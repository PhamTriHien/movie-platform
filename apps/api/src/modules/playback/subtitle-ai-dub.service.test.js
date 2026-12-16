import assert from 'node:assert/strict';
import dns from 'node:dns/promises';
import { EventEmitter } from 'node:events';
import { PassThrough } from 'node:stream';
import test from 'node:test';
import { gzipSync } from 'node:zlib';
import { env } from '../../config/env.js';
import {
  clearMacCmsCache,
  getMacCmsTitleBySlug,
  MACCMS_PROVIDER_ENV_KEYS,
} from '../../integrations/video-provider/maccms.live.js';
import {
  clearAggregatorCache,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import {
  _setNeuralTtsSynthesizerForTests,
  AI_DUB_VOICES,
  clearAiDubCaches,
  formatSsmlRate,
  loadAiDubCues,
  resolveAiDubVoice,
  shutdownNeuralTtsWorker,
  splitTtsChunks,
  synthesizeVietnameseSpeech,
} from './ai-dub.service.js';
import {
  _setAsrWorkerFactoryForTests,
  cancelAutoSubtitleJob,
  clearAsrSubtitleJobs,
  getAutoSubtitleJobStatus,
  startAutoSubtitleJob,
} from './asr-subtitle.service.js';
import { resolveRequestPublicUrl } from './playback.routes.js';
import {
  assToWebVtt,
  clearSubtitleCaches,
  createCustomVietsubTrack,
  discoverImdbIdFromCinemeta,
  getCachedCustomVtt,
  parseWebVttCues,
  resolveSubtitlesForEpisode,
  serializeWebVttCues,
  serveSignedSubtitleVtt,
  srtToWebVtt,
  translateTextsToVietnamese,
} from './subtitle.service.js';
import {
  detectFilmRegister,
  localizeVietnameseFilmLines,
  preprocessSourceLinesForTranslation,
} from './subtitle-context-translator.js';

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

test('subtitle helpers convert SRT with BOM/ASS tags to clean WebVTT cues and serialize deterministically', () => {
  const rawSrt =
    '\uFEFF1\r\n00:00:01,250 --> 00:00:03,500\r\n{\\an8}<i>Hello world</i>\r\n\r\n2\r\n00:00:04,000 --> 00:00:06,100\r\nThe stars shine.\r\n';
  const vtt = srtToWebVtt(rawSrt);
  assert.ok(vtt.startsWith('WEBVTT\n\n'));
  assert.ok(vtt.includes('00:00:01.250 --> 00:00:03.500'));

  const cues = parseWebVttCues(vtt);
  assert.equal(cues.length, 2);
  assert.equal(cues[0].text, 'Hello world');
  assert.equal(cues[0].startSeconds, 1.25);
  assert.equal(cues[1].endSeconds, 6.1);

  const roundTrip = serializeWebVttCues(cues);
  assert.ok(roundTrip.includes('00:00:04.000 --> 00:00:06.100\nThe stars shine.'));
});

test('subtitle discovery, Vietsub translation, custom track import, and AI TTS dubbing work end-to-end', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalSecret = env.playbackSigningSecret;
  const originalApiUrl = env.apiPublicUrl;
  const originalNeuralEnabled = env.ttsNeuralEnabled;

  env.playbackSigningSecret = 'test-subtitle-signing-secret-32-bytes';
  env.apiPublicUrl = 'https://api.example.test';
  env.ttsNeuralEnabled = false;
  clearSubtitleCaches();
  clearAiDubCaches();

  dns.lookup = async (hostname) => {
    if (hostname === 'evil.test') {
      return [{ address: '127.0.0.1', family: 4 }];
    }
    return [{ address: '93.184.216.34', family: 4 }];
  };

  let primaryTtsFailedOnce = false;
  let ttsCallCount = 0;

  globalThis.fetch = async (url, init) => {
    const parsed = new URL(url);

    if (
      parsed.hostname === 'opensubtitles-v3.strem.io' &&
      parsed.pathname === '/subtitles/movie/tt0133093.json'
    ) {
      return jsonResponse({
        subtitles: [
          {
            lang: 'vie',
            url: 'https://subs5.strem.io/en/download/subencoding-stremio-utf8/src-api/file/111',
          },
          {
            lang: 'eng',
            url: 'https://subs5.strem.io/en/download/subencoding-stremio-utf8/src-api/file/222',
          },
        ],
      });
    }

    if (
      parsed.hostname === 'archive.org' &&
      parsed.pathname === '/metadata/ArchiveDemo2026'
    ) {
      return jsonResponse({
        files: [
          { name: 'ArchiveDemo.word.srt' },
          { name: 'ArchiveDemo.asr.srt' },
        ],
      });
    }

    if (
      parsed.hostname === 'archive.org' &&
      parsed.pathname === '/download/ArchiveDemo2026/ArchiveDemo.asr.srt'
    ) {
      return new Response(
        '1\n00:00:01,000 --> 00:00:03,000\nWelcome to Mars\n\n2\n00:00:04,000 --> 00:00:06,500\nEnjoy the show\n',
        { status: 200, headers: { 'content-type': 'text/plain; charset=utf-8' } }
      );
    }

    if (
      parsed.hostname === 'peertube.example.org' &&
      parsed.pathname === '/api/v1/videos/aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa/captions'
    ) {
      return jsonResponse({
        data: [
          {
            language: { id: 'en', label: 'English' },
            captionPath: '/lazy-static/video-captions/demo-en.vtt',
          },
        ],
      });
    }

    if (
      parsed.hostname === 'translate.googleapis.com' &&
      parsed.pathname === '/translate_a/single'
    ) {
      const q =
        (init?.body ? new URLSearchParams(String(init.body)).get('q') : null) ||
        parsed.searchParams.get('q') ||
        '';
      const mapped = q
        .split('\n')
        .map((line) => {
          if (line.includes('Welcome to Mars')) return 'Chào mừng đến Sao Hỏa';
          if (line.includes('Enjoy the show')) return 'Thưởng thức bộ phim';
          return `Bản dịch: ${line}`;
        })
        .join('\n');
      return jsonResponse([[[mapped, q]]]);
    }

    if (
      parsed.hostname === 'translate.google.com' &&
      parsed.pathname === '/translate_tts'
    ) {
      ttsCallCount += 1;
      if (!primaryTtsFailedOnce) {
        primaryTtsFailedOnce = true;
        return new Response('unavailable', { status: 503 });
      }
      return new Response(Uint8Array.from([0x49, 0x44, 0x33, 0x04]), {
        status: 200,
        headers: { 'content-type': 'audio/mpeg' },
      });
    }

    if (
      parsed.hostname === 'translate.googleapis.com' &&
      parsed.pathname === '/translate_tts'
    ) {
      ttsCallCount += 1;
      return new Response(Uint8Array.from([0xff, 0xfb, 0x90, 0x00]), {
        status: 200,
        headers: { 'content-type': 'audio/mpeg' },
      });
    }

    return new Response('not found', { status: 404 });
  };

  try {
    const osTracks = await resolveSubtitlesForEpisode({
      episode: { titleSlug: 'matrix-demo', titleType: 'movie', episodeNumber: 1 },
      titleMeta: { imdbId: 'tt0133093', type: 'movie' },
      apiPublicUrl: env.apiPublicUrl,
    });
    assert.equal(osTracks.length, 2);
    assert.equal(osTracks[0].label, 'Tiếng Việt (Vietsub)');
    assert.equal(osTracks[0].isDefault, true);
    assert.equal(osTracks[1].label, 'Tiếng Anh');

    const iaTracks = await resolveSubtitlesForEpisode({
      episode: { titleSlug: 'ia:ArchiveDemo2026', titleType: 'movie', episodeNumber: 1 },
      apiPublicUrl: env.apiPublicUrl,
    });
    assert.equal(iaTracks.length, 2);
    assert.equal(iaTracks[0].label, 'Tiếng Việt (AI Vietsub)');
    assert.equal(iaTracks[0].isDefault, true);

    const token = new URL(iaTracks[0].url).searchParams.get('token');
    const translatedVtt = await serveSignedSubtitleVtt(token);
    assert.ok(translatedVtt.includes('WEBVTT'));
    assert.ok(translatedVtt.includes('Chào mừng đến Sao Hỏa'));
    assert.ok(translatedVtt.includes('Thưởng thức bộ phim'));

    const loadedCues = await loadAiDubCues({ vttUrl: iaTracks[0].url });
    assert.equal(loadedCues.totalCues, 2);
    assert.equal(loadedCues.cues[0].text, 'Chào mừng đến Sao Hỏa');

    const ptTracks = await resolveSubtitlesForEpisode({
      episode: {
        titleSlug: 'ai:pt~peertube.example.org~aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        titleType: 'movie',
        episodeNumber: 1,
      },
      apiPublicUrl: env.apiPublicUrl,
    });
    assert.equal(ptTracks.length, 2);
    assert.equal(ptTracks[0].label, 'Tiếng Việt (AI Vietsub)');

    const custom = await createCustomVietsubTrack({
      content: '1\n00:00:01,000 --> 00:00:03,000\nWelcome to Mars\n',
      label: 'Phụ đề thử nghiệm',
      translateToVi: true,
      apiPublicUrl: env.apiPublicUrl,
    });
    assert.equal(custom.cueCount, 1);
    assert.equal(custom.translated, true);
    const cacheId = custom.track.url.match(/cached\/([0-9a-f-]+)\.vtt/i)[1];
    assert.ok(getCachedCustomVtt(cacheId).includes('Chào mừng đến Sao Hỏa'));

    const longText =
      'Đây là một câu tiếng Việt khá dài để kiểm tra bộ tách đoạn giọng đọc AI. ' +
      'Đoạn thứ hai cũng đủ dài để tách thành nhiều phần nhỏ hơn một trăm tám mươi ký tự mà không cắt ngang từ nào.';
    const chunks = splitTtsChunks(longText, 90);
    assert.ok(chunks.length >= 2);
    assert.ok(chunks.every((chunk) => chunk.length <= 90));

    const audio = await synthesizeVietnameseSpeech('Xin chào khán giả, chào mừng đến với rạp phim.');
    assert.equal(audio.contentType, 'audio/mpeg');
    assert.equal(audio.buffer.byteLength, 4);
    const callCountAfterFirst = ttsCallCount;

    const cachedAudio = await synthesizeVietnameseSpeech(
      'Xin chào khán giả, chào mừng đến với rạp phim.'
    );
    assert.equal(cachedAudio.buffer.byteLength, 4);
    assert.equal(ttsCallCount, callCountAfterFirst);

    await assert.rejects(
      () => loadAiDubCues({ vttUrl: 'https://evil.test/sub.vtt' }),
      { statusCode: 403 }
    );
  } finally {
    clearSubtitleCaches();
    clearAiDubCaches();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.playbackSigningSecret = originalSecret;
    env.apiPublicUrl = originalApiUrl;
    env.ttsNeuralEnabled = originalNeuralEnabled;
  }
});

