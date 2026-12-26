import hashlib
import io
import ipaddress
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

SCRIPTS_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, SCRIPTS_DIR)

import threading
import time
import urllib.error

import asr_hls
import asr_model
import asr_transcribe
import neural_tts_worker
import trickplay_worker

try:
    import numpy as _real_np
except ImportError:
    _real_np = None

try:
    from PIL import Image as _real_pil_image
except ImportError:
    _real_pil_image = None


class TestTrickplayWorker(unittest.TestCase):
    def test_ssrf_blocks_multicast_private_loopback_and_ipv4_mapped(self):
        blocked_ips = [
            '127.0.0.1',
            '10.0.0.5',
            '172.16.10.2',
            '192.168.1.25',
            '169.254.169.254',
            '224.0.0.1',
            '239.255.255.250',
            '0.0.0.0',
            '::1',
            'fc00::1',
            'fe80::1',
            'ff02::1',
            '::ffff:127.0.0.1',
            '::ffff:224.0.0.2',
        ]
        for ip_str in blocked_ips:
            with self.subTest(ip=ip_str):
                self.assertTrue(trickplay_worker._is_blocked_ip(ipaddress.ip_address(ip_str)))

        self.assertFalse(trickplay_worker._is_blocked_ip(ipaddress.ip_address('93.184.216.34')))

        blocked_urls = [
            '',
            'file:///etc/passwd',
            'ftp://93.184.216.34/video.m3u8',
            'https://user:pass@93.184.216.34/video.m3u8',
            'http://localhost:4000/stream.m3u8',
            'http://media.localhost/stream.m3u8',
            'http://metadata.google.internal/computeMetadata/v1/',
            'http://127.0.0.1/stream.m3u8',
            'http://10.1.2.3/stream.m3u8',
            'http://224.0.0.1/multicast.m3u8',
            'http://[ff02::1]/multicast.m3u8',
            'http://[::ffff:192.168.1.1]/stream.m3u8',
        ]
        for raw_url in blocked_urls:
            with self.subTest(url=raw_url):
                with self.assertRaises(ValueError):
                    trickplay_worker.assert_safe_url(raw_url)

        self.assertEqual(
            trickplay_worker.assert_safe_url('https://93.184.216.34/live/master.m3u8'),
            'https://93.184.216.34/live/master.m3u8',
        )

    def test_detect_hls_stream_sniffs_extm3u_prefix(self):
        extless_url = 'https://93.184.216.34/play/stream-token'
        with mock.patch.object(
            trickplay_worker,
            'resolve_safe_stream_url',
            return_value=(
                extless_url,
                'application/octet-stream',
                b'\xef\xbb\xbf#EXTM3U\n#EXT-X-VERSION:3\n#EXTINF:6.0,\nseg0.ts\n',
            ),
        ) as probe_mock:
            is_hls, resolved = trickplay_worker.detect_hls_stream(extless_url, {})
            self.assertTrue(is_hls)
            self.assertEqual(resolved, extless_url)
            probe_mock.assert_called_once()

        with mock.patch.object(
            trickplay_worker,
            'resolve_safe_stream_url',
            return_value=(extless_url, 'video/mp4', b'\x00\x00\x00\x18ftypmp42'),
        ):
            is_hls, resolved = trickplay_worker.detect_hls_stream(extless_url, {})
            self.assertFalse(is_hls)
            self.assertEqual(resolved, extless_url)

        direct_m3u8 = 'https://93.184.216.34/video/index.m3u8?token=abc'
        with mock.patch.object(trickplay_worker, 'resolve_safe_stream_url') as probe_mock:
            is_hls, resolved = trickplay_worker.detect_hls_stream(direct_m3u8, {})
            self.assertTrue(is_hls)
            self.assertEqual(resolved, direct_m3u8)
            probe_mock.assert_not_called()

    def test_webvtt_timestamp_and_xywh_formatting(self):
        self.assertEqual(trickplay_worker.format_vtt_timestamp(0), '00:00:00.000')
        self.assertEqual(trickplay_worker.format_vtt_timestamp(-5), '00:00:00.000')
        self.assertEqual(trickplay_worker.format_vtt_timestamp(65.5), '00:01:05.500')
        self.assertEqual(trickplay_worker.format_vtt_timestamp(3661.25), '01:01:01.250')

        if _real_pil_image is None or trickplay_worker.Image is None:
            self.skipTest('Pillow not installed; skipping WebVTT sprite sheet write assertion')

        with tempfile.TemporaryDirectory() as tmpdir:
            tiles = [
                {'start': 0.0, 'image': _real_pil_image.new('RGB', (160, 90), (20, 40, 60))},
                {'start': 10.0, 'image': _real_pil_image.new('RGB', (160, 90), (60, 40, 20))},
                {'start': 20.0, 'image': _real_pil_image.new('RGB', (160, 90), (40, 60, 20))},
            ]
            meta = trickplay_worker.write_sprite_sheets_and_vtt(
                tiles=tiles,
                output_dir=tmpdir,
                tile_width=160,
                tile_height=90,
                cols=2,
                rows=2,
                total_duration=32.5,
                interval_sec=10.0,
            )
            self.assertEqual(meta['sheetCount'], 1)
            self.assertEqual(meta['tileCount'], 3)
            self.assertTrue(os.path.isfile(os.path.join(tmpdir, 'sheet-0.webp')))

            with open(os.path.join(tmpdir, 'storyboard.vtt'), 'r', encoding='utf-8') as f:
                vtt = f.read()
            self.assertTrue(vtt.startswith('WEBVTT\n\n'))
            self.assertIn('00:00:00.000 --> 00:00:10.000\nsheet-0.webp#xywh=0,0,160,90', vtt)
            self.assertIn('00:00:10.000 --> 00:00:20.000\nsheet-0.webp#xywh=160,0,160,90', vtt)
            self.assertIn('00:00:20.000 --> 00:00:32.500\nsheet-0.webp#xywh=0,90,160,90', vtt)


