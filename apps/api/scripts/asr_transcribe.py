import concurrent.futures
import ctypes
import gc
import http.client
import io
import ipaddress
import json
import math
import os
import queue
import re
import site
import socket
import ssl
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

_DLL_DIR_HANDLES = []


def _register_windows_cuda_dll_dirs():
    if os.name != 'nt' or not hasattr(os, 'add_dll_directory'):
        return

    search_roots = []
    seen_roots = set()
    candidates_roots = list(sys.path)
    try:
        candidates_roots.extend(site.getsitepackages())
    except Exception:
        pass
    for root in candidates_roots:
        if not isinstance(root, str) or not root:
            continue
        norm = os.path.normcase(os.path.abspath(root))
        if norm not in seen_roots:
            seen_roots.add(norm)
            search_roots.append(root)

    dll_dirs = []
    seen_dirs = set()

    def add_dir(path):
        if not path or not os.path.isdir(path):
            return
        abs_path = os.path.abspath(path)
        norm = os.path.normcase(abs_path)
        if norm not in seen_dirs:
            seen_dirs.add(norm)
            dll_dirs.append(abs_path)

    for root in search_roots:
        nvidia_root = os.path.join(root, 'nvidia')
        if not os.path.isdir(nvidia_root):
            continue
        for preferred in ('cublas', 'cudnn', 'cuda_runtime', 'nvjitlink'):
            add_dir(os.path.join(nvidia_root, preferred, 'bin'))
        try:
            for entry in os.listdir(nvidia_root):
                add_dir(os.path.join(nvidia_root, entry, 'bin'))
        except OSError:
            pass

    cuda_path = os.environ.get('CUDA_PATH')
    if cuda_path:
        add_dir(os.path.join(cuda_path, 'bin'))

    v12_env_keys = sorted(
        (k for k in os.environ.keys() if k.upper().startswith('CUDA_PATH_V12_')),
        reverse=True,
    )
    for env_key in v12_env_keys:
        env_val = os.environ.get(env_key)
        if env_val:
            add_dir(os.path.join(env_val, 'bin'))

    toolkit_roots = []
    prog_files = os.environ.get('ProgramFiles')
    if prog_files:
        toolkit_roots.append(os.path.join(prog_files, 'NVIDIA GPU Computing Toolkit', 'CUDA'))
    toolkit_roots.append(r'C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA')
    for toolkit_root in toolkit_roots:
        if not os.path.isdir(toolkit_root):
            continue
        try:
            entries = sorted(
                (e for e in os.listdir(toolkit_root) if e.lower().startswith('v12.')),
                reverse=True,
            )
        except OSError:
            entries = []
        for entry in entries:
            add_dir(os.path.join(toolkit_root, entry, 'bin'))

    if not dll_dirs:
        return

    for dll_dir in dll_dirs:
        try:
            _DLL_DIR_HANDLES.append(os.add_dll_directory(dll_dir))
        except OSError:
            pass

    existing_path = os.environ.get('PATH', '')
    existing_norm = {
        os.path.normcase(os.path.abspath(p))
        for p in existing_path.split(os.pathsep)
        if p
    }
    prefix = [d for d in dll_dirs if os.path.normcase(d) not in existing_norm]
    if prefix:
        os.environ['PATH'] = os.pathsep.join(prefix) + (os.pathsep + existing_path if existing_path else '')


_register_windows_cuda_dll_dirs()

_MISSING_DEPS = []
try:
    import av
except ImportError:
    av = None
    _MISSING_DEPS.append('av')

try:
    import certifi
except ImportError:
    certifi = None
    _MISSING_DEPS.append('certifi')

try:
    import urllib3
except ImportError:
    urllib3 = None

try:
    import numpy as np
except ImportError:
    np = None
    _MISSING_DEPS.append('numpy')

try:
    from cryptography.hazmat.primitives import padding as crypto_padding
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
except ImportError:
    crypto_padding = None
    Cipher = algorithms = modes = None
    _MISSING_DEPS.append('cryptography')

try:
    from faster_whisper import WhisperModel
except ImportError:
    WhisperModel = None
    _MISSING_DEPS.append('faster-whisper')

try:
    from faster_whisper import BatchedInferencePipeline
except Exception:
    BatchedInferencePipeline = None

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
BLOCKED_HOSTNAMES = {
    'localhost',
    'localhost.localdomain',
    'ip6-localhost',
    'ip6-loopback',
    'metadata.google.internal',
    'metadata.goog',
}
ATTR_RE = re.compile(r'([A-Z0-9-]+)=("([^"]*)"|[^,\s]*)')
PUNCT_ONLY_RE = re.compile(r'^[\s\W_]+$', re.UNICODE)
SILENCE_BOILERPLATE_RE = re.compile(
    r'^(?:'
    r'thank(?:s|\s+you)\s+(?:very\s+much\s+)?for\s+watching[.!?\s]*|'
    r'(?:please\s+)?(?:like\s+and\s+)?subscribe(?:\s+to\s+(?:my|our|the)\s+channel)?[.!?\s]*|'
    r'(?:subtitles|captions|captioning)\s+by\s+.*|'
    r'amara\.org.*|'
    r'cảm\s+ơn\s+(?:các\s+)?bạn\s+đã\s+(?:xem|theo\s+dõi).*|'
    r'(?:hãy\s+)?đăng\s+ký\s+kênh.*|'
    r'请不吝点赞.*|谢谢观看.*|感谢观看.*|感谢收看.*|字幕志愿者.*|明镜与点点.*|'
    r'시청해\s*주셔서\s*감사합니다.*|구독과\s*좋아요.*|'
    r'ご視聴ありがとうございました.*|チャンネル登録.*|'
    r'[\[(（【]\s*(?:music|âm nhạc|nhạc|applause|vỗ tay|laughter|♪+|♫+)\s*[\])）】]|'
    r'[♪♫\s]+'
    r')$',
    re.IGNORECASE | re.UNICODE,
)
SAFE_HOST_CACHE_TTL_SEC = 60.0
_SAFE_HOST_CACHE = {}
_SAFE_HOST_CACHE_LOCK = threading.Lock()
_EMIT_LOCK = threading.Lock()


def emit(payload):
    line = json.dumps(payload, ensure_ascii=False) + '\n'
    with _EMIT_LOCK:
        try:
            sys.stdout.write(line)
            sys.stdout.flush()
        except BrokenPipeError:
            sys.exit(0)


def _make_job_emitter(job_id=None, run_id=None):
    if not job_id and not run_id:
        return emit

    def _emit_tagged(payload):
        tagged = dict(payload)
        if job_id and 'jobId' not in tagged:
            tagged['jobId'] = job_id
        if run_id and 'runId' not in tagged:
            tagged['runId'] = run_id
        emit(tagged)

    return _emit_tagged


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

    hostname = parsed.hostname.lower()
    if (
        hostname in BLOCKED_HOSTNAMES
        or hostname.endswith('.localhost')
        or hostname.endswith('.local')
        or hostname.endswith('.internal')
    ):
        raise ValueError(f'Blocked hostname: {hostname}')

    port = parsed.port or (443 if parsed.scheme == 'https' else 80)
    cache_key = (hostname, port)
    now = time.monotonic()
    with _SAFE_HOST_CACHE_LOCK:
        expires_at = _SAFE_HOST_CACHE.get(cache_key)
        if expires_at is not None and expires_at > now:
            return parsed.geturl()

    try:
        ip_literal = ipaddress.ip_address(hostname)
    except ValueError:
        ip_literal = None

    if ip_literal is not None:
        if not ip_literal.is_global:
            raise ValueError(f'Blocked non-public address {hostname}')
        with _SAFE_HOST_CACHE_LOCK:
            _SAFE_HOST_CACHE[cache_key] = now + SAFE_HOST_CACHE_TTL_SEC
        return parsed.geturl()

    try:
        addr_infos = socket.getaddrinfo(hostname, port, type=socket.SOCK_STREAM)
    except OSError as exc:
        raise ValueError(f'DNS resolution failed for {hostname}: {exc}') from exc

    if not addr_infos:
        raise ValueError(f'No addresses resolved for {hostname}')

    for _, _, _, _, sockaddr in addr_infos:
        ip_str = sockaddr[0].split('%', 1)[0]
        ip_obj = ipaddress.ip_address(ip_str)
        if not ip_obj.is_global:
            raise ValueError(f'Blocked non-public address {ip_str} for {hostname}')

    with _SAFE_HOST_CACHE_LOCK:
        if len(_SAFE_HOST_CACHE) > 500:
            _SAFE_HOST_CACHE.clear()
        _SAFE_HOST_CACHE[cache_key] = now + SAFE_HOST_CACHE_TTL_SEC

    return parsed.geturl()


class _SafeRedirectHandler(urllib.request.HTTPRedirectHandler):
    max_repeats = 4
    max_redirections = 4

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        abs_url = urllib.parse.urljoin(req.full_url, newurl)
        assert_safe_url(abs_url)
        return super().redirect_request(req, fp, code, msg, headers, abs_url)


if certifi is not None:
    _SSL_CTX = ssl.create_default_context(cafile=certifi.where())
    os.environ.setdefault('SSL_CERT_FILE', certifi.where())
else:
    _SSL_CTX = ssl.create_default_context()

_OPENER = urllib.request.build_opener(
    _SafeRedirectHandler(),
    urllib.request.HTTPSHandler(context=_SSL_CTX),
)

_REDIRECT_STATUSES = (301, 302, 303, 307, 308)
if urllib3 is not None:
    _pool_kwargs = {
        'maxsize': 8,
        'cert_reqs': 'CERT_REQUIRED',
        'retries': False,
    }
    if certifi is not None:
        _pool_kwargs['ca_certs'] = certifi.where()
    _HTTP_POOL = urllib3.PoolManager(**_pool_kwargs)
    _FETCH_RETRY_ERRORS = (
        urllib3.exceptions.HTTPError,
        http.client.HTTPException,
        urllib.error.URLError,
        TimeoutError,
        ConnectionError,
        OSError,
    )
else:
    _HTTP_POOL = None
    _FETCH_RETRY_ERRORS = (
        http.client.HTTPException,
        urllib.error.URLError,
        TimeoutError,
        ConnectionError,
        OSError,
    )


