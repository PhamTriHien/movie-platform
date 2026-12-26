part of 'account_screen.dart';

extension _AccountDevicesSection on _AccountScreenState {
  List<Widget> _buildDevicesSection() {
    final primary = Theme.of(context).colorScheme.primary;
    return [
      _AccountSectionTitle(
        title: 'Thiết bị đã đăng nhập (${_viewModel.devices.length})',
      ),
      const SizedBox(height: 10),
      for (final device in _viewModel.devices)
        Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: ListTile(
            leading: Icon(
              device.platform == 'android'
                  ? Icons.phone_android
                  : Icons.desktop_windows,
              color: device.deviceFingerprint == _viewModel.currentFingerprint
                  ? primary
                  : AppTheme.textSecondary,
            ),
            title: Text(
              device.deviceFingerprint == _viewModel.currentFingerprint
                  ? '${device.deviceName} (Thiết bị này)'
                  : device.deviceName,
            ),
            subtitle: Text(
              '${device.platform.toUpperCase()} · Hoạt động: ${device.lastActiveAt.toLocal().toString().split('.').first}',
              style: const TextStyle(color: AppTheme.textSecondary),
            ),
            trailing: device.isRevoked
                ? const Text(
                    'Đã thu hồi',
                    style: TextStyle(color: AppTheme.danger),
                  )
                : IconButton(
                    tooltip: 'Thu hồi thiết bị',
                    onPressed: () => _viewModel.revokeDevice(device.id),
                    icon: const Icon(Icons.link_off),
                  ),
          ),
        ),
    ];
  }
}

class _AccountSectionTitle extends StatelessWidget {
  const _AccountSectionTitle({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    return Row(
      children: [
        Container(
          width: 3,
          height: 18,
          decoration: BoxDecoration(
            color: colors.primary,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          title,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
        ),
      ],
    );
  }
}
