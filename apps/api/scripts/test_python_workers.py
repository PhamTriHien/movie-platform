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


if __name__ == '__main__':
    unittest.main()
