import concurrent.futures
import http.client
import io
import ipaddress
import json
import os
import re
import socket
import ssl
import sys
import time
import urllib.parse
import urllib.request

import av
import certifi
import numpy as np
from cryptography.hazmat.primitives import padding as crypto_padding
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from faster_whisper import WhisperModel

try:
    sys.stdout.reconfigure(encoding='utf-8')
    sys.stderr.reconfigure(encoding='utf-8')
except Exception:
    pass

DEFAULT_USER_AGENT = (
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
    'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'
)
FORBIDDEN_HEADERS = {
    'host',
    'connection',
    'content-length',
    'transfer-encoding',
    'cookie',
    'authorization',
}
ATTR_RE = re.compile(r'([A-Z0-9-]+)=("([^"]*)"|[^,\s]*)')
PUNCT_ONLY_RE = re.compile(r'^[\s\W_]+$', re.UNICODE)


def emit(payload):
    try:
        sys.stdout.write(json.dumps(payload, ensure_ascii=False) + '\n')
        sys.stdout.flush()
    except BrokenPipeError:
        sys.exit(0)


def sanitize_headers(raw_headers):
    clean = {'User-Agent': DEFAULT_USER_AGENT}
    if not isinstance(raw_headers, dict):
        return clean
    for k, v in raw_headers.items():
        if not isinstance(k, str) or not isinstance(v, str):
            continue
        if k.lower() in FORBIDDEN_HEADERS:
            continue
        clean[k] = v
    return clean


def assert_safe_url(raw_url):
    if not isinstance(raw_url, str) or not raw_url.strip():
        raise ValueError('Empty URL')
    parsed = urllib.parse.urlparse(raw_url.strip())
    if parsed.scheme not in ('http', 'https') or not parsed.hostname:
        raise ValueError(f'Unsafe URL scheme or missing host: {raw_url}')
    if parsed.username or parsed.password:
        raise ValueError('URL credentials are not allowed')

    port = parsed.port or (443 if parsed.scheme == 'https' else 80)
    try:
        addr_infos = socket.getaddrinfo(parsed.hostname, port, type=socket.SOCK_STREAM)
    except OSError as exc:
        raise ValueError(f'DNS resolution failed for {parsed.hostname}: {exc}') from exc

    if not addr_infos:
        raise ValueError(f'No addresses resolved for {parsed.hostname}')

    for _, _, _, _, sockaddr in addr_infos:
        ip_str = sockaddr[0].split('%', 1)[0]
        ip_obj = ipaddress.ip_address(ip_str)
        if not ip_obj.is_global:
            raise ValueError(f'Blocked non-public address {ip_str} for {parsed.hostname}')

    return parsed.geturl()


class _SafeRedirectHandler(urllib.request.HTTPRedirectHandler):
    max_repeats = 4
    max_redirections = 4

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        abs_url = urllib.parse.urljoin(req.full_url, newurl)
        assert_safe_url(abs_url)
        return super().redirect_request(req, fp, code, msg, headers, abs_url)


_SSL_CTX = ssl.create_default_context(cafile=certifi.where())
os.environ.setdefault('SSL_CERT_FILE', certifi.where())
_OPENER = urllib.request.build_opener(
    _SafeRedirectHandler(),
    urllib.request.HTTPSHandler(context=_SSL_CTX),
)


def safe_fetch_bytes(raw_url, headers, timeout_sec=15.0, retries=3):
    validated = assert_safe_url(raw_url)
    req_headers = dict(headers)
    req_headers.setdefault('Connection', 'close')
    last_exc = None
    for attempt in range(retries):
        req = urllib.request.Request(validated, headers=req_headers)
        try:
            with _OPENER.open(req, timeout=timeout_sec) as resp:
                return resp.read(), resp.geturl()
        except (
            http.client.HTTPException,
            urllib.error.URLError,
            TimeoutError,
            ConnectionError,
            OSError,
        ) as exc:
            last_exc = exc
            if attempt < retries - 1:
                time.sleep(0.35 * (attempt + 1))
    raise last_exc