def safe_fetch_bytes(raw_url, headers, timeout_sec=15.0, retries=3, byterange=None):
    validated = assert_safe_url(raw_url)
    req_headers = dict(headers)
    if byterange is not None:
        start_b, end_b = byterange
        req_headers['Range'] = f'bytes={start_b}-{end_b}'

    last_exc = None
    for attempt in range(retries):
        try:
            if _HTTP_POOL is not None:
                current_url = validated
                for hop in range(5):
                    resp = _HTTP_POOL.request(
                        'GET',
                        current_url,
                        headers=req_headers,
                        redirect=False,
                        timeout=timeout_sec,
                    )
                    if resp.status in _REDIRECT_STATUSES:
                        location = resp.headers.get('Location')
                        if not location:
                            break
                        if hop >= 4:
                            raise urllib.error.HTTPError(
                                current_url,
                                resp.status,
                                'Too many redirects',
                                resp.headers,
                                None,
                            )
                        abs_url = urllib.parse.urljoin(current_url, location)
                        current_url = assert_safe_url(abs_url)
                        continue
                    if resp.status >= 400:
                        raise urllib.error.HTTPError(
                            current_url,
                            resp.status,
                            resp.reason or 'HTTP Error',
                            resp.headers,
                            None,
                        )
                    return resp.data, current_url
                raise urllib.error.HTTPError(
                    current_url,
                    resp.status,
                    resp.reason or 'Invalid redirect',
                    resp.headers,
                    None,
                )

            req = urllib.request.Request(validated, headers=req_headers)
            with _OPENER.open(req, timeout=timeout_sec) as resp:
                return resp.read(), resp.geturl()
        except _FETCH_RETRY_ERRORS as exc:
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


def parse_byterange(raw_range, prev_end=0):
    if not raw_range:
        return None, prev_end
    cleaned = str(raw_range).strip().strip('"')
    if '@' in cleaned:
        len_s, off_s = cleaned.split('@', 1)
        length = max(0, int(len_s))
        offset = max(0, int(off_s))
    else:
        length = max(0, int(cleaned))
        offset = max(0, int(prev_end))
    if length <= 0:
        return None, offset
    next_end = offset + length
    return (offset, next_end - 1), next_end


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


def _select_audio_rendition_uri(audio_groups, group_id):
    entries = audio_groups.get(group_id) or []
    if not entries:
        return None
    for entry in entries:
        if entry['default'] and entry['uri']:
            return entry['uri']
    for entry in entries:
        if entry['autoselect'] and entry['uri']:
            return entry['uri']
    for entry in entries:
        if entry['uri']:
            return entry['uri']
    return None


def parse_hls_segments(stream_url, headers):
    text, final_url = safe_fetch_text(stream_url, headers)
    lines = [line.strip() for line in text.splitlines() if line.strip()]

    if any(line.startswith('#EXT-X-STREAM-INF') for line in lines):
        audio_groups = {}
        variants = []
        pending_bw = None
        pending_audio_group = None

        for line in lines:
            if line.startswith('#EXT-X-MEDIA:'):
                attrs = parse_attributes(line.split(':', 1)[1])
                if attrs.get('TYPE', '').upper() == 'AUDIO' and attrs.get('GROUP-ID') and attrs.get('URI'):
                    group_id = attrs['GROUP-ID']
                    audio_groups.setdefault(group_id, []).append({
                        'uri': urllib.parse.urljoin(final_url, attrs['URI']),
                        'default': attrs.get('DEFAULT', '').upper() == 'YES',
                        'autoselect': attrs.get('AUTOSELECT', '').upper() == 'YES',
                    })
            elif line.startswith('#EXT-X-STREAM-INF'):
                attrs = parse_attributes(line.split(':', 1)[1] if ':' in line else '')
                try:
                    pending_bw = int(attrs.get('BANDWIDTH', '0'))
                except ValueError:
                    pending_bw = 99999999
                pending_audio_group = attrs.get('AUDIO')
            elif not line.startswith('#'):
                variants.append((
                    pending_bw if pending_bw is not None else 99999999,
                    line,
                    pending_audio_group,
                ))
                pending_bw = None
                pending_audio_group = None

        if variants:
            variants.sort(key=lambda item: item[0])
            _, chosen_uri, chosen_audio_group = variants[0]
            audio_uri = (
                _select_audio_rendition_uri(audio_groups, chosen_audio_group)
                if chosen_audio_group
                else None
            )
            target_url = audio_uri or urllib.parse.urljoin(final_url, chosen_uri)
            text, final_url = safe_fetch_text(target_url, headers)
            lines = [line.strip() for line in text.splitlines() if line.strip()]

    media_seq = 0
    cur_dur = 0.0
    cur_time = 0.0
    active_key = None
    active_init = None
    pending_byterange = None
    prev_byterange_end = 0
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
        elif line.startswith('#EXT-X-MAP:'):
            attrs = parse_attributes(line.split(':', 1)[1])
            if attrs.get('URI'):
                init_url = urllib.parse.urljoin(final_url, attrs['URI'])
                init_range = None
                if attrs.get('BYTERANGE'):
                    try:
                        init_range, _ = parse_byterange(attrs['BYTERANGE'], 0)
                    except ValueError:
                        init_range = None
                active_init = {
                    'url': init_url,
                    'byterange': init_range,
                    'key': dict(active_key) if active_key else None,
                }
        elif line.startswith('#EXT-X-BYTERANGE:'):
            try:
                pending_byterange, prev_byterange_end = parse_byterange(
                    line.split(':', 1)[1], prev_byterange_end
                )
            except ValueError:
                pending_byterange = None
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
                'init': dict(active_init) if active_init else None,
                'byterange': pending_byterange,
            })
            pending_byterange = None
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


def normalize_skip_ranges(skip_ranges):
    parsed = []
    if isinstance(skip_ranges, list):
        for pair in skip_ranges:
            if isinstance(pair, (list, tuple)) and len(pair) >= 2:
                try:
                    rs = float(pair[0])
                    re_end = float(pair[1])
                except (TypeError, ValueError):
                    continue
                if re_end > rs:
                    parsed.append((max(0.0, rs), re_end))
    if not parsed:
        return []
    parsed.sort(key=lambda item: item[0])
    merged = [parsed[0]]
    for rs, re_end in parsed[1:]:
        prev_s, prev_e = merged[-1]
        if rs <= prev_e + 1.0:
            merged[-1] = (prev_s, max(prev_e, re_end))
        else:
            merged.append((rs, re_end))
    return merged


def _find_covering_range(ts, skip_ranges):
    for rs, re_end in skip_ranges:
        if rs - 0.2 <= ts <= re_end + 0.2:
            return (rs, re_end)
    return None


def build_hls_windows(segments, start_sec, first_win_sec, win_sec, max_dur_sec, skip_ranges=None):
    if not segments:
        return []

    clean_skip = normalize_skip_ranges(skip_ranges)

    start_idx = 0
    for i, seg in enumerate(segments):
        if seg['end'] > start_sec:
            start_idx = i
            break
    else:
        start_idx = max(0, len(segments) - 1)

    def group_range(begin_i, end_i):
        windows = []
        cursor = begin_i
        target_dur = first_win_sec
        while cursor < end_i:
            if clean_skip and is_segment_covered(segments[cursor]['start'], segments[cursor]['end'], clean_skip):
                cursor += 1
                continue
            group = []
            acc = 0.0
            while cursor < end_i and (acc < target_dur or not group):
                seg = segments[cursor]
                if clean_skip and is_segment_covered(seg['start'], seg['end'], clean_skip):
                    break
                group.append(seg)
                acc += seg['dur']
                cursor += 1
            if group:
                windows.append(group)
                target_dur = win_sec
        return windows

    ordered = group_range(start_idx, len(segments))
    if start_idx > 0:
        ordered.extend(group_range(0, start_idx))

    if clean_skip:
        ordered = [
            group
            for group in ordered
            if not is_window_covered(float(group[0]['start']), float(group[-1]['end']), clean_skip)
        ]

    budget_limit = float(max_dur_sec or 0.0)
    if not ordered or budget_limit <= 0.0:
        return ordered

    budgeted = []
    budget_acc = 0.0
    for group in ordered:
        if budgeted and budget_acc >= budget_limit:
            break
        budgeted.append(group)
        window_dur = sum(float(s.get('dur', 0.0)) for s in group)
        if window_dur <= 0.0:
            window_dur = max(0.0, float(group[-1]['end']) - float(group[0]['start']))
        budget_acc += window_dur
    return budgeted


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
        for resampled in resampler.resample(None):
            arr = resampled.to_ndarray()
            if arr.size > 0:
                parts.append(arr[0].astype(np.float32, copy=False))
    return np.concatenate(parts) if parts else np.zeros(0, dtype=np.float32)


def make_window_time_map(win_start, seg_map):
    if not seg_map:
        return lambda t: win_start + float(t)

    def map_time(t):
        tf = float(t)
        if tf <= seg_map[0][0]:
            return seg_map[0][2]
        if tf >= seg_map[-1][1]:
            return seg_map[-1][3]
        for i, (buf_start, buf_end, seg_start, seg_end) in enumerate(seg_map):
            if buf_start <= tf <= buf_end:
                span = buf_end - buf_start
                if span <= 0.0:
                    return seg_start
                ratio = (tf - buf_start) / span
                return seg_start + ratio * (seg_end - seg_start)
            if i + 1 < len(seg_map):
                next_buf_start, _, next_seg_start, _ = seg_map[i + 1]
                if buf_end < tf < next_buf_start:
                    gap = next_buf_start - buf_end
                    ratio = (tf - buf_end) / gap if gap > 0.0 else 0.0
                    return seg_end + ratio * (next_seg_start - seg_end)
        return seg_map[-1][3]

    return map_time


CJK_CHAR_RE = re.compile(r'[\u4e00-\u9fff]')
_SENTENCE_SPLIT_RE = re.compile(r'((?:[。！？；]+|[.!?;]+(?=\s)))')
_CLAUSE_SPLIT_RE = re.compile(r'([，,、：:])')
_NO_SPACE_AFTER = set('。！？；，、：')


def _join_pieces(left, right):
    if not left:
        return right
    if not right:
        return left
    if left[-1] in _NO_SPACE_AFTER or (CJK_CHAR_RE.search(left[-1]) and CJK_CHAR_RE.search(right[0])):
        return left + right
    return f'{left} {right}'


def _split_keeping_delim(text, pattern):
    parts = pattern.split(text)
    chunks = []
    cur = ''
    for idx, part in enumerate(parts):
        cur += part
        if idx % 2 == 1:
            stripped = cur.strip()
            if stripped:
                chunks.append(stripped)
            cur = ''
    tail = cur.strip()
    if tail:
        chunks.append(tail)
    return chunks


