import { HttpError } from '../../common/errors.js';
import { readBufferWithLimit } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import {
  DISGUISED_TS_MAX_PREFIX_BYTES,
  buildProxiedHlsUrl,
  fetchWithSafeRedirects,
  findDisguisedMpegTsOffset,
  hasDisguisedImageMagic,
  parseResolutionHeight,
  rewriteHlsManifest,
} from '../../integrations/video-provider/external-hls.provider.js';
import {
  MAX_PLAYLIST_BYTES,
  MAX_SINGLE_SEGMENT_BYTES,
  getCachedPlaylist,
  getCachedSegment,
  getOrFetchPlaylist,
  setCachedPlaylist,
  setCachedSegment,
  waitForInFlightSegment,
} from './hls-prewarm.cache.js';
import {
  signHlsProxyToken,
  verifyHlsProxyToken,
} from './playback-token.service.js';
import { recordCdnOutcome } from './cdn-health.service.js';

const STREAM_STALL_TIMEOUT_MS = 25_000;
const PLAYLIST_SNIFF_MAX_BYTES = 524288;
const VOD_PLAYLIST_CACHE_TTL_MS = 60_000;
const SHORT_PLAYLIST_CACHE_CONTROL = 'private, max-age=30';
const SHORT_SEGMENT_CACHE_CONTROL = 'private, max-age=60';
const BINARY_DISGUISED_MIME_TYPES = new Set([
  '',
  'application/octet-stream',
  'binary/octet-stream',
  'application/binary',
  'unknown/unknown',
]);

function sanitizeRangeHeader(rawRange) {
  if (typeof rawRange !== 'string') {
    return null;
  }
  const trimmed = rawRange.trim();
  return /^bytes=(?:\d+-\d*|-\d+)$/i.test(trimmed) ? trimmed : null;
}

function readChunkWithStallTimeout(reader, stallTimeoutMs, signal, onStall = null) {
  if (signal?.aborted) {
    return Promise.reject(new HttpError(504, 'Upstream media stream aborted', 'Gateway Timeout'));
  }
  return new Promise((resolve, reject) => {
    let settled = false;
    const cleanup = () => {
      clearTimeout(timer);
      signal?.removeEventListener('abort', onAbort);
    };
    const onAbort = () => {
      if (settled) return;
      settled = true;
      cleanup();
      reader.cancel().catch(() => {});
      reject(new HttpError(504, 'Upstream media stream aborted', 'Gateway Timeout'));
    };
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      cleanup();
      reader.cancel().catch(() => {});
      try {
        onStall?.();
      } catch {}
      reject(new HttpError(504, 'Upstream media stream stalled', 'Gateway Timeout'));
    }, stallTimeoutMs);
    signal?.addEventListener('abort', onAbort, { once: true });

    reader.read().then(
      (result) => {
        if (settled) return;
        settled = true;
        cleanup();
        resolve(result);
      },
      (err) => {
        if (settled) return;
        settled = true;
        cleanup();
        reject(err);
      }
    );
  });
}

function createStallGuardedReaderStream(
  reader,
  { stallTimeoutMs = STREAM_STALL_TIMEOUT_MS, signal = null, initialChunks = [], onStall = null } = {}
) {
  const pending = initialChunks.filter((chunk) => chunk && chunk.byteLength > 0);
  return new ReadableStream({
    async pull(controller) {
      if (pending.length > 0) {
        controller.enqueue(pending.shift());
        return;
      }
      try {
        const { done, value } = await readChunkWithStallTimeout(reader, stallTimeoutMs, signal, onStall);
        if (done) {
          controller.close();
          return;
        }
        if (value && value.byteLength > 0) {
          controller.enqueue(value);
        }
      } catch (err) {
        controller.error(err);
      }
    },
    cancel(reason) {
      return reader.cancel(reason).catch(() => {});
    },
  });
}

function createStallGuardedWebStream(
  webStream,
  { stallTimeoutMs = STREAM_STALL_TIMEOUT_MS, signal = null, initialChunks = [], onStall = null } = {}
) {
  const reader = webStream.getReader();
  return createStallGuardedReaderStream(reader, { stallTimeoutMs, signal, initialChunks, onStall });
}

