import argparse
import concurrent.futures
import http.client
import io
import ipaddress
import json
import math
import os
import re
import socket
import ssl
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

_MISSING_DEPS = []
try:
    import av
except ImportError:
    av = None
    _MISSING_DEPS.append('av')

try:
    from PIL import Image
except ImportError:
    Image = None
    _MISSING_DEPS.append('Pillow')

try:
    import certifi
except ImportError:
    certifi = None

try:
    import urllib3
except ImportError:
    urllib3 = None

try:
    from cryptography.hazmat.primitives import padding as crypto_padding
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
except ImportError:
    crypto_padding = None
    Cipher = algorithms = modes = None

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
_HEADER_CTRL_RE = re.compile(r'[\x00-\x1f\x7f]')
_HEADER_KEY_RE = re.compile(r"^[A-Za-z0-9!#$%&'*+.^_`|~-]+$")
MAX_SEGMENT_FETCH_BYTES = 16 * 1024 * 1024
PNG_MAGIC = b'\x89PNG'
PNG_IEND = b'IEND'
TS_SYNC_BYTE = 0x47
TS_PACKET_SIZE = 188
IMAGE_TS_SCAN_WINDOW = 65536


def sanitize_headers(raw_headers):
    clean = {'User-Agent': DEFAULT_USER_AGENT}
    if not isinstance(raw_headers, dict):
        return clean
    for key, value in raw_headers.items():
        if not isinstance(key, str) or not isinstance(value, str):
            continue
        if _HEADER_CTRL_RE.search(key):
            continue
        clean_key = key.strip()
        if not clean_key or not _HEADER_KEY_RE.match(clean_key):
            continue
        if clean_key.lower() in FORBIDDEN_HEADERS:
            continue
        safe_val = _HEADER_CTRL_RE.sub('', value).strip()
        if safe_val:
            clean[clean_key] = safe_val
    return clean


def _is_blocked_ip(ip_obj):
    if isinstance(ip_obj, ipaddress.IPv6Address) and ip_obj.ipv4_mapped is not None:
        ip_obj = ip_obj.ipv4_mapped
    return (
        ip_obj.is_multicast
        or ip_obj.is_private
        or ip_obj.is_loopback
        or ip_obj.is_link_local
        or ip_obj.is_reserved
        or ip_obj.is_unspecified
        or not ip_obj.is_global
    )


def assert_safe_url(raw_url):
    if not isinstance(raw_url, str) or not raw_url.strip():
        raise ValueError('Empty stream URL')
    parsed = urllib.parse.urlparse(raw_url.strip())
    if parsed.scheme not in ('http', 'https') or not parsed.hostname:
        raise ValueError('Only HTTP and HTTPS stream URLs are permitted')
    if parsed.username or parsed.password:
        raise ValueError('URL credentials are not permitted')

    hostname = parsed.hostname.lower()
    if (
        hostname in BLOCKED_HOSTNAMES
        or hostname.endswith('.localhost')
        or hostname.endswith('.local')
        or hostname.endswith('.internal')
    ):
        raise ValueError(f'Blocked hostname: {hostname}')

    port = parsed.port or (443 if parsed.scheme == 'https' else 80)
    try:
        ip_literal = ipaddress.ip_address(hostname)
    except ValueError:
        ip_literal = None

    if ip_literal is not None:
        if _is_blocked_ip(ip_literal):
            raise ValueError(f'Blocked non-public address {hostname}')
        return parsed.geturl()

    try:
        addr_infos = socket.getaddrinfo(hostname, port, type=socket.SOCK_STREAM)
    except OSError as exc:
        raise ValueError(f'DNS resolution failed for {hostname}: {exc}') from exc

    if not addr_infos:
        raise ValueError(f'No addresses resolved for {hostname}')

    for _, _, _, _, sockaddr in addr_infos:
        ip_str = sockaddr[0].split('%', 1)[0]
        if _is_blocked_ip(ipaddress.ip_address(ip_str)):
            raise ValueError(f'Blocked non-public address {ip_str} for {hostname}')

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
        'maxsize': 6,
        'cert_reqs': 'CERT_REQUIRED',
        'retries': False,
    }
    if certifi is not None:
        _pool_kwargs['ca_certs'] = certifi.where()
    _HTTP_POOL = urllib3.PoolManager(**_pool_kwargs)
    _RETRY_ERRORS = (
        urllib3.exceptions.HTTPError,
        http.client.HTTPException,
        urllib.error.URLError,
        TimeoutError,
        ConnectionError,
        OSError,
    )