def safe_fetch_text(raw_url, headers, timeout_sec=15.0):
    data, final_url = safe_fetch_bytes(raw_url, headers, timeout_sec=timeout_sec)
    return data.decode('utf-8', 'ignore'), final_url


def parse_attributes(attr_text):
    attrs = {}
    for match in ATTR_RE.finditer(attr_text):
        key = match.group(1)
        val = match.group(3) if match.group(3) is not None else match.group(2)
        attrs[key] = val
    return attrs


def parse_iv(raw_iv, media_seq):
    if raw_iv:
        hex_str = raw_iv.strip()
        if hex_str.lower().startswith('0x'):
            hex_str = hex_str[2:]
        if hex_str:
            val = int(hex_str, 16)
            return val.to_bytes(16, 'big')[-16:]
    return int(media_seq).to_bytes(16, 'big')


def decrypt_aes128(raw_bytes, key_bytes, iv_bytes):
    if len(raw_bytes) < 16 or len(raw_bytes) % 16 != 0:
        return raw_bytes
    cipher = Cipher(algorithms.AES(key_bytes), modes.CBC(iv_bytes))
    decryptor = cipher.decryptor()
    padded = decryptor.update(raw_bytes) + decryptor.finalize()
    try:
        unpadder = crypto_padding.PKCS7(128).unpadder()
        return unpadder.update(padded) + unpadder.finalize()
    except Exception:
        return padded


def parse_hls_segments(stream_url, headers):
    text, final_url = safe_fetch_text(stream_url, headers)
    lines = [line.strip() for line in text.splitlines() if line.strip()]

    if any(line.startswith('#EXT-X-STREAM-INF') for line in lines):
        variants = []
        pending_bw = None
        for line in lines:
            if line.startswith('#EXT-X-STREAM-INF'):
                attrs = parse_attributes(line.split(':', 1)[1] if ':' in line else '')
                try:
                    pending_bw = int(attrs.get('BANDWIDTH', '0'))
                except ValueError:
                    pending_bw = 99999999
            elif not line.startswith('#'):
                variants.append((pending_bw if pending_bw is not None else 99999999, line))
                pending_bw = None
        if variants:
            variants.sort(key=lambda item: item[0])
            variant_url = urllib.parse.urljoin(final_url, variants[0][1])
            text, final_url = safe_fetch_text(variant_url, headers)
            lines = [line.strip() for line in text.splitlines() if line.strip()]

    media_seq = 0
    cur_dur = 0.0
    cur_time = 0.0
    active_key = None
    segments = []
    idx = 0

    for line in lines:
        if line.startswith('#EXT-X-MEDIA-SEQUENCE:'):
            try:
                media_seq = int(line.split(':', 1)[1].strip())
            except ValueError:
                pass
        elif line.startswith('#EXT-X-KEY:'):
            attrs = parse_attributes(line.split(':', 1)[1])
            method = attrs.get('METHOD', 'NONE').upper()
            if method == 'NONE':
                active_key = None
            elif method == 'AES-128' and attrs.get('URI'):
                key_url = urllib.parse.urljoin(final_url, attrs['URI'])
                active_key = {
                    'method': 'AES-128',
                    'uri': key_url,
                    'iv': attrs.get('IV'),
                }
            else:
                raise ValueError(f'Unsupported HLS encryption method: {method}')
        elif line.startswith('#EXTINF:'):
            try:
                cur_dur = max(0.0, float(line.split(':', 1)[1].split(',', 1)[0]))
            except ValueError:
                cur_dur = 4.0
        elif not line.startswith('#'):
            seg_url = urllib.parse.urljoin(final_url, line)
            seg_end = cur_time + cur_dur
            segments.append({
                'seq': media_seq + idx,
                'url': seg_url,
                'start': cur_time,
                'end': seg_end,
                'dur': cur_dur,
                'key': dict(active_key) if active_key else None,
            })
            cur_time = seg_end
            cur_dur = 0.0
            idx += 1

    return segments, cur_time


def is_window_covered(win_start, win_end, skip_ranges):
    for rs, re_end in skip_ranges:
        if rs <= win_start + 0.5 and re_end >= win_end - 0.5:
            return True
    return False


