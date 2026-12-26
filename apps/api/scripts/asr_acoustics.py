import math

try:
    import numpy as np
except ImportError:
    np = None

_SAMPLE_RATE = 16000
_MIN_F0_HZ = 65.0
_MAX_F0_HZ = 380.0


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

    def to_state(self):
        return {
            'version': 1,
            'max_speakers': self.max_speakers,
            'merge_threshold': self.merge_threshold,
            'clusters': [
                {
                    'id': str(cluster['id']),
                    'log_f0': round(float(cluster['log_f0']), 6),
                    'centroid': round(float(cluster['centroid']), 3),
                    'energy': round(float(cluster['energy']), 6),
                    'count': max(1, int(cluster['count'])),
                }
                for cluster in self.clusters
            ],
        }

    @classmethod
    def from_state(cls, state, max_speakers=6, merge_threshold=2.8):
        if not isinstance(state, dict):
            return cls(max_speakers=max_speakers, merge_threshold=merge_threshold)
        try:
            restored_max = max(1, int(state.get('max_speakers', max_speakers)))
        except (TypeError, ValueError):
            restored_max = max(1, int(max_speakers))
        try:
            restored_thresh = float(state.get('merge_threshold', merge_threshold))
        except (TypeError, ValueError):
            restored_thresh = float(merge_threshold)

        instance = cls(max_speakers=restored_max, merge_threshold=restored_thresh)
        raw_clusters = state.get('clusters')
        if isinstance(raw_clusters, list):
            for idx, item in enumerate(raw_clusters[:restored_max]):
                if not isinstance(item, dict):
                    continue
                try:
                    cid = str(item.get('id') or f'spk_{idx + 1}').strip() or f'spk_{idx + 1}'
                    log_f0 = float(item['log_f0'])
                    centroid = float(item.get('centroid', 1600.0))
                    energy = float(item.get('energy', 0.05))
                    count = max(1, int(item.get('count', 1)))
                except (KeyError, TypeError, ValueError):
                    continue
                if not (math.isfinite(log_f0) and math.isfinite(centroid) and math.isfinite(energy)):
                    continue
                instance.clusters.append({
                    'id': cid,
                    'log_f0': log_f0,
                    'centroid': centroid,
                    'energy': energy,
                    'count': count,
                })
        return instance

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


def detect_speech_intervals_vad(
    audio,
    sample_rate=_SAMPLE_RATE,
    frame_ms=30,
    hop_ms=15,
    min_speech_ms=180,
    min_silence_ms=260,
):
    if np is None or audio is None or getattr(audio, 'size', 0) == 0:
        return []
    frame_len = max(160, int(round(sample_rate * frame_ms / 1000.0)))
    hop_len = max(80, int(round(sample_rate * hop_ms / 1000.0)))
    if audio.size < frame_len:
        return []

    n_frames = 1 + (audio.size - frame_len) // hop_len
    if n_frames <= 0:
        return []

    rms = np.empty(n_frames, dtype=np.float32)
    zcr = np.empty(n_frames, dtype=np.float32)
    for i in range(n_frames):
        off = i * hop_len
        frame = audio[off:off + frame_len]
        rms[i] = math.sqrt(float(np.mean(frame * frame)) + 1e-12)
        signs = frame >= 0.0
        zcr[i] = float(np.count_nonzero(signs[1:] != signs[:-1])) / float(frame_len - 1)

    peak_rms = float(np.max(rms)) if rms.size else 0.0
    if peak_rms < 0.008:
        return []

    noise_floor = float(np.percentile(rms, 15))
    energy_thresh = max(0.012, noise_floor * 2.2, peak_rms * 0.14)
    speech_mask = (rms >= energy_thresh) & (zcr <= 0.42)

    min_speech_frames = max(1, int(round(min_speech_ms / float(hop_ms))))
    min_silence_frames = max(1, int(round(min_silence_ms / float(hop_ms))))

    intervals = []
    in_speech = False
    seg_start_idx = 0
    silence_run = 0

    for idx, is_speech in enumerate(speech_mask):
        if is_speech:
            if not in_speech:
                in_speech = True
                seg_start_idx = idx
            silence_run = 0
        elif in_speech:
            silence_run += 1
            if silence_run >= min_silence_frames:
                seg_end_idx = idx - silence_run
                if (seg_end_idx - seg_start_idx + 1) >= min_speech_frames:
                    start_sec = round(seg_start_idx * hop_len / float(sample_rate), 3)
                    end_sec = round((seg_end_idx * hop_len + frame_len) / float(sample_rate), 3)
                    intervals.append([start_sec, end_sec])
                in_speech = False
                silence_run = 0

    if in_speech:
        seg_end_idx = n_frames - 1 - silence_run
        if (seg_end_idx - seg_start_idx + 1) >= min_speech_frames:
            start_sec = round(seg_start_idx * hop_len / float(sample_rate), 3)
            end_sec = round((seg_end_idx * hop_len + frame_len) / float(sample_rate), 3)
            intervals.append([start_sec, end_sec])

    return intervals