else:
    _HTTP_POOL = None
    _RETRY_ERRORS = (
        http.client.HTTPException,
        urllib.error.URLError,
        TimeoutError,
        ConnectionError,
        OSError,
    )


def safe_fetch_bytes(raw_url, headers, timeout_sec=15.0, retries=2, byterange=None, max_bytes=MAX_SEGMENT_FETCH_BYTES):
    validated = assert_safe_url(raw_url)
    req_headers = dict(headers)
    if byterange is not None:
        req_headers['Range'] = f'bytes={byterange[0]}-{byterange[1]}'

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
                                    'Redirect failed',
                                    resp.headers,
                                    None,
                                )
                            current_url = assert_safe_url(urllib.parse.urljoin(current_url, location))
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
                            if total > max_bytes:
                                raise ValueError('Segment exceeds size limit')
                            chunks.append(chunk)
                        return b''.join(chunks), current_url
                    finally:
                        resp.release_conn()
                raise ValueError('Too many redirects')

            req = urllib.request.Request(validated, headers=req_headers)
            with _OPENER.open(req, timeout=timeout_sec) as resp:
                data = resp.read(max_bytes + 1)
                if len(data) > max_bytes:
                    raise ValueError('Segment exceeds size limit')
                return data, resp.geturl()
        except urllib.error.HTTPError as exc:
            last_exc = exc
            if (exc.code != 429 and not (500 <= exc.code < 600)) or attempt >= retries - 1:
                raise
            time.sleep(0.3 * (attempt + 1))
        except _RETRY_ERRORS as exc:
            last_exc = exc
            if attempt < retries - 1:
                time.sleep(0.3 * (attempt + 1))
    raise last_exc


def _read_prefix_from_urllib3(resp, max_bytes):
    if max_bytes <= 0:
        return b''
    chunks = []
    total = 0
    for chunk in resp.stream(min(max_bytes, 4096)):
        if not chunk:
            continue
        need = max_bytes - total
        if len(chunk) >= need:
            chunks.append(chunk[:need])
            break
        chunks.append(chunk)
        total += len(chunk)
    return b''.join(chunks)


def _safe_probe_request(validated_url, method, req_headers, timeout_sec, sniff_bytes):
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
                            'Redirect failed',
                            resp.headers,
                            None,
                        )
                    current_url = assert_safe_url(urllib.parse.urljoin(current_url, location))
                    continue
                content_type = resp.headers.get('Content-Type') or ''
                prefix = b''
                if sniff_bytes > 0 and resp.status < 400:
                    prefix = _read_prefix_from_urllib3(resp, sniff_bytes)
                return resp.status, current_url, content_type, prefix
            finally:
                resp.close()
                resp.release_conn()
        raise ValueError('Too many redirects')

    req = urllib.request.Request(validated_url, headers=req_headers, method=method)
    try:
        with _OPENER.open(req, timeout=timeout_sec) as resp:
            final_url = assert_safe_url(resp.geturl())
            content_type = resp.headers.get('Content-Type') or ''
            prefix = resp.read(sniff_bytes) if sniff_bytes > 0 else b''
            return getattr(resp, 'status', 200), final_url, content_type, prefix
    except urllib.error.HTTPError as exc:
        final_url = assert_safe_url(exc.geturl() or validated_url)
        content_type = exc.headers.get('Content-Type') if exc.headers else ''
        return exc.code, final_url, content_type or '', b''


