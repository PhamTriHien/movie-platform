import http.client
import io
import ipaddress
import os
import re
import socket
import ssl
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

try:
    import av
except ImportError:
    av = None

try:
    import certifi
except ImportError:
    certifi = None

try:
    import urllib3
except ImportError:
    urllib3 = None

try:
    import numpy as np
except ImportError:
    np = None

try:
    from cryptography.hazmat.primitives import padding as crypto_padding
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
except ImportError:
    crypto_padding = None
    Cipher = algorithms = modes = None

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
_HEADER_CTRL_RE = re.compile(r'[\x00-\x1f\x7f]')
_HEADER_KEY_RE = re.compile(r"^[A-Za-z0-9!#$%&'*+.^_`|~-]+$")
SAFE_HOST_CACHE_TTL_SEC = 60.0
_SAFE_HOST_CACHE = {}
_SAFE_HOST_CACHE_LOCK = threading.Lock()
MAX_SEGMENT_FETCH_BYTES = 16 * 1024 * 1024

TS_SYNC_BYTE = 0x47
TS_PACKET_SIZE = 188
PNG_MAGIC = b'\x89PNG'
PNG_IEND = b'IEND'
IMAGE_TS_SCAN_WINDOW = 65536


def sanitize_headers(raw_headers):
    clean = {'User-Agent': DEFAULT_USER_AGENT}
    if not isinstance(raw_headers, dict):
        return clean
    for k, v in raw_headers.items():
        if not isinstance(k, str) or not isinstance(v, str):
            continue
        if _HEADER_CTRL_RE.search(k):
            continue
        clean_k = k.strip()
        if not clean_k or not _HEADER_KEY_RE.match(clean_k):
            continue
        if clean_k.lower() in FORBIDDEN_HEADERS:
            continue
        clean_v = _HEADER_CTRL_RE.sub('', v).strip()
        if not clean_v:
            continue
        clean[clean_k] = clean_v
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


def _is_retryable_http_status(status_code):
    return status_code == 429 or (500 <= status_code < 600)