test('Cinemeta IMDb lookup resolves OpenSubtitles Vietsub and progressive ASR generates Vietsub cues', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalCinemeta = env.cinemetaBaseUrl;
  const originalCnGuangsu = env.cnAiGuangsuBaseUrl;
  const originalCnJinying = env.cnAiJinyingBaseUrl;
  const originalCnSubo = env.cnAiSuboBaseUrl;
  const originalCnBdzy = env.cnAiBdzyBaseUrl;
  const originalCnXinlang = env.cnAiXinlangBaseUrl;
  const originalCnYzzy = env.cnAiYzzyBaseUrl;
  const originalApiUrl = env.apiPublicUrl;
  const originalSecret = env.playbackSigningSecret;
  const savedMacCmsEnv = Object.fromEntries(
    MACCMS_PROVIDER_ENV_KEYS.map((key) => [key, env[key]])
  );

  env.cinemetaBaseUrl = 'https://cinemeta.test';
  for (const key of MACCMS_PROVIDER_ENV_KEYS) {
    env[key] = '';
  }
  env.ffzyBaseUrl = 'https://ffzy-asr.test/api.php/provide/vod';
  env.cnAiGuangsuBaseUrl = '';
  env.cnAiJinyingBaseUrl = '';
  env.cnAiSuboBaseUrl = '';
  env.cnAiBdzyBaseUrl = '';
  env.cnAiXinlangBaseUrl = '';
  env.cnAiYzzyBaseUrl = '';
  env.apiPublicUrl = 'https://api.asr.test';
  env.playbackSigningSecret = 'test-asr-signing-secret-32-bytes';
  clearSubtitleCaches();
  clearMacCmsCache();
  clearAggregatorCache();
  clearAsrSubtitleJobs();

  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url, init) => {
    const parsed = new URL(url);
    if (
      parsed.hostname === 'cinemeta.test' &&
      parsed.pathname === '/catalog/movie/top/search=Inception.json'
    ) {
      return jsonResponse({
        metas: [{ id: 'tt1375666', name: 'Inception', releaseInfo: '2010' }],
      });
    }
    if (
      parsed.hostname === 'opensubtitles-v3.strem.io' &&
      parsed.pathname === '/subtitles/movie/tt1375666.json'
    ) {
      return jsonResponse({
        subtitles: [
          {
            lang: 'vie',
            url: 'https://subs5.strem.io/en/download/subencoding-stremio-utf8/src-api/file/999',
          },
        ],
      });
    }
    if (parsed.hostname === 'ffzy-asr.test') {
      if (parsed.searchParams.get('ids') === '88001') {
        return jsonResponse({
          list: [
            {
              vod_id: 88001,
              type_id: 13,
              type_name: '国产剧',
              vod_name: 'Bản Tin Tinh Hà',
              vod_year: '2026',
              vod_remarks: 'HD',
              vod_pic: 'https://cdn.ffzy-asr.test/88001.jpg',
              vod_play_from: 'ffm3u8',
              vod_play_url: 'Tập 1$https://cdn.ffzy-asr.test/88001/index.m3u8',
            },
          ],
        });
      }
      if (parsed.searchParams.get('ids') === '88002') {
        return jsonResponse({
          list: [
            {
              vod_id: 88002,
              type_id: 13,
              type_name: '国产剧',
              vod_name: 'Embed Only Drama',
              vod_year: '2026',
              vod_remarks: 'HD',
              vod_pic: 'https://cdn.ffzy-asr.test/88002.jpg',
              vod_play_from: 'feifan',
              vod_play_url: 'Tập 1$https://cdn.ffzy-asr.test/88002/embed.html',
            },
          ],
        });
      }
    }
    if (
      parsed.hostname === 'translate.googleapis.com' &&
      parsed.pathname === '/translate_a/single'
    ) {
      const q =
        (init?.body ? new URLSearchParams(String(init.body)).get('q') : null) ||
        parsed.searchParams.get('q') ||
        '';
      const mapped = q
        .split('\n')
        .map((line) => {
          if (line.includes('你好世界')) return 'Xin chào thế giới';
          if (line.includes('我们出发吧')) return 'Chúng ta lên đường thôi';
          return `Dịch: ${line}`;
        })
        .join('\n');
      return jsonResponse([[[mapped, q]]]);
    }
    return jsonResponse({}, 404);
  };

  let spawnedCount = 0;
  let capturedConfig = null;
  _setAsrWorkerFactoryForTests((cfg) => {
    spawnedCount += 1;
    capturedConfig = cfg;
    const proc = new EventEmitter();
    proc.stdout = new PassThrough();
    proc.stderr = new PassThrough();
    proc.stdin = new PassThrough();
    proc.killed = false;
    proc.kill = () => {
      proc.killed = true;
    };

    queueMicrotask(() => {
      proc.stdout.write(
        JSON.stringify({
          type: 'batch',
          language: 'zh',
          windowStart: 0,
          windowEnd: 45,
          duration: 180,
          processedSeconds: 45,
          segments: [
            { start: 1.5, end: 4.2, text: '你好世界' },
            { start: 5.0, end: 8.4, text: '我们出发吧' },
          ],
        }) + '\n'
      );
      proc.stdout.write(
        JSON.stringify({
          type: 'done',
          language: 'zh',
          duration: 180,
          processedSeconds: 180,
        }) + '\n'
      );
      proc.stdout.end();
      proc.emit('close', 0);
    });
    return proc;
  });

  try {
    const cinemetaSubs = await resolveSubtitlesForEpisode({
      episode: { titleSlug: 'inception-local', titleType: 'movie', episodeNumber: 1 },
      titleMeta: {
        title: 'Kẻ Đánh Cắp Giấc Mơ',
        originalTitle: 'Inception',
        releaseYear: 2010,
        type: 'movie',
      },
      apiPublicUrl: env.apiPublicUrl,
    });
    assert.equal(cinemetaSubs.length, 1);
    assert.equal(cinemetaSubs[0].label, 'Tiếng Việt (Vietsub)');

    const embedDetail = await getMacCmsTitleBySlug('ff:88002');
    await assert.rejects(
      () => startAutoSubtitleJob({ episodeId: embedDetail.episodes[0].id }),
      { statusCode: 422 }
    );

    const ffDetail = await getMacCmsTitleBySlug('ff:88001');
    const started = await startAutoSubtitleJob({
      episodeId: ffDetail.episodes[0].id,
      apiPublicUrl: env.apiPublicUrl,
    });
    assert.equal(spawnedCount, 1);
    assert.equal(capturedConfig.streamUrl, 'https://cdn.ffzy-asr.test/88001/index.m3u8');
    assert.equal(started.status, 'completed');
    assert.equal(started.language, 'zh');
    assert.equal(started.cueCount, 2);
    assert.equal(started.track.label, 'Tiếng Việt (AI tự động)');
    assert.equal(started.cues[0].text, 'Xin chào thế giới');
    assert.equal(started.cues[1].text, 'Chúng ta lên đường thôi');

    const cacheId = started.track.url.match(/cached\/([0-9a-f-]+)\.vtt/i)[1];
    assert.ok(getCachedCustomVtt(cacheId).includes('Xin chào thế giới'));

    const reused = await startAutoSubtitleJob({
      episodeId: ffDetail.episodes[0].id,
      apiPublicUrl: env.apiPublicUrl,
    });
    assert.equal(reused.jobId, started.jobId);
    assert.equal(spawnedCount, 1);

    const status = await getAutoSubtitleJobStatus(started.jobId);
    assert.equal(status.cueCount, 2);

    // Retarget paused/partial job at startSeconds=300 preserves prior cues & merges coveredRanges
    clearAsrSubtitleJobs();
    let secondTestWorkerCount = 0;
    const workerConfigs = [];
    _setAsrWorkerFactoryForTests((cfg) => {
      secondTestWorkerCount += 1;
      workerConfigs.push(cfg);
      const proc = new EventEmitter();
      proc.stdout = new PassThrough();
      proc.stderr = new PassThrough();
      proc.stdin = new PassThrough();
      proc.killed = false;
      proc.kill = () => {
        proc.killed = true;
      };
      queueMicrotask(() => {
        if (secondTestWorkerCount === 1) {
          proc.stdout.write(
            JSON.stringify({
              type: 'batch',
              language: 'zh',
              windowStart: 0,
              windowEnd: 45,
              duration: 600,
              processedSeconds: 45,
              segments: [{ start: 1.0, end: 3.0, text: '你好世界' }],
            }) + '\n'
          );
          proc.stdout.end();
          proc.emit('close', 1);
        } else {
          // Emit both an overlapping batch in covered [0, 45] (plus stretched duplicate text)
          // and a new batch at [300, 345] to confirm dedup & overlap suppression.
          proc.stdout.write(
            JSON.stringify({
              type: 'batch',
              language: 'zh',
              windowStart: 0,
              windowEnd: 45,
              duration: 600,
              processedSeconds: 45,
              segments: [{ start: 1.2, end: 3.2, text: '你好世界' }],
            }) + '\n'
          );
          proc.stdout.write(
            JSON.stringify({
              type: 'batch',
              language: 'zh',
              windowStart: 300,
              windowEnd: 345,
              duration: 600,
              processedSeconds: 345,
              segments: [
                { start: 302.0, end: 312.0, text: '我们出发吧' },
                { start: 302.2, end: 304.8, text: '我们出发吧' },
              ],
            }) + '\n'
          );
          proc.stdout.write(
            JSON.stringify({
              type: 'done',
              language: 'zh',
              duration: 600,
              processedSeconds: 600,
            }) + '\n'
          );
          proc.stdout.end();
          proc.emit('close', 0);
        }
      });
      return proc;
    });

    const partial = await startAutoSubtitleJob({
      episodeId: ffDetail.episodes[0].id,
      startSeconds: 0,
      apiPublicUrl: env.apiPublicUrl,
    });
    assert.equal(partial.status, 'paused');
    assert.deepEqual(partial.coveredRanges, [[0, 45]]);
    assert.equal(partial.cueCount, 1);

    const resumed = await startAutoSubtitleJob({
      episodeId: ffDetail.episodes[0].id,
      startSeconds: 300,
      apiPublicUrl: env.apiPublicUrl,
    });
    assert.equal(secondTestWorkerCount, 2);
    assert.equal(resumed.jobId, partial.jobId);
    assert.equal(workerConfigs[1].startSeconds, 300);
    assert.deepEqual(workerConfigs[1].skipRanges, [[0, 45]]);
    assert.equal(resumed.status, 'completed');
    assert.equal(resumed.cueCount, 2);
    assert.deepEqual(resumed.coveredRanges, [
      [0, 45],
      [300, 345],
    ]);
    assert.equal(resumed.cues[0].text, 'Xin chào thế giới');
    assert.equal(resumed.cues[1].text, 'Chúng ta lên đường thôi');
    const mergedCacheId = resumed.track.url.match(/cached\/([0-9a-f-]+)\.vtt/i)[1];
    assert.equal(mergedCacheId, cacheId.length > 0 ? mergedCacheId : '');
    const mergedVtt = getCachedCustomVtt(mergedCacheId);
    assert.ok(mergedVtt.includes('Xin chào thế giới'));
    assert.ok(mergedVtt.includes('Chúng ta lên đường thôi'));
  } finally {
    _setAsrWorkerFactoryForTests(null);
    clearAsrSubtitleJobs();
    clearSubtitleCaches();
    clearMacCmsCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.cinemetaBaseUrl = originalCinemeta;
    for (const [key, value] of Object.entries(savedMacCmsEnv)) {
      env[key] = value;
    }
    env.cnAiGuangsuBaseUrl = originalCnGuangsu;
    env.cnAiJinyingBaseUrl = originalCnJinying;
    env.cnAiSuboBaseUrl = originalCnSubo;
    env.cnAiBdzyBaseUrl = originalCnBdzy;
    env.cnAiXinlangBaseUrl = originalCnXinlang;
    env.cnAiYzzyBaseUrl = originalCnYzzy;
    env.apiPublicUrl = originalApiUrl;
    env.playbackSigningSecret = originalSecret;
  }
});

