import 'package:flutter/material.dart';

import '../../../domain/models/playback_models.dart';
import '../../core/app_theme.dart';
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
  List<OnlineDevice> _devices = const <OnlineDevice>[];
  bool _loading = true;
  String? _error;
  String? _sendingDeviceId;
  String? _feedbackMessage;
  bool _feedbackIsError = false;

  @override
  void initState() {
    super.initState();
    _loadDevices();
  }

  Future<void> _loadDevices() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.viewModel.listHandoffTargetDevices();
      if (!mounted) return;
      setState(() {
        _devices = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = formatUserError(e);
        _loading = false;
      });
    }
  }

  Future<void> _sendToDevice(OnlineDevice device) async {
    if (_sendingDeviceId != null) return;
    setState(() {
      _sendingDeviceId = device.deviceId;
      _feedbackMessage = null;
      _feedbackIsError = false;
    });
    try {
      final result = await widget.viewModel.handoffPlaybackToDevice(device);
      if (!mounted) return;
      if (result.delivered) {
        setState(() {
          _sendingDeviceId = null;
          _feedbackMessage = 'Đã chuyển phát sang ${device.deviceName}.';
          _feedbackIsError = false;
        });
        await Future<void>.delayed(const Duration(milliseconds: 550));
        if (mounted) {
          Navigator.of(context).pop();
        }
      } else {
        setState(() {
          _sendingDeviceId = null;
          _feedbackMessage =
              'Thiết bị ${device.deviceName} hiện đang ngoại tuyến, chưa thể nhận phát ngay.';
          _feedbackIsError = true;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sendingDeviceId = null;
        _feedbackMessage = formatUserError(e);
        _feedbackIsError = true;
      });
    }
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
    final vm = widget.viewModel;
    final title = vm.handoffPreviewTitle;
    final subtitle = vm.handoffPreviewSubtitle;
    final posSec = vm.playerSnapshot.position.inSeconds;

    return SafeArea(
      top: false,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 520),
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppTheme.borderHighlight),
        ),
        child: Column(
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
                      'Chuyển phát sang thiết bị khác',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Làm mới danh sách',
                    onPressed: _loading ? null : _loadDevices,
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
            if (_feedbackMessage != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: _feedbackIsError
                        ? const Color(0x2AEF4444)
                        : const Color(0x2A22C55E),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: _feedbackIsError
                          ? const Color(0x66EF4444)
                          : const Color(0x6622C55E),
                    ),
                  ),
                  child: Text(
                    _feedbackMessage!,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: _feedbackIsError
                          ? Colors.redAccent
                          : AppTheme.success,
                    ),
                  ),
                ),
              ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: _loading
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 34),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : _error != null
                      ? Padding(
                          padding: const EdgeInsets.fromLTRB(18, 16, 18, 22),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _error!,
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
                      : _devices.isEmpty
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
                              itemCount: _devices.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 6),
                              itemBuilder: (context, index) {
                                final device = _devices[index];
                                final isSending =
                                    _sendingDeviceId == device.deviceId;
                                return Material(
                                  color: colors.surfaceElevated,
                                  borderRadius: BorderRadius.circular(12),
                                  child: ListTile(
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                      side: const BorderSide(
                                        color: AppTheme.borderSubtle,
                                      ),
                                    ),
                                    leading: CircleAvatar(
                                      backgroundColor: device.isOnline
                                          ? colors.primary.withValues(alpha: 0.18)
                                          : Colors.white.withValues(alpha: 0.06),
                                      child: Icon(
                                        _platformIcon(device.platform),
                                        size: 20,
                                        color: device.isOnline
                                            ? colors.primary
                                            : AppTheme.textSecondary,
                                      ),
                                    ),
                                    title: Text(
                                      device.deviceName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                        color: AppTheme.textPrimary,
                                      ),
                                    ),
                                    subtitle: Row(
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
                                            fontSize: 12,
                                            color: AppTheme.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                    trailing: FilledButton.tonal(
                                      onPressed: _sendingDeviceId != null
                                          ? null
                                          : () => _sendToDevice(device),
                                      style: FilledButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                        ),
                                      ),
                                      child: isSending
                                          ? const SizedBox(
                                              width: 14,
                                              height: 14,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            )
                                          : const Text('Chuyển phát'),
                                    ),
                                  ),
                                );
                              },
                            ),
            ),
          ],
        ),
      ),
    );
  }
}
