import asyncio
import base64
from collections import OrderedDict
from concurrent.futures import CancelledError, ThreadPoolExecutor
from fractions import Fraction
import gc
import hashlib
import inspect
import io
import json
import os
import re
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
onnxruntime = None
PiperConfig = None
PiperVoice = None
SynthesisConfig = None
try:
    import av
    import numpy as np
    import onnxruntime
    from piper_tts import PiperConfig, PiperVoice, SynthesisConfig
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

MODEL_LENGTH_SCALE = {
    'cake_v3': 1.00,
    'diemdam': 0.90,
    'tramvang': 0.88,
    'thanhnien': 1.06,
}
MIN_NATURAL_WPS = 4.65


def _count_spoken_words(text):
    return len(re.findall(r'[\w\u00C0-\u1EF9]+', str(text or '')))


def resolve_piper_length_scale(model_key, text):
    base = MODEL_LENGTH_SCALE.get(str(model_key or '').strip(), 1.00)
    words = _count_spoken_words(text)
    if 1 <= words <= 3:
        base *= 0.92
    elif 4 <= words <= 5:
        base *= 0.96
    return round(min(1.12, max(0.80, base)), 3)


def compute_balanced_tempo(text, raw_dur, safe_rate, max_duration=None):
    safe_rate = min(2.25, max(0.75, float(safe_rate or 1.0)))
    words = _count_spoken_words(text)
    floor_tempo = safe_rate
    if 1 <= words <= 8 and raw_dur > 0.05:
        raw_wps = words / float(raw_dur)
        desired_wps = MIN_NATURAL_WPS * safe_rate
        if (raw_wps * safe_rate) < desired_wps and raw_wps > 0.1:
            floor_tempo = min(safe_rate * 1.16, desired_wps / raw_wps)

    effective_tempo = floor_tempo
    if max_duration is not None and raw_dur > 0.0:
        projected_dur = float(raw_dur) / floor_tempo
        if projected_dur > float(max_duration):
            ratio = projected_dur / float(max_duration)
            max_rel_boost = max(0.12, min(0.28, 0.28 - max(0.0, safe_rate - 1.25) * 0.22))
            abs_cap = min(2.25, safe_rate * (1.0 + max_rel_boost))
            linear_knee = 1.16
            if ratio <= linear_knee:
                fit_tempo = floor_tempo * ratio
            else:
                excess = ratio - linear_knee
                knee_base = floor_tempo * linear_knee
                headroom = max(0.0, abs_cap - knee_base)
                fit_tempo = knee_base + headroom * (excess / (excess + 0.45))
            effective_tempo = min(abs_cap, max(floor_tempo, fit_tempo))

    return round(min(2.25, max(0.75, effective_tempo)), 3)

_WRITE_LOCK = threading.Lock()
_CACHE_LOCK = threading.Lock()
_ESPEAK_LOCK = threading.Lock()
_CANCEL_LOCK = threading.Lock()
_CANCELLED_IDS = OrderedDict()
_MAX_CANCELLED_IDS = 2000
_EDGE_LOCK = threading.Lock()
_EDGE_LOOP = None
_EDGE_THREAD = None
_EDGE_CONNECTOR = None
_ACTIVE_EDGE_FUTURES = {}
_MODEL_CACHE = OrderedDict()
_MODEL_LOAD_LOCKS = {}
_DOWNLOADING_MODELS = set()
_DOWNLOAD_FAILED_AT = {}
_DOWNLOAD_COOLDOWN_SEC = 300.0
MAX_WORKER_THREADS = 4
_EDGE_PITCH_RE = re.compile(r'^([+-]?)(\d{1,2})Hz$', re.IGNORECASE)
try:
    _raw_max_models = (
        os.environ.get('AI_DUB_MAX_LOADED_MODELS')
        or os.environ.get('TTS_MAX_LOADED_MODELS')
        or 4
    )
    MAX_LOADED_MODELS = max(1, int(_raw_max_models))
except (TypeError, ValueError):
    MAX_LOADED_MODELS = 4


def _normalize_edge_pitch(raw_pitch):
    text = str(raw_pitch or '').strip()
    if not text:
        return '+0Hz'
    match = _EDGE_PITCH_RE.match(text)
    if not match:
        return '+0Hz'
    sign = match.group(1) or '+'
    val = int(match.group(2))
    signed = -val if sign == '-' else val
    clamped = max(-20, min(20, signed))
    return f'+{clamped}Hz' if clamped >= 0 else f'{clamped}Hz'


class _RequestCancelled(Exception):
    pass


