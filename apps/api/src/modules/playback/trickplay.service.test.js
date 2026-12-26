import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import dns from 'node:dns/promises';
import { EventEmitter } from 'node:events';
import fs from 'node:fs/promises';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { PassThrough } from 'node:stream';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { createApp } from '../../app.js';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { clearAggregatorCache } from '../../integrations/video-provider/multi-source.aggregator.js';
import { clearPhimApiCache, getLiveTitleBySlug } from '../../integrations/video-provider/phimapi.live.js';
import { resetRateLimitersForTests } from '../../common/security.middleware.js';
import { signHlsProxyToken } from './playback-token.service.js';
import { createPlaybackSession } from './playback.service.js';
import {
  _setTrickplayWorkerSpawnerForTests,
  clearTrickplayJobsForTests,
  computeTrickplayCacheId,
  formatStoryboardVtt,
  getCachedTrickplayUrl,
  getTrickplayStatus,
  pruneTrickplayDiskCache,
  resolveTrickplayAsset,
  shutdownTrickplayWorkers,
  startTrickplayJob,
  validateTrickplayCacheId,
  validateTrickplaySheetIndex,
} from './trickplay.service.js';

function createFakeProc() {
  const proc = new EventEmitter();
  proc.stdout = new PassThrough();
  proc.stderr = new PassThrough();
  proc.killed = false;
  proc.kill = () => {
    proc.killed = true;
    proc.emit('close', 1);
  };
  return proc;
}

test('formatStoryboardVtt computes WebVTT #xywh coordinates across rows and multiple sprite sheets', () => {
  const tiles = Array.from({ length: 102 }, (_, idx) => ({
    startSeconds: idx * 10,
    endSeconds: (idx + 1) * 10,
  }));

  const vtt = formatStoryboardVtt(tiles, { tileWidth: 160, tileHeight: 90, cols: 10, rows: 10 });
  assert.ok(vtt.startsWith('WEBVTT\n\n'));
  assert.ok(vtt.includes('00:00:00.000 --> 00:00:10.000\nsheet-0.webp#xywh=0,0,160,90'));
  assert.ok(vtt.includes('00:00:10.000 --> 00:00:20.000\nsheet-0.webp#xywh=160,0,160,90'));
  assert.ok(vtt.includes('00:01:40.000 --> 00:01:50.000\nsheet-0.webp#xywh=0,90,160,90'));
  assert.ok(vtt.includes('00:16:40.000 --> 00:16:50.000\nsheet-1.webp#xywh=0,0,160,90'));
  assert.ok(vtt.includes('00:16:50.000 --> 00:17:00.000\nsheet-1.webp#xywh=160,0,160,90'));
  assert.equal(formatStoryboardVtt([]), 'WEBVTT\n\n');
});