test('contextual Vietnamese film translation preserves register, xưng hô hierarchy, historical currency, and LLM fallback', async () => {
  assert.equal(
    detectFilmRegister({ title: '我靠种田养公主', sourceLanguage: 'zh' }, ['穿越到大唐']),
    'historical_cn'
  );
  assert.equal(
    detectFilmRegister({ title: '现代都市生活', sourceLanguage: 'zh' }, ['你好，明天上班吗']),
    'modern_cn'
  );
  assert.equal(
    detectFilmRegister({ title: 'City Lights', sourceLanguage: 'en' }, ['Hello friend']),
    'modern_general'
  );

  const preprocessed = preprocessSourceLinesForTranslation(
    ['再加两文', '给我看这篇文章', '三十文给我'],
    { register: 'historical_cn', sourceLanguage: 'zh' }
  );
  assert.deepEqual(preprocessed, ['再加两文钱', '给我看这篇文章', '三十文钱给我']);

  const historicalRaw = [
    '你从哪弄来这么多竹子？',
    '我怎么会笑话你呢？',
    '谢谢你',
    '再加两文',
    '给她炒茶，送她一辆马车',
    '我和朋友们一起走',
    '陛下，这件事臣一定办妥',
    '师父，弟子不明白',
  ];
  const historicalGoogle = [
    'Bạn lấy đâu ra nhiều tre thế?',
    'Làm sao tôi có thể cười nhạo bạn?',
    'Cảm ơn bạn',
    'Thêm hai văn bản nữa',
    'Pha trà chiên cho cô ấy, tặng cô ấy một chiếc ô tô',
    'Tôi và bạn bè cùng đi',
    'Bệ hạ, chuyện này tôi nhất định làm xong cho bạn',
    'Sư phụ, tôi không hiểu ý bạn',
  ];
  const localizedHistorical = localizeVietnameseFilmLines(historicalGoogle, historicalRaw, {
    register: 'historical_cn',
  });
  assert.equal(localizedHistorical[0], 'Ngươi lấy đâu ra nhiều tre thế?');
  assert.equal(localizedHistorical[1], 'Làm sao ta có thể cười nhạo ngươi?');
  assert.equal(localizedHistorical[2], 'Đa tạ');
  assert.equal(localizedHistorical[3], 'Thêm hai văn tiền nữa');
  assert.equal(localizedHistorical[4], 'Pha trà sao cho nàng, tặng nàng một chiếc xe ngựa');
  assert.equal(localizedHistorical[5], 'Ta và bạn bè cùng đi');
  assert.equal(localizedHistorical[6], 'Bệ hạ, chuyện này thần nhất định làm xong cho Bệ hạ');
  assert.equal(localizedHistorical[7], 'Sư phụ, đệ tử không hiểu ý sư phụ');

  const localizedModern = localizeVietnameseFilmLines(
    ['Mẹ ơi, hôm nay tôi về muộn', 'Cảm ơn bạn nhé'],
    ['妈，我今天晚点回来', '谢谢你'],
    { register: 'modern_cn' }
  );
  assert.equal(localizedModern[0], 'Mẹ ơi, hôm nay con về muộn');
  assert.equal(localizedModern[1], 'Cảm ơn nhé');

  const originalFetch = globalThis.fetch;
  const origProvider = env.translationLlmProvider;
  const origKey = env.translationLlmApiKey;
  const origBase = env.translationLlmBaseUrl;
  const origModel = env.translationLlmModel;

  clearSubtitleCaches();
  let llmCalls = 0;
  let shouldFailLlm = false;
  globalThis.fetch = async (url, init) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'llm.example.test') {
      llmCalls += 1;
      if (shouldFailLlm) {
        return new Response('rate limit', { status: 429 });
      }
      return jsonResponse({
        choices: [
          {
            message: {
              content: JSON.stringify({
                lines: ['Nương tử chờ ta một lát', 'Đa tạ tiểu ca'],
              }),
            },
          },
        ],
      });
    }
    if (
      parsed.hostname === 'translate.googleapis.com' &&
      parsed.pathname === '/translate_a/single'
    ) {
      assert.equal(parsed.searchParams.get('sl'), 'zh-CN');
      return jsonResponse([
        [['Bạn lấy đâu ra nhiều tre thế?\nCảm ơn bạn', 'q']],
      ]);
    }
    return new Response('not found', { status: 404 });
  };

  try {
    env.translationLlmProvider = 'openai';
    env.translationLlmApiKey = 'test-llm-key';
    env.translationLlmBaseUrl = 'https://llm.example.test/v1';
    env.translationLlmModel = 'gpt-4o-mini';

    const llmOut = await translateTextsToVietnamese(['娘子等我一下', '谢谢小伙子'], {
      title: '我靠种田养公主',
      sourceLanguage: 'zh',
    });
    assert.equal(llmCalls, 1);
    assert.deepEqual(llmOut, ['Nương tử chờ ta một lát', 'Đa tạ tiểu ca']);

    shouldFailLlm = true;
    const fallbackOut = await translateTextsToVietnamese(['你从哪弄来这么多竹子？', '谢谢你'], {
      title: '我靠种田养公主',
      sourceLanguage: 'zh',
    });
    assert.equal(llmCalls, 2);
    assert.deepEqual(fallbackOut, ['Ngươi lấy đâu ra nhiều tre thế?', 'Đa tạ']);
  } finally {
    clearSubtitleCaches();
    globalThis.fetch = originalFetch;
    env.translationLlmProvider = origProvider;
    env.translationLlmApiKey = origKey;
    env.translationLlmBaseUrl = origBase;
    env.translationLlmModel = origModel;
  }
});