def _mark_cancelled(req_id):
    clean_id = str(req_id or '').strip()
    if not clean_id:
        return
    active_fut = None
    with _CANCEL_LOCK:
        _CANCELLED_IDS[clean_id] = None
        _CANCELLED_IDS.move_to_end(clean_id)
        while len(_CANCELLED_IDS) > _MAX_CANCELLED_IDS:
            _CANCELLED_IDS.popitem(last=False)
        active_fut = _ACTIVE_EDGE_FUTURES.pop(clean_id, None)
    if active_fut is not None:
        try:
            active_fut.cancel()
        except Exception:
            pass


def _is_cancelled(req_id):
    if not req_id:
        return False
    with _CANCEL_LOCK:
        return req_id in _CANCELLED_IDS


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


def _download_file(url, dest_path, expected_sha256=None):
    tmp_path = f'{dest_path}.{os.getpid()}.tmp'
    req = urllib.request.Request(url, headers={'User-Agent': 'Mozilla/5.0'})
    ssl_ctx = _build_ssl_context()
    expected_digest = str(expected_sha256 or '').strip().lower()
    hasher = hashlib.sha256() if expected_digest else None
    try:
        with urllib.request.urlopen(req, timeout=120, context=ssl_ctx) as resp, open(tmp_path, 'wb') as out:
            while True:
                chunk = resp.read(262144)
                if not chunk:
                    break
                out.write(chunk)
                if hasher is not None:
                    hasher.update(chunk)
        if hasher is not None:
            actual_digest = hasher.hexdigest().lower()
            if actual_digest != expected_digest:
                raise ValueError(
                    f'SHA-256 checksum mismatch for {os.path.basename(dest_path)}: '
                    f'expected {expected_digest}, got {actual_digest}'
                )
        os.replace(tmp_path, dest_path)
    except Exception:
        try:
            if os.path.exists(tmp_path):
                os.remove(tmp_path)
        except OSError:
            pass
        raise


def _start_background_model_download(
    key,
    onnx_path,
    json_path,
    onnx_url,
    json_url,
    onnx_sha256=None,
    json_sha256=None,
):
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
                _download_file(onnx_url, onnx_path, expected_sha256=onnx_sha256)
            if not (os.path.exists(json_path) and os.path.getsize(json_path) > 0):
                _download_file(json_url, json_path, expected_sha256=json_sha256)
        except Exception:
            with _CACHE_LOCK:
                _DOWNLOAD_FAILED_AT[key] = time.monotonic()
        finally:
            with _CACHE_LOCK:
                _DOWNLOADING_MODELS.discard(key)

    thread = threading.Thread(target=_download_worker, daemon=True)
    thread.start()


