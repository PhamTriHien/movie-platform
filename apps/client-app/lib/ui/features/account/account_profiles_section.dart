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
                            : () async {
                                String? pin;
                                if ((active?.isKids ?? false) &&
                                    _viewModel.hasKidsPin) {
                                  pin = await _promptPinDialog(
                                    title: 'Nhập mã PIN phụ huynh',
                                    subtitle: 'Cần xác thực để xóa hồ sơ.',
                                  );
                                  if (pin == null) return;
                                }
                                final err = await _viewModel.deleteViewerProfile(
                                  p.id,
                                  pin: pin,
                                );
                                if (mounted && err != null) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text(err)),
                                  );
                                }
                              },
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