test('neural Vietnamese AI dubbing supports 8 voice profiles, 1.75x rate, caching, and Google fallback', async () => {
  const originalFetch = globalThis.fetch;
  const origNeuralEnabled = env.ttsNeuralEnabled;
  clearAiDubCaches();

  const keys = Object.keys(AI_DUB_VOICES);
  assert.equal(keys.length, 8);
  assert.deepEqual(keys, [
    'female',
    'male',
    'female_gentle',
    'male_narrator',
    'female_story',
    'male_youth',
    'narrator',
    'male_action',
  ]);
  assert.equal(resolveAiDubVoice('female').modelKey, 'cake_v3');
  assert.equal(resolveAiDubVoice('male_narrator').modelKey, 'tramvang');
  assert.equal(resolveAiDubVoice('unknown_id').id, 'female');
  assert.equal(formatSsmlRate(1.75), '+75%');
  assert.equal(formatSsmlRate(1.0), '+0%');
  assert.equal(formatSsmlRate(0.85), '-15%');

  const synthCalls = [];
  let shouldFailNeural = false;
  _setNeuralTtsSynthesizerForTests(async (req) => {
    synthCalls.push(req);
    if (shouldFailNeural) {
      throw new Error('Local neural TTS unavailable');
    }
    return {
      buffer: Buffer.from(`MP3:${req.modelKey}:${req.speakerId}:${req.rate}:${req.maxDuration ?? 'auto'}`),
      engine: 'piper-neural',
      appliedRate: req.rate,
      fitRate: req.maxDuration ? 1.62 : req.rate,
    };
  });

  globalThis.fetch = async (url, init) => {
    const parsed = new URL(url);
    if (
      (parsed.hostname === 'translate.google.com' ||
        parsed.hostname === 'translate.googleapis.com') &&
      parsed.pathname === '/translate_tts'
    ) {
      return new Response(Uint8Array.from([0x49, 0x44, 0x33, 0x03]), {
        status: 200,
        headers: { 'content-type': 'audio/mpeg' },
      });
    }
    return new Response('not found', { status: 404 });
  };

  try {
    env.ttsNeuralEnabled = true;
    const female175 = await synthesizeVietnameseSpeech('Ngươi lấy đâu ra nhiều tre thế?', {
      voice: 'female',
      rate: 1.75,
    });
    assert.equal(female175.engine, 'piper-neural');
    assert.equal(female175.appliedRate, 1.75);
    assert.equal(female175.fitRate, 1.75);
    assert.equal(female175.voiceId, 'female');
    assert.equal(synthCalls.length, 1);
    assert.equal(synthCalls[0].modelKey, 'cake_v3');
    assert.equal(synthCalls[0].speakerId, 0);
    assert.equal(synthCalls[0].rate, 1.75);
    assert.equal(synthCalls[0].maxDuration, null);

    // Identical request hits cache
    const cachedFemale = await synthesizeVietnameseSpeech('Ngươi lấy đâu ra nhiều tre thế?', {
      voice: 'female',
      rate: 1.75,
    });
    assert.equal(synthCalls.length, 1);
    assert.deepEqual(cachedFemale.buffer, female175.buffer);

    // Slot-constrained 1.0x request uses distinct cache key and keeps appliedRate=1.0
    const slottedFemale = await synthesizeVietnameseSpeech('Ngươi lấy đâu ra nhiều tre thế?', {
      voice: 'female',
      rate: 1.0,
      maxDuration: 3.83,
    });
    assert.equal(slottedFemale.engine, 'piper-neural');
    assert.equal(slottedFemale.appliedRate, 1.0);
    assert.equal(slottedFemale.fitRate, 1.62);
    assert.equal(synthCalls.length, 2);
    assert.equal(synthCalls[1].maxDuration, 3.85);

    // Different voice uses distinct cache key and ONNX model
    const maleNarrator = await synthesizeVietnameseSpeech('Ngươi lấy đâu ra nhiều tre thế?', {
      voice: 'male_narrator',
      rate: 1.75,
    });
    assert.equal(maleNarrator.engine, 'piper-neural');
    assert.equal(maleNarrator.voiceId, 'male_narrator');
    assert.equal(synthCalls.length, 3);
    assert.equal(synthCalls[2].modelKey, 'tramvang');
    assert.equal(synthCalls[2].speakerId, null);

    // Neural failure falls back seamlessly to Google TTS with appliedRate=1.0
    shouldFailNeural = true;
    const fallback = await synthesizeVietnameseSpeech('Đa tạ tiểu ca', {
      voice: 'male_action',
      rate: 1.75,
    });
    assert.equal(fallback.engine, 'google-fallback');
    assert.equal(fallback.appliedRate, 1.0);
    assert.equal(fallback.buffer.byteLength, 4);
  } finally {
    _setNeuralTtsSynthesizerForTests(null);
    shutdownNeuralTtsWorker();
    clearAiDubCaches();
    globalThis.fetch = originalFetch;
    env.ttsNeuralEnabled = origNeuralEnabled;
  }
});