def _split_piece_recursive(piece, max_len, depth=0):
    clean = piece.strip()
    if len(clean) <= max_len or len(clean) <= 2 or depth >= 10:
        return [clean] if clean else []

    clauses = _split_keeping_delim(clean, _CLAUSE_SPLIT_RE)
    if len(clauses) > 1:
        mid = len(clean) / 2.0
        best_idx = 1
        best_dist = float('inf')
        running = 0
        for i in range(1, len(clauses)):
            running += len(clauses[i - 1])
            dist = abs(running - mid)
            if dist < best_dist:
                best_dist = dist
                best_idx = i
        left = ''
        for clause in clauses[:best_idx]:
            left = _join_pieces(left, clause)
        right = ''
        for clause in clauses[best_idx:]:
            right = _join_pieces(right, clause)
        if left and right and len(left) < len(clean) and len(right) < len(clean):
            return (
                _split_piece_recursive(left, max_len, depth + 1)
                + _split_piece_recursive(right, max_len, depth + 1)
            )

    mid_i = len(clean) // 2
    ws_positions = [i for i, ch in enumerate(clean) if ch.isspace()]
    if ws_positions:
        split_at = min(ws_positions, key=lambda pos: abs(pos - mid_i))
        left = clean[:split_at].strip()
        right = clean[split_at:].strip()
        if left and right:
            return (
                _split_piece_recursive(left, max_len, depth + 1)
                + _split_piece_recursive(right, max_len, depth + 1)
            )

    left = clean[:mid_i].strip()
    right = clean[mid_i:].strip()
    if left and right:
        return (
            _split_piece_recursive(left, max_len, depth + 1)
            + _split_piece_recursive(right, max_len, depth + 1)
        )
    return [clean]


def split_long_segment(start_ts, end_ts, text, max_dur=7.5, max_chars=90):
    clean = str(text or '').strip()
    if not clean:
        return []

    start_f = float(start_ts)
    end_f = max(float(end_ts), start_f + 0.4)
    total_dur = end_f - start_f
    if (float(end_ts) - start_f) <= max_dur and len(clean) <= max_chars:
        return [{'start': round(start_f, 3), 'end': round(end_f, 3), 'text': clean}]

    if total_dur > max_dur:
        dur_char_cap = max(12, int(len(clean) * (max_dur / total_dur)))
        effective_max_chars = min(max_chars, dur_char_cap)
    else:
        effective_max_chars = max_chars

    sentence_pieces = _split_keeping_delim(clean, _SENTENCE_SPLIT_RE)

    merged = []
    for piece in sentence_pieces:
        if len(piece) < 8 and merged:
            candidate = _join_pieces(merged[-1], piece)
            if len(candidate) <= effective_max_chars:
                merged[-1] = candidate
                continue
        merged.append(piece)

    idx = 0
    while idx < len(merged) - 1:
        if len(merged[idx]) < 8:
            candidate = _join_pieces(merged[idx], merged[idx + 1])
            if len(candidate) <= effective_max_chars:
                merged[idx + 1] = candidate
                merged.pop(idx)
                continue
        idx += 1

    pieces = []
    for piece in merged:
        pieces.extend(_split_piece_recursive(piece, effective_max_chars))
    pieces = [p.strip() for p in pieces if p and p.strip()]
    if not pieces:
        return [{'start': round(start_f, 3), 'end': round(end_f, 3), 'text': clean}]

    n = len(pieces)
    if n == 1:
        return [{'start': round(start_f, 3), 'end': round(end_f, 3), 'text': pieces[0]}]

    min_step = 0.4
    if total_dur <= (min_step + 0.002) * n:
        span_end = max(end_f, start_f + min_step * n)
        step = (span_end - start_f) / n
        cues = []
        cur_start = round(start_f, 3)
        for i, piece in enumerate(pieces):
            c_end = round(span_end if i == n - 1 else start_f + (i + 1) * step, 3)
            if c_end <= cur_start:
                c_end = round(cur_start + 0.001, 3)
            cues.append({'start': cur_start, 'end': c_end, 'text': piece})
            cur_start = c_end
        return cues

    weights = [max(1, len(p)) for p in pieces]
    total_weight = sum(weights)
    cues = []
    cur_start = round(start_f, 3)
    cum_weight = 0
    for i, piece in enumerate(pieces):
        cum_weight += weights[i]
        if i == n - 1:
            c_end = round(max(end_f, cur_start + min_step), 3)
        else:
            remaining = n - 1 - i
            weighted_end = start_f + total_dur * (cum_weight / total_weight)
            max_allowed_end = end_f - min_step * remaining
            c_end = round(min(max_allowed_end, max(cur_start + min_step, weighted_end)), 3)
        if c_end <= cur_start:
            c_end = round(cur_start + 0.001, 3)
        cues.append({'start': cur_start, 'end': c_end, 'text': piece})
        cur_start = c_end
    return cues


_SENTENCE_END_CHARS = set('。！？；.!?;')
_CLAUSE_END_CHARS = set('，,、：:')
_SAMPLE_RATE = 16000
_MIN_F0_HZ = 65.0
_MAX_F0_HZ = 380.0
_DEFAULT_CUDA_BATCH_SIZE = 8
_MIN_SMALL_VRAM_BYTES = int(2.2 * 1024 * 1024 * 1024)
_CUDA_RUNTIME_ERROR_RE = re.compile(
    r'(?:(?<![a-z0-9_-])cuda(?:error|rt|_|[\s:])|cublas|cudnn|cudart|ctranslate|'
    r'out\s+of\s+memory|outofmemory|(?<![a-z0-9_])oom(?![a-z0-9_])|device-side\s+assert|'
    r'nccl|curand|cufft|nvrtc|nvjitlink|gpu\s+memory|illegal\s+memory\s+access|'
    r'driver\s+shutting\s+down|insufficient\s+driver|no\s+kernel\s+image)',
    re.IGNORECASE,
)


def _parse_cuda_batch_size():
    raw = os.environ.get('ASR_CUDA_BATCH_SIZE')
    if raw is None or not str(raw).strip():
        return _DEFAULT_CUDA_BATCH_SIZE
    try:
        return max(1, min(32, int(str(raw).strip())))
    except (TypeError, ValueError):
        return _DEFAULT_CUDA_BATCH_SIZE


def _is_cuda_runtime_error(exc):
    if isinstance(exc, MemoryError):
        return True
    cls_name = type(exc).__name__
    msg = str(exc or '')
    return bool(_CUDA_RUNTIME_ERROR_RE.search(f'{cls_name} {msg}'))


def _build_initial_prompt(locked_lang, title_hint='', source_lang_hint='', glossary_terms=None):
    clean_terms = []
    if isinstance(glossary_terms, (list, tuple)):
        seen_terms = set()
        for raw_term in glossary_terms:
            term = str(raw_term or '').strip()
            term_key = term.lower()
            if not term or term_key in seen_terms:
                continue
            seen_terms.add(term_key)
            clean_terms.append(term)
            if len(clean_terms) >= 12:
                break

    clean_hint = str(title_hint or '').strip()
    clean_lang_hint = str(source_lang_hint or '').strip().lower()
    if not clean_hint and not clean_terms:
        return None

    is_chinese = locked_lang == 'zh' or (
        locked_lang is None
        and (bool(CJK_CHAR_RE.search(clean_hint)) or clean_lang_hint.startswith('zh'))
    )
    if is_chinese:
        prompt = f'以下是简体中文影视字幕：{clean_hint[:80]}。' if clean_hint else '以下是简体中文影视字幕：'
        if clean_terms:
            prompt += f'专有名词：{", ".join(clean_terms)}。'
        return prompt[:160]

    effective_lang = (locked_lang or clean_lang_hint or '').split('-', 1)[0].split('_', 1)[0]
    if effective_lang == 'ja':
        prompt = f'日本語の映像字幕：{clean_hint[:80]}。' if clean_hint else '日本語の映像字幕：'
        if clean_terms:
            prompt += f'固有名詞：{", ".join(clean_terms)}。'
        return prompt[:160]
    if effective_lang == 'ko':
        prompt = f'한국어 영상 자막: {clean_hint[:80]}.' if clean_hint else '한국어 영상 자막:'
        if clean_terms:
            prompt += f' 고유명사: {", ".join(clean_terms)}.'
        return prompt[:160]
    if effective_lang == 'vi':
        prompt = f'Phụ đề phim tiếng Việt: {clean_hint[:80]}.' if clean_hint else 'Phụ đề phim tiếng Việt:'
        if clean_terms:
            prompt += f' Tên riêng: {", ".join(clean_terms)}.'
        return prompt[:160]

    if clean_hint and clean_terms:
        prompt = f'Movie subtitles ({clean_hint[:60]}). Glossary: {", ".join(clean_terms)}.'
    elif clean_terms:
        prompt = f'Proper nouns and glossary: {", ".join(clean_terms)}.'
    else:
        prompt = f'Movie subtitles: {clean_hint[:80]}.'
    return prompt[:160]


def extract_segment_acoustics(audio, local_start, local_end, sample_rate=_SAMPLE_RATE):
    if np is None or audio is None or getattr(audio, 'size', 0) < 800:
        return None
    try:
        s_idx = max(0, int(round(float(local_start) * sample_rate)))
        e_idx = min(int(audio.size), int(round(float(local_end) * sample_rate)))
    except (TypeError, ValueError):
        return None
    if e_idx - s_idx < 800:
        return None

    clip = audio[s_idx:e_idx]
    max_samples = int(4.0 * sample_rate)
    if clip.size > max_samples:
        offset = (clip.size - max_samples) // 2
        clip = clip[offset:offset + max_samples]

    frame_len = 512
    hop = 256
    if clip.size < frame_len:
        return None

    n_frames = 1 + (clip.size - frame_len) // hop
    if n_frames <= 0:
        return None
    max_frames = 36
    if n_frames > max_frames:
        indices = np.linspace(0, n_frames - 1, max_frames, dtype=np.int32)
    else:
        indices = np.arange(n_frames, dtype=np.int32)

    offsets = indices * hop
    frames = np.stack([clip[off:off + frame_len] for off in offsets], axis=0).astype(np.float32, copy=False)
    rms = np.sqrt(np.mean(frames * frames, axis=1) + 1e-12)
    max_rms = float(np.max(rms)) if rms.size else 0.0
    if max_rms < 0.01:
        return None

    active_mask = rms >= max(0.012, max_rms * 0.25)
    active_frames = frames[active_mask]
    active_rms = rms[active_mask]
    if active_frames.shape[0] == 0:
        return None

    window = np.hanning(frame_len).astype(np.float32)
    centered = (active_frames - np.mean(active_frames, axis=1, keepdims=True)) * window[None, :]
    n_fft = 1024
    spec = np.fft.rfft(centered, n=n_fft, axis=1)
    power = (spec.real * spec.real) + (spec.imag * spec.imag)
    acf = np.fft.irfft(power, n=n_fft, axis=1)[:, :frame_len]

    min_lag = max(2, int(sample_rate / _MAX_F0_HZ))
    max_lag = min(frame_len - 2, int(sample_rate / _MIN_F0_HZ))
    if max_lag <= min_lag:
        return None

    mag = np.sqrt(power + 1e-12)
    freqs = np.fft.rfftfreq(n_fft, d=1.0 / sample_rate).astype(np.float32)

    f0_vals = []
    centroid_vals = []
    for i in range(acf.shape[0]):
        zero_lag = float(acf[i, 0])
        if zero_lag <= 1e-9:
            continue
        region = acf[i, min_lag:max_lag + 1]
        rel_peak = int(np.argmax(region))
        peak_lag = min_lag + rel_peak
        peak_val = float(acf[i, peak_lag]) / zero_lag
        if peak_val < 0.35:
            continue
        refined_lag = float(peak_lag)
        if 1 <= peak_lag < frame_len - 1:
            y0 = float(acf[i, peak_lag - 1])
            y1 = float(acf[i, peak_lag])
            y2 = float(acf[i, peak_lag + 1])
            denom = (y0 - 2.0 * y1 + y2)
            if abs(denom) > 1e-9:
                delta = 0.5 * (y0 - y2) / denom
                if -0.5 <= delta <= 0.5:
                    refined_lag += delta
        f0 = float(sample_rate) / refined_lag
        if _MIN_F0_HZ <= f0 <= _MAX_F0_HZ:
            f0_vals.append(f0)
            mag_sum = float(np.sum(mag[i]))
            if mag_sum > 1e-9:
                centroid_vals.append(float(np.sum(freqs * mag[i]) / mag_sum))

    if len(f0_vals) < 2:
        return None

    return {
        'f0': float(np.median(f0_vals)),
        'centroid': float(np.median(centroid_vals)) if centroid_vals else 1600.0,
        'energy': float(np.mean(active_rms)),
    }


