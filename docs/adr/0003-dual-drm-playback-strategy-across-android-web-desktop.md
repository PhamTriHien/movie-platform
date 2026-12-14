---
status: accepted
---

# Dual DRM and Playback Strategy Across Android, Web, and Desktop

Android uses native AndroidX Media3 (`ExoPlayer` + `OfflineLicenseHelper`) and Web uses Shaka Player EME for hardware/browser Widevine DRM, while Flutter Desktop uses `media_kit` (`libmpv`) with short-lived Signed URLs and an AES-256-GCM loopback decrypting vault.

## Considered Options

- **Electron with Castlabs ECS everywhere on Desktop**: Supports Widevine CDM on Windows/macOS, but fragments the Flutter client and increases desktop runtime footprint.
- **Flutter Desktop with `media_kit` (`libmpv`) + Android Media3 + Web Shaka Player**: Keeps one Flutter codebase for Android and Desktop, preserves full Widevine online/offline support on Android and Web, and provides AES-256 encrypted offline playback on Desktop.

## Consequences

- Widevine-protected assets (`drm_protected = true`) play natively on Android and supported desktop browsers via Shaka EME, while Desktop native `libmpv` targets non-DRM HLS/DASH streams and encrypted local AES-256-GCM vaults.
- All three clients interact with a single unified `PlaybackSession` contract from `apps/api`, hiding platform player differences behind client adapters.