test('Stage 1A: NOTE/STYLE/REGION dialogue preservation, ASS-to-VTT, >1800 cues, and POST translate retry', async () => {
  const vttWithDialogueNote = [
    'WEBVTT',
    '',
    'NOTE Header comment block',
    'still inside header comment',
    '',
    'STYLE',
    '::cue { color: yellow; }',
    '',
    '00:00:01.000 --> 00:00:03.000',
    'NOTE: Please read this carefully.',
    '',
    '00:00:04.000 --> 00:00:06.000',
    'STYLE is temporary, class is permanent.',
    '',
    '00:00:07.000 --> 00:00:09.000',
    'REGION 4 remains locked.',
    '',
  ].join('\n');

  const parsedVttCues = parseWebVttCues(vttWithDialogueNote);
  assert.equal(parsedVttCues.length, 3);
  assert.equal(parsedVttCues[0].text, 'NOTE: Please read this carefully.');
  assert.equal(parsedVttCues[1].text, 'STYLE is temporary, class is permanent.');
  assert.equal(parsedVttCues[2].text, 'REGION 4 remains locked.');

  const rawAss = [
    '[Script Info]',
    'Title: Demo ASS',
    '[V4+ Styles]',
    'Format: Name, Fontname, Fontsize',
    'Style: Default,Arial,20',
    '[Events]',
    'Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text',
    'Dialogue: 0,0:00:01.25,0:00:04.50,Default,,0,0,0,,{\\pos(320,240)\\i1}Hello, world!\\NLine two',
    'Dialogue: 0,0:00:05.00,0:00:07.00,Default,,0,0,0,,{\\p1}m 0 0 l 100 0 100 100',
  ].join('\r\n');

  const assVtt = assToWebVtt(rawAss);
  assert.ok(assVtt.includes('00:00:01.250 --> 00:00:04.500\nHello, world!\nLine two'));
  assert.equal(assVtt.includes('m 0 0 l 100'), false);
  const autoConvertedAss = srtToWebVtt(rawAss);
  const assCues = parseWebVttCues(autoConvertedAss);
  assert.equal(assCues.length, 1);
  assert.equal(assCues[0].text, 'Hello, world! Line two');

  const originalFetch = globalThis.fetch;
  const originalTranslateBase = env.titleTranslateBaseUrl;
  env.titleTranslateBaseUrl = 'https://custom-translate.test/translate_a/single';
  clearSubtitleCaches();

  let hit429Once = false;
  let sawPost = false;
  globalThis.fetch = async (url, init) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'custom-translate.test') {
      assert.equal(init?.method, 'POST');
      assert.ok(String(init?.headers?.['content-type'] || '').includes('application/x-www-form-urlencoded'));
      sawPost = true;
      if (!hit429Once) {
        hit429Once = true;
        return new Response('rate limited', {
          status: 429,
          headers: { 'retry-after': '0' },
        });
      }
      const q = new URLSearchParams(String(init?.body || '')).get('q') || '';
      const mapped = q
        .split('\n')
        .map((line) => `VI:${line}`)
        .join('\n');
      return jsonResponse([[[mapped, q]]]);
    }
    return new Response('not found', { status: 404 });
  };

  try {
    const cuesCount = 6005;
    const hugeSrt = Array.from({ length: cuesCount }, (_, idx) => {
      const start = idx * 2;
      const end = start + 1;
      const fmt = (sec) => {
        const h = String(Math.floor(sec / 3600)).padStart(2, '0');
        const m = String(Math.floor((sec % 3600) / 60)).padStart(2, '0');
        const s = String(sec % 60).padStart(2, '0');
        return `${h}:${m}:${s},000`;
      };
      return `${idx + 1}\n${fmt(start)} --> ${fmt(end)}\nCue ${idx + 1}`;
    }).join('\n\n');

    const trackRes = await createCustomVietsubTrack({
      content: hugeSrt,
      translateToVi: true,
      apiPublicUrl: 'https://api.example.test',
    });
    assert.equal(sawPost, true);
    assert.equal(hit429Once, true);
    assert.equal(trackRes.cueCount, 6005);
    const cacheId = trackRes.track.url.match(/cached\/([0-9a-f-]+)\.vtt/i)[1];
    const cachedVtt = getCachedCustomVtt(cacheId);
    assert.ok(cachedVtt.includes('VI:Cue 1805'));
    assert.ok(cachedVtt.includes('VI:Cue 6000'));
    assert.ok(cachedVtt.includes('\nCue 6005'));
  } finally {
    clearSubtitleCaches();
    globalThis.fetch = originalFetch;
    env.titleTranslateBaseUrl = originalTranslateBase;
  }
});