def classify_acoustic_profile(f0, centroid=1600.0):
    if f0 < 155.0:
        gender = 'male'
    elif f0 >= 175.0:
        gender = 'female'
    elif centroid >= 1950.0:
        gender = 'female'
    elif centroid <= 1550.0:
        gender = 'male'
    else:
        gender = 'unknown'

    if f0 < 125.0:
        pitch_band = 'deep'
    elif f0 < 205.0:
        pitch_band = 'mid'
    else:
        pitch_band = 'high'
    return gender, pitch_band


class EpisodeSpeakerClusterer:
    def __init__(self, max_speakers=6, merge_threshold=2.8):
        self.max_speakers = max(1, int(max_speakers))
        self.merge_threshold = float(merge_threshold)
        self.clusters = []

    def assign(self, acoustics):
        if not acoustics:
            return None
        f0 = float(acoustics['f0'])
        centroid = float(acoustics.get('centroid', 1600.0))
        energy = float(acoustics.get('energy', 0.05))
        log_f0 = math.log2(max(_MIN_F0_HZ, f0))

        best_idx = -1
        best_dist = float('inf')
        for idx, cluster in enumerate(self.clusters):
            pitch_semitones = abs(12.0 * (log_f0 - cluster['log_f0']))
            centroid_diff = abs(centroid - cluster['centroid']) / 900.0
            dist = pitch_semitones + 1.2 * centroid_diff
            if dist < best_dist:
                best_dist = dist
                best_idx = idx

        if best_idx >= 0 and best_dist <= self.merge_threshold:
            cluster = self.clusters[best_idx]
            n = cluster['count'] + 1
            alpha = min(0.35, 1.0 / n)
            cluster['log_f0'] = (1.0 - alpha) * cluster['log_f0'] + alpha * log_f0
            cluster['centroid'] = (1.0 - alpha) * cluster['centroid'] + alpha * centroid
            cluster['energy'] = (1.0 - alpha) * cluster['energy'] + alpha * energy
            cluster['count'] = n
            chosen = cluster
        elif len(self.clusters) < self.max_speakers:
            chosen = {
                'id': f'spk_{len(self.clusters) + 1}',
                'log_f0': log_f0,
                'centroid': centroid,
                'energy': energy,
                'count': 1,
            }
            self.clusters.append(chosen)
        else:
            chosen = self.clusters[best_idx]
            if best_dist <= 4.5:
                n = chosen['count'] + 1
                alpha = min(0.2, 1.0 / n)
                chosen['log_f0'] = (1.0 - alpha) * chosen['log_f0'] + alpha * log_f0
                chosen['centroid'] = (1.0 - alpha) * chosen['centroid'] + alpha * centroid
                chosen['count'] = n

        center_f0 = 2.0 ** chosen['log_f0']
        gender, pitch_band = classify_acoustic_profile(center_f0, chosen['centroid'])
        return {
            'speaker': chosen['id'],
            'gender': gender,
            'pitchBand': pitch_band,
        }


def _extract_valid_words(words):
    valid = []
    if not words:
        return valid
    for item in words:
        if isinstance(item, dict):
            raw_text = item.get('word')
            raw_start = item.get('start')
            raw_end = item.get('end')
        else:
            raw_text = getattr(item, 'word', None)
            raw_start = getattr(item, 'start', None)
            raw_end = getattr(item, 'end', None)
        if raw_text is None:
            continue
        token = str(raw_text)
        if not token.strip():
            continue
        try:
            start_f = float(raw_start)
            end_f = float(raw_end)
        except (TypeError, ValueError):
            continue
        if not (math.isfinite(start_f) and math.isfinite(end_f)):
            continue
        if end_f < start_f:
            end_f = start_f
        valid.append((start_f, end_f, token))
    return valid


def _join_word_tokens(tokens):
    return re.sub(r'\s+', ' ', ''.join(tokens)).strip()


def split_segment_by_words(
    words,
    time_map_fn,
    max_dur=5.5,
    max_chars_cjk=42,
    max_chars_latin=85,
    pause_gap=0.45,
    include_local_bounds=False,
):
    valid = _extract_valid_words(words)
    if not valid:
        return []

    cues = []

    def flush_chunk(chunk):
        if not chunk:
            return
        text = _join_word_tokens(t for _, _, t in chunk)
        if not text or PUNCT_ONLY_RE.match(text):
            return
        s = round(float(time_map_fn(chunk[0][0])), 3)
        e = round(max(float(time_map_fn(chunk[-1][1])), s + 0.35), 3)
        cue = {'start': s, 'end': e, 'text': text}
        if include_local_bounds:
            cue['_local_start'] = float(chunk[0][0])
            cue['_local_end'] = float(chunk[-1][1])
        cues.append(cue)

    cur_words = []
    for next_w in valid:
        if not cur_words:
            cur_words.append(next_w)
            continue

        cur_text = _join_word_tokens(t for _, _, t in cur_words)
        cur_is_cjk = bool(CJK_CHAR_RE.search(cur_text))
        min_sent_len = 6 if cur_is_cjk else 16
        if cur_text and cur_text[-1] in _SENTENCE_END_CHARS and len(cur_text) >= min_sent_len:
            flush_chunk(cur_words)
            cur_words = [next_w]
            continue

        prev_end = cur_words[-1][1]
        cur_start = cur_words[0][0]
        n_start, n_end, _ = next_w
        if (n_start - prev_end) >= pause_gap and (prev_end - cur_start) >= 0.8:
            flush_chunk(cur_words)
            cur_words = [next_w]
            continue

        cand_words = cur_words + [next_w]
        cand_text = _join_word_tokens(t for _, _, t in cand_words)
        char_cap = max_chars_cjk if CJK_CHAR_RE.search(cand_text) else max_chars_latin
        if (n_end - cur_start) >= max_dur or len(cand_text) > char_cap:
            split_idx = len(cur_words)
            half_start = len(cur_words) // 2
            for i in range(len(cur_words) - 1, half_start - 1, -1):
                stripped_tok = cur_words[i][2].strip()
                if stripped_tok and stripped_tok[-1] in _CLAUSE_END_CHARS:
                    split_idx = i + 1
                    break
            flush_chunk(cur_words[:split_idx])
            cur_words = cur_words[split_idx:] + [next_w]
            continue

        cur_words.append(next_w)

    flush_chunk(cur_words)
    return cues