def is_segment_covered(seg_start, seg_end, skip_ranges):
    mid = (float(seg_start) + float(seg_end)) * 0.5
    for rs, re_end in skip_ranges:
        if rs - 0.2 <= mid <= re_end + 0.2:
            return True
    return False


def build_hls_windows(segments, start_sec, first_win_sec, win_sec, max_dur_sec, skip_ranges=None):
    limited = [s for s in segments if s['start'] < max_dur_sec]
    if not limited:
        return []

    clean_skip = []
    if isinstance(skip_ranges, list):
        for pair in skip_ranges:
            if isinstance(pair, (list, tuple)) and len(pair) >= 2:
                try:
                    clean_skip.append((float(pair[0]), float(pair[1])))
                except (TypeError, ValueError):
                    pass

    start_idx = 0
    for i, seg in enumerate(limited):
        if seg['end'] > start_sec:
            start_idx = i
            break
    else:
        start_idx = max(0, len(limited) - 1)

    def group_range(begin_i, end_i):
        windows = []
        cursor = begin_i
        target_dur = first_win_sec
        while cursor < end_i:
            if clean_skip and is_segment_covered(limited[cursor]['start'], limited[cursor]['end'], clean_skip):
                cursor += 1
                continue
            group = []
            acc = 0.0
            while cursor < end_i and (acc < target_dur or not group):
                seg = limited[cursor]
                if clean_skip and is_segment_covered(seg['start'], seg['end'], clean_skip):
                    break
                group.append(seg)
                acc += seg['dur']
                cursor += 1
            if group:
                windows.append(group)
                target_dur = win_sec
        return windows

    ordered = group_range(start_idx, len(limited))
    if start_idx > 0:
        ordered.extend(group_range(0, start_idx))

    if not clean_skip:
        return ordered

    return [
        group
        for group in ordered
        if not is_window_covered(float(group[0]['start']), float(group[-1]['end']), clean_skip)
    ]


def decode_segment_bytes(raw_bytes):
    resampler = av.AudioResampler(format='fltp', layout='mono', rate=16000)
    parts = []
    with av.open(io.BytesIO(raw_bytes)) as container:
        if not container.streams.audio:
            return np.zeros(0, dtype=np.float32)
        stream = container.streams.audio[0]
        for frame in container.decode(stream):
            for resampled in resampler.resample(frame):
                arr = resampled.to_ndarray()
                if arr.size > 0:
                    parts.append(arr[0].astype(np.float32, copy=False))
    return np.concatenate(parts) if parts else np.zeros(0, dtype=np.float32)


CJK_CHAR_RE = re.compile(r'[\u4e00-\u9fff]')


def transcribe_audio_chunk(model, audio, window_start, locked_lang, title_hint=''):
    if audio.size < 1600:
        return [], locked_lang

    prompt = None
    clean_hint = str(title_hint or '').strip()
    if clean_hint and CJK_CHAR_RE.search(clean_hint) and locked_lang in (None, 'zh'):
        prompt = f'以下是简体中文影视字幕：{clean_hint[:80]}。'

    transcribe_kwargs = {
        'language': locked_lang,
        'vad_filter': True,
        'vad_parameters': {'min_silence_duration_ms': 350},
        'beam_size': 1,
        'condition_on_previous_text': False,
    }
    if prompt:
        transcribe_kwargs['initial_prompt'] = prompt

    segments_iter, info = model.transcribe(audio, **transcribe_kwargs)

    out_segments = []
    for seg in segments_iter:
        text = re.sub(r'\s+', ' ', (seg.text or '')).strip()
        if not text or PUNCT_ONLY_RE.match(text):
            continue
        start_ts = round(window_start + float(seg.start), 3)
        end_ts = round(window_start + max(float(seg.end), float(seg.start) + 0.4), 3)
        out_segments.append({
            'start': start_ts,
            'end': end_ts,
            'text': text,
        })

    next_lang = locked_lang
    if next_lang is None and out_segments and getattr(info, 'language', None):
        if float(getattr(info, 'language_probability', 0.0)) >= 0.35:
            next_lang = info.language

    return out_segments, next_lang