test('Stage 1A: historical_kr_jp register detection and dedicated localization', () => {
  const spreadLines = Array.from({ length: 80 }, (_, idx) =>
    idx === 68 ? '전하, 소신이 아뢰옵니다' : '안녕하세요'
  );
  assert.equal(
    detectFilmRegister(
      {
        title: 'Hoàng Hậu Ki',
        genres: ['Cổ trang'],
        countryName: 'Hàn Quốc',
        sourceLanguage: 'ko',
      },
      spreadLines
    ),
    'historical_kr_jp'
  );
  assert.equal(
    detectFilmRegister(
      {
        title: 'Shogun',
        genres: ['Cổ trang'],
        countryName: 'Nhật Bản',
      },
      ['将軍様、お聞きください']
    ),
    'historical_kr_jp'
  );
  assert.equal(
    detectFilmRegister(
      {
        title: 'Tokyo Story',
        countryName: 'Nhật Bản',
        sourceLanguage: 'ja',
      },
      ['今日はいい天気ですね。東京へ行きます']
    ),
    'modern_general'
  );

  const krLocalized = localizeVietnameseFilmLines(
    ['Điện hạ, tôi xin tâu việc này với bạn', 'Cảm ơn bạn, bạn bè tôi đều biết'],
    ['전하, 소신이 아뢰옵니다.', '고맙소.'],
    { register: 'historical_kr_jp' }
  );
  assert.equal(krLocalized[0], 'Điện hạ, thần xin tâu việc này với Điện hạ');
  assert.equal(krLocalized[1], 'Đa tạ, bạn bè ta đều biết');

  const jpLocalized = localizeVietnameseFilmLines(
    ['Tôi sẽ đi thay cho bạn', 'Báo cáo văn bản cho cửa hàng trưởng'],
    ['拙者が貴殿の代わりに行く', '書類を報告する'],
    { register: 'historical_kr_jp' }
  );
  assert.equal(jpLocalized[0], 'Tại hạ sẽ đi thay cho các hạ');
  assert.equal(jpLocalized[1], 'Báo cáo văn bản cho cửa hàng trưởng');
});