def transcribe_audio_chunk(
    model,
    audio,
    window_start,
    locked_lang,
    title_hint='',
    beam_size=1,
    consecutive_mid_lang=None,
    source_lang_hint='',
    glossary_terms=None,
    time_map_fn=None,
    batched_pipeline=None,
    cuda_batch_size=None,
    speaker_clusterer=None,
):
    if audio.size < 1600:
        return [], locked_lang, locked_lang or 'und'

    if consecutive_mid_lang is None:
        consecutive_mid_lang = {'lang': None, 'count': 0}

    map_fn = time_map_fn if time_map_fn is not None else (lambda t: window_start + float(t))

    prompt = _build_initial_prompt(
        locked_lang,
        title_hint=title_hint,
        source_lang_hint=source_lang_hint,
        glossary_terms=glossary_terms,
    )

    transcribe_kwargs = {
        'language': locked_lang,
        'vad_filter': True,
        'vad_parameters': {
            'min_silence_duration_ms': 300,
            'speech_pad_ms': 60,
            'threshold': 0.48,
        },
        'beam_size': max(1, int(beam_size or 1)),
        'word_timestamps': True,
        'hallucination_silence_threshold': 1.5,
        'compression_ratio_threshold': 2.2,
        'condition_on_previous_text': True,
        'prompt_reset_on_temperature': 0.5,
    }
    if prompt:
        transcribe_kwargs['initial_prompt'] = prompt

    if batched_pipeline is not None:
        batch_sz = max(1, int(cuda_batch_size or _parse_cuda_batch_size()))
        segments_iter, info = batched_pipeline.transcribe(
            audio,
            batch_size=batch_sz,
            **transcribe_kwargs,
        )
    else:
        segments_iter, info = model.transcribe(audio, **transcribe_kwargs)

    out_segments = []
    for seg in segments_iter:
        no_speech_prob = float(getattr(seg, 'no_speech_prob', 0.0) or 0.0)
        compression_ratio = float(getattr(seg, 'compression_ratio', 1.0) or 1.0)
        avg_logprob = float(getattr(seg, 'avg_logprob', 0.0) or 0.0)
        if no_speech_prob > 0.75:
            continue
        if compression_ratio > 2.4:
            continue
        if avg_logprob < -1.35 and no_speech_prob > 0.5:
            continue

        text = re.sub(r'\s+', ' ', (seg.text or '')).strip()
        if not text or PUNCT_ONLY_RE.match(text):
            continue
        if SILENCE_BOILERPLATE_RE.match(text):
            continue

        seg_local_start = float(getattr(seg, 'start', 0.0) or 0.0)
        seg_local_end = float(getattr(seg, 'end', seg_local_start + 0.4) or (seg_local_start + 0.4))
        raw_words = getattr(seg, 'words', None)
        if _extract_valid_words(raw_words):
            produced = split_segment_by_words(
                raw_words,
                map_fn,
                include_local_bounds=(speaker_clusterer is not None),
            )
        else:
            start_ts = round(map_fn(seg_local_start), 3)
            end_ts = round(max(map_fn(seg_local_end), start_ts + 0.4), 3)
            produced = split_long_segment(start_ts, end_ts, text)
            if speaker_clusterer is not None and produced:
                seg_local_span = max(0.0, seg_local_end - seg_local_start)
                total_mapped = max(0.001, produced[-1]['end'] - produced[0]['start'])
                base_mapped = produced[0]['start']
                for item in produced:
                    r0 = max(0.0, min(1.0, (item['start'] - base_mapped) / total_mapped))
                    r1 = max(r0, min(1.0, (item['end'] - base_mapped) / total_mapped))
                    item['_local_start'] = seg_local_start + r0 * seg_local_span
                    item['_local_end'] = seg_local_start + r1 * seg_local_span

        for item in produced:
            l_start = item.pop('_local_start', seg_local_start)
            l_end = item.pop('_local_end', seg_local_end)
            if speaker_clusterer is not None:
                acoustics = extract_segment_acoustics(audio, l_start, l_end)
                tag = speaker_clusterer.assign(acoustics)
                if tag:
                    item['speaker'] = tag['speaker']
                    item['gender'] = tag['gender']
                    item['pitchBand'] = tag['pitchBand']
            out_segments.append(item)

    next_lang = locked_lang
    detected_lang = getattr(info, 'language', None)
    detected_prob = float(getattr(info, 'language_probability', 0.0) or 0.0)
    total_chars = sum(len(s['text']) for s in out_segments)

    if next_lang is None and out_segments and detected_lang:
        if detected_prob >= 0.72 and total_chars >= 20:
            next_lang = detected_lang
            consecutive_mid_lang['lang'] = None
            consecutive_mid_lang['count'] = 0
        elif detected_prob >= 0.55 and total_chars >= 10:
            if consecutive_mid_lang.get('lang') == detected_lang:
                consecutive_mid_lang['count'] = int(consecutive_mid_lang.get('count', 0)) + 1
            else:
                consecutive_mid_lang['lang'] = detected_lang
                consecutive_mid_lang['count'] = 1
            if consecutive_mid_lang['count'] >= 2:
                next_lang = detected_lang
        else:
            consecutive_mid_lang['lang'] = None
            consecutive_mid_lang['count'] = 0

    if next_lang:
        batch_lang = next_lang
    elif detected_lang and detected_prob >= 0.65 and total_chars >= 12:
        batch_lang = detected_lang
    else:
        batch_lang = 'und'

    return out_segments, next_lang, batch_lang


def _get_or_create_batched_pipeline(state):
    if (
        state.get('device') != 'cuda'
        or state.get('batched_disabled')
        or BatchedInferencePipeline is None
        or state.get('model') is None
    ):
        return None
    cached = state.get('batched_pipeline')
    if cached is not None and state.get('batched_model_ref') is state.get('model'):
        return cached
    try:
        pipeline = BatchedInferencePipeline(model=state['model'])
        state['batched_pipeline'] = pipeline
        state['batched_model_ref'] = state['model']
        return pipeline
    except Exception:
        state['batched_pipeline'] = None
        state['batched_disabled'] = True
        return None


def _transcribe_with_fallback(
    state,
    audio,
    window_start,
    locked_lang,
    title_hint='',
    beam_size=1,
    consecutive_mid_lang=None,
    source_lang_hint='',
    glossary_terms=None,
    time_map_fn=None,
    emit_fn=emit,
    speaker_clusterer=None,
):
    effective_beam = max(1, int(state.get('beam_size') or beam_size or 1))
    batched_pipeline = _get_or_create_batched_pipeline(state)
    cuda_batch_size = _parse_cuda_batch_size() if batched_pipeline is not None else None
    try:
        return transcribe_audio_chunk(
            state['model'],
            audio,
            window_start,
            locked_lang,
            title_hint,
            beam_size=effective_beam,
            consecutive_mid_lang=consecutive_mid_lang,
            source_lang_hint=source_lang_hint,
            glossary_terms=glossary_terms,
            time_map_fn=time_map_fn,
            batched_pipeline=batched_pipeline,
            cuda_batch_size=cuda_batch_size,
            speaker_clusterer=speaker_clusterer,
        )
    except Exception as exc:
        if batched_pipeline is not None and not _is_cuda_runtime_error(exc):
            state['batched_pipeline'] = None
            state['batched_disabled'] = True
            try:
                return transcribe_audio_chunk(
                    state['model'],
                    audio,
                    window_start,
                    locked_lang,
                    title_hint,
                    beam_size=effective_beam,
                    consecutive_mid_lang=consecutive_mid_lang,
                    source_lang_hint=source_lang_hint,
                    glossary_terms=glossary_terms,
                    time_map_fn=time_map_fn,
                    speaker_clusterer=speaker_clusterer,
                )
            except Exception as fallback_exc:
                exc = fallback_exc

        if state.get('device') != 'cuda' or not _is_cuda_runtime_error(exc):
            raise exc
        next_model_name = 'base' if state.get('is_auto_model') else state['model_name']
        next_beam = 1 if (state.get('is_auto_model') or state.get('is_auto_beam')) else effective_beam
        old_model = state.get('model')
        state['model'] = None
        state['batched_pipeline'] = None
        state['batched_model_ref'] = None
        del old_model
        gc.collect()
        cpu_model, next_dev, next_comp = load_whisper_model(
            next_model_name,
            'cpu',
            'int8',
            state['threads'],
        )
        state['model'] = cpu_model
        state['device'] = next_dev
        state['compute_type'] = next_comp
        state['model_name'] = next_model_name
        state['beam_size'] = next_beam
        emit_fn({
            'type': 'status',
            'stage': 'model_ready',
            'model': next_model_name,
            'device': next_dev,
        })
        return transcribe_audio_chunk(
            state['model'],
            audio,
            window_start,
            locked_lang,
            title_hint,
            beam_size=next_beam,
            consecutive_mid_lang=consecutive_mid_lang,
            source_lang_hint=source_lang_hint,
            glossary_terms=glossary_terms,
            time_map_fn=time_map_fn,
            speaker_clusterer=speaker_clusterer,
        )


def run_hls_pipeline(
    cfg,
    state,
    prefetched_hls=None,
    beam_size=None,
    glossary_terms=None,
    cancel_event=None,
    emit_fn=emit,
):
    def is_cancelled():
        return cancel_event is not None and cancel_event.is_set()

    if is_cancelled():
        return

    headers = sanitize_headers(cfg.get('headers'))
    title_hint = str(cfg.get('titleHint') or '').strip()
    source_lang_hint = str(cfg.get('sourceLanguageHint') or '').strip()
    if beam_size is None:
        _, beam_size = resolve_model_and_beam(
            state.get('model_name'), cfg.get('beamSize'), state.get('device')
        )
    else:
        beam_size = max(1, int(beam_size))
    if glossary_terms is None:
        glossary_terms = cfg.get('glossaryTerms')
    emit_fn({'type': 'status', 'stage': 'fetching_audio'})
    if prefetched_hls is not None:
        segments, total_duration = prefetched_hls.result()
    else:
        segments, total_duration = parse_hls_segments(cfg['streamUrl'], headers)
    if is_cancelled():
        return
    if not segments:
        raise ValueError('No playable segments found in HLS playlist')

    max_dur = float(cfg.get('maxDurationSeconds', 21600))
    effective_total = total_duration
    windows = build_hls_windows(
        segments,
        float(cfg.get('startSeconds', 0)),
        float(cfg.get('firstWindowSeconds', 16)),
        float(cfg.get('windowSeconds', 45)),
        max_dur,
        skip_ranges=cfg.get('skipRanges'),
    )

    cache_lock = threading.Lock()
    key_cache = {}
    init_cache = {}
    locked_lang = str(cfg.get('lockedLanguage') or '').strip() or None
    consecutive_mid_lang = {'lang': None, 'count': 0}
    speaker_clusterer = EpisodeSpeakerClusterer() if np is not None else None
    processed_sec = 0.0
    consecutive_failed_windows = 0
    emitted_transcribing = False

    def get_key_bytes(key_info):
        key_uri = key_info['uri']
        with cache_lock:
            cached = key_cache.get(key_uri)
        if cached is not None:
            return cached
        fetched = safe_fetch_bytes(key_uri, headers, timeout_sec=10.0, retries=3)[0]
        with cache_lock:
            key_cache[key_uri] = fetched
        return fetched

    def get_init_bytes(init_info):
        init_key = (init_info['url'], init_info.get('byterange'))
        with cache_lock:
            cached = init_cache.get(init_key)
        if cached is not None:
            return cached
        fetched, _ = safe_fetch_bytes(
            init_info['url'],
            headers,
            timeout_sec=12.0,
            retries=3,
            byterange=init_info.get('byterange'),
        )
        if init_info.get('key') and init_info['key'].get('method') == 'AES-128':
            k_bytes = get_key_bytes(init_info['key'])
            iv_bytes = parse_iv(init_info['key'].get('iv'), 0)
            fetched = decrypt_aes128(fetched, k_bytes, iv_bytes)
        with cache_lock:
            init_cache[init_key] = fetched
        return fetched

    def fetch_and_decode(seg):
        if is_cancelled():
            return np.zeros(0, dtype=np.float32), False
        try:
            raw_bytes, _ = safe_fetch_bytes(
                seg['url'],
                headers,
                timeout_sec=15.0,
                retries=3,
                byterange=seg.get('byterange'),
            )
            if is_cancelled():
                return np.zeros(0, dtype=np.float32), False
            key_info = seg.get('key')
            if key_info and key_info.get('method') == 'AES-128':
                key_bytes = get_key_bytes(key_info)
                iv_bytes = parse_iv(key_info.get('iv'), seg['seq'])
                raw_bytes = decrypt_aes128(raw_bytes, key_bytes, iv_bytes)
            if seg.get('init'):
                init_bytes = get_init_bytes(seg['init'])
                raw_bytes = init_bytes + raw_bytes
            return decode_segment_bytes(raw_bytes), True
        except Exception:
            pad_samples = int(max(0.0, float(seg.get('dur', 0.0))) * 16000)
            return np.zeros(pad_samples, dtype=np.float32), False

    if windows:
        with concurrent.futures.ThreadPoolExecutor(max_workers=3) as seg_pool, \
                concurrent.futures.ThreadPoolExecutor(max_workers=1) as prefetch_pool:
            def load_window(group):
                if is_cancelled():
                    return np.zeros(0, dtype=np.float32), True, []
                decoded_results = list(seg_pool.map(fetch_and_decode, group))
                ok_count = sum(1 for _, ok in decoded_results if ok)
                all_failed = len(decoded_results) > 0 and ok_count == 0
                non_empty = []
                seg_map = []
                buf_cursor = 0.0
                for seg, (arr, _) in zip(group, decoded_results):
                    if arr.size > 0:
                        dur_actual = arr.size / 16000.0
                        seg_map.append((
                            buf_cursor,
                            buf_cursor + dur_actual,
                            float(seg['start']),
                            float(seg['end']),
                        ))
                        buf_cursor += dur_actual
                        non_empty.append(arr)
                audio = np.concatenate(non_empty) if non_empty else np.zeros(0, dtype=np.float32)
                return audio, all_failed, seg_map

            next_future = prefetch_pool.submit(load_window, windows[0])
            for idx, group in enumerate(windows):
                if is_cancelled():
                    next_future.cancel()
                    return
                audio, all_failed, seg_map = next_future.result()
                if is_cancelled():
                    return
                if idx + 1 < len(windows):
                    next_future = prefetch_pool.submit(load_window, windows[idx + 1])

                win_start = float(group[0]['start'])
                win_end = float(group[-1]['end'])
                win_dur = max(0.0, win_end - win_start)

                if all_failed:
                    consecutive_failed_windows += 1
                    emit_fn({
                        'type': 'batch',
                        'language': locked_lang or 'und',
                        'windowStart': round(win_start, 3),
                        'windowEnd': round(win_end, 3),
                        'duration': round(total_duration, 3),
                        'processedSeconds': round(processed_sec, 3),
                        'failedWindow': True,
                        'segments': [],
                    })
                    if consecutive_failed_windows >= 3:
                        raise ValueError('Failed to fetch/decode HLS segments for 3 consecutive windows')
                    continue

                consecutive_failed_windows = 0
                if not emitted_transcribing:
                    emitted_transcribing = True
                    emit_fn({'type': 'status', 'stage': 'transcribing'})
                time_map_fn = make_window_time_map(win_start, seg_map)
                cues, locked_lang, batch_lang = _transcribe_with_fallback(
                    state,
                    audio,
                    win_start,
                    locked_lang,
                    title_hint,
                    beam_size=beam_size,
                    consecutive_mid_lang=consecutive_mid_lang,
                    source_lang_hint=source_lang_hint,
                    glossary_terms=glossary_terms,
                    time_map_fn=time_map_fn,
                    emit_fn=emit_fn,
                    speaker_clusterer=speaker_clusterer,
                )
                if is_cancelled():
                    return
                processed_sec = min(effective_total, processed_sec + win_dur)

                emit_fn({
                    'type': 'batch',
                    'language': batch_lang,
                    'windowStart': round(win_start, 3),
                    'windowEnd': round(win_end, 3),
                    'duration': round(total_duration, 3),
                    'processedSeconds': round(processed_sec, 3),
                    'segments': cues,
                })

    if is_cancelled():
        return
    emit_fn({
        'type': 'done',
        'language': locked_lang or 'und',
        'duration': round(total_duration, 3),
        'processedSeconds': round(processed_sec, 3),
    })