test('trickplay cacheId strips volatile params, validates strictly, and blocks path traversal', async () => {
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'trickplay-sec-test-'));
  const origDataDir = env.dataDir;
  env.dataDir = tempDir;

  try {
    const id1 = computeTrickplayCacheId(
      'ep-1',
      'https://cdn.example.com/hls/ep1.m3u8?token=abc&exp=100&quality=720'
    );
    const id2 = computeTrickplayCacheId(
      'ep-1',
      'https://cdn.example.com/hls/ep1.m3u8?quality=720&sig=xyz&token=def'
    );
    assert.equal(id1, id2);
    assert.match(id1, /^[0-9a-f]{40}$/);
    assert.equal(validateTrickplayCacheId(id1), id1);
    assert.equal(validateTrickplaySheetIndex('0'), 0);
    assert.equal(validateTrickplaySheetIndex('12'), 12);

    for (const badId of ['', '../etc', 'abc123', `${'a'.repeat(39)}z`, `../../${'a'.repeat(34)}`]) {
      assert.throws(() => validateTrickplayCacheId(badId), (err) => err?.statusCode === 400);
    }
    for (const badIdx of ['-1', '100', '../0', 'abc']) {
      assert.throws(() => validateTrickplaySheetIndex(badIdx), (err) => err?.statusCode === 400);
    }

    for (const badFile of ['../secret.txt', 'meta.json', 'sheet-999.webp', 'sheet-0.png', 'subdir/sheet-0.webp']) {
      await assert.rejects(
        () => resolveTrickplayAsset(id1, badFile),
        (err) => err instanceof HttpError && err.statusCode === 400
      );
    }

    await assert.rejects(
      () => resolveTrickplayAsset(id1, 'storyboard.vtt'),
      (err) => err instanceof HttpError && err.statusCode === 404
    );

    const cacheDir = path.join(tempDir, 'trickplay-cache', id1);
    await fs.mkdir(cacheDir, { recursive: true });
    await fs.writeFile(path.join(cacheDir, 'storyboard.vtt'), 'WEBVTT\n\n00:00:00.000 --> 00:00:10.000\nsheet-0.webp#xywh=0,0,160,90\n');
    await fs.writeFile(path.join(cacheDir, 'sheet-0.webp'), Buffer.from('RIFF....WEBP'));

    const vttAsset = await resolveTrickplayAsset(id1, 'storyboard.vtt');
    assert.equal(vttAsset.contentType, 'text/vtt; charset=utf-8');
    assert.ok(vttAsset.buffer.toString('utf8').includes('sheet-0.webp#xywh=0,0,160,90'));

    const sheetAsset = await resolveTrickplayAsset(id1, 'sheet-0.webp');
    assert.equal(sheetAsset.contentType, 'image/webp');
    assert.equal(sheetAsset.buffer.toString('utf8'), 'RIFF....WEBP');
  } finally {
    env.dataDir = origDataDir;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('trickplay job manager deduplicates jobs, caps concurrency <= 2, enforces SSRF, evicts LRU cache, and serves HTTP routes', async () => {
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'trickplay-mgr-test-'));
  const origDataDir = env.dataDir;
  const origLookup = dns.lookup;
  const origHasDb = env.hasDatabaseUrl;
  const origRest = env.supabaseRestEnabled;
  const origSecret = env.playbackSigningSecret;
  const origPhimApi = env.phimApiBaseUrl;
  const origFetch = globalThis.fetch;

  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.playbackSigningSecret = 'test-trickplay-signing-secret-32b';
  env.phimApiBaseUrl = 'https://phimapi.trickplay-test';
  clearTrickplayJobsForTests();
  clearPhimApiCache();
  clearAggregatorCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  const spawnedProcs = [];
  _setTrickplayWorkerSpawnerForTests((_bin, _args, job) => {
    const proc = createFakeProc();
    spawnedProcs.push({ proc, job });
    return proc;
  });

  try {
    // SSRF guard blocks loopback & private URLs
    await assert.rejects(
      () =>
        startTrickplayJob({
          episodeId: 'ep-ssrf',
          streamUrl: 'http://127.0.0.1/private.m3u8',
        }),
      (err) => err instanceof HttpError && err.statusCode === 403
    );

    // Deduplication for same episode + URL
    const job1a = await startTrickplayJob({
      episodeId: 'ep-1',
      streamUrl: 'https://cdn.example.com/tp/ep1.m3u8',
      apiPublicUrl: 'https://api.example.test',
    });
    const job1b = await startTrickplayJob({
      episodeId: 'ep-1',
      streamUrl: 'https://cdn.example.com/tp/ep1.m3u8?token=fresh',
      apiPublicUrl: 'https://api.example.test',
    });
    assert.equal(job1a.cacheId, job1b.cacheId);
    assert.equal(job1a.status, 'processing');
    assert.equal(spawnedProcs.length, 1);

    // Concurrency cap <= 2: ep-2 runs immediately, ep-3 queues
    const job2 = await startTrickplayJob({
      episodeId: 'ep-2',
      streamUrl: 'https://cdn.example.com/tp/ep2.m3u8',
      apiPublicUrl: 'https://api.example.test',
    });
    const job3 = await startTrickplayJob({
      episodeId: 'ep-3',
      streamUrl: 'https://cdn.example.com/tp/ep3.m3u8',
      apiPublicUrl: 'https://api.example.test',
    });
    assert.equal(job2.status, 'processing');
    assert.equal(job3.status, 'queued');
    assert.equal(spawnedProcs.length, 2);

    // Finish job 1 -> writes files on disk, marks ready, and starts queued job 3
    const dir1 = path.join(tempDir, 'trickplay-cache', job1a.cacheId);
    await fs.mkdir(dir1, { recursive: true });
    await fs.writeFile(
      path.join(dir1, 'storyboard.vtt'),
      'WEBVTT\n\n00:00:00.000 --> 00:00:10.000\nsheet-0.webp#xywh=0,0,160,90\n'
    );
    await fs.writeFile(path.join(dir1, 'sheet-0.webp'), Buffer.from('WEBP-DATA-1'));
    await fs.writeFile(path.join(dir1, 'meta.json'), JSON.stringify({ sheetCount: 1, tileCount: 12 }));
    spawnedProcs[0].proc.stdout.write(`${JSON.stringify({ ok: true, sheetCount: 1, tileCount: 12 })}\n`);
    spawnedProcs[0].proc.emit('close', 0);

    await new Promise((resolve) => setTimeout(resolve, 25));
    const status1 = await getTrickplayStatus(job1a.cacheId, { apiPublicUrl: 'https://api.example.test' });
    assert.equal(status1.status, 'ready');
    assert.equal(status1.sheetCount, 1);
    assert.equal(status1.tileCount, 12);
    assert.equal(
      status1.trickplayUrl,
      `https://api.example.test/v1/playback/trickplay/${job1a.cacheId}/storyboard.vtt`
    );
    assert.equal(spawnedProcs.length, 3);

    // Finish jobs 2 and 3
    for (const idx of [1, 2]) {
      const targetDir = spawnedProcs[idx].job.outputDir;
      await fs.mkdir(targetDir, { recursive: true });
      await fs.writeFile(path.join(targetDir, 'storyboard.vtt'), 'WEBVTT\n\n');
      await fs.writeFile(path.join(targetDir, 'sheet-0.webp'), Buffer.alloc(1024, idx));
      await fs.writeFile(path.join(targetDir, 'meta.json'), JSON.stringify({ sheetCount: 1, tileCount: 4 }));
      spawnedProcs[idx].proc.stdout.write(`${JSON.stringify({ ok: true, sheetCount: 1, tileCount: 4 })}\n`);
      spawnedProcs[idx].proc.emit('close', 0);
    }
    await new Promise((resolve) => setTimeout(resolve, 25));

    // Disk cache hit returns ready without spawning again
    const cachedHit = await startTrickplayJob({
      episodeId: 'ep-1',
      streamUrl: 'https://cdn.example.com/tp/ep1.m3u8',
      apiPublicUrl: 'https://api.example.test',
    });
    assert.equal(cachedHit.status, 'ready');
    assert.equal(spawnedProcs.length, 3);

    // Synchronous zero-latency lookup works
    assert.equal(
      getCachedTrickplayUrl({
        episodeId: 'ep-1',
        streamUrl: 'https://cdn.example.com/tp/ep1.m3u8',
        apiPublicUrl: 'https://api.example.test',
      }),
      `https://api.example.test/v1/playback/trickplay/${job1a.cacheId}/storyboard.vtt`
    );
    assert.equal(
      getCachedTrickplayUrl({
        episodeId: 'ep-uncached',
        streamUrl: 'https://cdn.example.com/tp/none.m3u8',
      }),
      null
    );

    // Express routes serve storyboard.vtt & sheet-0.webp with proper headers
    const app = createApp();
    const server = http.createServer(app);
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    const { port } = server.address();
    const baseUrl = `http://127.0.0.1:${port}`;
    try {
      const genRes = await origFetch(`${baseUrl}/v1/playback/trickplay/generate`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({
          episodeId: 'ep-1',
          streamUrl: 'https://cdn.example.com/tp/ep1.m3u8',
        }),
      });
      assert.equal(genRes.status, 200);
      const genJson = await genRes.json();
      assert.equal(genJson.status, 'ready');
      assert.equal(genJson.cacheId, job1a.cacheId);

      const vttRes = await origFetch(`${baseUrl}/v1/playback/trickplay/${job1a.cacheId}/storyboard.vtt`);
      assert.equal(vttRes.status, 200);
      assert.equal(vttRes.headers.get('content-type'), 'text/vtt; charset=utf-8');
      assert.equal(vttRes.headers.get('cache-control'), 'public, max-age=86400');

      const sheetRes = await origFetch(`${baseUrl}/v1/playback/trickplay/${job1a.cacheId}/sheet-0.webp`);
      assert.equal(sheetRes.status, 200);
      assert.equal(sheetRes.headers.get('content-type'), 'image/webp');
      assert.equal(sheetRes.headers.get('cache-control'), 'public, max-age=86400');

      const badCacheRes = await origFetch(`${baseUrl}/v1/playback/trickplay/not-a-valid-hash/storyboard.vtt`);
      assert.equal(badCacheRes.status, 400);
    } finally {
      await new Promise((resolve) => server.close(resolve));
    }

    // createPlaybackSession surfaces trickplayUrl automatically when storyboard exists on disk
    globalThis.fetch = async (url) => {
      const parsed = new URL(url);
      if (parsed.pathname === '/phim/trickplay-session-film') {
        return new Response(
          JSON.stringify({
            status: true,
            movie: {
              slug: 'trickplay-session-film',
              name: 'Trickplay Session Film',
              type: 'single',
              quality: 'FHD',
            },
            episodes: [
              {
                server_name: 'Vietsub #1',
                server_data: [
                  {
                    slug: 'full',
                    name: 'Full',
                    link_m3u8: 'https://cdn.example.com/tp/session.m3u8',
                  },
                ],
              },
            ],
          }),
          { status: 200, headers: { 'content-type': 'application/json' } }
        );
      }
      return new Response('not found', { status: 404 });
    };
    const detail = await getLiveTitleBySlug('trickplay-session-film');
    const epId = detail.episodes[0].id;
    const epCacheId = computeTrickplayCacheId(epId, 'https://cdn.example.com/tp/session.m3u8');
    const epDir = path.join(tempDir, 'trickplay-cache', epCacheId);
    await fs.mkdir(epDir, { recursive: true });
    await fs.writeFile(path.join(epDir, 'storyboard.vtt'), 'WEBVTT\n\n');

    const session = await createPlaybackSession({
      user: null,
      episodeId: epId,
      deviceFingerprint: 'device-tp-1',
      platform: 'windows',
      apiPublicUrl: 'https://api.example.test',
    });
    assert.equal(
      session.trickplayUrl,
      `https://api.example.test/v1/playback/trickplay/${epCacheId}/storyboard.vtt`
    );

    // LRU eviction trims oldest directories beyond maxEpisodes
    const pruned = await pruneTrickplayDiskCache({ maxEpisodes: 2, maxBytes: 1024 * 1024 });
    assert.ok(pruned.evicted >= 2);
  } finally {
    _setTrickplayWorkerSpawnerForTests(null);
    clearTrickplayJobsForTests();
    clearPhimApiCache();
    clearAggregatorCache();
    dns.lookup = origLookup;
    globalThis.fetch = origFetch;
    env.dataDir = origDataDir;
    env.hasDatabaseUrl = origHasDb;
    env.supabaseRestEnabled = origRest;
    env.playbackSigningSecret = origSecret;
    env.phimApiBaseUrl = origPhimApi;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('Python trickplay_worker helpers format VTT, select segments, strip disguised image prefix, and write WebP sprites', () => {
  const testDir = path.dirname(fileURLToPath(import.meta.url));
  const scriptDir = path.resolve(testDir, '../../../scripts');
  const pythonBin = env.asrPythonBin || 'python';
  const pyCode = [
    'import json, os, sys, tempfile',
    `sys.path.insert(0, ${JSON.stringify(scriptDir)})`,
    'import trickplay_worker as mod',
    '',
    'assert mod.format_vtt_timestamp(0) == "00:00:00.000"',
    'assert mod.format_vtt_timestamp(3661.25) == "01:01:01.250"',
    '',
    'segs = [{"seq": i, "start": i * 4.0, "end": (i + 1) * 4.0, "dur": 4.0, "url": f"https://ex/{i}.ts"} for i in range(15)]',
    'chosen = mod.select_segments_for_interval(segs, 10.0, 180)',
    'assert len(chosen) == 6, f"Expected 6 chosen segments, got {len(chosen)}"',
    '',
    'ts = bytearray(188 * 3)',
    'ts[0] = ts[188] = ts[376] = 0x47',
    'png_wrapped = b"\\x89PNG\\r\\n\\x1a\\nIEND\\xaeB`\\x82" + bytes(ts)',
    'assert mod.strip_disguised_image_prefix(png_wrapped) == bytes(ts)',
    '',
    'for blocked in ("http://224.0.0.1/stream.m3u8", "http://[::ffff:224.0.0.1]/stream.m3u8", "http://127.0.0.1/a.m3u8", "http://0.0.0.0/a.m3u8"):',
    '    try:',
    '        mod.assert_safe_url(blocked)',
    '        raise AssertionError(f"Expected ValueError for {blocked}")',
    '    except ValueError:',
    '        pass',
    '',
    'orig_assert_safe = mod.assert_safe_url',
    'orig_probe = mod._safe_probe_request',
    'orig_av = mod.av',
    'try:',
    '    mod.assert_safe_url = lambda u: u if "127.0.0.1" not in u else (_ for _ in ()).throw(ValueError("Blocked non-public address 127.0.0.1"))',
    '    mod._safe_probe_request = lambda u, m, h, t, s: (200, "https://cdn.example/play/abc123", "application/octet-stream", b"#EXTM3U\\n#EXT-X-VERSION:3\\n")',
    '    is_hls, final_url = mod.detect_hls_stream("https://cdn.example/play/abc123", {})',
    '    assert is_hls is True and final_url == "https://cdn.example/play/abc123"',
    '    mod._safe_probe_request = lambda u, m, h, t, s: (200, "https://cdn.example/video/123", "video/mp4", bytes([0, 0, 0, 24]) + b"ftypmp42")',
    '    is_hls_mp4, final_mp4 = mod.detect_hls_stream("https://cdn.example/video/123", {})',
    '    assert is_hls_mp4 is False and final_mp4 == "https://cdn.example/video/123"',
    '    captured_opts = {}',
    '    class _FakeAv:',
    '        time_base = 1000000',
    '        @staticmethod',
    '        def open(url, options=None):',
    '            captured_opts["url"] = url',
    '            captured_opts["options"] = dict(options or {})',
    '            raise RuntimeError("stop_after_opts")',
    '    mod.av = _FakeAv',
    '    mod._safe_probe_request = lambda u, m, h, t, s: (200, "https://cdn2.example/final.mp4", "video/mp4", b"")',
    '    try:',
    '        mod.extract_direct_media_tiles("https://cdn1.example/redir", {"Referer": "https://src.example"}, 10.0, 160, 90, 10)',
    '    except RuntimeError as exc:',
    '        assert str(exc) == "stop_after_opts"',
    '    assert captured_opts["url"] == "https://cdn2.example/final.mp4"',
    '    assert captured_opts["options"].get("follow_redirects") == "0"',
    '    captured_opts.clear()',
    '    mod._safe_probe_request = lambda u, m, h, t, s: (200, "http://127.0.0.1/internal.mp4", "video/mp4", b"")',
    '    try:',
    '        mod.extract_direct_media_tiles("https://cdn1.example/ssrf", {}, 10.0, 160, 90, 10)',
    '        raise AssertionError("Expected ValueError on loopback redirect")',
    '    except ValueError:',
    '        assert captured_opts == {}',
    'finally:',
    '    mod.assert_safe_url = orig_assert_safe',
    '    mod._safe_probe_request = orig_probe',
    '    mod.av = orig_av',
    '',
    'wrote_sheets = False',
    'if mod.Image is not None:',
    '    out_dir = tempfile.mkdtemp(prefix="tp_py_test_")',
    '    try:',
    '        tiles = [',
    '            {"start": 0.0, "end": 10.0, "image": mod.Image.new("RGB", (160, 90), (200, 10, 10))},',
    '            {"start": 10.0, "end": 20.0, "image": mod.Image.new("RGB", (160, 90), (10, 200, 10))},',
    '            {"start": 20.0, "end": 30.0, "image": mod.Image.new("RGB", (160, 90), (10, 10, 200))},',
    '        ]',
    '        meta = mod.write_sprite_sheets_and_vtt(tiles, out_dir, 160, 90, 2, 1, 30.0, 10.0)',
    '        assert meta["sheetCount"] == 2 and meta["tileCount"] == 3',
    '        assert os.path.exists(os.path.join(out_dir, "sheet-0.webp"))',
    '        assert os.path.exists(os.path.join(out_dir, "sheet-1.webp"))',
    '        vtt = open(os.path.join(out_dir, "storyboard.vtt"), encoding="utf-8").read()',
    '        assert "sheet-0.webp#xywh=0,0,160,90" in vtt',
    '        assert "sheet-0.webp#xywh=160,0,160,90" in vtt',
    '        assert "sheet-1.webp#xywh=0,0,160,90" in vtt',
    '        wrote_sheets = True',
    '    finally:',
    '        import shutil',
    '        shutil.rmtree(out_dir, ignore_errors=True)',
    'print(json.dumps({"ok": True, "wroteSheets": wrote_sheets}))',
  ].join('\n');

  const rawOut = execFileSync(pythonBin, ['-c', pyCode], {
    encoding: 'utf8',
    timeout: 30000,
    windowsHide: true,
  });
  const parsed = JSON.parse(rawOut.trim());
  assert.equal(parsed.ok, true);
});

test('trickplay unwraps signed hls-proxy URLs, exposes deterministic trickplayUrl/statusUrl, serves /status, evicts stale memory entries, and shuts down workers', async () => {
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'trickplay-live-fix-test-'));
  const origDataDir = env.dataDir;
  const origLookup = dns.lookup;
  const origSecret = env.playbackSigningSecret;

  env.dataDir = tempDir;
  env.playbackSigningSecret = 'test-trickplay-live-fix-secret-32b';
  clearTrickplayJobsForTests();
  resetRateLimitersForTests();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  const spawned = [];
  _setTrickplayWorkerSpawnerForTests((_bin, args, job) => {
    const proc = createFakeProc();
    proc.killSignals = [];
    proc.kill = (sig) => {
      proc.killed = true;
      proc.killSignals.push(sig || 'DEFAULT');
      proc.emit('close', 1);
    };
    spawned.push({ proc, args, job });
    return proc;
  });

  try {
    const upstreamUrl = 'https://cdn.example.com/hls/live-ep.m3u8?token=ephemeral';
    const signedToken = signHlsProxyToken({
      url: upstreamUrl,
      headers: { referer: 'https://source.example/', origin: 'https://source.example' },
      sessionId: 'sess-tp-unwrap',
      episodeId: 'ep-proxy',
    });
    const localhostProxyUrl = `http://127.0.0.1:4000/v1/playback/hls-proxy?token=${encodeURIComponent(signedToken)}`;
    const expectedCacheId = computeTrickplayCacheId('ep-proxy', upstreamUrl);

    // Signed localhost proxy URL unwraps to upstream URL + headers without SSRF 403
    const job1 = await startTrickplayJob({
      episodeId: 'ep-proxy',
      streamUrl: localhostProxyUrl,
      apiPublicUrl: 'https://api.example.test',
    });
    assert.equal(job1.cacheId, expectedCacheId);
    assert.equal(job1.status, 'processing');
    assert.equal(
      job1.trickplayUrl,
      `https://api.example.test/v1/playback/trickplay/${expectedCacheId}/storyboard.vtt`
    );
    assert.equal(
      job1.statusUrl,
      `https://api.example.test/v1/playback/trickplay/${expectedCacheId}/status`
    );
    assert.equal(spawned.length, 1);
    assert.equal(spawned[0].job.streamUrl, upstreamUrl);
    assert.equal(spawned[0].job.headers.referer, 'https://source.example/');
    assert.equal(spawned[0].job.headers.origin, 'https://source.example');

    // Relative proxy path deduplicates to the exact same job
    const job1Dup = await startTrickplayJob({
      episodeId: 'ep-proxy',
      streamUrl: `/v1/playback/hls-proxy?token=${encodeURIComponent(signedToken)}`,
      apiPublicUrl: 'https://api.example.test',
    });
    assert.equal(job1Dup.cacheId, expectedCacheId);
    assert.equal(spawned.length, 1);

    // Signed proxy token wrapping a private IP is still blocked by SSRF
    const privateToken = signHlsProxyToken({
      url: 'http://127.0.0.1/private.m3u8',
      sessionId: 'sess-ssrf',
      episodeId: 'ep-ssrf-wrapped',
    });
    await assert.rejects(
      () =>
        startTrickplayJob({
          episodeId: 'ep-ssrf-wrapped',
          streamUrl: `http://127.0.0.1:4000/v1/playback/hls-proxy?token=${encodeURIComponent(privateToken)}`,
        }),
      (err) => err instanceof HttpError && err.statusCode === 403
    );

    // Tampered proxy token rejects with 401
    await assert.rejects(
      () =>
        startTrickplayJob({
          episodeId: 'ep-bad-tok',
          streamUrl: 'http://127.0.0.1:4000/v1/playback/hls-proxy?token=tampered.signature',
        }),
      (err) => err instanceof HttpError && err.statusCode === 401
    );

    // Fill concurrency cap and check queued job returns deterministic trickplayUrl & statusUrl
    const job2 = await startTrickplayJob({
      episodeId: 'ep-2',
      streamUrl: 'https://cdn.example.com/hls/ep2.m3u8',
      apiPublicUrl: 'https://api.example.test',
    });
    const job3 = await startTrickplayJob({
      episodeId: 'ep-3',
      streamUrl: 'https://cdn.example.com/hls/ep3.m3u8',
      apiPublicUrl: 'https://api.example.test',
    });
    assert.equal(job2.status, 'processing');
    assert.equal(job3.status, 'queued');
    assert.equal(
      job3.trickplayUrl,
      `https://api.example.test/v1/playback/trickplay/${job3.cacheId}/storyboard.vtt`
    );
    assert.equal(
      job3.statusUrl,
      `https://api.example.test/v1/playback/trickplay/${job3.cacheId}/status`
    );

    // HTTP routes: GET /v1/playback/trickplay/:cacheId/status, aiPostLimiter on /generate, skip generalApiLimiter on GET
    const app = createApp();
    const server = http.createServer(app);
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    const { port } = server.address();
    const baseUrl = `http://127.0.0.1:${port}`;
    const expectedPublicBase = env.hasExplicitApiPublicUrl
      ? String(env.apiPublicUrl || '').replace(/\/+$/, '')
      : baseUrl;
    try {
      const procStatusRes = await fetch(`${baseUrl}/v1/playback/trickplay/${job1.cacheId}/status`);
      assert.equal(procStatusRes.status, 200);
      assert.equal(procStatusRes.headers.get('cache-control'), 'no-store');
      assert.equal(procStatusRes.headers.get('ratelimit-limit'), null);
      const procStatusJson = await procStatusRes.json();
      assert.equal(procStatusJson.status, 'processing');
      assert.equal(
        procStatusJson.trickplayUrl,
        `${expectedPublicBase}/v1/playback/trickplay/${job1.cacheId}/storyboard.vtt`
      );
      assert.equal(
        procStatusJson.statusUrl,
        `${expectedPublicBase}/v1/playback/trickplay/${job1.cacheId}/status`
      );

      const queuedStatusRes = await fetch(`${baseUrl}/v1/playback/trickplay/${job3.cacheId}/status`);
      assert.equal(queuedStatusRes.status, 200);
      const queuedStatusJson = await queuedStatusRes.json();
      assert.equal(queuedStatusJson.status, 'queued');

      const badIdRes = await fetch(`${baseUrl}/v1/playback/trickplay/invalid-id/status`);
      assert.equal(badIdRes.status, 400);

      const missingIdRes = await fetch(`${baseUrl}/v1/playback/trickplay/${'f'.repeat(40)}/status`);
      assert.equal(missingIdRes.status, 404);

      const genLimiterRes = await fetch(`${baseUrl}/v1/playback/trickplay/generate`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ episodeId: 'ep-proxy', streamUrl: localhostProxyUrl }),
      });
      assert.equal(genLimiterRes.status, 200);
      assert.equal(genLimiterRes.headers.get('ratelimit-limit'), '15');

      // Finish jobs 1 and 2 on disk
      for (const idx of [0, 1]) {
        const targetDir = spawned[idx].job.outputDir;
        await fs.mkdir(targetDir, { recursive: true });
        await fs.writeFile(path.join(targetDir, 'storyboard.vtt'), 'WEBVTT\n\n');
        await fs.writeFile(path.join(targetDir, 'sheet-0.webp'), Buffer.alloc(512, idx + 1));
        await fs.writeFile(path.join(targetDir, 'meta.json'), JSON.stringify({ sheetCount: 1, tileCount: 5 }));
        spawned[idx].proc.stdout.write(`${JSON.stringify({ ok: true, sheetCount: 1, tileCount: 5 })}\n`);
        spawned[idx].proc.emit('close', 0);
      }
      await new Promise((resolve) => setTimeout(resolve, 25));

      // Finish job 3 as well
      const dir3 = spawned[2].job.outputDir;
      await fs.mkdir(dir3, { recursive: true });
      await fs.writeFile(path.join(dir3, 'storyboard.vtt'), 'WEBVTT\n\n');
      await fs.writeFile(path.join(dir3, 'sheet-0.webp'), Buffer.alloc(512, 3));
      await fs.writeFile(path.join(dir3, 'meta.json'), JSON.stringify({ sheetCount: 1, tileCount: 6 }));
      spawned[2].proc.stdout.write(`${JSON.stringify({ ok: true, sheetCount: 1, tileCount: 6 })}\n`);
      spawned[2].proc.emit('close', 0);
      await new Promise((resolve) => setTimeout(resolve, 25));

      // Make job1 directory oldest so prune evicts job1 specifically
      const oldTime = new Date(Date.now() - 60_000);
      await fs.utimes(spawned[0].job.outputDir, oldTime, oldTime);

      const pruned = await pruneTrickplayDiskCache({ maxEpisodes: 2, maxBytes: 1024 * 1024 });
      assert.equal(pruned.evicted, 1);

      // Evicted entry must also be removed from jobsByCacheId -> status returns 404
      await assert.rejects(
        () => getTrickplayStatus(job1.cacheId),
        (err) => err instanceof HttpError && err.statusCode === 404
      );
      const evictedStatusRes = await fetch(`${baseUrl}/v1/playback/trickplay/${job1.cacheId}/status`);
      assert.equal(evictedStatusRes.status, 404);

      // Externally deleted disk directory invalidates stale in-memory ready state
      await fs.rm(spawned[1].job.outputDir, { recursive: true, force: true });
      await assert.rejects(
        () => getTrickplayStatus(job2.cacheId),
        (err) => err instanceof HttpError && err.statusCode === 404
      );
      const regenerated = await startTrickplayJob({
        episodeId: 'ep-2',
        streamUrl: 'https://cdn.example.com/hls/ep2.m3u8',
        apiPublicUrl: 'https://api.example.test',
      });
      assert.equal(regenerated.status, 'processing');
      assert.equal(spawned.length, 4);

      // Graceful shutdown terminates active trickplay worker processes with SIGTERM
      shutdownTrickplayWorkers();
      assert.equal(spawned[3].proc.killed, true);
      assert.ok(spawned[3].proc.killSignals.includes('SIGTERM'));
    } finally {
      await new Promise((resolve) => server.close(resolve));
    }
  } finally {
    _setTrickplayWorkerSpawnerForTests(null);
    clearTrickplayJobsForTests();
    resetRateLimitersForTests();
    dns.lookup = origLookup;
    env.dataDir = origDataDir;
    env.playbackSigningSecret = origSecret;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});