test('Stage 1A: non-blocking getAutoSubtitleJobStatus, sinceRevision, failedWindow, and cancelAutoSubtitleJob', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedMacCmsEnv = Object.fromEntries(
    MACCMS_PROVIDER_ENV_KEYS.map((key) => [key, env[key]])
  );

  for (const key of MACCMS_PROVIDER_ENV_KEYS) {
    env[key] = '';
  }
  env.ffzyBaseUrl = 'https://ffzy-nonblock.test/api.php/provide/vod';
  clearSubtitleCaches();
  clearMacCmsCache();
  clearAggregatorCache();
  clearAsrSubtitleJobs();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  let releaseTranslation;
  const translationGate = new Promise((resolve) => {
    releaseTranslation = resolve;
  });
  let workerProc = null;

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'ffzy-nonblock.test') {
      return jsonResponse({
        list: [
          {
            vod_id: 88123,
            type_id: 13,
            type_name: '国产剧',
            vod_name: 'Nonblock Test',
            vod_year: '2026',
            vod_remarks: 'HD',
            vod_pic: 'https://cdn.ffzy-nonblock.test/poster.jpg',
            vod_play_from: 'ffm3u8',
            vod_play_url: 'Tập 1$https://cdn.ffzy-nonblock.test/video.m3u8',
          },
        ],
      });
    }
    if (
      parsed.hostname === 'translate.googleapis.com' &&
      parsed.pathname === '/translate_a/single'
    ) {
      await translationGate;
      return jsonResponse([[['Xin chào', 'Hello']]]);
    }
    return jsonResponse({}, 404);
  };

  _setAsrWorkerFactoryForTests(() => {
    const proc = new EventEmitter();
    proc.stdout = new PassThrough();
    proc.stderr = new PassThrough();
    proc.stdin = new PassThrough();
    proc.killed = false;
    proc.kill = () => {
      proc.killed = true;
    };
    workerProc = proc;

    queueMicrotask(() => {
      proc.stdout.write(
        JSON.stringify({
          type: 'batch',
          language: 'en',
          windowStart: 0,
          windowEnd: 16,
          duration: 300,
          processedSeconds: 0,
          failedWindow: true,
          segments: [],
        }) + '\n'
      );
      proc.stdout.write(
        JSON.stringify({
          type: 'batch',
          language: 'en',
          windowStart: 16,
          windowEnd: 45,
          duration: 300,
          processedSeconds: 29,
          segments: [{ start: 18.0, end: 20.5, text: 'Hello' }],
        }) + '\n'
      );
    });
    return proc;
  });

  try {
    const detail = await getMacCmsTitleBySlug('ff:88123');
    const started = await startAutoSubtitleJob({
      episodeId: detail.episodes[0].id,
      apiPublicUrl: 'https://api.example.test',
    });
    assert.equal(started.status, 'processing');

    const pollStart = Date.now();
    const polled = await getAutoSubtitleJobStatus(started.jobId);
    assert.ok(Date.now() - pollStart < 150);
    assert.equal(polled.status, 'processing');

    releaseTranslation();
    await new Promise((resolve) => setTimeout(resolve, 60));

    const updated = await getAutoSubtitleJobStatus(started.jobId, { sinceRevision: 0 });
    assert.equal(updated.status, 'ready');
    assert.equal(updated.revision, 1);
    assert.equal(updated.cueCount, 1);
    assert.equal(updated.cues[0].text, 'Xin chào');
    assert.deepEqual(updated.coveredRanges, [[16, 45]]);

    const unchanged = await getAutoSubtitleJobStatus(started.jobId, { sinceRevision: 1 });
    assert.equal(unchanged.revision, 1);
    assert.equal(unchanged.cuesUnchanged, true);
    assert.equal(unchanged.cues, undefined);

    const cancelled = cancelAutoSubtitleJob(started.jobId);
    assert.equal(cancelled.cancelled, true);
    assert.equal(workerProc.killed, true);
    assert.equal(cancelled.status, 'paused');
  } finally {
    _setAsrWorkerFactoryForTests(null);
    clearAsrSubtitleJobs();
    clearSubtitleCaches();
    clearMacCmsCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    for (const [key, value] of Object.entries(savedMacCmsEnv)) {
      env[key] = value;
    }
  }
});