async function peekAndStripDisguisedTsStream(
  webStream,
  { stallTimeoutMs, signal, expectedLength = null, onStall = null }
) {
  const reader = webStream.getReader();
  const chunks = [];
  let totalBytes = 0;
  let eof = false;

  const isFullyBuffered = () =>
    eof || (expectedLength !== null && !Number.isNaN(expectedLength) && totalBytes >= expectedLength);

  try {
    while (totalBytes < 6) {
      const { done, value } = await readChunkWithStallTimeout(reader, stallTimeoutMs, signal, onStall);
      if (done) {
        eof = true;
        break;
      }
      if (value && value.byteLength > 0) {
        const buf = Buffer.from(value);
        chunks.push(buf);
        totalBytes += buf.byteLength;
      }
    }

    if (totalBytes === 0) {
      return { stripped: false, bufferedBody: Buffer.alloc(0) };
    }

    let combined = chunks.length === 1 ? chunks[0] : Buffer.concat(chunks, totalBytes);
    if (!hasDisguisedImageMagic(combined)) {
      if (isFullyBuffered()) {
        await reader.cancel().catch(() => {});
        return { stripped: false, bufferedBody: combined };
      }
      return {
        stripped: false,
        stream: createStallGuardedReaderStream(reader, {
          stallTimeoutMs,
          signal,
          initialChunks: [combined],
          onStall,
        }),
      };
    }

    let tsOffset = findDisguisedMpegTsOffset(combined);
    while (tsOffset === -1 && !isFullyBuffered() && totalBytes < DISGUISED_TS_MAX_PREFIX_BYTES) {
      const { done, value } = await readChunkWithStallTimeout(reader, stallTimeoutMs, signal, onStall);
      if (done) {
        eof = true;
        break;
      }
      if (value && value.byteLength > 0) {
        const buf = Buffer.from(value);
        chunks.push(buf);
        totalBytes += buf.byteLength;
        combined = Buffer.concat(chunks, totalBytes);
        tsOffset = findDisguisedMpegTsOffset(combined);
      }
    }

    if (tsOffset !== -1) {
      const strippedPrefix = Buffer.from(combined.subarray(tsOffset));
      if (isFullyBuffered()) {
        await reader.cancel().catch(() => {});
        return { stripped: true, tsOffset, bufferedBody: strippedPrefix };
      }
      return {
        stripped: true,
        tsOffset,
        stream: createStallGuardedReaderStream(reader, {
          stallTimeoutMs,
          signal,
          initialChunks: [strippedPrefix],
          onStall,
        }),
      };
    }

    if (isFullyBuffered()) {
      await reader.cancel().catch(() => {});
      return { stripped: false, bufferedBody: combined };
    }
    return {
      stripped: false,
      stream: createStallGuardedReaderStream(reader, {
        stallTimeoutMs,
        signal,
        initialChunks: [combined],
        onStall,
      }),
    };
  } catch (err) {
    await reader.cancel().catch(() => {});
    throw err;
  }
}

async function peekBoundedPrefixStream(webStream, maxBytes, { stallTimeoutMs, signal, onStall = null }) {
  const reader = webStream.getReader();
  const chunks = [];
  let totalBytes = 0;

  try {
    while (totalBytes <= maxBytes) {
      const { done, value } = await readChunkWithStallTimeout(reader, stallTimeoutMs, signal, onStall);
      if (done) {
        const body = chunks.length === 1 ? chunks[0] : Buffer.concat(chunks, totalBytes);
        return { exceeded: false, body, reader: null };
      }
      if (value && value.byteLength > 0) {
        const buf = Buffer.from(value);
        chunks.push(buf);
        totalBytes += buf.byteLength;
      }
    }
    const prefix = chunks.length === 1 ? chunks[0] : Buffer.concat(chunks, totalBytes);
    return { exceeded: true, prefix, reader };
  } catch (err) {
    await reader.cancel().catch(() => {});
    throw err;
  }
}