def run_hls_pipeline(cfg, model):
    headers = sanitize_headers(cfg.get('headers'))
    title_hint = str(cfg.get('titleHint') or '').strip()
    segments, total_duration = parse_hls_segments(cfg['streamUrl'], headers)
    if not segments:
        raise ValueError('No playable segments found in HLS playlist')

    effective_total = min(total_duration, float(cfg.get('maxDurationSeconds', 5400)))
    windows = build_hls_windows(
        segments,
        float(cfg.get('startSeconds', 0)),
        float(cfg.get('firstWindowSeconds', 16)),
        float(cfg.get('windowSeconds', 45)),
        float(cfg.get('maxDurationSeconds', 5400)),
        skip_ranges=cfg.get('skipRanges'),
    )

    key_cache = {}
    locked_lang = None
    processed_sec = 0.0

    def fetch_and_decode(seg):
        try:
            raw_bytes, _ = safe_fetch_bytes(seg['url'], headers, timeout_sec=15.0, retries=3)
            key_info = seg.get('key')
            if key_info and key_info.get('method') == 'AES-128':
                key_uri = key_info['uri']
                if key_uri not in key_cache:
                    key_cache[key_uri] = safe_fetch_bytes(key_uri, headers, timeout_sec=10.0, retries=3)[0]
                iv_bytes = parse_iv(key_info.get('iv'), seg['seq'])
                raw_bytes = decrypt_aes128(raw_bytes, key_cache[key_uri], iv_bytes)
            return decode_segment_bytes(raw_bytes)
        except Exception:
            pad_samples = int(max(0.0, float(seg.get('dur', 0.0))) * 16000)
            return np.zeros(pad_samples, dtype=np.float32)

    if windows:
        with concurrent.futures.ThreadPoolExecutor(max_workers=3) as seg_pool, \
                concurrent.futures.ThreadPoolExecutor(max_workers=1) as prefetch_pool:
            def load_window(group):
                decoded_list = list(seg_pool.map(fetch_and_decode, group))
                non_empty = [arr for arr in decoded_list if arr.size > 0]
                return np.concatenate(non_empty) if non_empty else np.zeros(0, dtype=np.float32)

            next_future = prefetch_pool.submit(load_window, windows[0])
            for idx, group in enumerate(windows):
                audio = next_future.result()
                if idx + 1 < len(windows):
                    next_future = prefetch_pool.submit(load_window, windows[idx + 1])

                win_start = float(group[0]['start'])
                win_end = float(group[-1]['end'])
                win_dur = max(0.0, win_end - win_start)
                cues, locked_lang = transcribe_audio_chunk(model, audio, win_start, locked_lang, title_hint)
                processed_sec = min(effective_total, processed_sec + win_dur)

                emit({
                    'type': 'batch',
                    'language': locked_lang or 'und',
                    'windowStart': round(win_start, 3),
                    'windowEnd': round(win_end, 3),
                    'duration': round(total_duration, 3),
                    'processedSeconds': round(processed_sec, 3),
                    'segments': cues,
                })

    emit({
        'type': 'done',
        'language': locked_lang or 'und',
        'duration': round(total_duration, 3),
        'processedSeconds': round(processed_sec, 3),
    })


