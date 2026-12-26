part of 'account_screen.dart';

extension _AccountProfilesSection on _AccountScreenState {
  Future<void> _onSelectViewerProfile(ViewerProfile target) async {
    final active = _viewModel.activeViewerProfile;
    if (active?.id == target.id) return;

    String? pin;
    if (target.hasPin) {
      pin = await _promptPinDialog(
        title: 'Nhập mã PIN hồ sơ',
        subtitle: 'Nhập mã PIN 4 chữ số để mở hồ sơ "${target.name}".',
      );
      if (pin == null || !mounted) return;
    } else if ((active?.isKids ?? false) &&
        !target.isKids &&
        _viewModel.hasKidsPin) {
      pin = await _promptPinDialog(
        title: 'Nhập mã PIN phụ huynh',
        subtitle: 'Cần xác thực mã PIN để thoát khỏi chế độ trẻ em.',
      );
      if (pin == null || !mounted) return;
    }

    final error = await _viewModel.switchViewerProfile(target.id, pin: pin);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(error ?? 'Đã chuyển sang hồ sơ "${target.name}".'),
      ),
    );
  }

  Future<void> _confirmAndDeleteViewerProfile(ViewerProfile target) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Xóa hồ sơ "${target.name}"?'),
        content: const Text(
          'Toàn bộ lịch sử xem, danh sách theo dõi và khoảnh khắc đã ghim của hồ sơ này sẽ bị xóa vĩnh viễn.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            child: const Text('Xóa hồ sơ'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    String? profilePin;
    String? kidsPin;
    if (target.hasPin) {
      profilePin = await _promptPinDialog(
        title: 'Nhập mã PIN hồ sơ',
        subtitle:
            'Nhập mã PIN 4 chữ số của hồ sơ "${target.name}" để xác nhận xóa.',
      );
      if (profilePin == null || !mounted) return;
    }

    final isInKidsMode = _viewModel.activeViewerProfile?.isKids ?? false;
    if (isInKidsMode && _viewModel.hasKidsPin) {
      kidsPin = await _promptPinDialog(
        title: 'Nhập mã PIN phụ huynh',
        subtitle:
            'Cần xác thực mã PIN phụ huynh để xóa hồ sơ khi đang ở chế độ trẻ em.',
      );
      if (kidsPin == null || !mounted) return;
    }

    final err = await _viewModel.deleteViewerProfile(
      target.id,
      pin: profilePin,
      kidsPin: kidsPin,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(err ?? 'Đã xóa hồ sơ "${target.name}".'),
      ),
    );
  }

  String _maturityLabel(String maturity) {
    switch (maturity) {
      case ViewerProfile.maturityKids:
        return 'Trẻ em';
      case ViewerProfile.maturityTeen:
        return 'Thiếu niên';
      default:
        return 'Người lớn';
    }
  }

  Widget _buildViewerProfilesCard() {
    if (widget.profileRepository == null) {
      return const SizedBox.shrink();
    }
    final profiles = _viewModel.viewerProfiles;
    final active = _viewModel.activeViewerProfile;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Hồ sơ người xem',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                TextButton.icon(
                  onPressed: _openManageKidsPinDialog,
                  icon: Icon(
                    _viewModel.hasKidsPin
                        ? Icons.lock_outline
                        : Icons.lock_open_outlined,
                    size: 18,
                  ),
                  label: Text(
                    _viewModel.hasKidsPin ? 'Đã đặt PIN' : 'Đặt PIN trẻ em',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final p in profiles)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      InputChip(
                        selected: active?.id == p.id,
                        avatar: CircleAvatar(
                          backgroundColor: Color(p.avatarColorHex),
                          child: Icon(
                            p.isKids ? Icons.child_care : Icons.person,
                            size: 14,
                            color: Colors.black,
                          ),
                        ),
                        label: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              p.isKids
                                  ? '${p.name} (Trẻ em)'
                                  : p.maxMaturity == ViewerProfile.maturityTeen
                                      ? '${p.name} (Thiếu niên)'
                                      : p.name,
                              style: TextStyle(
                                fontWeight: active?.id == p.id
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                            ),
                            if (p.hasPin) ...[
                              const SizedBox(width: 4),
                              const Icon(Icons.lock_outline, size: 13),
                            ],
                          ],
                        ),
                        onPressed: () => _onSelectViewerProfile(p),
                        onDeleted: p.id == ViewerProfile.defaultProfileId
                            ? null
                            : () => _confirmAndDeleteViewerProfile(p),
                      ),
                      IconButton(
                        tooltip: 'Chỉnh sửa hồ sơ ${p.name}',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.edit_outlined, size: 17),
                        onPressed: () => _openEditViewerProfileDialog(p),
                      ),
                    ],
                  ),
                ActionChip(
                  avatar: const Icon(Icons.add, size: 18),
                  label: const Text('Thêm hồ sơ'),
                  onPressed: _openCreateViewerProfileDialog,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