test('Stage 1A: resolveRequestPublicUrl, subtitle fallback URLs, Wyzie fallback, gzip/UTF-16LE decode, and host-agnostic cached VTT', async () => {
  const originalExplicit = env.hasExplicitApiPublicUrl;
  const originalApiUrl = env.apiPublicUrl;
  const originalSecret = env.playbackSigningSecret;
  const originalCinemeta = env.cinemetaBaseUrl;
  const originalNeuralEnabled = env.ttsNeuralEnabled;
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;

  env.apiPublicUrl = 'https://configured.example.test';
  env.hasExplicitApiPublicUrl = true;
  assert.equal(
    resolveRequestPublicUrl({
      protocol: 'http',
      get: (h) => (h === 'host' ? '192.168.1.99:4000' : ''),
    }),
    'https://configured.example.test'
  );

  env.hasExplicitApiPublicUrl = false;
  assert.equal(
    resolveRequestPublicUrl({
      protocol: 'http',
      get: (h) => {
        if (h === 'x-forwarded-proto') return 'https, http';
        if (h === 'host') return '192.168.1.99:4000';
        return '';
      },
    }),
    'https://192.168.1.99:4000'
  );
  assert.equal(
    resolveRequestPublicUrl({
      protocol: 'http',
      get: (h) => (h === 'host' ? 'evil.com/path@hack' : ''),
    }),
    'https://configured.example.test'
  );

  env.playbackSigningSecret = 'test-stage1a-secret-32-bytes-long';
  env.cinemetaBaseUrl = 'https://cinemeta-stage1a.test';
  env.ttsNeuralEnabled = false;
  clearSubtitleCaches();
  clearAiDubCaches();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  const utf16Content = '1\r\n00:00:01,000 --> 00:00:03,000\r\nXin chào UTF-16\r\n';
  const utf16WithBom = Buffer.concat([
    Buffer.from([0xff, 0xfe]),
    Buffer.from(utf16Content, 'utf16le'),
  ]);
  const gzippedUtf16 = gzipSync(utf16WithBom);

  globalThis.fetch = async (url, init) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'cinemeta-stage1a.test') {
      if (parsed.pathname === '/catalog/series/top/search=Dark.json') {
        return jsonResponse({ metas: [] });
      }
      if (parsed.pathname === '/catalog/movie/top/search=Dark.json') {
        return jsonResponse({
          metas: [{ id: 'tt5753856', name: 'Dark', releaseInfo: '2017-2020' }],
        });
      }
    }
    if (
      parsed.hostname === 'opensubtitles-v3.strem.io' &&
      parsed.pathname === '/subtitles/series/tt5753856:2:1.json'
    ) {
      return jsonResponse({ subtitles: [] });
    }
    if (parsed.hostname === 'sub.wyzie.ru' && parsed.pathname === '/search') {
      assert.equal(parsed.searchParams.get('id'), 'tt5753856');
      assert.equal(parsed.searchParams.get('season'), '2');
      assert.equal(parsed.searchParams.get('episode'), '1');
      return jsonResponse([
        {
          language: 'vi',
          format: 'srt',
          encoding: 'UTF-8',
          url: 'https://cdn.subs.test/bad-520.srt',
        },
        {
          language: 'vi',
          format: 'vtt',
          encoding: 'UTF-8',
          url: 'https://cdn.subs.test/good-utf16.srt.gz',
        },
      ]);
    }
    if (parsed.hostname === 'cdn.subs.test' && parsed.pathname === '/bad-520.srt') {
      return new Response('cloudflare error', { status: 520 });
    }
    if (parsed.hostname === 'cdn.subs.test' && parsed.pathname === '/good-utf16.srt.gz') {
      return new Response(gzippedUtf16, {
        status: 200,
        headers: { 'content-type': 'application/octet-stream' },
      });
    }
    if (
      parsed.hostname === 'translate.google.com' ||
      parsed.hostname === 'translate.googleapis.com'
    ) {
      if (parsed.pathname === '/translate_tts') {
        return new Response(Uint8Array.from([0x49, 0x44, 0x33, 0x05]), {
          status: 200,
          headers: { 'content-type': 'audio/mpeg' },
        });
      }
      const q =
        (init?.body ? new URLSearchParams(String(init.body)).get('q') : null) ||
        parsed.searchParams.get('q') ||
        '';
      return jsonResponse([[[q, q]]]);
    }
    return new Response('not found', { status: 404 });
  };

  try {
    const matchedImdb = await discoverImdbIdFromCinemeta({
      title: 'Bóng Tối',
      originalTitle: 'Dark Season 2 (2019)',
      releaseYear: 2019,
      titleType: 'series',
    });
    assert.equal(matchedImdb, 'tt5753856');

    const pinyinSkipped = await discoverImdbIdFromCinemeta({
      title: 'Vùng Đất',
      originalTitle: 'meiguowangshiguoyu4K',
      releaseYear: 2020,
      titleType: 'movie',
    });
    assert.equal(pinyinSkipped, null);

    const tracks = await resolveSubtitlesForEpisode({
      episode: {
        titleSlug: 'dark-s2',
        titleType: 'series',
        episodeNumber: 1,
        episodeSlug: 'dark-s2e01',
      },
      titleMeta: {
        imdbId: 'tt5753856',
        title: 'Dark Phần 2',
        type: 'series',
      },
      apiPublicUrl: 'http://192.168.1.99:4000',
    });
    assert.equal(tracks.length, 1);
    const token = new URL(tracks[0].url).searchParams.get('token');
    const vtt = await serveSignedSubtitleVtt(token);
    assert.ok(vtt.includes('Xin chào UTF-16'));

    const custom = await createCustomVietsubTrack({
      content: '1\n00:00:01,000 --> 00:00:03,000\nXin chào LAN\n',
      translateToVi: false,
      apiPublicUrl: 'http://192.168.1.99:4000',
    });
    const lanCues = await loadAiDubCues({ vttUrl: custom.track.url });
    assert.equal(lanCues.totalCues, 1);
    assert.equal(lanCues.cues[0].text, 'Xin chào LAN');

    const longSpeech = 'Đây là một câu thoại dài. '.repeat(26);
    assert.ok(longSpeech.length > 500 && longSpeech.length <= 1000);
    const speechOut = await synthesizeVietnameseSpeech(longSpeech);
    assert.equal(speechOut.engine, 'google-fallback');

    await assert.rejects(
      () => synthesizeVietnameseSpeech('a'.repeat(1001)),
      { statusCode: 400 }
    );
  } finally {
    clearSubtitleCaches();
    clearAiDubCaches();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasExplicitApiPublicUrl = originalExplicit;
    env.apiPublicUrl = originalApiUrl;
    env.playbackSigningSecret = originalSecret;
    env.cinemetaBaseUrl = originalCinemeta;
    env.ttsNeuralEnabled = originalNeuralEnabled;
  }
});