def _load_piper_voice_with_thread_cap(onnx_path, json_path):
    init_params = inspect.signature(PiperVoice.__init__).parameters
    if 'session' not in init_params or 'config' not in init_params:
        return PiperVoice.load(onnx_path, config_path=json_path)

    with open(json_path, 'r', encoding='utf-8') as cfg_file:
        config_dict = json.load(cfg_file)

    sess_options = onnxruntime.SessionOptions()
    sess_options.intra_op_num_threads = max(1, min(2, (os.cpu_count() or 4) // 4))
    sess_options.inter_op_num_threads = 1
    sess_options.execution_mode = onnxruntime.ExecutionMode.ORT_SEQUENTIAL
    sess_options.graph_optimization_level = onnxruntime.GraphOptimizationLevel.ORT_ENABLE_ALL

    session = onnxruntime.InferenceSession(
        onnx_path,
        sess_options=sess_options,
        providers=['CPUExecutionProvider'],
    )
    return PiperVoice(
        config=PiperConfig.from_dict(config_dict),
        session=session,
    )


def _cache_put_piper_voice(key, voice):
    evicted = []
    with _CACHE_LOCK:
        _MODEL_CACHE[key] = voice
        _MODEL_CACHE.move_to_end(key)
        while len(_MODEL_CACHE) > MAX_LOADED_MODELS:
            _, old_voice = _MODEL_CACHE.popitem(last=False)
            evicted.append(old_voice)
    if evicted:
        evicted.clear()
        gc.collect()


def _get_piper_voice(model_key):
    if not HAS_PIPER:
        raise RuntimeError('Piper TTS dependencies are not installed')

    key = model_key if model_key in MODEL_SOURCES else 'cake_v3'
    with _CACHE_LOCK:
        cached = _MODEL_CACHE.get(key)
        if cached is not None:
            _MODEL_CACHE.move_to_end(key)
            return cached

    model_dir = os.environ.get('TTS_MODEL_DIR') or DEFAULT_MODEL_DIR
    os.makedirs(model_dir, exist_ok=True)
    onnx_path = os.path.join(model_dir, f'{key}.onnx')
    json_path = os.path.join(model_dir, f'{key}.onnx.json')
    onnx_url, json_url = MODEL_SOURCES[key]

    has_onnx = os.path.exists(onnx_path) and os.path.getsize(onnx_path) > 0
    has_json = os.path.exists(json_path) and os.path.getsize(json_path) > 0
    if not (has_onnx and has_json):
        onnx_sha256 = (os.environ.get(f'TTS_MODEL_SHA256_{key.upper()}') or '').strip() or None
        json_sha256 = (os.environ.get(f'TTS_MODEL_JSON_SHA256_{key.upper()}') or '').strip() or None
        _start_background_model_download(
            key,
            onnx_path,
            json_path,
            onnx_url,
            json_url,
            onnx_sha256=onnx_sha256,
            json_sha256=json_sha256,
        )
        raise FileNotFoundError(f'Piper model {key} downloading in background')

    with _CACHE_LOCK:
        cached = _MODEL_CACHE.get(key)
        if cached is not None:
            _MODEL_CACHE.move_to_end(key)
            return cached
        lock = _MODEL_LOAD_LOCKS.setdefault(key, threading.Lock())

    with lock:
        with _CACHE_LOCK:
            cached = _MODEL_CACHE.get(key)
            if cached is not None:
                _MODEL_CACHE.move_to_end(key)
                return cached

        voice = _load_piper_voice_with_thread_cap(onnx_path, json_path)
        _cache_put_piper_voice(key, voice)
        return voice


def _warmup_model(model_key, req_id=None):
    key = str(model_key or 'cake_v3').strip()
    if key not in MODEL_SOURCES:
        key = 'cake_v3'
    status = 'ready'
    try:
        _get_piper_voice(key)
    except FileNotFoundError:
        status = 'downloading'
    except Exception:
        status = 'unavailable'
    if req_id:
        emit({'id': req_id, 'ok': True, 'type': 'warmup', 'modelKey': key, 'status': status})
    return status


def _trim_and_join_chunks(chunk_arrays, sample_rate):
    trimmed = []
    lead_pad = int(0.015 * sample_rate)
    tail_pad = int(0.025 * sample_rate)
    fade_target = max(0, int(round(0.005 * sample_rate)))
    for arr in chunk_arrays:
        if arr is None or arr.size == 0:
            continue
        active = np.where(np.abs(arr) > 0.008)[0]
        if active.size == 0:
            continue
        start = max(0, int(active[0]) - lead_pad)
        end = min(int(arr.size), int(active[-1]) + tail_pad)
        if end > start:
            seg = np.array(arr[start:end], dtype=np.float32, copy=True)
            fade_len = min(fade_target, seg.size // 2)
            if fade_len > 1:
                angles = np.linspace(0.0, np.pi, fade_len, dtype=np.float32)
                ramp_in = 0.5 * (1.0 - np.cos(angles))
                ramp_out = 0.5 * (1.0 + np.cos(angles))
                seg[:fade_len] *= ramp_in
                seg[-fade_len:] *= ramp_out
            trimmed.append(seg)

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


def _synthesize_piper(req, safe_rate, max_duration=None, req_id=None):
    if not HAS_PIPER:
        raise RuntimeError('Piper TTS dependencies are not installed')
    if _is_cancelled(req_id):
        raise _RequestCancelled()
    model_key = str(req.get('modelKey') or 'cake_v3').strip()
    text = str(req.get('text') or '').strip()
    raw_spk = req.get('speakerId')
    speaker_id = int(raw_spk) if raw_spk is not None else None

    noise_scale = req.get('noiseScale')
    noise_w = req.get('noiseW')
    cfg = SynthesisConfig(
        speaker_id=speaker_id,
        length_scale=resolve_piper_length_scale(model_key, text),
        noise_scale=float(noise_scale) if noise_scale is not None else None,
        noise_w_scale=float(noise_w) if noise_w is not None else None,
    )

    voice = _get_piper_voice(model_key)
    if _is_cancelled(req_id):
        raise _RequestCancelled()
    sample_rate = int(voice.config.sample_rate)
    chunks = []
    with _ESPEAK_LOCK:
        if _is_cancelled(req_id):
            raise _RequestCancelled()
        for chunk in voice.synthesize(text, cfg):
            if _is_cancelled(req_id):
                raise _RequestCancelled()
            chunks.append(chunk.audio_float_array)
    pcm = _trim_and_join_chunks(chunks, sample_rate)
    if pcm.size == 0:
        raise RuntimeError('Piper synthesized empty audio')

    raw_dur = pcm.size / float(sample_rate)
    effective_tempo = compute_balanced_tempo(text, raw_dur, safe_rate, max_duration)

    if _is_cancelled(req_id):
        raise _RequestCancelled()
    mp3_bytes = _encode_pcm_to_mp3(pcm, sample_rate, effective_tempo)
    if not mp3_bytes:
        raise RuntimeError('Failed to encode Piper audio to MP3')
    return mp3_bytes, round(effective_tempo, 3)


def _ensure_edge_loop():
    global _EDGE_LOOP, _EDGE_THREAD, _EDGE_CONNECTOR
    with _EDGE_LOCK:
        if (
            _EDGE_LOOP is not None
            and not _EDGE_LOOP.is_closed()
            and _EDGE_THREAD is not None
            and _EDGE_THREAD.is_alive()
        ):
            return _EDGE_LOOP

        ready = threading.Event()
        loop_holder = {}

        def _loop_runner():
            loop = asyncio.new_event_loop()
            asyncio.set_event_loop(loop)
            loop_holder['loop'] = loop
            ready.set()
            try:
                loop.run_forever()
            finally:
                loop.close()

        thread = threading.Thread(target=_loop_runner, daemon=True)
        thread.start()
        ready.wait(timeout=5.0)
        _EDGE_LOOP = loop_holder['loop']
        _EDGE_THREAD = thread
        _EDGE_CONNECTOR = None
        return _EDGE_LOOP


def _get_edge_connector():
    global _EDGE_CONNECTOR
    if _EDGE_CONNECTOR is None or _EDGE_CONNECTOR.closed:
        _EDGE_CONNECTOR = aiohttp.TCPConnector(
            family=socket.AF_INET,
            ssl=_build_ssl_context(),
            limit=4,
            keepalive_timeout=30,
        )
    return _EDGE_CONNECTOR


def _shutdown_edge_loop():
    global _EDGE_LOOP, _EDGE_THREAD, _EDGE_CONNECTOR
    with _EDGE_LOCK:
        loop = _EDGE_LOOP
        thread = _EDGE_THREAD
        connector = _EDGE_CONNECTOR
        _EDGE_LOOP = None
        _EDGE_THREAD = None
        _EDGE_CONNECTOR = None

    if loop is None or loop.is_closed():
        return

    async def _cleanup_loop():
        current = asyncio.current_task()
        pending = [t for t in asyncio.all_tasks() if t is not current and not t.done()]
        for task in pending:
            task.cancel()
        if pending:
            await asyncio.gather(*pending, return_exceptions=True)
        if connector is not None and not connector.closed:
            await connector.close()

    try:
        fut = asyncio.run_coroutine_threadsafe(_cleanup_loop(), loop)
        fut.result(timeout=2.0)
    except Exception:
        pass
    try:
        loop.call_soon_threadsafe(loop.stop)
    except RuntimeError:
        pass
    if thread is not None:
        thread.join(timeout=2.0)


async def _edge_fallback_async(text, voice_name, ssml_rate, req_id=None, pitch='+0Hz'):
    if _is_cancelled(req_id):
        raise _RequestCancelled()
    connector = _get_edge_connector()
    safe_pitch = _normalize_edge_pitch(pitch)
    comm = edge_tts.Communicate(
        text=text,
        voice=voice_name,
        rate=ssml_rate,
        pitch=safe_pitch,
        connector=connector,
        connect_timeout=5,
        receive_timeout=8,
        max_retries=1,
        retry_delay=0.15,
    )
    parts = []
    async for chunk in comm.stream():
        if _is_cancelled(req_id):
            raise _RequestCancelled()
        if chunk.get('type') == 'audio' and chunk.get('data'):
            parts.append(chunk['data'])
    return b''.join(parts)


def _synthesize_edge_fallback(req, safe_rate, max_duration=None, req_id=None):
    if not HAS_EDGE_TTS:
        raise RuntimeError('Edge TTS dependencies are not installed')
    if _is_cancelled(req_id):
        raise _RequestCancelled()
    text = str(req.get('text') or '').strip()
    edge_voice = str(req.get('edgeVoice') or 'vi-VN-HoaiMyNeural').strip()
    edge_pitch = _normalize_edge_pitch(req.get('edgePitch'))
    words = _count_spoken_words(text)
    est_dur = max(0.35, words / 4.8) if words > 0 else 1.0
    balanced_rate = compute_balanced_tempo(text, est_dur, safe_rate, max_duration)
    pct = round((balanced_rate - 1.0) * 100)
    ssml_rate = f'+{pct}%' if pct >= 0 else f'{pct}%'
    loop = _ensure_edge_loop()
    edge_kwargs = {'req_id': req_id}
    try:
        edge_params = inspect.signature(_edge_fallback_async).parameters
        if 'pitch' in edge_params:
            edge_kwargs['pitch'] = edge_pitch
    except (TypeError, ValueError):
        pass
    fut = asyncio.run_coroutine_threadsafe(
        _edge_fallback_async(text, edge_voice, ssml_rate, **edge_kwargs),
        loop,
    )
    clean_id = str(req_id or '').strip()
    if clean_id:
        cancelled_now = False
        with _CANCEL_LOCK:
            if clean_id in _CANCELLED_IDS:
                cancelled_now = True
            else:
                _ACTIVE_EDGE_FUTURES[clean_id] = fut
        if cancelled_now:
            fut.cancel()
            raise _RequestCancelled()
    try:
        audio_bytes = fut.result(timeout=20.0)
    except CancelledError:
        raise _RequestCancelled()
    finally:
        if clean_id:
            with _CANCEL_LOCK:
                if _ACTIVE_EDGE_FUTURES.get(clean_id) is fut:
                    _ACTIVE_EDGE_FUTURES.pop(clean_id, None)
    if _is_cancelled(req_id):
        raise _RequestCancelled()
    return audio_bytes, balanced_rate


def process_request(req):
    req_id = str(req.get('id') or '').strip()
    text = str(req.get('text') or '').strip()
    if not req_id or _is_cancelled(req_id):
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
        mp3_bytes, fit_rate = _synthesize_piper(
            req,
            safe_rate,
            max_duration=max_duration,
            req_id=req_id,
        )
        if _is_cancelled(req_id):
            return
        emit({
            'id': req_id,
            'ok': True,
            'engine': 'piper-neural',
            'appliedRate': safe_rate,
            'fitRate': fit_rate,
            'audioBase64': base64.b64encode(mp3_bytes).decode('ascii'),
        })
        return
    except _RequestCancelled:
        return
    except Exception as piper_err:
        last_err = str(piper_err)[:200]

    if _is_cancelled(req_id):
        return

    try:
        edge_bytes, edge_fit_rate = _synthesize_edge_fallback(
            req,
            safe_rate,
            max_duration=max_duration,
            req_id=req_id,
        )
        if _is_cancelled(req_id):
            return
        if edge_bytes:
            emit({
                'id': req_id,
                'ok': True,
                'engine': 'edge-neural',
                'appliedRate': safe_rate,
                'fitRate': edge_fit_rate,
                'audioBase64': base64.b64encode(edge_bytes).decode('ascii'),
            })
            return
    except _RequestCancelled:
        return
    except Exception as edge_err:
        last_err = f'{last_err}; edge: {str(edge_err)[:100]}'

    if _is_cancelled(req_id):
        return
    emit({'id': req_id, 'ok': False, 'error': last_err})


def main():
    try:
        with ThreadPoolExecutor(max_workers=MAX_WORKER_THREADS) as executor:
            for raw_line in sys.stdin:
                trimmed = raw_line.strip()
                if not trimmed:
                    continue
                try:
                    req = json.loads(trimmed)
                except Exception:
                    continue
                if not isinstance(req, dict):
                    continue
                msg_type = str(req.get('type') or '').strip().lower()
                if msg_type == 'cancel':
                    _mark_cancelled(req.get('id'))
                    continue
                if msg_type == 'warmup':
                    req_id = str(req.get('id') or '').strip() or None
                    raw_keys = req.get('modelKeys')
                    if isinstance(raw_keys, list) and raw_keys:
                        seen_keys = set()
                        for raw_key in raw_keys:
                            clean_key = str(raw_key or '').strip()
                            if clean_key and clean_key in MODEL_SOURCES and clean_key not in seen_keys:
                                seen_keys.add(clean_key)
                                executor.submit(_warmup_model, clean_key, None)
                        if req_id:
                            emit({'id': req_id, 'ok': True, 'type': 'warmup', 'modelKeys': list(seen_keys)})
                    else:
                        model_key = str(req.get('modelKey') or 'cake_v3').strip()
                        executor.submit(_warmup_model, model_key, req_id)
                    continue
                executor.submit(process_request, req)
    finally:
        _shutdown_edge_loop()


if __name__ == '__main__':
    main()