def resolve_safe_stream_url(raw_url, headers, timeout_sec=12.0, sniff_bytes=0):
    validated = assert_safe_url(raw_url)
    if sniff_bytes > 0:
        range_headers = dict(headers)
        range_headers['Range'] = f'bytes=0-{sniff_bytes - 1}'
        status, final_url, content_type, prefix = _safe_probe_request(
            validated, 'GET', range_headers, timeout_sec, sniff_bytes
        )
        if status in (400, 416, 501):
            status, final_url, content_type, prefix = _safe_probe_request(
                validated, 'GET', dict(headers), timeout_sec, sniff_bytes
            )
        return final_url, content_type, prefix

    try:
        status, final_url, content_type, _ = _safe_probe_request(
            validated, 'HEAD', dict(headers), timeout_sec, 0
        )
        if status not in (400, 403, 405, 501):
            return final_url, content_type, b''
    except _RETRY_ERRORS:
        pass

    range_headers = dict(headers)
    range_headers['Range'] = 'bytes=0-0'
    _, final_url, content_type, _ = _safe_probe_request(
        validated, 'GET', range_headers, timeout_sec, 0
    )
    return final_url, content_type, b''


def detect_hls_stream(raw_url, headers, timeout_sec=12.0):
    validated_url = assert_safe_url(raw_url)
    if validated_url.split('?', 1)[0].lower().endswith('.m3u8'):
        return True, validated_url
    final_url, content_type, prefix = resolve_safe_stream_url(
        validated_url, headers, timeout_sec=timeout_sec, sniff_bytes=1024
    )
    final_path_is_m3u8 = final_url.split('?', 1)[0].lower().endswith('.m3u8')
    lower_ct = (content_type or '').split(';', 1)[0].strip().lower()
    ct_is_hls = (
        'mpegurl' in lower_ct
        or lower_ct in ('application/x-mpegurl', 'application/vnd.apple.mpegurl')
    )
    prefix_text = prefix.decode('utf-8', 'ignore').lstrip('\ufeff \t\r\n')
    content_is_hls = prefix_text.startswith('#EXTM3U')
    return (final_path_is_m3u8 or ct_is_hls or content_is_hls), final_url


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
    if Cipher is None or crypto_padding is None:
        raise RuntimeError('cryptography package is required for AES-128 HLS streams')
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