def safe_fetch_bytes(
    raw_url,
    headers,
    timeout_sec=15.0,
    retries=3,
    byterange=None,
    max_bytes=MAX_SEGMENT_FETCH_BYTES,
):
    validated = assert_safe_url(raw_url)
    byte_limit = max(1, int(max_bytes))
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
                        preload_content=False,
                    )
                    try:
                        if resp.status in _REDIRECT_STATUSES:
                            location = resp.headers.get('Location')
                            if not location or hop >= 4:
                                raise urllib.error.HTTPError(
                                    current_url,
                                    resp.status,
                                    'Too many redirects' if hop >= 4 else 'Invalid redirect',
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
                        chunks = []
                        total = 0
                        for chunk in resp.stream(65536):
                            if not chunk:
                                continue
                            total += len(chunk)
                            if total > byte_limit:
                                raise ValueError(
                                    f'Response exceeds max_bytes limit ({byte_limit} bytes)'
                                )
                            chunks.append(chunk)
                        return b''.join(chunks), current_url
                    finally:
                        resp.close()
                        resp.release_conn()
                raise ValueError('Too many redirects')

            req = urllib.request.Request(validated, headers=req_headers)
            with _OPENER.open(req, timeout=timeout_sec) as resp:
                data = resp.read(byte_limit + 1)
                if len(data) > byte_limit:
                    raise ValueError(f'Response exceeds max_bytes limit ({byte_limit} bytes)')
                return data, resp.geturl()
        except urllib.error.HTTPError as exc:
            last_exc = exc
            if not _is_retryable_http_status(exc.code) or attempt >= retries - 1:
                raise
            time.sleep(0.35 * (attempt + 1))
        except _FETCH_RETRY_ERRORS as exc:
            last_exc = exc
            if attempt < retries - 1:
                time.sleep(0.35 * (attempt + 1))
    raise last_exc


def _safe_probe_request(validated_url, method, req_headers, timeout_sec, url_validator=assert_safe_url):
    if _HTTP_POOL is not None:
        current_url = validated_url
        for hop in range(5):
            resp = _HTTP_POOL.request(
                method,
                current_url,
                headers=req_headers,
                redirect=False,
                timeout=timeout_sec,
                preload_content=False,
            )
            try:
                if resp.status in _REDIRECT_STATUSES:
                    location = resp.headers.get('Location')
                    if not location or hop >= 4:
                        raise urllib.error.HTTPError(
                            current_url,
                            resp.status,
                            'Too many redirects' if hop >= 4 else 'Invalid redirect',
                            resp.headers,
                            None,
                        )
                    abs_url = urllib.parse.urljoin(current_url, location)
                    current_url = url_validator(abs_url)
                    continue
                return resp.status, current_url
            finally:
                resp.close()
                resp.release_conn()
        raise ValueError('Too many redirects')

    class _HopRedirectHandler(urllib.request.HTTPRedirectHandler):
        max_repeats = 4
        max_redirections = 4

        def redirect_request(self, req, fp, code, msg, headers, newurl):
            abs_url = urllib.parse.urljoin(req.full_url, newurl)
            url_validator(abs_url)
            return super().redirect_request(req, fp, code, msg, headers, abs_url)

    opener = urllib.request.build_opener(
        _HopRedirectHandler(),
        urllib.request.HTTPSHandler(context=_SSL_CTX),
    )
    req = urllib.request.Request(validated_url, headers=req_headers, method=method)
    try:
        with opener.open(req, timeout=timeout_sec) as resp:
            final_url = url_validator(resp.geturl())
            return getattr(resp, 'status', 200), final_url
    except urllib.error.HTTPError as exc:
        final_url = url_validator(exc.geturl() or validated_url)
        return exc.code, final_url


def resolve_safe_stream_url(raw_url, headers, timeout_sec=12.0, url_validator=assert_safe_url):
    validated = url_validator(raw_url)
    if not isinstance(validated, str) or not validated.lower().startswith(('http://', 'https://')):
        return validated

    req_headers = sanitize_headers(headers)
    try:
        status, final_url = _safe_probe_request(
            validated, 'HEAD', dict(req_headers), timeout_sec, url_validator=url_validator
        )
        if status not in (400, 403, 405, 501):
            return final_url
    except _FETCH_RETRY_ERRORS:
        pass

    range_headers = dict(req_headers)
    range_headers['Range'] = 'bytes=0-0'
    _, final_url = _safe_probe_request(
        validated, 'GET', range_headers, timeout_sec, url_validator=url_validator
    )
    return final_url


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


def strip_disguised_image_prefix(raw_bytes):
    if not raw_bytes or len(raw_bytes) < TS_PACKET_SIZE * 2 + 8:
        return raw_bytes
    start_offset = -1
    if raw_bytes[:4] == PNG_MAGIC:
        iend_idx = raw_bytes.find(PNG_IEND, 8)
        start_offset = iend_idx + 8 if iend_idx != -1 else 8
    elif raw_bytes[:3] == b'\xff\xd8\xff':
        start_offset = 2
    elif raw_bytes[:6] in (b'GIF87a', b'GIF89a'):
        start_offset = 6
    elif raw_bytes[:2] == b'BM':
        start_offset = 2
    if start_offset < 0:
        return raw_bytes
    max_offset = min(len(raw_bytes) - (TS_PACKET_SIZE * 2 + 1), start_offset + IMAGE_TS_SCAN_WINDOW)
    for pos in range(start_offset, max_offset + 1):
        if (
            raw_bytes[pos] == TS_SYNC_BYTE
            and raw_bytes[pos + TS_PACKET_SIZE] == TS_SYNC_BYTE
            and raw_bytes[pos + TS_PACKET_SIZE * 2] == TS_SYNC_BYTE
        ):
            return raw_bytes[pos:]
    return raw_bytes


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
    cleaned = strip_disguised_image_prefix(raw_bytes)
    resampler = av.AudioResampler(format='fltp', layout='mono', rate=16000)
    parts = []
    with av.open(io.BytesIO(cleaned)) as container:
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
