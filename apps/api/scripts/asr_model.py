import ctypes
import os
import re
import site
import sys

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

try:
    import numpy as np
except ImportError:
    np = None

try:
    from faster_whisper import WhisperModel
except ImportError:
    WhisperModel = None

try:
    from faster_whisper import BatchedInferencePipeline
except Exception:
    BatchedInferencePipeline = None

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


def resolve_device_and_compute(raw_device, raw_compute, probe_cuda_dlls=None):
    probe_fn = _probe_cuda_dlls if probe_cuda_dlls is None else probe_cuda_dlls
    dev = str(raw_device or 'auto').strip().lower() or 'auto'
    comp = str(raw_compute or 'int8').strip().lower() or 'int8'
    if dev == 'auto':
        has_cuda = False
        try:
            import ctranslate2
            has_cuda = ctranslate2.get_cuda_device_count() > 0 and probe_fn()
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
    if np is None:
        return
    segs, _ = model.transcribe(
        np.zeros(8000, dtype=np.float32),
        beam_size=1,
        vad_filter=False,
    )
    list(segs)


def _load_single_device_model(
    model_name,
    device,
    compute_type,
    cpu_threads,
    probe_cuda=False,
    whisper_model_cls=None,
):
    model_cls = WhisperModel if whisper_model_cls is None else whisper_model_cls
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
            model = model_cls(model_name, **kwargs)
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
    *,
    whisper_model_cls=None,
    probe_cuda_dlls=None,
    probe_cuda_free_vram_bytes=None,
):
    probe_dlls_fn = _probe_cuda_dlls if probe_cuda_dlls is None else probe_cuda_dlls
    probe_vram_fn = _probe_cuda_free_vram_bytes if probe_cuda_free_vram_bytes is None else probe_cuda_free_vram_bytes
    cpu_cap = min(6, max(2, (os.cpu_count() or 4) // 2))
    cpu_threads = min(cpu_cap, max(2, int(threads))) if threads else cpu_cap
    is_auto_model = _is_auto_model_spec(raw_model)
    is_auto_beam = _is_auto_beam_spec(raw_beam)

    device, compute_type = resolve_device_and_compute(
        raw_device,
        raw_compute,
        probe_cuda_dlls=probe_dlls_fn,
    )
    if device == 'cuda' and not probe_dlls_fn():
        device = 'cpu'
        compute_type = 'int8'

    model_name, beam_size = resolve_model_and_beam(raw_model, raw_beam, device)
    if device == 'cuda' and model_name == 'small':
        free_vram = probe_vram_fn()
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
                whisper_model_cls=whisper_model_cls,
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
        whisper_model_cls=whisper_model_cls,
    )
    return model, 'cpu', 'int8', model_name, beam_size, is_auto_model, is_auto_beam


def load_whisper_model(
    model_name,
    device,
    compute_type,
    threads,
    *,
    whisper_model_cls=None,
    probe_cuda_dlls=None,
    probe_cuda_free_vram_bytes=None,
):
    model, active_dev, active_comp, _, _, _, _ = resolve_and_load_whisper_model(
        model_name,
        None,
        device,
        compute_type,
        threads,
        whisper_model_cls=whisper_model_cls,
        probe_cuda_dlls=probe_cuda_dlls,
        probe_cuda_free_vram_bytes=probe_cuda_free_vram_bytes,
    )
    return model, active_dev, active_comp


def _get_or_create_batched_pipeline(state, batched_pipeline_cls=None):
    pipeline_cls = BatchedInferencePipeline if batched_pipeline_cls is None else batched_pipeline_cls
    if (
        state.get('device') != 'cuda'
        or state.get('batched_disabled')
        or pipeline_cls is None
        or state.get('model') is None
    ):
        return None
    cached = state.get('batched_pipeline')
    if cached is not None and state.get('batched_model_ref') is state.get('model'):
        return cached
    try:
        pipeline = pipeline_cls(model=state['model'])
        state['batched_pipeline'] = pipeline
        state['batched_model_ref'] = state['model']
        return pipeline
    except Exception:
        state['batched_pipeline'] = None
        state['batched_disabled'] = True
        return None