def _has_uncovered_in_range(range_start, range_end, skip_ranges):
    cur = max(0.0, float(range_start))
    limit = float(range_end)
    if limit - cur < 0.5:
        return False
    if not skip_ranges:
        return True
    for rs, re_end in skip_ranges:
        if re_end <= cur:
            continue
        if rs > cur + 0.5:
            return True
        cur = max(cur, re_end)
        if cur >= limit - 0.5:
            return False
    return cur < limit - 0.5


def run_direct_media_pipeline(
    cfg,
    state,
    beam_size=None,
    glossary_terms=None,
    cancel_event=None,
    emit_fn=emit,
):
    def is_cancelled():
        return cancel_event is not None and cancel_event.is_set()

    if is_cancelled():
        return

    headers = sanitize_headers(cfg.get('headers'))
    title_hint = str(cfg.get('titleHint') or '').strip()
    source_lang_hint = str(cfg.get('sourceLanguageHint') or '').strip()
    if beam_size is None:
        _, beam_size = resolve_model_and_beam(
            state.get('model_name'), cfg.get('beamSize'), state.get('device')
        )
    else:
        beam_size = max(1, int(beam_size))
    if glossary_terms is None:
        glossary_terms = cfg.get('glossaryTerms')
    validated_url = assert_safe_url(cfg['streamUrl'])
    header_blob = ''.join(f'{k}: {v}\r\n' for k, v in headers.items())
    first_win = float(cfg.get('firstWindowSeconds', 16))
    next_win = float(cfg.get('windowSeconds', 45))
    max_dur = float(cfg.get('maxDurationSeconds', 21600))
    start_sec = max(0.0, float(cfg.get('startSeconds', 0) or 0.0))
    clean_skip = normalize_skip_ranges(cfg.get('skipRanges'))

    locked_lang = str(cfg.get('lockedLanguage') or '').strip() or None
    consecutive_mid_lang = {'lang': None, 'count': 0}
    speaker_clusterer = EpisodeSpeakerClusterer() if np is not None else None
    processed_sec = 0.0
    chunk_queue = queue.Queue(maxsize=2)
    stop_event = threading.Event()
    meta = {'duration': 0.0, 'error': None}

    def should_stop():
        return stop_event.is_set() or is_cancelled()

    def put_item(item):
        while not should_stop():
            try:
                chunk_queue.put(item, timeout=0.2)
                return True
            except queue.Full:
                continue
        return False

    def decode_worker():
        target_dur = first_win

        def decode_pass(container, stream, total_duration, pass_start, pass_end_limit):
            nonlocal target_dur
            resampler = av.AudioResampler(format='fltp', layout='mono', rate=16000)
            buffer_parts = []
            buffered_samples = 0
            window_start = None

            def flush_buffer():
                nonlocal buffer_parts, buffered_samples, window_start, target_dur
                if buffered_samples <= 1600 or window_start is None:
                    buffer_parts = []
                    buffered_samples = 0
                    window_start = None
                    return True
                chunk_sec = buffered_samples / 16000.0
                win_end = window_start + chunk_sec
                if pass_end_limit is not None and win_end > pass_end_limit:
                    keep_sec = max(0.0, pass_end_limit - window_start)
                    keep_samples = int(keep_sec * 16000)
                    if keep_samples <= 1600:
                        buffer_parts = []
                        buffered_samples = 0
                        window_start = None
                        return True
                    audio = np.concatenate(buffer_parts)[:keep_samples]
                    chunk_sec = audio.shape[0] / 16000.0
                    win_end = window_start + chunk_sec
                else:
                    audio = np.concatenate(buffer_parts)
                if not (clean_skip and is_segment_covered(window_start, win_end, clean_skip)):
                    if not put_item((window_start, win_end, chunk_sec, audio)):
                        return False
                    target_dur = next_win
                buffer_parts = []
                buffered_samples = 0
                window_start = win_end
                return True

            initial_seek = pass_start
            if clean_skip:
                for _ in range(len(clean_skip)):
                    covered = _find_covering_range(initial_seek, clean_skip)
                    if covered is None:
                        break
                    _, re_end = covered
                    if pass_end_limit is not None and re_end >= pass_end_limit - 0.5:
                        return True
                    if total_duration > 0 and re_end >= total_duration - 1.0:
                        return True
                    initial_seek = re_end

            if pass_end_limit is not None and initial_seek >= pass_end_limit - 0.5:
                return True

            last_seek_target = pass_start
            if initial_seek > 0.5 and (total_duration <= 0 or initial_seek < total_duration - 2.0):
                try:
                    container.seek(int(initial_seek * av.time_base))
                    last_seek_target = initial_seek
                except Exception:
                    pass
            elif total_duration > 0 and clean_skip and initial_seek >= total_duration - 1.0:
                return True

            fallback_ts = initial_seek
            for frame in container.decode(stream):
                if should_stop():
                    return False
                if frame.pts is not None and stream.time_base is not None:
                    frame_ts = max(0.0, float(frame.pts * stream.time_base))
                    fallback_ts = frame_ts
                else:
                    frame_ts = fallback_ts
                sample_rate = float(frame.sample_rate or 48000)
                fallback_ts += frame.samples / sample_rate

                if pass_end_limit is not None and frame_ts >= pass_end_limit:
                    break

                if clean_skip:
                    covered = _find_covering_range(frame_ts, clean_skip)
                    if covered is not None:
                        _, re_end = covered
                        if buffered_samples > 1600 and window_start is not None:
                            if not flush_buffer():
                                return False
                        buffer_parts = []
                        buffered_samples = 0
                        window_start = None
                        if pass_end_limit is not None and re_end >= pass_end_limit - 0.5:
                            break
                        if (
                            re_end - frame_ts > 2.0
                            and re_end > last_seek_target + 1.0
                            and (total_duration <= 0 or re_end < total_duration - 1.0)
                        ):
                            try:
                                container.seek(int(re_end * av.time_base))
                                last_seek_target = re_end
                            except Exception:
                                last_seek_target = re_end
                        continue

                if window_start is None:
                    window_start = frame_ts
                for resampled in resampler.resample(frame):
                    arr = resampled.to_ndarray()
                    if arr.size == 0:
                        continue
                    samples = arr[0].astype(np.float32, copy=False)
                    buffer_parts.append(samples)
                    buffered_samples += samples.shape[0]

                if buffered_samples >= int(target_dur * 16000):
                    if not flush_buffer():
                        return False

            if not should_stop() and buffered_samples > 1600 and window_start is not None:
                if not flush_buffer():
                    return False
            return not should_stop()

        try:
            open_opts = {'rw_timeout': '15000000', 'headers': header_blob}
            with av.open(validated_url, options=open_opts) as container:
                if not container.streams.audio:
                    raise ValueError('No audio stream found in media')
                stream = container.streams.audio[0]
                total_duration = (
                    float(container.duration / av.time_base) if container.duration else 0.0
                )
                meta['duration'] = total_duration

                keep_going = decode_pass(container, stream, total_duration, start_sec, None)

                wrap_limit = min(start_sec, total_duration) if total_duration > 0 else start_sec
                if (
                    keep_going
                    and not should_stop()
                    and wrap_limit > 0.5
                    and _has_uncovered_in_range(0.0, wrap_limit, clean_skip)
                ):
                    rewound = False
                    try:
                        container.seek(0)
                        rewound = True
                    except Exception:
                        rewound = False
                    if rewound:
                        decode_pass(container, stream, total_duration, 0.0, wrap_limit)
                    else:
                        with av.open(validated_url, options=open_opts) as wrap_container:
                            if wrap_container.streams.audio:
                                wrap_stream = wrap_container.streams.audio[0]
                                decode_pass(wrap_container, wrap_stream, total_duration, 0.0, wrap_limit)
        except Exception as exc:
            meta['error'] = exc
        finally:
            if not should_stop():
                put_item(None)

    emit_fn({'type': 'status', 'stage': 'fetching_audio'})
    decoder_thread = threading.Thread(target=decode_worker, daemon=True)
    decoder_thread.start()
    emitted_transcribing = False

    try:
        while not should_stop():
            try:
                item = chunk_queue.get(timeout=0.2)
            except queue.Empty:
                if not decoder_thread.is_alive():
                    break
                continue
            if item is None:
                break
            chunk_start, win_end, chunk_sec, audio = item
            if clean_skip and is_segment_covered(chunk_start, win_end, clean_skip):
                continue
            if not emitted_transcribing:
                emitted_transcribing = True
                emit_fn({'type': 'status', 'stage': 'transcribing'})
            cues, locked_lang, batch_lang = _transcribe_with_fallback(
                state,
                audio,
                chunk_start,
                locked_lang,
                title_hint,
                beam_size=beam_size,
                consecutive_mid_lang=consecutive_mid_lang,
                source_lang_hint=source_lang_hint,
                glossary_terms=glossary_terms,
                time_map_fn=None,
                emit_fn=emit_fn,
                speaker_clusterer=speaker_clusterer,
            )
            if is_cancelled():
                stop_event.set()
                break
            processed_sec += chunk_sec
            total_duration = meta['duration']
            emit_fn({
                'type': 'batch',
                'language': batch_lang,
                'windowStart': round(chunk_start, 3),
                'windowEnd': round(win_end, 3),
                'duration': round(max(total_duration, processed_sec), 3),
                'processedSeconds': round(processed_sec, 3),
                'segments': cues,
            })
            if processed_sec >= max_dur:
                stop_event.set()
                break
    finally:
        stop_event.set()
        decoder_thread.join(timeout=2.0)

    if is_cancelled():
        return
    if meta['error'] is not None:
        raise meta['error']

    emit_fn({
        'type': 'done',
        'language': locked_lang or 'und',
        'duration': round(max(meta['duration'], processed_sec), 3),
        'processedSeconds': round(processed_sec, 3),
    })


