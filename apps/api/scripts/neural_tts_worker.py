import asyncio
import base64
from concurrent.futures import ThreadPoolExecutor
from fractions import Fraction
import io
import json
import os
import socket
import ssl
import sys
import threading
import time
import urllib.request

try:
    import certifi
    _CA_FILE = certifi.where()
    os.environ.setdefault('SSL_CERT_FILE', _CA_FILE)
except Exception:
    _CA_FILE = None

HAS_PIPER = False
av = None
np = None
PiperVoice = None
SynthesisConfig = None
try:
    import av
    import numpy as np
    from piper_tts import PiperVoice, SynthesisConfig
    HAS_PIPER = True
except Exception:
    pass

HAS_EDGE_TTS = False
aiohttp = None
edge_tts = None
try:
    import aiohttp
    import edge_tts
    HAS_EDGE_TTS = True
except Exception:
    pass

try:
    sys.stdin.reconfigure(encoding='utf-8')
    sys.stdout.reconfigure(encoding='utf-8')
    sys.stderr.reconfigure(encoding='utf-8')
except Exception:
    pass

DEFAULT_MODEL_DIR = os.path.abspath(
    os.path.join(os.path.dirname(__file__), '..', '.data', 'tts-models')
)

MODEL_SOURCES = {
    'cake_v3': (
        'https://huggingface.co/CakeByVPBank/piper-pgl-v4-vi_VN-version39_epoch39/resolve/main/vi_VN-csa-voice-piper-v3-medium.onnx',
        'https://huggingface.co/CakeByVPBank/piper-pgl-v4-vi_VN-version39_epoch39/resolve/main/vi_VN-csa-voice-piper-v3-medium.onnx.json',
    ),
    'diemdam': (
        'https://huggingface.co/vnhellboy/vietnamese-piper-voices/resolve/main/vits-piper-vi_VN-diemdam-medium/vi_VN-diemdam-medium.onnx',
        'https://huggingface.co/vnhellboy/vietnamese-piper-voices/resolve/main/vits-piper-vi_VN-diemdam-medium/vi_VN-diemdam-medium.onnx.json',
    ),
    'tramvang': (
        'https://huggingface.co/vnhellboy/vietnamese-piper-voices/resolve/main/vits-piper-vi_VN-tramvang-medium/vi_VN-tramvang-medium.onnx',
        'https://huggingface.co/vnhellboy/vietnamese-piper-voices/resolve/main/vits-piper-vi_VN-tramvang-medium/vi_VN-tramvang-medium.onnx.json',
    ),
    'thanhnien': (
        'https://huggingface.co/vongocanhthi/acut-piper-vietnamese/resolve/main/piper/vi/vi_VN/thanh_nien_tu_tin/medium/vi_VN-thanh_nien_tu_tin-medium.onnx',
        'https://huggingface.co/vongocanhthi/acut-piper-vietnamese/resolve/main/piper/vi/vi_VN/thanh_nien_tu_tin/medium/vi_VN-thanh_nien_tu_tin-medium.onnx.json',
    ),
}

_WRITE_LOCK = threading.Lock()
_CACHE_LOCK = threading.Lock()
_MODEL_CACHE = {}
_MODEL_LOAD_LOCKS = {}
_DOWNLOADING_MODELS = set()
_DOWNLOAD_FAILED_AT = {}
_DOWNLOAD_COOLDOWN_SEC = 300.0


def emit(payload):
    line = json.dumps(payload, ensure_ascii=False) + '\n'
    with _WRITE_LOCK:
        try:
            sys.stdout.write(line)
            sys.stdout.flush()
        except BrokenPipeError:
            pass


def _build_ssl_context():
    return (
        ssl.create_default_context(cafile=_CA_FILE)
        if _CA_FILE
        else ssl.create_default_context()
    )


