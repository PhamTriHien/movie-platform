import 'dart:async';

import 'package:flutter/material.dart';

import '../../../domain/models/playback_models.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/tv_focus_utils.dart';
import '../../core/user_error_formatter.dart';
import 'watch_view_model.dart';

Future<void> showWatchHandoffSheet(
  BuildContext context, {
  required WatchViewModel viewModel,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => WatchHandoffSheet(viewModel: viewModel),
  );
}

class WatchHandoffSheet extends StatefulWidget {
  const WatchHandoffSheet({
    super.key,
    required this.viewModel,
  });

  final WatchViewModel viewModel;

  @override
  State<WatchHandoffSheet> createState() => _WatchHandoffSheetState();
}

class _WatchHandoffSheetState extends State<WatchHandoffSheet> {
  String? _sendingDeviceId;
  double? _draggingSeekSeconds;
  double? _draggingVolumePercent;
  int _seekCommitToken = 0;
  int _volumeCommitToken = 0;

  WatchHandoffRemoteController get _remoteController =>
      widget.viewModel.handoffRemoteController;

  @override
  void initState() {
    super.initState();
    _loadDevices();
  }

  Future<void> _loadDevices() async {
    try {
      await _remoteController.loadDevices();
    } catch (_) {}
  }

  Future<void> _handoffToDevice(OnlineDevice device) async {
    if (_sendingDeviceId != null) return;
    setState(() => _sendingDeviceId = device.deviceId);
    _remoteController.setFeedback(null);
    try {
      final result = await widget.viewModel.handoffPlaybackToDevice(device);
      if (!mounted) return;
      setState(() {
        _sendingDeviceId = null;
        _draggingSeekSeconds = null;
        _draggingVolumePercent = null;
      });
      if (!result.delivered) {
        _remoteController.setFeedback(
          'Thiết bị ${device.deviceName} hiện đang ngoại tuyến, chưa thể nhận phát ngay.',
          isError: true,
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _sendingDeviceId = null);
      _remoteController.setFeedback(formatUserError(e), isError: true);
    }
  }

  void _openRemoteForDevice(OnlineDevice device) {
    _seekCommitToken += 1;
    _volumeCommitToken += 1;
    setState(() {
      _draggingSeekSeconds = null;
      _draggingVolumePercent = null;
    });
    _remoteController.selectRemoteTarget(device);
  }

  void _returnToDevicePicker() {
    _seekCommitToken += 1;
    _volumeCommitToken += 1;
    setState(() {
      _draggingSeekSeconds = null;
      _draggingVolumePercent = null;
    });
    _remoteController.clearRemoteTarget();
    _loadDevices();
  }

  Future<void> _sendRemoteCommand(String command, {num? value}) async {
    await _remoteController.sendRemoteCommand(command: command, value: value);
  }

  IconData _platformIcon(String platform) {
    final normalized = platform.trim().toLowerCase();
    if (normalized.contains('tv')) return Icons.tv_rounded;
    if (normalized.contains('android') || normalized.contains('ios')) {
      return Icons.phone_android_rounded;
    }
    if (normalized.contains('web')) return Icons.language_rounded;
    return Icons.laptop_rounded;
  }

  String _platformLabel(String platform) {
    final normalized = platform.trim().toLowerCase();
    if (normalized.contains('tv')) return 'TV';
    if (normalized.contains('android')) return 'Android';
    if (normalized.contains('ios')) return 'iOS';
    if (normalized.contains('windows')) return 'Windows';
    if (normalized.contains('macos')) return 'macOS';
    if (normalized.contains('linux')) return 'Linux';
    if (normalized.contains('web')) return 'Trình duyệt';
    return 'Thiết bị';
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);

    return SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: _remoteController,
        builder: (context, _) {
          final target = _remoteController.activeRemoteTarget;
          return Container(
            constraints: const BoxConstraints(maxWidth: 520),
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: AppTheme.borderHighlight),
            ),
            child: AnimatedSwitcher(
              duration: AppMotion.duration(context, AppMotion.fast),
              switchInCurve: AppMotion.easeOut,
              switchOutCurve: Curves.easeOut,
              child: target == null
                  ? _buildDevicePickerMode(context, colors)
                  : _buildRemoteControllerMode(context, colors, target),
            ),
          );
        },
      ),
    );
  }

  Widget _buildFeedbackBanner(String message, bool isError) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isError ? const Color(0x2AEF4444) : const Color(0x2A22C55E),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isError ? const Color(0x66EF4444) : const Color(0x6622C55E),
          ),
        ),
        child: Text(
          message,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: isError ? Colors.redAccent : AppTheme.success,
          ),
        ),
      ),
    );
  }

  Widget _buildDevicePickerMode(BuildContext context, AppThemeColors colors) {
    final vm = widget.viewModel;
    final title = vm.handoffPreviewTitle;
    final subtitle = vm.handoffPreviewSubtitle;
    final posSec = vm.playerSnapshot.position.inSeconds;
    final devices = _remoteController.devices;
    final loading = _remoteController.isLoadingDevices;
    final error = _remoteController.devicesError;
    final feedback = _remoteController.feedbackMessage;
    final feedbackIsError = _remoteController.feedbackIsError;

    return Column(
      key: const ValueKey('handoff-device-picker'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 10, 10),
          child: Row(
            children: [
              Icon(
                Icons.cast_connected_rounded,
                size: 20,
                color: colors.primary,
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Chuyển phát & Điều khiển từ xa',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Làm mới danh sách',
                onPressed: loading ? null : _loadDevices,
                icon: const Icon(Icons.refresh_rounded, size: 19),
              ),
              IconButton(
                tooltip: 'Đóng',
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded, size: 19),
              ),
            ],
          ),
        ),
        const Divider(height: 1, color: Colors.white12),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: colors.surfaceElevated,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.borderSubtle),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.play_circle_outline_rounded,
                  size: 18,
                  color: colors.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      if (subtitle != null && subtitle.isNotEmpty)
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  formatDurationShort(posSec),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: colors.primary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (feedback != null) _buildFeedbackBanner(feedback, feedbackIsError),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 360),
          child: loading && devices.isEmpty
              ? const Padding(
                  padding: EdgeInsets.symmetric(vertical: 34),
                  child: Center(child: CircularProgressIndicator()),
                )
              : error != null && devices.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(18, 16, 18, 22),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            error,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.redAccent,
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            onPressed: _loadDevices,
                            icon: const Icon(Icons.refresh_rounded, size: 16),
                            label: const Text('Thử lại'),
                          ),
                        ],
                      ),
                    )
                  : devices.isEmpty
                      ? const Padding(
                          padding: EdgeInsets.fromLTRB(20, 20, 20, 28),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.devices_other_rounded,
                                size: 36,
                                color: AppTheme.textSecondary,
                              ),
                              SizedBox(height: 10),
                              Text(
                                'Chưa tìm thấy thiết bị nào khác đang đăng nhập cùng tài khoản.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: AppTheme.textSecondary,
                                  height: 1.4,
                                ),
                              ),
                            ],
                          ),
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          padding: const EdgeInsets.fromLTRB(14, 2, 14, 16),
                          itemCount: devices.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (context, index) => _buildDeviceTile(
                            context,
                            colors,
                            devices[index],
                          ),
                        ),
        ),
      ],
    );
  }

  Widget _buildDeviceTile(
    BuildContext context,
    AppThemeColors colors,
    OnlineDevice device,
  ) {
    final isSending = _sendingDeviceId == device.deviceId;
    final liveState = _remoteController.playbackStateForDevice(device.deviceId);
    final liveTitle = liveState?.titleName?.trim();
    final liveEp = liveState?.episodeLabel?.trim();

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 19,
                backgroundColor: device.isOnline
                    ? colors.primary.withValues(alpha: 0.18)
                    : Colors.white.withValues(alpha: 0.06),
                child: Icon(
                  _platformIcon(device.platform),
                  size: 19,
                  color: device.isOnline
                      ? colors.primary
                      : AppTheme.textSecondary,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      device.deviceName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: device.isOnline
                                ? AppTheme.success
                                : AppTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${_platformLabel(device.platform)} · ${device.isOnline ? 'Trực tuyến' : 'Ngoại tuyến'}',
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (liveState != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.24),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.white10),
              ),
              child: Row(
                children: [
                  Icon(
                    liveState.isPlaying
                        ? Icons.play_arrow_rounded
                        : Icons.pause_rounded,
                    size: 15,
                    color: liveState.isPlaying
                        ? colors.primary
                        : AppTheme.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      [
                        if (liveTitle != null && liveTitle.isNotEmpty) liveTitle,
                        if (liveEp != null && liveEp.isNotEmpty) liveEp,
                      ].isNotEmpty
                          ? [
                              if (liveTitle != null && liveTitle.isNotEmpty)
                                liveTitle,
                              if (liveEp != null && liveEp.isNotEmpty) liveEp,
                            ].join(' · ')
                          : (liveState.isPlaying ? 'Đang phát' : 'Tạm dừng'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                  ),
                  if (liveState.positionSeconds > 0 ||
                      (liveState.durationSeconds ?? 0) > 0) ...[
                    const SizedBox(width: 8),
                    Text(
                      liveState.durationSeconds != null &&
                              liveState.durationSeconds! > 0
                          ? '${formatDurationShort(liveState.positionSeconds.round())} / ${formatDurationShort(liveState.durationSeconds!.round())}'
                          : formatDurationShort(
                              liveState.positionSeconds.round(),
                            ),
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppTheme.textSecondary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonalIcon(
                onPressed: (_sendingDeviceId != null || !device.isOnline)
                    ? null
                    : () => _handoffToDevice(device),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                icon: isSending
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.cast_connected_rounded, size: 16),
                label: const Text('Chuyển phát sang đây'),
              ),
              OutlinedButton.icon(
                onPressed: (_sendingDeviceId != null || !device.isOnline)
                    ? null
                    : () => _openRemoteForDevice(device),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                icon: const Icon(Icons.settings_remote_rounded, size: 16),
                label: const Text('Điều khiển'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRemoteControllerMode(
    BuildContext context,
    AppThemeColors colors,
    OnlineDevice target,
  ) {
    final liveState = _remoteController.activeTargetPlaybackState;
    final isPlaying = liveState?.isPlaying ?? false;
    final rawDuration = liveState?.durationSeconds ?? 0.0;
    final hasDuration = rawDuration > 0;
    final livePos = (liveState?.positionSeconds ?? 0.0).clamp(
      0.0,
      hasDuration ? rawDuration : double.infinity,
    );
    final effectivePos = (_draggingSeekSeconds ?? livePos).clamp(
      0.0,
      hasDuration ? rawDuration : double.infinity,
    );
    final liveVolume = (liveState?.volume ?? 100.0).clamp(0.0, 100.0);
    final effectiveVolume =
        (_draggingVolumePercent ?? liveVolume).clamp(0.0, 100.0);
    final feedback = _remoteController.feedbackMessage;
    final feedbackIsError = _remoteController.feedbackIsError;
    final titleText = (liveState?.titleName?.trim().isNotEmpty ?? false)
        ? liveState!.titleName!.trim()
        : 'Chưa có nội dung đang phát';
    final episodeText = liveState?.episodeLabel?.trim();

    return Column(
      key: ValueKey('handoff-remote-${target.deviceId}'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 12, 10, 10),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Đổi thiết bị',
                onPressed: _returnToDevicePicker,
                icon: const Icon(Icons.arrow_back_rounded, size: 20),
              ),
              Icon(
                _platformIcon(target.platform),
                size: 19,
                color: colors.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      target.deviceName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: target.isOnline
                                ? AppTheme.success
                                : AppTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          target.isOnline
                              ? 'Điều khiển từ xa · ${_platformLabel(target.platform)}'
                              : 'Ngoại tuyến · ${_platformLabel(target.platform)}',
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Đóng',
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded, size: 19),
              ),
            ],
          ),
        ),
        const Divider(height: 1, color: Colors.white12),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 10),
          child: Container(
            padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: colors.surfaceElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.borderSubtle),
            ),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    isPlaying
                        ? Icons.graphic_eq_rounded
                        : Icons.pause_circle_outline_rounded,
                    color: colors.primary,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        titleText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      if (episodeText != null && episodeText.isNotEmpty)
                        Text(
                          episodeText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: (isPlaying ? AppTheme.success : Colors.white24)
                        .withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    isPlaying ? 'Đang phát' : 'Tạm dừng',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: isPlaying
                          ? AppTheme.success
                          : AppTheme.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (feedback != null) _buildFeedbackBanner(feedback, feedbackIsError),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Column(
            children: [
              TvFriendlySlider(
                builder: (context, focusNode) => Slider(
                  focusNode: focusNode,
                  value: hasDuration ? effectivePos.toDouble() : 0.0,
                  min: 0.0,
                  max: hasDuration ? rawDuration : 1.0,
                  onChanged: hasDuration
                      ? (value) {
                          _seekCommitToken += 1;
                          setState(() => _draggingSeekSeconds = value);
                        }
                      : null,
                  onChangeEnd: hasDuration
                      ? (value) {
                          final targetSec = value.round();
                          final token = ++_seekCommitToken;
                          setState(
                            () => _draggingSeekSeconds = targetSec.toDouble(),
                          );
                          unawaited(
                            _sendRemoteCommand('seek', value: targetSec)
                                .whenComplete(() {
                              if (mounted && _seekCommitToken == token) {
                                setState(() => _draggingSeekSeconds = null);
                              }
                            }),
                          );
                        }
                      : null,
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      formatDurationShort(effectivePos.round()),
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.textPrimary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    Text(
                      formatDurationShort(rawDuration.round()),
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppTheme.textSecondary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              IconButton(
                tooltip: 'Tập trước',
                onPressed: () => _sendRemoteCommand('prev_episode'),
                icon: const Icon(Icons.skip_previous_rounded, size: 26),
              ),
              IconButton(
                tooltip: 'Tua lại 10 giây',
                onPressed: () =>
                    _sendRemoteCommand('seek_delta', value: -10),
                icon: const Icon(Icons.replay_10_rounded, size: 26),
              ),
              FilledButton(
                onPressed: () => _sendRemoteCommand(
                  isPlaying ? 'pause' : 'play',
                ),
                style: FilledButton.styleFrom(
                  shape: const CircleBorder(),
                  padding: const EdgeInsets.all(16),
                  backgroundColor: colors.primary,
                  foregroundColor: Colors.black,
                ),
                child: Icon(
                  isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: 30,
                ),
              ),
              IconButton(
                tooltip: 'Tua tới 10 giây',
                onPressed: () =>
                    _sendRemoteCommand('seek_delta', value: 10),
                icon: const Icon(Icons.forward_10_rounded, size: 26),
              ),
              IconButton(
                tooltip: 'Tập tiếp theo',
                onPressed: () => _sendRemoteCommand('next_episode'),
                icon: const Icon(Icons.skip_next_rounded, size: 26),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Row(
            children: [
              Icon(
                effectiveVolume <= 1
                    ? Icons.volume_off_rounded
                    : Icons.volume_up_rounded,
                size: 19,
                color: AppTheme.textSecondary,
              ),
              Expanded(
                child: TvFriendlySlider(
                  builder: (context, focusNode) => Slider(
                    focusNode: focusNode,
                    value: effectiveVolume,
                    min: 0,
                    max: 100,
                    divisions: 20,
                    onChanged: (value) {
                      _volumeCommitToken += 1;
                      setState(() => _draggingVolumePercent = value);
                    },
                    onChangeEnd: (value) {
                      final snapped = (value / 5).round() * 5;
                      final token = ++_volumeCommitToken;
                      setState(
                        () => _draggingVolumePercent = snapped.toDouble(),
                      );
                      unawaited(
                        _sendRemoteCommand('volume', value: snapped)
                            .whenComplete(() {
                          if (mounted && _volumeCommitToken == token) {
                            setState(() => _draggingVolumePercent = null);
                          }
                        }),
                      );
                    },
                  ),
                ),
              ),
              SizedBox(
                width: 38,
                child: Text(
                  '${effectiveVolume.round()}%',
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textSecondary,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _returnToDevicePicker,
                  icon: const Icon(Icons.devices_rounded, size: 17),
                  label: const Text('Đổi thiết bị'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _sendRemoteCommand('stop'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.redAccent,
                    side: BorderSide(
                      color: Colors.redAccent.withValues(alpha: 0.45),
                    ),
                  ),
                  icon: const Icon(Icons.stop_circle_outlined, size: 17),
                  label: const Text('Dừng phát'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