def run_direct_media_pipeline(cfg, model):
    headers = sanitize_headers(cfg.get('headers'))
    title_hint = str(cfg.get('titleHint') or '').strip()
    validated_url = assert_safe_url(cfg['streamUrl'])
    header_blob = ''.join(f'{k}: {v}\r\n' for k, v in headers.items())
    first_win = float(cfg.get('firstWindowSeconds', 16))
    next_win = float(cfg.get('windowSeconds', 45))
    max_dur = float(cfg.get('maxDurationSeconds', 5400))
    start_sec = max(0.0, float(cfg.get('startSeconds', 0) or 0.0))

    resampler = av.AudioResampler(format='fltp', layout='mono', rate=16000)
    locked_lang = None
    processed_sec = 0.0

    with av.open(
        validated_url,
        options={'rw_timeout': '15000000', 'headers': header_blob},
    ) as container:
        if not container.streams.audio:
            raise ValueError('No audio stream found in media')
        stream = container.streams.audio[0]
        total_duration = float(container.duration / av.time_base) if container.duration else 0.0
        if start_sec > 0.5 and (total_duration <= 0 or start_sec < total_duration - 2.0):
            try:
                container.seek(int(start_sec * av.time_base))
            except Exception:
                pass
        target_dur = first_win
        buffer_parts = []
        buffered_samples = 0
        window_start = None

        for frame in container.decode(stream):
            if window_start is None:
                if frame.pts is not None and stream.time_base is not None:
                    window_start = max(0.0, float(frame.pts * stream.time_base))
                else:
                    window_start = start_sec
            for resampled in resampler.resample(frame):
                arr = resampled.to_ndarray()
                if arr.size == 0:
                    continue
                samples = arr[0].astype(np.float32, copy=False)
                buffer_parts.append(samples)
                buffered_samples += samples.shape[0]

            if buffered_samples >= int(target_dur * 16000):
                audio = np.concatenate(buffer_parts)
                chunk_sec = buffered_samples / 16000.0
                win_end = window_start + chunk_sec
                cues, locked_lang = transcribe_audio_chunk(model, audio, window_start, locked_lang, title_hint)
                processed_sec += chunk_sec
                emit({
                    'type': 'batch',
                    'language': locked_lang or 'und',
                    'windowStart': round(window_start, 3),
                    'windowEnd': round(win_end, 3),
                    'duration': round(max(total_duration, processed_sec), 3),
                    'processedSeconds': round(processed_sec, 3),
                    'segments': cues,
                })
                window_start = win_end
                buffer_parts = []
                buffered_samples = 0
                target_dur = next_win
                if processed_sec >= max_dur:
                    break

        if buffered_samples > 1600 and processed_sec < max_dur:
            audio = np.concatenate(buffer_parts)
            chunk_sec = buffered_samples / 16000.0
            win_end = window_start + chunk_sec
            cues, locked_lang = transcribe_audio_chunk(model, audio, window_start, locked_lang, title_hint)
            processed_sec += chunk_sec
            emit({
                'type': 'batch',
                'language': locked_lang or 'und',
                'windowStart': round(window_start, 3),
                'windowEnd': round(win_end, 3),
                'duration': round(max(total_duration, processed_sec), 3),
                'processedSeconds': round(processed_sec, 3),
                'segments': cues,
            })

    if window_start is None:
        window_start = start_sec
    emit({
        'type': 'done',
        'language': locked_lang or 'und',
        'duration': round(max(total_duration, processed_sec), 3),
        'processedSeconds': round(processed_sec, 3),
    })


def main():
    raw_input = sys.stdin.read().strip()
    if not raw_input:
        emit({'type': 'error', 'message': 'Missing ASR configuration on stdin'})
        sys.exit(1)

    cfg = json.loads(raw_input)
    model_name = str(cfg.get('model') or 'small').strip() or 'small'
    threads = min(8, max(2, os.cpu_count() or 4))
    try:
        model = WhisperModel(
            model_name,
            device='cpu',
            compute_type='int8',
            cpu_threads=threads,
            local_files_only=True,
        )
    except Exception:
        model = WhisperModel(
            model_name,
            device='cpu',
            compute_type='int8',
            cpu_threads=threads,
        )

    stream_url = str(cfg.get('streamUrl') or '').strip()
    stream_type = str(cfg.get('streamType') or '').strip().lower()
    is_hls = stream_type == 'hls' or stream_url.split('?', 1)[0].lower().endswith('.m3u8')

    if is_hls:
        run_hls_pipeline(cfg, model)
    else:
        run_direct_media_pipeline(cfg, model)


if __name__ == '__main__':
    try:
        main()
    except SystemExit:
        raise
    except Exception as exc:
        emit({'type': 'error', 'message': str(exc)})
        sys.exit(1)