def _download_file(url, dest_path):
    tmp_path = dest_path + '.tmp'
    req = urllib.request.Request(url, headers={'User-Agent': 'Mozilla/5.0'})
    ssl_ctx = _build_ssl_context()
    try:
        with urllib.request.urlopen(req, timeout=120, context=ssl_ctx) as resp, open(tmp_path, 'wb') as out:
            while True:
                chunk = resp.read(262144)
                if not chunk:
                    break
                out.write(chunk)
        os.replace(tmp_path, dest_path)
    except Exception:
        try:
            if os.path.exists(tmp_path):
                os.remove(tmp_path)
        except OSError:
            pass
        raise


def _start_background_model_download(key, onnx_path, json_path, onnx_url, json_url):
    now = time.monotonic()
    with _CACHE_LOCK:
        if key in _DOWNLOADING_MODELS:
            return
        last_fail = _DOWNLOAD_FAILED_AT.get(key)
        if last_fail is not None and (now - last_fail) < _DOWNLOAD_COOLDOWN_SEC:
            return
        _DOWNLOADING_MODELS.add(key)

    def _download_worker():
        try:
            if not (os.path.exists(onnx_path) and os.path.getsize(onnx_path) > 0):
                _download_file(onnx_url, onnx_path)
            if not (os.path.exists(json_path) and os.path.getsize(json_path) > 0):
                _download_file(json_url, json_path)
        except Exception:
            with _CACHE_LOCK:
                _DOWNLOAD_FAILED_AT[key] = time.monotonic()
        finally:
            with _CACHE_LOCK:
                _DOWNLOADING_MODELS.discard(key)

    thread = threading.Thread(target=_download_worker, daemon=True)
    thread.start()


def _get_piper_voice(model_key):
    if not HAS_PIPER:
        raise RuntimeError('Piper TTS dependencies are not installed')

    key = model_key if model_key in MODEL_SOURCES else 'cake_v3'
    cached = _MODEL_CACHE.get(key)
    if cached is not None:
        return cached

    model_dir = os.environ.get('TTS_MODEL_DIR') or DEFAULT_MODEL_DIR
    os.makedirs(model_dir, exist_ok=True)
    onnx_path = os.path.join(model_dir, f'{key}.onnx')
    json_path = os.path.join(model_dir, f'{key}.onnx.json')
    onnx_url, json_url = MODEL_SOURCES[key]

    has_onnx = os.path.exists(onnx_path) and os.path.getsize(onnx_path) > 0
    has_json = os.path.exists(json_path) and os.path.getsize(json_path) > 0
    if not (has_onnx and has_json):
        _start_background_model_download(key, onnx_path, json_path, onnx_url, json_url)
        raise FileNotFoundError(f'Piper model {key} downloading in background')

    with _CACHE_LOCK:
        cached = _MODEL_CACHE.get(key)
        if cached is not None:
            return cached
        lock = _MODEL_LOAD_LOCKS.setdefault(key, threading.Lock())

    with lock:
        cached = _MODEL_CACHE.get(key)
        if cached is not None:
            return cached

        voice = PiperVoice.load(onnx_path, config_path=json_path)
        _MODEL_CACHE[key] = voice
        return voice


def _trim_and_join_chunks(chunk_arrays, sample_rate):
    trimmed = []
    lead_pad = int(0.015 * sample_rate)
    tail_pad = int(0.025 * sample_rate)
    for arr in chunk_arrays:
        if arr is None or arr.size == 0:
            continue
        active = np.where(np.abs(arr) > 0.008)[0]
        if active.size == 0:
            continue
        start = max(0, int(active[0]) - lead_pad)
        end = min(int(arr.size), int(active[-1]) + tail_pad)
        if end > start:
            trimmed.append(arr[start:end])

    if not trimmed:
        non_empty = [arr for arr in chunk_arrays if arr is not None and arr.size > 0]
        if not non_empty:
            return np.zeros(0, dtype=np.float32)
        return np.concatenate(non_empty).astype(np.float32)

    gap = np.zeros(int(0.045 * sample_rate), dtype=np.float32)
    joined = []
    for idx, part in enumerate(trimmed):
        if idx > 0:
            joined.append(gap)
        joined.append(part)
    pcm = np.concatenate(joined).astype(np.float32)
    peak = float(np.max(np.abs(pcm))) if pcm.size else 0.0
    if peak > 0.01:
        pcm = pcm * min(0.92 / peak, 1.25)
    return np.clip(pcm, -1.0, 1.0)