class TestAsrTranscribe(unittest.TestCase):
    def test_prompt_language_gating(self):
        self.assertIsNone(asr_transcribe._build_initial_prompt(None, '', '', None))

        zh_prompt = asr_transcribe._build_initial_prompt(
            'zh',
            title_hint='斗破苍穹',
            glossary_terms=['萧炎', '萧炎', '药老'],
        )
        self.assertIn('以下是简体中文影视字幕', zh_prompt)
        self.assertIn('萧炎, 药老', zh_prompt)
        self.assertLessEqual(len(zh_prompt), 160)

        # Locked Japanese must stay Japanese even if title contains Kanji/CJK codepoints
        ja_prompt = asr_transcribe._build_initial_prompt(
            'ja',
            title_hint='進撃の巨人',
            glossary_terms=['エレン'],
        )
        self.assertIn('日本語の映像字幕', ja_prompt)
        self.assertNotIn('简体中文', ja_prompt)

        ko_prompt = asr_transcribe._build_initial_prompt('ko', title_hint='기생충')
        self.assertIn('한국어 영상 자막', ko_prompt)

        vi_prompt = asr_transcribe._build_initial_prompt('vi', title_hint='Đất Rừng Phương Nam')
        self.assertIn('Phụ đề phim tiếng Việt', vi_prompt)

        en_prompt = asr_transcribe._build_initial_prompt(
            'en',
            title_hint='Dune',
            glossary_terms=['Arrakis', 'Atreides'],
        )
        self.assertIn('Movie subtitles (Dune)', en_prompt)
        self.assertIn('Arrakis, Atreides', en_prompt)

    def test_cuda_error_classification(self):
        cuda_errors = [
            RuntimeError('CUDA error: out of memory'),
            RuntimeError('cublasLtMatmul failed with status 7'),
            RuntimeError('Could not load library cudnn_ops64_9.dll'),
            RuntimeError('ctranslate2: failed to allocate GPU memory'),
            RuntimeError('illegal memory access was encountered'),
            RuntimeError('Process hit OOM during beam search'),
            MemoryError('cannot allocate tensor'),
        ]
        for err in cuda_errors:
            with self.subTest(err=str(err)):
                self.assertTrue(asr_transcribe._is_cuda_runtime_error(err))

        non_cuda_errors = [
            ValueError('Blocked hostname: localhost'),
            RuntimeError('HTTP 404 Not Found'),
            RuntimeError('Barracuda stream timed out'),
            RuntimeError('bloom filter mismatch'),
        ]
        for err in non_cuda_errors:
            with self.subTest(err=str(err)):
                self.assertFalse(asr_transcribe._is_cuda_runtime_error(err))

    def test_speaker_clusterer_centroid_persistence_and_acoustics(self):
        clusterer = asr_transcribe.EpisodeSpeakerClusterer(max_speakers=4)
        first_male = clusterer.assign({'f0': 115.0, 'centroid': 1320.0, 'energy': 0.08})
        second_male = clusterer.assign({'f0': 118.0, 'centroid': 1360.0, 'energy': 0.09})
        first_female = clusterer.assign({'f0': 238.0, 'centroid': 2300.0, 'energy': 0.07})

        self.assertEqual(first_male['speaker'], 'spk_1')
        self.assertEqual(first_male['gender'], 'male')
        self.assertEqual(first_male['pitchBand'], 'deep')
        self.assertEqual(second_male['speaker'], 'spk_1')
        self.assertEqual(first_female['speaker'], 'spk_2')
        self.assertEqual(first_female['gender'], 'female')
        self.assertEqual(first_female['pitchBand'], 'high')

        state = clusterer.to_state()
        round_tripped = json.loads(json.dumps(state))
        restored = asr_transcribe.EpisodeSpeakerClusterer.from_state(round_tripped)
        self.assertEqual(len(restored.clusters), 2)
        self.assertEqual(restored.clusters[0]['count'], 2)

        reassigned_male = restored.assign({'f0': 116.5, 'centroid': 1340.0, 'energy': 0.085})
        reassigned_female = restored.assign({'f0': 235.0, 'centroid': 2280.0, 'energy': 0.075})
        self.assertEqual(reassigned_male['speaker'], 'spk_1')
        self.assertEqual(reassigned_female['speaker'], 'spk_2')
        self.assertEqual(len(restored.clusters), 2)

        if _real_np is None:
            self.skipTest('numpy not installed; skipping acoustic F0 waveform extraction check')

        sample_rate = 16000
        t = _real_np.arange(sample_rate, dtype=_real_np.float32) / float(sample_rate)
        male_wave = (0.35 * _real_np.sin(2.0 * _real_np.pi * 120.0 * t)).astype(_real_np.float32)
        female_wave = (0.35 * _real_np.sin(2.0 * _real_np.pi * 230.0 * t)).astype(_real_np.float32)

        male_acoustics = asr_transcribe.extract_segment_acoustics(male_wave, 0.0, 1.0, sample_rate)
        female_acoustics = asr_transcribe.extract_segment_acoustics(female_wave, 0.0, 1.0, sample_rate)
        self.assertIsNotNone(male_acoustics)
        self.assertIsNotNone(female_acoustics)
        self.assertAlmostEqual(male_acoustics['f0'], 120.0, delta=6.0)
        self.assertAlmostEqual(female_acoustics['f0'], 230.0, delta=8.0)

        wave_clusterer = asr_transcribe.EpisodeSpeakerClusterer()
        m_tag = wave_clusterer.assign(male_acoustics)
        f_tag = wave_clusterer.assign(female_acoustics)
        self.assertEqual(m_tag['gender'], 'male')
        self.assertEqual(f_tag['gender'], 'female')
        self.assertNotEqual(m_tag['speaker'], f_tag['speaker'])