def _probe_cuda_dlls():
    if os.name == 'nt':
        for dll_name in ('cublas64_12.dll', 'cublasLt64_12.dll'):
            try:
                ctypes.WinDLL(dll_name)
            except OSError:
                return False
        return True
    for lib_name in ('libcublas.so.12', 'libcublas.so'):
        try:
            ctypes.CDLL(lib_name)
            return True
        except OSError:
            continue
    return False


class _NvmlMemory(ctypes.Structure):
    _fields_ = [
        ('total', ctypes.c_ulonglong),
        ('free', ctypes.c_ulonglong),
        ('used', ctypes.c_ulonglong),
    ]


def _probe_cuda_free_vram_bytes():
    cudart_names = (
        ('cudart64_12.dll', 'cudart64_110.dll')
        if os.name == 'nt'
        else ('libcudart.so.12', 'libcudart.so.11.0', 'libcudart.so')
    )
    loader = ctypes.WinDLL if os.name == 'nt' else ctypes.CDLL
    for lib_name in cudart_names:
        try:
            lib = loader(lib_name)
            fn = getattr(lib, 'cudaMemGetInfo', None)
            if fn is None:
                continue
            free_bytes = ctypes.c_size_t(0)
            total_bytes = ctypes.c_size_t(0)
            rc = fn(ctypes.byref(free_bytes), ctypes.byref(total_bytes))
            if rc == 0 and total_bytes.value > 0:
                return int(free_bytes.value)
        except Exception:
            continue

    nvml_names = (
        ('nvml.dll', os.path.join(os.environ.get('SystemRoot', r'C:\Windows'), 'System32', 'nvml.dll'))
        if os.name == 'nt'
        else ('libnvidia-ml.so.1', 'libnvidia-ml.so')
    )
    for lib_name in nvml_names:
        nvml = None
        initialized = False
        try:
            nvml = loader(lib_name)
            init_fn = getattr(nvml, 'nvmlInit_v2', None) or getattr(nvml, 'nvmlInit', None)
            get_handle = getattr(nvml, 'nvmlDeviceGetHandleByIndex_v2', None) or getattr(nvml, 'nvmlDeviceGetHandleByIndex', None)
            get_mem = getattr(nvml, 'nvmlDeviceGetMemoryInfo', None)
            if not (init_fn and get_handle and get_mem):
                continue
            if init_fn() != 0:
                continue
            initialized = True
            handle = ctypes.c_void_p()
            if get_handle(ctypes.c_uint(0), ctypes.byref(handle)) != 0:
                continue
            mem_info = _NvmlMemory()
            if get_mem(handle, ctypes.byref(mem_info)) == 0 and mem_info.total > 0:
                return int(mem_info.free)
        except Exception:
            continue
        finally:
            if initialized and nvml is not None:
                try:
                    shutdown_fn = getattr(nvml, 'nvmlShutdown', None)
                    if shutdown_fn:
                        shutdown_fn()
                except Exception:
                    pass
    return None


def _is_auto_model_spec(raw_model):
    model = str(raw_model or '').strip()
    return not model or model.lower() == 'auto'


def _is_auto_beam_spec(raw_beam):
    return (
        raw_beam is None
        or raw_beam == 0
        or (isinstance(raw_beam, str) and raw_beam.strip().lower() in ('', '0', 'auto'))
    )


def _is_local_cache_miss(exc):
    cls_name = type(exc).__name__
    msg = str(exc or '').lower()
    if any(tok in msg for tok in ('cublas', 'cudnn', 'cudart', 'cuda', '.dll', '.so', 'winerror', 'ctranslate')):
        return False
    if cls_name in ('LocalEntryNotFoundError', 'EntryNotFoundError', 'RepositoryNotFoundError'):
        return True
    return any(
        phrase in msg
        for phrase in (
            'local_files_only',
            'cannot find the requested files',
            'not found in the local cache',
            'offline mode',
            'no cached',
            'snapshot',
        )
    )


def resolve_device_and_compute(raw_device, raw_compute):
    dev = str(raw_device or 'auto').strip().lower() or 'auto'
    comp = str(raw_compute or 'int8').strip().lower() or 'int8'
    if dev == 'auto':
        has_cuda = False
        try:
            import ctranslate2
            has_cuda = ctranslate2.get_cuda_device_count() > 0 and _probe_cuda_dlls()
        except Exception:
            has_cuda = False
        dev = 'cuda' if has_cuda else 'cpu'
    if dev == 'cuda' and comp == 'int8':
        comp = 'int8_float16'
    if dev == 'cpu' and comp in ('float16', 'bfloat16'):
        comp = 'int8'
    return dev, comp


def resolve_model_and_beam(raw_model, raw_beam, active_device):
    dev = str(active_device or 'cpu').strip().lower()
    model = str(raw_model or '').strip()
    if not model or model.lower() == 'auto':
        model = 'small' if dev == 'cuda' else 'base'

    if _is_auto_beam_spec(raw_beam):
        beam = 2 if dev == 'cuda' else 1
    else:
        beam = max(1, int(raw_beam))
    return model, beam


def _probe_cuda_model(model):
    segs, _ = model.transcribe(
        np.zeros(8000, dtype=np.float32),
        beam_size=1,
        vad_filter=False,
    )
    list(segs)


def _load_single_device_model(model_name, device, compute_type, cpu_threads, probe_cuda=False):
    last_exc = None
    for local_only in (True, False):
        kwargs = {
            'device': device,
            'compute_type': compute_type,
        }
        if local_only:
            kwargs['local_files_only'] = True
        if device == 'cpu':
            kwargs['cpu_threads'] = cpu_threads
        model = None
        try:
            model = WhisperModel(model_name, **kwargs)
            if probe_cuda and device == 'cuda':
                _probe_cuda_model(model)
            return model
        except Exception as exc:
            del model
            last_exc = exc
            if local_only and device == 'cuda' and not _is_local_cache_miss(exc):
                raise
    raise last_exc