def parse_hls_video_segments(stream_url, headers):
    raw_bytes, final_url = safe_fetch_bytes(stream_url, headers, max_bytes=4 * 1024 * 1024)
    text = raw_bytes.decode('utf-8', 'ignore')
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    if not lines or not lines[0].startswith('#EXTM3U'):
        return None, 0.0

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
            raw_bytes, final_url = safe_fetch_bytes(variant_url, headers, max_bytes=4 * 1024 * 1024)
            text = raw_bytes.decode('utf-8', 'ignore')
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
                active_key = {
                    'method': 'AES-128',
                    'uri': urllib.parse.urljoin(final_url, attrs['URI']),
                    'iv': attrs.get('IV'),
                }
            else:
                raise ValueError(f'Unsupported HLS encryption method: {method}')
        elif line.startswith('#EXT-X-MAP:'):
            attrs = parse_attributes(line.split(':', 1)[1])
            if attrs.get('URI'):
                init_range = None
                if attrs.get('BYTERANGE'):
                    try:
                        init_range, _ = parse_byterange(attrs['BYTERANGE'], 0)
                    except ValueError:
                        init_range = None
                active_init = {
                    'url': urllib.parse.urljoin(final_url, attrs['URI']),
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


def select_segments_for_interval(segments, interval_sec, max_tiles):
    if not segments:
        return []
    total_dur = max(0.0, float(segments[-1]['end']))
    effective_interval = max(2.0, float(interval_sec))
    if total_dur > 0 and (total_dur / effective_interval) > max_tiles:
        effective_interval = math.ceil(total_dur / max_tiles)

    chosen = []
    seen_seqs = set()
    target = 0.0
    seg_idx = 0
    while len(chosen) < max_tiles and target < max(total_dur, 0.1):
        while seg_idx + 1 < len(segments) and segments[seg_idx]['end'] <= target:
            seg_idx += 1
        seg = segments[seg_idx]
        if seg['seq'] not in seen_seqs:
            seen_seqs.add(seg['seq'])
            chosen.append((target, seg))
        target += effective_interval
    return chosen


def _resample_filter():
    if hasattr(Image, 'Resampling'):
        return Image.Resampling.LANCZOS
    return Image.LANCZOS


def decode_first_keyframe_image(raw_bytes, tile_width, tile_height):
    cleaned = strip_disguised_image_prefix(raw_bytes)
    for skip_mode in ('NONKEY', 'DEFAULT'):
        try:
            with av.open(io.BytesIO(cleaned)) as container:
                if not container.streams.video:
                    return None
                vstream = container.streams.video[0]
                vstream.codec_context.skip_frame = skip_mode
                for frame in container.decode(vstream):
                    img = frame.to_image().convert('RGB')
                    return img.resize((tile_width, tile_height), _resample_filter())
        except Exception:
            continue
    return None


def extract_hls_tiles(stream_url, headers, interval_sec, tile_width, tile_height, max_tiles):
    segments, total_duration = parse_hls_video_segments(stream_url, headers)
    if segments is None:
        return None, 0.0
    if not segments:
        raise ValueError('No playable video segments found in HLS playlist')

    selected = select_segments_for_interval(segments, interval_sec, max_tiles)
    if not selected:
        return [], total_duration

    key_cache = {}
    init_cache = {}
    key_cache_lock = threading.Lock()
    init_cache_lock = threading.Lock()

    def get_key_bytes(key_info):
        uri = key_info['uri']
        with key_cache_lock:
            if uri not in key_cache:
                key_cache[uri] = safe_fetch_bytes(uri, headers, timeout_sec=10.0, max_bytes=4096)[0]
            return key_cache[uri]

    def get_init_bytes(init_info):
        init_key = (init_info['url'], init_info.get('byterange'))
        with init_cache_lock:
            if init_key not in init_cache:
                fetched, _ = safe_fetch_bytes(
                    init_info['url'],
                    headers,
                    timeout_sec=12.0,
                    byterange=init_info.get('byterange'),
                    max_bytes=4 * 1024 * 1024,
                )
                if init_info.get('key') and init_info['key'].get('method') == 'AES-128':
                    k_bytes = get_key_bytes(init_info['key'])
                    iv_bytes = parse_iv(init_info['key'].get('iv'), 0)
                    fetched = decrypt_aes128(fetched, k_bytes, iv_bytes)
                init_cache[init_key] = fetched
            return init_cache[init_key]

    def fetch_tile(entry):
        target_ts, seg = entry
        try:
            raw_bytes, _ = safe_fetch_bytes(
                seg['url'],
                headers,
                timeout_sec=15.0,
                byterange=seg.get('byterange'),
            )
            key_info = seg.get('key')
            if key_info and key_info.get('method') == 'AES-128':
                key_bytes = get_key_bytes(key_info)
                iv_bytes = parse_iv(key_info.get('iv'), seg['seq'])
                raw_bytes = decrypt_aes128(raw_bytes, key_bytes, iv_bytes)
            if seg.get('init'):
                raw_bytes = get_init_bytes(seg['init']) + raw_bytes
            img = decode_first_keyframe_image(raw_bytes, tile_width, tile_height)
            if img is None:
                return None
            return {
                'start': float(seg['start']),
                'end': float(seg['end']),
                'target': float(target_ts),
                'image': img,
            }
        except Exception:
            return None

    tiles = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        for res in pool.map(fetch_tile, selected):
            if res is not None:
                tiles.append(res)

    tiles.sort(key=lambda item: item['start'])
    return tiles, total_duration


def extract_direct_media_tiles(stream_url, headers, interval_sec, tile_width, tile_height, max_tiles):
    resolved_url, _, _ = resolve_safe_stream_url(stream_url, headers, timeout_sec=12.0, sniff_bytes=0)
    validated_url = assert_safe_url(resolved_url)
    header_blob = ''.join(f'{k}: {v}\r\n' for k, v in headers.items())
    open_opts = {
        'rw_timeout': '15000000',
        'headers': header_blob,
        'follow_redirects': '0',
    }

    tiles = []
    total_duration = 0.0
    with av.open(validated_url, options=open_opts) as container:
        if not container.streams.video:
            raise ValueError('No video stream found in media')
        vstream = container.streams.video[0]
        vstream.codec_context.skip_frame = 'NONKEY'
        if container.duration:
            total_duration = float(container.duration / av.time_base)
        elif vstream.duration and vstream.time_base:
            total_duration = float(vstream.duration * vstream.time_base)

        effective_interval = max(2.0, float(interval_sec))
        if total_duration > 0 and (total_duration / effective_interval) > max_tiles:
            effective_interval = math.ceil(total_duration / max_tiles)

        sample_points = []
        if total_duration > 0:
            t = 0.0
            while t < total_duration and len(sample_points) < max_tiles:
                sample_points.append(t)
                t += effective_interval
        else:
            sample_points = [0.0]

        for target_ts in sample_points:
            try:
                if target_ts > 0.0:
                    container.seek(int(target_ts * av.time_base), backward=True, any_frame=False)
                for frame in container.decode(vstream):
                    img = frame.to_image().convert('RGB').resize(
                        (tile_width, tile_height),
                        _resample_filter(),
                    )
                    frame_ts = target_ts
                    if frame.pts is not None and vstream.time_base is not None:
                        pts_sec = float(frame.pts * vstream.time_base)
                        if pts_sec >= 0.0:
                            frame_ts = pts_sec
                    tiles.append({
                        'start': target_ts,
                        'end': min(total_duration, target_ts + effective_interval)
                        if total_duration > 0
                        else target_ts + effective_interval,
                        'target': frame_ts,
                        'image': img,
                    })
                    break
            except Exception:
                continue

    return tiles, total_duration


def format_vtt_timestamp(total_seconds):
    safe_ms = max(0, int(round(float(total_seconds or 0.0) * 1000)))
    hours = safe_ms // 3600000
    minutes = (safe_ms % 3600000) // 60000
    seconds = (safe_ms % 60000) // 1000
    millis = safe_ms % 1000
    return f'{hours:02d}:{minutes:02d}:{seconds:02d}.{millis:03d}'


def write_sprite_sheets_and_vtt(
    tiles,
    output_dir,
    tile_width,
    tile_height,
    cols,
    rows,
    total_duration,
    interval_sec,
):
    os.makedirs(output_dir, exist_ok=True)
    tiles_per_sheet = max(1, cols * rows)
    sheet_count = math.ceil(len(tiles) / tiles_per_sheet)
    vtt_blocks = []

    for sheet_idx in range(sheet_count):
        batch = tiles[sheet_idx * tiles_per_sheet:(sheet_idx + 1) * tiles_per_sheet]
        actual_rows = min(rows, math.ceil(len(batch) / cols))
        sheet_img = Image.new('RGB', (cols * tile_width, actual_rows * tile_height), (0, 0, 0))
        sheet_filename = f'sheet-{sheet_idx}.webp'

        for local_idx, tile in enumerate(batch):
            global_idx = sheet_idx * tiles_per_sheet + local_idx
            col = local_idx % cols
            row = local_idx // cols
            x = col * tile_width
            y = row * tile_height
            sheet_img.paste(tile['image'], (x, y))

            cue_start = float(tile['start'])
            if global_idx + 1 < len(tiles):
                cue_end = max(cue_start + 0.5, float(tiles[global_idx + 1]['start']))
            else:
                fallback_end = max(float(total_duration or 0.0), cue_start + float(interval_sec))
                cue_end = max(cue_start + 0.5, fallback_end)

            vtt_blocks.append(
                f'{format_vtt_timestamp(cue_start)} --> {format_vtt_timestamp(cue_end)}\n'
                f'{sheet_filename}#xywh={x},{y},{tile_width},{tile_height}'
            )

        sheet_path = os.path.join(output_dir, sheet_filename)
        tmp_sheet = f'{sheet_path}.{os.getpid()}.tmp'
        sheet_img.save(tmp_sheet, format='WEBP', quality=72, method=4)
        os.replace(tmp_sheet, sheet_path)

    vtt_text = 'WEBVTT\n\n' + '\n\n'.join(vtt_blocks) + '\n'
    vtt_path = os.path.join(output_dir, 'storyboard.vtt')
    tmp_vtt = f'{vtt_path}.{os.getpid()}.tmp'
    with open(tmp_vtt, 'w', encoding='utf-8') as f:
        f.write(vtt_text)
    os.replace(tmp_vtt, vtt_path)

    meta_payload = {
        'sheetCount': sheet_count,
        'tileCount': len(tiles),
        'intervalSeconds': float(interval_sec),
        'tileWidth': int(tile_width),
        'tileHeight': int(tile_height),
        'cols': int(cols),
        'rows': int(rows),
        'durationSeconds': round(float(total_duration or 0.0), 3),
        'updatedAt': int(time.time() * 1000),
    }
    meta_path = os.path.join(output_dir, 'meta.json')
    tmp_meta = f'{meta_path}.{os.getpid()}.tmp'
    with open(tmp_meta, 'w', encoding='utf-8') as f:
        json.dump(meta_payload, f)
    os.replace(tmp_meta, meta_path)

    return meta_payload


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description='Generate WebVTT trickplay storyboard sprites')
    parser.add_argument('--stream-url', required=True)
    parser.add_argument('--output-dir', required=True)
    parser.add_argument('--interval', type=float, default=10.0)
    parser.add_argument('--tile-width', type=int, default=160)
    parser.add_argument('--tile-height', type=int, default=90)
    parser.add_argument('--cols', type=int, default=10)
    parser.add_argument('--rows', type=int, default=10)
    parser.add_argument('--max-tiles', type=int, default=180)
    parser.add_argument('--headers-json', default='')
    return parser.parse_args(argv)