function maybeCachePlaylist(url, headers, finalUrl, manifestText, { isShortProxy, cleanRange }) {
  if (cleanRange || !manifestText.trimStart().startsWith('#EXTM3U')) {
    return;
  }
  if (isShortProxy) {
    setCachedPlaylist(url, headers, { finalUrl, manifestText });
    return;
  }
  if (/^#EXT-X-ENDLIST\b/m.test(manifestText)) {
    setCachedPlaylist(url, headers, {
      finalUrl,
      manifestText,
      expiresAt: Date.now() + VOD_PLAYLIST_CACHE_TTL_MS,
    });
  }
}

export async function proxyHlsRequest({
  token,
  rangeHeader = null,
  stream = false,
  signal = null,
  method = 'GET',
  stallTimeoutMs = STREAM_STALL_TIMEOUT_MS,
  apiPublicUrl = env.apiPublicUrl,
}) {
  if (!token) {
    throw new HttpError(400, 'Missing token query parameter');
  }

  const claims = verifyHlsProxyToken(token);
  if (!claims.url || typeof claims.url !== 'string') {
    throw new HttpError(401, 'Playback token missing target URL', 'Unauthorized');
  }

  const cleanRange = sanitizeRangeHeader(rangeHeader);
  const normalizedMethod = String(method || 'GET').trim().toUpperCase();
  const claimHeaders = claims.headers || {};
  const isShortProxy = typeof claims.sessionId === 'string' && claims.sessionId.startsWith('short:');
  const playlistCacheControl = isShortProxy ? SHORT_PLAYLIST_CACHE_CONTROL : 'no-store';

  const rewritePlaylist = (manifestText, baseUrl) => {
    const rewritten = rewriteHlsManifest({
      manifestText,
      baseUrl,
      maxResolutionHeight: parseResolutionHeight(claims.maxResolution),
      signUrl: (resolvedUrl) => {
        const childToken = signHlsProxyToken({
          url: resolvedUrl,
          headers: claimHeaders,
          sessionId: claims.sessionId,
          episodeId: claims.episodeId,
          maxResolution: claims.maxResolution ?? null,
        });
        return buildProxiedHlsUrl({
          apiPublicUrl: apiPublicUrl || env.apiPublicUrl,
          token: childToken,
        });
      },
    });
    return {
      status: 200,
      isPlaylist: true,
      contentType: 'application/vnd.apple.mpegurl; charset=utf-8',
      cacheControl: playlistCacheControl,
      contentRange: null,
      acceptRanges: null,
      body: rewritten,
    };
  };

  if (normalizedMethod === 'HEAD') {
    if (!cleanRange) {
      const cachedPlaylist = getCachedPlaylist(claims.url, claimHeaders);
      if (cachedPlaylist) {
        return {
          status: 200,
          isPlaylist: true,
          contentType: 'application/vnd.apple.mpegurl; charset=utf-8',
          contentLength: null,
          cacheControl: playlistCacheControl,
          contentRange: null,
          acceptRanges: null,
          body: Buffer.alloc(0),
        };
      }
    }
    const cachedSegForHead = getCachedSegment(claims.url, claimHeaders, cleanRange);
    if (cachedSegForHead) {
      return {
        status: cachedSegForHead.status,
        isPlaylist: false,
        contentType: cachedSegForHead.contentType,
        contentLength: String(cachedSegForHead.body.byteLength),
        cacheControl: isShortProxy ? SHORT_SEGMENT_CACHE_CONTROL : 'private, max-age=30',
        contentRange: cachedSegForHead.contentRange,
        acceptRanges: cachedSegForHead.acceptRanges,
        body: Buffer.alloc(0),
      };
    }
    const headUpstreamHeaders = {
      ...claimHeaders,
      ...(cleanRange ? { range: cleanRange } : {}),
    };
    const headStartedAt = Date.now();
    let headRes;
    let headFinalUrl;
    try {
      const probe = await fetchWithSafeRedirects(
        claims.url,
        headUpstreamHeaders,
        3,
        { signal, method: 'HEAD' }
      );
      headRes = probe.response;
      headFinalUrl = probe.finalUrl;
      if (headRes.status === 405 || headRes.status === 501) {
        headRes.body?.cancel?.().catch(() => {});
        const fallbackProbe = await fetchWithSafeRedirects(
          claims.url,
          { ...claimHeaders, range: cleanRange || 'bytes=0-0' },
          3,
          { signal, method: 'GET' }
        );
        headRes = fallbackProbe.response;
        headFinalUrl = fallbackProbe.finalUrl;
      }
      recordCdnOutcome(headFinalUrl || claims.url, {
        ok: headRes.ok,
        latencyMs: Date.now() - headStartedAt,
        statusCode: headRes.status,
      });
    } catch (err) {
      if (!signal?.aborted && !(err instanceof HttpError && err.statusCode === 403)) {
        recordCdnOutcome(claims.url, {
          ok: false,
          latencyMs: Date.now() - headStartedAt,
          statusCode: 0,
        });
      }
      throw err;
    }
    headRes.body?.cancel?.().catch(() => {});
    if (!headRes.ok) {
      throw new HttpError(502, `Upstream HLS origin returned HTTP ${headRes.status}`, 'Bad Gateway');
    }
    const rawHeadType = headRes.headers.get('content-type') || '';
    const lowerHeadType = rawHeadType.trim().toLowerCase();
    const isHeadPlaylist =
      lowerHeadType.includes('mpegurl') || headFinalUrl.toLowerCase().split('?')[0].endsWith('.m3u8');
    const headEncoding = (headRes.headers.get('content-encoding') || '').trim().toLowerCase();
    const headLength =
      isHeadPlaylist || (headEncoding && headEncoding !== 'identity')
        ? null
        : headRes.headers.get('content-length') || null;
    const headAcceptRanges =
      headRes.headers.get('accept-ranges') ||
      (headRes.status === 206 || lowerHeadType.includes('mp4') || lowerHeadType.includes('webm')
        ? 'bytes'
        : null);
    return {
      status: headRes.status === 206 ? 206 : 200,
      isPlaylist: isHeadPlaylist,
      contentType: isHeadPlaylist
        ? 'application/vnd.apple.mpegurl; charset=utf-8'
        : rawHeadType || 'application/octet-stream',
      contentLength: headLength,
      cacheControl: isHeadPlaylist ? playlistCacheControl : headRes.headers.get('cache-control') || null,
      contentRange: isHeadPlaylist ? null : headRes.headers.get('content-range') || null,
      acceptRanges: isHeadPlaylist ? null : headAcceptRanges,
      body: Buffer.alloc(0),
    };
  }

  if (!cleanRange) {
    const cachedPlaylist = getCachedPlaylist(claims.url, claimHeaders);
    if (cachedPlaylist) {
      return rewritePlaylist(cachedPlaylist.manifestText, cachedPlaylist.finalUrl);
    }
    if (isShortProxy && claims.url.toLowerCase().split('?')[0].endsWith('.m3u8')) {
      const playlistEntry = await getOrFetchPlaylist({
        url: claims.url,
        headers: claimHeaders,
        signal,
      });
      return rewritePlaylist(playlistEntry.manifestText, playlistEntry.finalUrl);
    }
  }

  let cachedSegment = getCachedSegment(claims.url, claimHeaders, cleanRange);
  if (!cachedSegment) {
    const inFlight = waitForInFlightSegment(claims.url, claimHeaders, cleanRange, signal);
    if (inFlight) {
      try {
        cachedSegment = await inFlight;
      } catch (err) {
        if (signal?.aborted) {
          throw err;
        }
      }
    }
  }
  if (cachedSegment) {
    return {
      status: cachedSegment.status,
      isPlaylist: false,
      contentType: cachedSegment.contentType,
      contentLength: String(cachedSegment.body.byteLength),
      cacheControl: isShortProxy ? SHORT_SEGMENT_CACHE_CONTROL : 'private, max-age=30',
      contentRange: cachedSegment.contentRange,
      acceptRanges: cachedSegment.acceptRanges,
      body: cachedSegment.body,
    };
  }

  const upstreamHeaders = {
    ...claimHeaders,
    ...(cleanRange ? { range: cleanRange } : {}),
  };

  const fetchStartedAt = Date.now();
  let response;
  let finalUrl;
  try {
    const fetched = await fetchWithSafeRedirects(claims.url, upstreamHeaders, 3, {
      signal,
    });
    response = fetched.response;
    finalUrl = fetched.finalUrl;
    recordCdnOutcome(finalUrl || claims.url, {
      ok: response.ok,
      latencyMs: Date.now() - fetchStartedAt,
      statusCode: response.status,
    });
  } catch (err) {
    if (!signal?.aborted && !(err instanceof HttpError && err.statusCode === 403)) {
      recordCdnOutcome(claims.url, {
        ok: false,
        latencyMs: Date.now() - fetchStartedAt,
        statusCode: 0,
      });
    }
    throw err;
  }
  const onStreamStall = () => {
    recordCdnOutcome(finalUrl || claims.url, {
      ok: false,
      stalled: true,
      statusCode: 504,
    });
  };
  if (!response.ok) {
    response.body?.cancel?.().catch(() => {});
    throw new HttpError(502, `Upstream HLS origin returned HTTP ${response.status}`, 'Bad Gateway');
  }

  const contentType = response.headers.get('content-type') || '';
  const lowerContentType = contentType.trim().toLowerCase();
  const mimeType = lowerContentType.split(';')[0].trim();
  const isPlaylist =
    lowerContentType.includes('mpegurl') ||
    finalUrl.toLowerCase().split('?')[0].endsWith('.m3u8');

  const upstreamEncoding = (response.headers.get('content-encoding') || '').trim().toLowerCase();
  const safeContentLength =
    upstreamEncoding && upstreamEncoding !== 'identity'
      ? null
      : response.headers.get('content-length') || null;

  if (isPlaylist) {
    const manifestBuf = await readBufferWithLimit(response, MAX_PLAYLIST_BYTES);
    const manifestText = manifestBuf.toString('utf8');
    maybeCachePlaylist(claims.url, claimHeaders, finalUrl, manifestText, {
      isShortProxy,
      cleanRange,
    });
    return rewritePlaylist(manifestText, finalUrl);
  }

  const acceptRanges =
    response.headers.get('accept-ranges') ||
    (response.status === 206 ||
    lowerContentType.includes('mp4') ||
    lowerContentType.includes('webm')
      ? 'bytes'
      : null);

  const parsedLength = safeContentLength !== null ? Number.parseInt(safeContentLength, 10) : null;
  const canSniffLength =
    parsedLength === null ||
    (!Number.isNaN(parsedLength) && parsedLength >= 0 && parsedLength <= PLAYLIST_SNIFF_MAX_BYTES);

  if ((mimeType === '' || mimeType === 'text/plain') && canSniffLength) {
    const status = response.status === 206 ? 206 : 200;
    let buf = null;

    if (response.body && typeof response.body.getReader === 'function') {
      const peeked = await peekBoundedPrefixStream(response.body, PLAYLIST_SNIFF_MAX_BYTES, {
        stallTimeoutMs,
        signal,
        onStall: onStreamStall,
      });
      if (peeked.exceeded) {
        const tsOffset = findDisguisedMpegTsOffset(peeked.prefix);
        if (tsOffset !== -1) {
          const strippedPrefix = Buffer.from(peeked.prefix.subarray(tsOffset));
          const tsStream = createStallGuardedReaderStream(peeked.reader, {
            stallTimeoutMs,
            signal,
            initialChunks: [strippedPrefix],
            onStall: onStreamStall,
          });
          if (stream) {
            return {
              status,
              isPlaylist: false,
              contentType: 'video/mp2t',
              contentLength: null,
              cacheControl: isShortProxy
                ? SHORT_SEGMENT_CACHE_CONTROL
                : response.headers.get('cache-control') || null,
              contentRange: null,
              acceptRanges: null,
              stream: tsStream,
            };
          }
          const bodyBuf = await readBufferWithLimit(
            new Response(tsStream),
            MAX_SINGLE_SEGMENT_BYTES
          );
          return {
            status,
            isPlaylist: false,
            contentType: 'video/mp2t',
            contentLength: String(bodyBuf.byteLength),
            cacheControl: isShortProxy
              ? SHORT_SEGMENT_CACHE_CONTROL
              : response.headers.get('cache-control') || null,
            contentRange: null,
            acceptRanges: null,
            body: bodyBuf,
          };
        }
        const passStream = createStallGuardedReaderStream(peeked.reader, {
          stallTimeoutMs,
          signal,
          initialChunks: [peeked.prefix],
          onStall: onStreamStall,
        });
        const resolvedType = contentType || 'application/octet-stream';
        if (stream) {
          return {
            status,
            isPlaylist: false,
            contentType: resolvedType,
            contentLength: safeContentLength,
            cacheControl: response.headers.get('cache-control') || null,
            contentRange: response.headers.get('content-range') || null,
            acceptRanges,
            stream: passStream,
          };
        }
        const bodyBuf = await readBufferWithLimit(
          new Response(passStream),
          MAX_SINGLE_SEGMENT_BYTES
        );
        return {
          status,
          isPlaylist: false,
          contentType: resolvedType,
          contentLength: String(bodyBuf.byteLength),
          cacheControl: response.headers.get('cache-control') || null,
          contentRange: response.headers.get('content-range') || null,
          acceptRanges,
          body: bodyBuf,
        };
      }
      buf = peeked.body;
    } else {
      buf = await readBufferWithLimit(response, MAX_SINGLE_SEGMENT_BYTES);
    }

    const textCandidate = buf.toString('utf8');
    if (textCandidate.trimStart().startsWith('#EXTM3U')) {
      maybeCachePlaylist(claims.url, claimHeaders, finalUrl, textCandidate, {
        isShortProxy,
        cleanRange,
      });
      return rewritePlaylist(textCandidate, finalUrl);
    }
    const tsOffset = findDisguisedMpegTsOffset(buf);
    if (tsOffset !== -1) {
      const tsBuf = Buffer.from(buf.subarray(tsOffset));
      if (isShortProxy && tsBuf.byteLength <= MAX_SINGLE_SEGMENT_BYTES) {
        setCachedSegment(claims.url, claimHeaders, cleanRange, {
          status,
          contentType: 'video/mp2t',
          body: tsBuf,
          acceptRanges: null,
          contentRange: null,
        });
      }
      return {
        status,
        isPlaylist: false,
        contentType: 'video/mp2t',
        contentLength: String(tsBuf.byteLength),
        cacheControl: isShortProxy
          ? SHORT_SEGMENT_CACHE_CONTROL
          : response.headers.get('cache-control') || null,
        contentRange: null,
        acceptRanges: null,
        body: tsBuf,
      };
    }
    const resolvedType = contentType || 'application/octet-stream';
    const contentRange = response.headers.get('content-range') || null;
    if (isShortProxy && buf.byteLength <= MAX_SINGLE_SEGMENT_BYTES) {
      setCachedSegment(claims.url, claimHeaders, cleanRange, {
        status,
        contentType: resolvedType,
        body: buf,
        acceptRanges,
        contentRange,
      });
    }
    return {
      status,
      isPlaylist: false,
      contentType: resolvedType,
      contentLength: String(buf.byteLength),
      cacheControl: isShortProxy
        ? SHORT_SEGMENT_CACHE_CONTROL
        : response.headers.get('cache-control') || null,
      contentRange,
      acceptRanges,
      body: buf,
    };
  }

  const isDisguisedImage = lowerContentType.startsWith('image/');
  const isTsSegment =
    lowerContentType.includes('mp2t') || finalUrl.toLowerCase().split('?')[0].endsWith('.ts');
  const isBinaryDisguisedCandidate = isDisguisedImage || BINARY_DISGUISED_MIME_TYPES.has(mimeType);
  const shouldCacheShortTs =
    isShortProxy &&
    !cleanRange &&
    (isTsSegment || isDisguisedImage) &&
    parsedLength !== null &&
    !Number.isNaN(parsedLength) &&
    parsedLength >= 0 &&
    parsedLength <= MAX_SINGLE_SEGMENT_BYTES;

  if (stream && response.body && !shouldCacheShortTs) {
    if (isBinaryDisguisedCandidate) {
      const peeked = await peekAndStripDisguisedTsStream(response.body, {
        stallTimeoutMs,
        signal,
        expectedLength: parsedLength,
        onStall: onStreamStall,
      });
      const status = response.status === 206 ? 206 : 200;
      if (peeked.stripped) {
        const adjustedLength = peeked.bufferedBody
          ? String(peeked.bufferedBody.byteLength)
          : parsedLength !== null && !Number.isNaN(parsedLength)
            ? String(Math.max(0, parsedLength - peeked.tsOffset))
            : null;
        return {
          status,
          isPlaylist: false,
          contentType: 'video/mp2t',
          contentLength: adjustedLength,
          cacheControl: isShortProxy
            ? SHORT_SEGMENT_CACHE_CONTROL
            : response.headers.get('cache-control') || null,
          contentRange: null,
          acceptRanges: null,
          ...(peeked.stream ? { stream: peeked.stream } : { body: peeked.bufferedBody }),
        };
      }
      return {
        status,
        isPlaylist: false,
        contentType: contentType || 'application/octet-stream',
        contentLength: peeked.bufferedBody ? String(peeked.bufferedBody.byteLength) : safeContentLength,
        cacheControl: response.headers.get('cache-control') || null,
        contentRange: response.headers.get('content-range') || null,
        acceptRanges,
        ...(peeked.stream ? { stream: peeked.stream } : { body: peeked.bufferedBody }),
      };
    }
    return {
      status: response.status === 206 ? 206 : 200,
      isPlaylist: false,
      contentType: contentType || 'application/octet-stream',
      contentLength: safeContentLength,
      cacheControl: response.headers.get('cache-control') || null,
      contentRange: response.headers.get('content-range') || null,
      acceptRanges,
      stream: createStallGuardedWebStream(response.body, {
        stallTimeoutMs,
        signal,
        onStall: onStreamStall,
      }),
    };
  }

  const rawBody = await readBufferWithLimit(response, MAX_SINGLE_SEGMENT_BYTES);
  const status = response.status === 206 ? 206 : 200;
  if (isBinaryDisguisedCandidate) {
    const tsOffset = findDisguisedMpegTsOffset(rawBody);
    if (tsOffset !== -1) {
      const tsBuf = Buffer.from(rawBody.subarray(tsOffset));
      if (isShortProxy && tsBuf.byteLength <= MAX_SINGLE_SEGMENT_BYTES) {
        setCachedSegment(claims.url, claimHeaders, cleanRange, {
          status,
          contentType: 'video/mp2t',
          body: tsBuf,
          acceptRanges: null,
          contentRange: null,
        });
      }
      return {
        status,
        isPlaylist: false,
        contentType: 'video/mp2t',
        contentLength: String(tsBuf.byteLength),
        cacheControl: isShortProxy
          ? SHORT_SEGMENT_CACHE_CONTROL
          : response.headers.get('cache-control') || null,
        contentRange: null,
        acceptRanges: null,
        body: tsBuf,
      };
    }
  }
  const body = rawBody;
  const resolvedType = contentType || 'application/octet-stream';
  const contentRange = response.headers.get('content-range') || null;
  if (isShortProxy && body.byteLength <= MAX_SINGLE_SEGMENT_BYTES) {
    setCachedSegment(claims.url, claimHeaders, cleanRange, {
      status,
      contentType: resolvedType,
      body,
      acceptRanges,
      contentRange,
    });
  }
  return {
    status,
    isPlaylist: false,
    contentType: resolvedType,
    contentLength: isShortProxy ? String(body.byteLength) : safeContentLength,
    cacheControl: isShortProxy
      ? SHORT_SEGMENT_CACHE_CONTROL
      : response.headers.get('cache-control') || null,
    contentRange,
    acceptRanges,
    body,
  };
}