def _build_atempo_factors(atempo):
    factors = []
    rem = float(atempo)
    while rem > 2.0:
        factors.append(2.0)
        rem /= 2.0
    while rem < 0.5:
        factors.append(0.5)
        rem /= 0.5
    factors.append(rem)
    return factors


def _encode_pcm_to_mp3(pcm_float, sample_rate, atempo):
    buf = io.BytesIO()
    with av.open(buf, mode='w', format='mp3') as container:
        stream = container.add_stream('libmp3lame', rate=sample_rate)
        stream.bit_rate = 64000
        stream.layout = 'mono'

        frame = av.AudioFrame.from_ndarray(
            np.asarray(pcm_float, dtype=np.float32)[np.newaxis, :],
            format='flt',
            layout='mono',
        )
        frame.sample_rate = sample_rate
        frame.pts = 0
        frame.time_base = Fraction(1, sample_rate)

        frames_to_encode = []
        if abs(atempo - 1.0) > 0.01:
            graph = av.filter.Graph()
            abuffer = graph.add_abuffer(
                format='flt',
                sample_rate=sample_rate,
                layout='mono',
                channels=1,
                time_base=Fraction(1, sample_rate),
            )
            prev_node = abuffer
            for factor in _build_atempo_factors(atempo):
                tempo_filter = graph.add('atempo', str(round(factor, 4)))
                prev_node.link_to(tempo_filter)
                prev_node = tempo_filter
            abuffersink = graph.add('abuffersink')
            prev_node.link_to(abuffersink)
            graph.configure()
            graph.push(frame)
            graph.push(None)
            while True:
                try:
                    frames_to_encode.append(graph.pull())
                except Exception:
                    break
        else:
            frames_to_encode.append(frame)

        resampler = av.AudioResampler(format='s16p', layout='mono', rate=sample_rate)
        for filt_frame in frames_to_encode:
            filt_frame.pts = None
            for resampled in resampler.resample(filt_frame):
                for packet in stream.encode(resampled):
                    container.mux(packet)
        for resampled in resampler.resample(None):
            for packet in stream.encode(resampled):
                container.mux(packet)
        for packet in stream.encode(None):
            container.mux(packet)

    return buf.getvalue()


def _synthesize_piper(req, safe_rate, max_duration=None):
    if not HAS_PIPER:
        raise RuntimeError('Piper TTS dependencies are not installed')
    model_key = str(req.get('modelKey') or 'cake_v3').strip()
    raw_spk = req.get('speakerId')
    speaker_id = int(raw_spk) if raw_spk is not None else None

    noise_scale = req.get('noiseScale')
    noise_w = req.get('noiseW')
    cfg = SynthesisConfig(
        speaker_id=speaker_id,
        length_scale=1.0,
        noise_scale=float(noise_scale) if noise_scale is not None else None,
        noise_w_scale=float(noise_w) if noise_w is not None else None,
    )

    voice = _get_piper_voice(model_key)
    sample_rate = int(voice.config.sample_rate)
    text = str(req.get('text') or '').strip()
    chunks = [chunk.audio_float_array for chunk in voice.synthesize(text, cfg)]
    pcm = _trim_and_join_chunks(chunks, sample_rate)
    if pcm.size == 0:
        raise RuntimeError('Piper synthesized empty audio')

    raw_dur = pcm.size / float(sample_rate)
    effective_tempo = safe_rate
    if max_duration is not None and raw_dur > 0.0 and (raw_dur / safe_rate) > max_duration:
        needed = raw_dur / max_duration
        max_fit = min(2.15, max(safe_rate, safe_rate * 1.85))
        effective_tempo = min(max_fit, max(safe_rate, needed))

    mp3_bytes = _encode_pcm_to_mp3(pcm, sample_rate, effective_tempo)
    if not mp3_bytes:
        raise RuntimeError('Failed to encode Piper audio to MP3')
    return mp3_bytes, round(effective_tempo, 3)