def main(argv=None):
    if _MISSING_DEPS:
        print(json.dumps({
            'ok': False,
            'error': f"Missing Python trickplay dependencies: {', '.join(_MISSING_DEPS)}",
        }))
        return 1

    args = parse_args(argv)
    interval_sec = max(2.0, min(60.0, float(args.interval or 10.0)))
    tile_width = max(64, min(320, int(args.tile_width or 160)))
    tile_height = max(36, min(180, int(args.tile_height or 90)))
    cols = max(1, min(20, int(args.cols or 10)))
    rows = max(1, min(20, int(args.rows or 10)))
    max_tiles = max(1, min(600, int(args.max_tiles or 180)))

    raw_headers = {}
    if args.headers_json:
        try:
            parsed_headers = json.loads(args.headers_json)
            if isinstance(parsed_headers, dict):
                raw_headers = parsed_headers
        except Exception:
            raw_headers = {}
    headers = sanitize_headers(raw_headers)

    stream_url = str(args.stream_url or '').strip()
    is_hls, resolved_url = detect_hls_stream(stream_url, headers)

    tiles = None
    total_duration = 0.0
    if is_hls:
        tiles, total_duration = extract_hls_tiles(
            resolved_url,
            headers,
            interval_sec,
            tile_width,
            tile_height,
            max_tiles,
        )

    if tiles is None:
        tiles, total_duration = extract_direct_media_tiles(
            resolved_url,
            headers,
            interval_sec,
            tile_width,
            tile_height,
            max_tiles,
        )

    if not tiles:
        print(json.dumps({'ok': False, 'error': 'Unable to extract video keyframes for storyboard'}))
        return 1

    meta = write_sprite_sheets_and_vtt(
        tiles,
        args.output_dir,
        tile_width,
        tile_height,
        cols,
        rows,
        total_duration,
        interval_sec,
    )
    print(json.dumps({'ok': True, **meta}))
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception as exc:
        print(json.dumps({'ok': False, 'error': str(exc)}))
        sys.exit(1)