class TestNeuralTtsWorker(unittest.TestCase):
    def test_edge_pitch_sanitization(self):
        self.assertEqual(neural_tts_worker._normalize_edge_pitch(None), '+0Hz')
        self.assertEqual(neural_tts_worker._normalize_edge_pitch(''), '+0Hz')
        self.assertEqual(neural_tts_worker._normalize_edge_pitch('+8Hz'), '+8Hz')
        self.assertEqual(neural_tts_worker._normalize_edge_pitch('-12hz'), '-12Hz')
        self.assertEqual(neural_tts_worker._normalize_edge_pitch('5Hz'), '+5Hz')
        self.assertEqual(neural_tts_worker._normalize_edge_pitch('+99Hz'), '+20Hz')
        self.assertEqual(neural_tts_worker._normalize_edge_pitch('-45Hz'), '-20Hz')
        self.assertEqual(neural_tts_worker._normalize_edge_pitch('+5Hz;rm -rf /'), '+0Hz')
        self.assertEqual(neural_tts_worker._normalize_edge_pitch('loud'), '+0Hz')

    def test_download_file_uses_pid_unique_temp_path(self):
        payload = b'piper-onnx-binary-payload-1234567890'
        expected_sha256 = hashlib.sha256(payload).hexdigest()

        class _FakeResponse(io.BytesIO):
            def __enter__(self):
                return self

            def __exit__(self, exc_type, exc, tb):
                self.close()
                return False

        with tempfile.TemporaryDirectory() as tmpdir:
            dest_path = os.path.join(tmpdir, 'voice.onnx')
            expected_tmp = f'{dest_path}.{os.getpid()}.tmp'
            replace_calls = []
            real_replace = os.replace

            def _tracking_replace(src, dst):
                replace_calls.append((src, dst))
                return real_replace(src, dst)

            with (
                mock.patch.object(
                    neural_tts_worker.urllib.request,
                    'urlopen',
                    side_effect=lambda *args, **kwargs: _FakeResponse(payload),
                ),
                mock.patch.object(neural_tts_worker.os, 'replace', side_effect=_tracking_replace),
            ):
                neural_tts_worker._download_file(
                    'https://example.test/voice.onnx',
                    dest_path,
                    expected_sha256=expected_sha256,
                )

            self.assertEqual(replace_calls, [(expected_tmp, dest_path)])
            self.assertFalse(os.path.exists(expected_tmp))
            with open(dest_path, 'rb') as f:
                self.assertEqual(f.read(), payload)

            bad_dest = os.path.join(tmpdir, 'bad.onnx')
            bad_tmp = f'{bad_dest}.{os.getpid()}.tmp'
            with mock.patch.object(
                neural_tts_worker.urllib.request,
                'urlopen',
                side_effect=lambda *args, **kwargs: _FakeResponse(payload),
            ):
                with self.assertRaises(ValueError):
                    neural_tts_worker._download_file(
                        'https://example.test/bad.onnx',
                        bad_dest,
                        expected_sha256='0' * 64,
                    )
            self.assertFalse(os.path.exists(bad_dest))
            self.assertFalse(os.path.exists(bad_tmp))

    @unittest.skipUnless(_real_np is not None, 'numpy not installed')
    def test_trim_and_join_chunks_fade_in_out(self):
        sample_rate = 22050
        chunk_len = int(0.08 * sample_rate)
        chunk_a = _real_np.full(chunk_len, 0.5, dtype=_real_np.float32)
        chunk_b = _real_np.full(chunk_len, 0.5, dtype=_real_np.float32)

        with mock.patch.object(neural_tts_worker, 'np', _real_np):
            joined = neural_tts_worker._trim_and_join_chunks([chunk_a, chunk_b], sample_rate)

        self.assertGreater(joined.size, chunk_len * 2)
        self.assertEqual(joined.dtype, _real_np.float32)
        self.assertLessEqual(float(_real_np.max(_real_np.abs(joined))), 1.0)
        # Cosine fade-in and fade-out taper endpoints to 0 to prevent audio clicks
        self.assertAlmostEqual(float(joined[0]), 0.0, places=5)
        self.assertAlmostEqual(float(joined[-1]), 0.0, places=5)
        mid_val = float(joined[chunk_len // 2])
        self.assertGreater(mid_val, 0.3)
        # Silence gap between chunks should be near zero
        gap_start = chunk_len + 5
        gap_end = chunk_len + int(0.045 * sample_rate) - 5
        self.assertEqual(float(_real_np.max(_real_np.abs(joined[gap_start:gap_end]))), 0.0)

    def test_espeak_lock_serializes_concurrent_piper_synthesize(self):
        if _real_np is None:
            self.skipTest('numpy not installed; skipping Piper concurrency test')

        active = {'count': 0, 'max_concurrent': 0}
        counter_lock = threading.Lock()

        class _FakeChunk:
            def __init__(self):
                self.audio_float_array = _real_np.full(2205, 0.25, dtype=_real_np.float32)

        class _FakeVoice:
            class config:
                sample_rate = 22050

            def synthesize(self, text, cfg):
                with counter_lock:
                    active['count'] += 1
                    if active['count'] > active['max_concurrent']:
                        active['max_concurrent'] = active['count']
                try:
                    time.sleep(0.03)
                    yield _FakeChunk()
                finally:
                    with counter_lock:
                        active['count'] -= 1

        class _FakeSynthesisConfig:
            def __init__(self, **kwargs):
                self.kwargs = kwargs

        fake_voice = _FakeVoice()
        errors = []
        results = []

        def _run(idx):
            try:
                out = neural_tts_worker._synthesize_piper(
                    {'modelKey': 'cake_v3', 'text': f'Xin chào {idx}'},
                    1.0,
                    req_id=f'req-{idx}',
                )
                results.append(out)
            except Exception as exc:
                errors.append(exc)

        with (
            mock.patch.object(neural_tts_worker, 'HAS_PIPER', True),
            mock.patch.object(neural_tts_worker, 'np', _real_np),
            mock.patch.object(neural_tts_worker, 'SynthesisConfig', _FakeSynthesisConfig),
            mock.patch.object(neural_tts_worker, '_get_piper_voice', return_value=fake_voice),
            mock.patch.object(neural_tts_worker, '_encode_pcm_to_mp3', return_value=b'ID3-fake-mp3'),
        ):
            threads = [threading.Thread(target=_run, args=(i,)) for i in range(4)]
            for t in threads:
                t.start()
            for t in threads:
                t.join(timeout=5.0)

        self.assertEqual(errors, [])
        self.assertEqual(len(results), 4)
        self.assertEqual(active['max_concurrent'], 1)


class TestWave1SecurityAndModularity(unittest.TestCase):
    def test_asr_hls_sanitize_headers_blocks_crlf_keys_and_values(self):
        sanitized = asr_hls.sanitize_headers({
            'Referer': 'https://cdn.example/video\r\nX-Injected: evil',
            'X-Bad\r\nKey': 'val',
            'X-Bad\nKey2': 'val',
            'Authorization': 'Bearer secret',
            'Cookie': 'sid=123',
            'X-Valid-Header': '  clean-value\x00  ',
        })
        self.assertEqual(sanitized['Referer'], 'https://cdn.example/videoX-Injected: evil')
        self.assertEqual(sanitized['X-Valid-Header'], 'clean-value')
        self.assertNotIn('X-Bad\r\nKey', sanitized)
        self.assertNotIn('X-Bad\nKey2', sanitized)
        self.assertNotIn('Authorization', sanitized)
        self.assertNotIn('Cookie', sanitized)

        tp_sanitized = trickplay_worker.sanitize_headers({
            'X-Bad\r\nKey': 'val',
            'Referer': 'https://ok.test/\r\nInject: 1',
        })
        self.assertNotIn('X-Bad\r\nKey', tp_sanitized)
        self.assertEqual(tp_sanitized['Referer'], 'https://ok.test/Inject: 1')

    def test_safe_fetch_bytes_enforces_max_bytes_and_never_retries_403_or_404(self):
        class _FakeUrllib3Resp:
            def __init__(self, status=200, chunks=None, headers=None):
                self.status = status
                self._chunks = list(chunks or [])
                self.headers = headers or {}
                self.reason = 'Error' if status >= 400 else 'OK'
                self.released = False
                self.closed = False

            def stream(self, amt=65536):
                for c in self._chunks:
                    yield c

            def close(self):
                self.closed = True

            def release_conn(self):
                self.released = True

        # 1. max_bytes cap rejects oversized stream with preload_content=False
        oversized_resp = _FakeUrllib3Resp(200, [b'a' * 64, b'b' * 64])
        pool_calls = []

        class _FakePool:
            def __init__(self, handler):
                self._handler = handler

            def request(self, method, url, **kwargs):
                pool_calls.append((method, url, kwargs))
                return self._handler(method, url, kwargs)

        with (
            mock.patch.object(asr_hls, 'assert_safe_url', side_effect=lambda u: u),
            mock.patch.object(asr_hls, '_HTTP_POOL', _FakePool(lambda m, u, kw: oversized_resp)),
        ):
            with self.assertRaises(ValueError):
                asr_hls.safe_fetch_bytes('https://93.184.216.34/seg.ts', {}, retries=2, max_bytes=100)
        self.assertEqual(len(pool_calls), 1)
        self.assertIs(pool_calls[0][2].get('preload_content'), False)
        self.assertTrue(oversized_resp.released)

        # 2. Deterministic 404 and 403 fail immediately without sleeping or retrying
        for status_code in (403, 404):
            for mod in (asr_hls, trickplay_worker):
                attempts = []
                sleep_calls = []
                fake_pool = _FakePool(lambda m, u, kw, sc=status_code: (attempts.append(u), _FakeUrllib3Resp(sc))[1])
                with (
                    mock.patch.object(mod, 'assert_safe_url', side_effect=lambda u: u),
                    mock.patch.object(mod, '_HTTP_POOL', fake_pool),
                    mock.patch.object(mod.time, 'sleep', side_effect=sleep_calls.append),
                ):
                    with self.assertRaises(urllib.error.HTTPError) as ctx:
                        mod.safe_fetch_bytes('https://93.184.216.34/missing.ts', {}, retries=3)
                self.assertEqual(ctx.exception.code, status_code)
                self.assertEqual(len(attempts), 1)
                self.assertEqual(sleep_calls, [])

        # 3. Transient 503 retries and succeeds on 2nd attempt
        seq = [_FakeUrllib3Resp(503), _FakeUrllib3Resp(200, [b'ok-data'])]
        sleep_calls = []
        with (
            mock.patch.object(asr_hls, 'assert_safe_url', side_effect=lambda u: u),
            mock.patch.object(asr_hls, '_HTTP_POOL', _FakePool(lambda m, u, kw: seq.pop(0))),
            mock.patch.object(asr_hls.time, 'sleep', side_effect=sleep_calls.append),
        ):
            data, _ = asr_hls.safe_fetch_bytes('https://93.184.216.34/retry.ts', {}, retries=3)
        self.assertEqual(data, b'ok-data')
        self.assertEqual(len(sleep_calls), 1)

    def test_resolve_safe_stream_url_blocks_ssrf_redirect_and_av_open_disables_redirects(self):
        class _RedirectPool:
            def request(self, method, url, **kwargs):
                class _Resp:
                    status = 302
                    headers = {'Location': 'http://127.0.0.1/internal.mp4'}
                    reason = 'Found'
                    def close(self): pass
                    def release_conn(self): pass
                return _Resp()

        with mock.patch.object(asr_hls, '_HTTP_POOL', _RedirectPool()):
            with self.assertRaises(ValueError):
                asr_hls.resolve_safe_stream_url('https://93.184.216.34/start.mp4', {})

        # Verify run_vad_only passes follow_redirects='0' and calls resolve_safe_stream_url
        captured_av_calls = []

        class _FakeContainer:
            class streams:
                audio = ['fake-audio']
            def __enter__(self): return self
            def __exit__(self, *a): return False
            def decode(self, stream): return []

        class _FakeAv:
            class AudioResampler:
                def __init__(self, **kw): pass
            @staticmethod
            def open(url, options=None):
                captured_av_calls.append((url, dict(options or {})))
                return _FakeContainer()

        emitted = []
        with (
            mock.patch.object(asr_transcribe, 'av', _FakeAv),
            mock.patch.object(asr_transcribe, 'np', _real_np if _real_np is not None else mock.MagicMock()),
            mock.patch.object(
                asr_transcribe,
                'resolve_safe_stream_url',
                return_value='https://93.184.216.34/final.mp4',
            ) as resolve_mock,
            mock.patch.object(asr_transcribe, 'detect_speech_intervals_vad', return_value=[]),
        ):
            asr_transcribe.run_vad_only(
                {'streamUrl': 'https://93.184.216.34/start.mp4', 'streamType': 'mp4'},
                emit_fn=emitted.append,
            )
        resolve_mock.assert_called_once()
        self.assertEqual(len(captured_av_calls), 1)
        self.assertEqual(captured_av_calls[0][0], 'https://93.184.216.34/final.mp4')
        self.assertEqual(captured_av_calls[0][1].get('follow_redirects'), '0')

    def test_asr_model_split_exports_and_cuda_vram_guard(self):
        self.assertIs(asr_transcribe.resolve_model_and_beam, asr_model.resolve_model_and_beam)
        self.assertIs(asr_transcribe.resolve_device_and_compute, asr_model.resolve_device_and_compute)
        self.assertIs(asr_transcribe._is_cuda_runtime_error, asr_model._is_cuda_runtime_error)
        self.assertEqual(asr_model.resolve_model_and_beam('auto', 0, 'cuda'), ('small', 2))
        self.assertEqual(asr_model.resolve_model_and_beam('auto', 0, 'cpu'), ('base', 1))

        class _DummyModel:
            def __init__(self, name, **kwargs):
                self.name = name
                self.kwargs = kwargs
            def transcribe(self, audio, **kwargs):
                return [], None

        model, dev, comp, eff_model, eff_beam, is_auto_m, is_auto_b = asr_model.resolve_and_load_whisper_model(
            'auto',
            0,
            'cuda',
            'int8',
            4,
            whisper_model_cls=_DummyModel,
            probe_cuda_dlls=lambda: True,
            probe_cuda_free_vram_bytes=lambda: int(1.4 * 1024 * 1024 * 1024),
        )
        self.assertEqual((dev, comp, eff_model, eff_beam, is_auto_m, is_auto_b), ('cuda', 'int8_float16', 'base', 2, True, True))
        self.assertEqual(model.name, 'base')


if __name__ == '__main__':
    unittest.main()