def resolve_and_load_whisper_model(
    raw_model,
    raw_beam,
    raw_device,
    raw_compute,
    threads,
    on_loading=None,
):
    cpu_cap = min(6, max(2, (os.cpu_count() or 4) // 2))
    cpu_threads = min(cpu_cap, max(2, int(threads))) if threads else cpu_cap
    is_auto_model = _is_auto_model_spec(raw_model)
    is_auto_beam = _is_auto_beam_spec(raw_beam)

    device, compute_type = resolve_device_and_compute(raw_device, raw_compute)
    if device == 'cuda' and not _probe_cuda_dlls():
        device = 'cpu'
        compute_type = 'int8'

    model_name, beam_size = resolve_model_and_beam(raw_model, raw_beam, device)
    if device == 'cuda' and model_name == 'small':
        free_vram = _probe_cuda_free_vram_bytes()
        if free_vram is not None and free_vram < _MIN_SMALL_VRAM_BYTES:
            model_name = 'base'
    if on_loading is not None:
        on_loading(model_name, device)

    if device == 'cuda':
        try:
            model = _load_single_device_model(
                model_name,
                'cuda',
                compute_type,
                cpu_threads,
                probe_cuda=True,
            )
            return model, 'cuda', compute_type, model_name, beam_size, is_auto_model, is_auto_beam
        except Exception:
            device = 'cpu'
            compute_type = 'int8'
            prev_model = model_name
            if is_auto_model:
                model_name = 'base'
                beam_size = 1
            elif is_auto_beam:
                beam_size = 1
            if on_loading is not None and model_name != prev_model:
                on_loading(model_name, device)

    model = _load_single_device_model(
        model_name,
        'cpu',
        'int8',
        cpu_threads,
        probe_cuda=False,
    )
    return model, 'cpu', 'int8', model_name, beam_size, is_auto_model, is_auto_beam


def load_whisper_model(model_name, device, compute_type, threads):
    model, active_dev, active_comp, _, _, _, _ = resolve_and_load_whisper_model(
        model_name,
        None,
        device,
        compute_type,
        threads,
    )
    return model, active_dev, active_comp


def _execute_asr_job(cfg, model_state, cancel_event=None, emit_fn=emit):
    stream_url = str(cfg.get('streamUrl') or '').strip()
    stream_type = str(cfg.get('streamType') or '').strip().lower()
    is_hls = stream_type == 'hls' or stream_url.split('?', 1)[0].lower().endswith('.m3u8')
    glossary_terms = cfg.get('glossaryTerms')
    threads = min(6, max(2, (os.cpu_count() or 4) // 2))

    raw_model = cfg.get('model')
    raw_beam = cfg.get('beamSize')
    raw_device = cfg.get('device')
    raw_compute = cfg.get('computeType')
    is_auto_model = _is_auto_model_spec(raw_model)
    is_auto_beam = _is_auto_beam_spec(raw_beam)

    hls_executor = None
    prefetched_hls = None
    if is_hls and not (cancel_event is not None and cancel_event.is_set()):
        hls_headers = sanitize_headers(cfg.get('headers'))
        hls_executor = concurrent.futures.ThreadPoolExecutor(max_workers=1)
        prefetched_hls = hls_executor.submit(parse_hls_segments, stream_url, hls_headers)

    try:
        cached_model = model_state.get('model')
        can_reuse_cached = False
        if cached_model is not None:
            if is_auto_model and model_state.get('is_auto_model'):
                can_reuse_cached = True
            elif not is_auto_model and str(raw_model or '').strip() == model_state.get('model_name'):
                can_reuse_cached = True

        if can_reuse_cached:
            active_device = model_state['device']
            active_compute = model_state['compute_type']
            model_name = model_state['model_name']
            if is_auto_model and active_device == 'cpu':
                beam_size = 1
            elif is_auto_beam:
                beam_size = 2 if active_device == 'cuda' else 1
            else:
                beam_size = max(1, int(raw_beam))
            model_state['beam_size'] = beam_size
            model_state['is_auto_beam'] = is_auto_beam
            emit_fn({
                'type': 'status',
                'stage': 'model_ready',
                'model': model_name,
                'device': active_device,
            })
        else:
            if cached_model is not None:
                model_state['model'] = None
                del cached_model
                gc.collect()

            def _on_loading(m_name, dev):
                emit_fn({
                    'type': 'status',
                    'stage': 'loading_model',
                    'model': m_name,
                    'device': dev,
                })

            (
                model,
                active_device,
                active_compute,
                model_name,
                beam_size,
                eff_auto_model,
                eff_auto_beam,
            ) = resolve_and_load_whisper_model(
                raw_model,
                raw_beam,
                raw_device,
                raw_compute,
                threads,
                on_loading=_on_loading,
            )
            model_state.update({
                'model': model,
                'device': active_device,
                'compute_type': active_compute,
                'threads': threads,
                'model_name': model_name,
                'beam_size': beam_size,
                'is_auto_model': eff_auto_model,
                'is_auto_beam': eff_auto_beam,
            })
            emit_fn({
                'type': 'status',
                'stage': 'model_ready',
                'model': model_name,
                'device': active_device,
            })

        if cancel_event is not None and cancel_event.is_set():
            return

        if is_hls:
            run_hls_pipeline(
                cfg,
                model_state,
                prefetched_hls=prefetched_hls,
                beam_size=beam_size,
                glossary_terms=glossary_terms,
                cancel_event=cancel_event,
                emit_fn=emit_fn,
            )
        else:
            run_direct_media_pipeline(
                cfg,
                model_state,
                beam_size=beam_size,
                glossary_terms=glossary_terms,
                cancel_event=cancel_event,
                emit_fn=emit_fn,
            )
    finally:
        if hls_executor is not None:
            if prefetched_hls is not None:
                prefetched_hls.cancel()
            hls_executor.shutdown(wait=False)


def _parse_idle_unload_seconds():
    raw = os.environ.get('ASR_WORKER_IDLE_UNLOAD_SECONDS')
    if raw is None or not str(raw).strip():
        return 180.0
    try:
        val = float(str(raw).strip())
        return max(0.0, val)
    except (TypeError, ValueError):
        return 180.0


def run_persistent_worker():
    idle_unload_sec = _parse_idle_unload_seconds()
    cond = threading.Condition()
    shutdown_flag = {'done': False}
    pending_job = {'entry': None}
    active_job = {'job_id': None, 'cancel_event': None}
    job_configs = {}
    model_state = {'model': None}

    def worker_loop():
        while True:
            with cond:
                while pending_job['entry'] is None and not shutdown_flag['done']:
                    if model_state.get('model') is not None and idle_unload_sec > 0:
                        notified = cond.wait(timeout=idle_unload_sec)
                        if not notified and pending_job['entry'] is None and not shutdown_flag['done']:
                            old_model = model_state.get('model')
                            if old_model is not None:
                                model_state.clear()
                                model_state['model'] = None
                                del old_model
                                gc.collect()
                                emit({'type': 'status', 'stage': 'model_unloaded'})
                    else:
                        cond.wait()
                if shutdown_flag['done'] and pending_job['entry'] is None:
                    break
                entry = pending_job['entry']
                pending_job['entry'] = None
                active_job['job_id'] = entry['jobId']
                active_job['cancel_event'] = entry['cancelEvent']

            job_id = entry['jobId']
            run_id = entry.get('runId')
            cfg = entry['config']
            cancel_ev = entry['cancelEvent']
            job_emit = _make_job_emitter(job_id=job_id, run_id=run_id)
            try:
                _execute_asr_job(cfg, model_state, cancel_event=cancel_ev, emit_fn=job_emit)
            except Exception as exc:
                if not cancel_ev.is_set():
                    job_emit({'type': 'error', 'message': str(exc)})
            finally:
                with cond:
                    if active_job['cancel_event'] is cancel_ev:
                        active_job['job_id'] = None
                        active_job['cancel_event'] = None

        old_model = model_state.get('model')
        if old_model is not None:
            model_state.clear()
            model_state['model'] = None
            del old_model
            gc.collect()

    exec_thread = threading.Thread(target=worker_loop, daemon=True)
    exec_thread.start()

    try:
        for raw_line in sys.stdin:
            trimmed = raw_line.strip()
            if not trimmed:
                continue
            try:
                cmd = json.loads(trimmed)
            except Exception:
                continue
            if not isinstance(cmd, dict):
                continue
            cmd_type = str(cmd.get('type') or '').strip().lower()

            if cmd_type == 'ping':
                emit({'type': 'pong'})
                continue

            if cmd_type == 'start':
                job_id = str(cmd.get('jobId') or '').strip()
                cfg = cmd.get('config')
                if not job_id or not isinstance(cfg, dict):
                    emit({'type': 'error', 'jobId': job_id or None, 'message': 'Invalid start command'})
                    continue
                run_id = str(cmd.get('runId') or '').strip() or None
                cfg_copy = dict(cfg)
                with cond:
                    job_configs[job_id] = cfg_copy
                    if len(job_configs) > 64:
                        oldest_key = next(iter(job_configs))
                        if oldest_key != job_id:
                            job_configs.pop(oldest_key, None)
                    if active_job['cancel_event'] is not None:
                        active_job['cancel_event'].set()
                    if pending_job['entry'] is not None:
                        pending_job['entry']['cancelEvent'].set()
                    pending_job['entry'] = {
                        'jobId': job_id,
                        'runId': run_id,
                        'config': cfg_copy,
                        'cancelEvent': threading.Event(),
                    }
                    cond.notify()
                continue

            if cmd_type == 'retarget':
                job_id = str(cmd.get('jobId') or '').strip()
                if not job_id:
                    continue
                run_id = str(cmd.get('runId') or '').strip() or None
                override_cfg = cmd.get('config') if isinstance(cmd.get('config'), dict) else None
                with cond:
                    base_cfg = dict(override_cfg) if override_cfg is not None else dict(job_configs.get(job_id) or {})
                    if not base_cfg:
                        emit({'type': 'error', 'jobId': job_id, 'message': 'Unknown jobId for retarget'})
                        continue
                    if 'startAtSeconds' in cmd and cmd['startAtSeconds'] is not None:
                        try:
                            base_cfg['startSeconds'] = max(0.0, float(cmd['startAtSeconds']))
                        except (TypeError, ValueError):
                            pass
                    if isinstance(cmd.get('skipRanges'), list):
                        base_cfg['skipRanges'] = cmd['skipRanges']
                    if cmd.get('lockedLanguage'):
                        base_cfg['lockedLanguage'] = cmd['lockedLanguage']
                    if isinstance(cmd.get('glossaryTerms'), list):
                        base_cfg['glossaryTerms'] = cmd['glossaryTerms']
                    job_configs[job_id] = base_cfg
                    if active_job['cancel_event'] is not None:
                        active_job['cancel_event'].set()
                    if pending_job['entry'] is not None:
                        pending_job['entry']['cancelEvent'].set()
                    pending_job['entry'] = {
                        'jobId': job_id,
                        'runId': run_id,
                        'config': base_cfg,
                        'cancelEvent': threading.Event(),
                    }
                    cond.notify()
                continue

            if cmd_type == 'cancel':
                job_id = str(cmd.get('jobId') or '').strip()
                with cond:
                    if not job_id or active_job['job_id'] == job_id:
                        if active_job['cancel_event'] is not None:
                            active_job['cancel_event'].set()
                    if pending_job['entry'] is not None and (not job_id or pending_job['entry']['jobId'] == job_id):
                        pending_job['entry']['cancelEvent'].set()
                        pending_job['entry'] = None
                continue
    finally:
        with cond:
            shutdown_flag['done'] = True
            if active_job['cancel_event'] is not None:
                active_job['cancel_event'].set()
            if pending_job['entry'] is not None:
                pending_job['entry']['cancelEvent'].set()
                pending_job['entry'] = None
            cond.notify_all()
        exec_thread.join(timeout=5.0)


def main():
    if _MISSING_DEPS:
        emit({
            'type': 'error',
            'message': f"Missing Python ASR dependencies: {', '.join(_MISSING_DEPS)}",
        })
        sys.exit(1)

    if '--worker' in sys.argv[1:]:
        run_persistent_worker()
        return

    raw_input = sys.stdin.read().strip()
    if not raw_input:
        emit({'type': 'error', 'message': 'Missing ASR configuration on stdin'})
        sys.exit(1)

    cfg = json.loads(raw_input)
    model_state = {'model': None}
    _execute_asr_job(cfg, model_state)


if __name__ == '__main__':
    try:
        main()
    except SystemExit:
        raise
    except Exception as exc:
        emit({'type': 'error', 'message': str(exc)})
        sys.exit(1)