async def _edge_fallback_async(text, voice_name, ssml_rate):
    ssl_ctx = _build_ssl_context()
    connector = aiohttp.TCPConnector(family=socket.AF_INET, ssl=ssl_ctx, force_close=True)
    try:
        comm = edge_tts.Communicate(
            text=text,
            voice=voice_name,
            rate=ssml_rate,
            pitch='+0Hz',
            connector=connector,
            connect_timeout=5,
            receive_timeout=8,
            max_retries=1,
            retry_delay=0.15,
        )
        parts = []
        async for chunk in comm.stream():
            if chunk.get('type') == 'audio' and chunk.get('data'):
                parts.append(chunk['data'])
        return b''.join(parts)
    finally:
        await connector.close()


def _synthesize_edge_fallback(req, safe_rate):
    if not HAS_EDGE_TTS:
        raise RuntimeError('Edge TTS dependencies are not installed')
    text = str(req.get('text') or '').strip()
    edge_voice = str(req.get('edgeVoice') or 'vi-VN-HoaiMyNeural').strip()
    pct = round((safe_rate - 1.0) * 100)
    ssml_rate = f'+{pct}%' if pct >= 0 else f'{pct}%'
    return asyncio.run(_edge_fallback_async(text, edge_voice, ssml_rate))


def process_request(req):
    req_id = str(req.get('id') or '').strip()
    text = str(req.get('text') or '').strip()
    if not req_id:
        return
    if not text:
        emit({'id': req_id, 'ok': False, 'error': 'Missing text'})
        return

    try:
        raw_rate = float(req.get('rate') or 1.0)
    except (TypeError, ValueError):
        raw_rate = 1.0
    safe_rate = round(min(2.25, max(0.75, raw_rate)), 3)

    max_duration = None
    raw_max_dur = req.get('maxDuration')
    if raw_max_dur is not None:
        try:
            parsed_max = float(raw_max_dur)
            if 0.35 <= parsed_max <= 30.0:
                max_duration = parsed_max
        except (TypeError, ValueError):
            pass

    try:
        mp3_bytes, fit_rate = _synthesize_piper(req, safe_rate, max_duration=max_duration)
        emit({
            'id': req_id,
            'ok': True,
            'engine': 'piper-neural',
            'appliedRate': safe_rate,
            'fitRate': fit_rate,
            'audioBase64': base64.b64encode(mp3_bytes).decode('ascii'),
        })
        return
    except Exception as piper_err:
        last_err = str(piper_err)[:200]

    try:
        edge_bytes = _synthesize_edge_fallback(req, safe_rate)
        if edge_bytes:
            emit({
                'id': req_id,
                'ok': True,
                'engine': 'edge-neural',
                'appliedRate': safe_rate,
                'fitRate': safe_rate,
                'audioBase64': base64.b64encode(edge_bytes).decode('ascii'),
            })
            return
    except Exception as edge_err:
        last_err = f'{last_err}; edge: {str(edge_err)[:100]}'

    emit({'id': req_id, 'ok': False, 'error': last_err})


def main():
    with ThreadPoolExecutor(max_workers=4) as executor:
        for raw_line in sys.stdin:
            trimmed = raw_line.strip()
            if not trimmed:
                continue
            try:
                req = json.loads(trimmed)
            except Exception:
                continue
            executor.submit(process_request, req)


if __name__ == '__main__':
    main()
