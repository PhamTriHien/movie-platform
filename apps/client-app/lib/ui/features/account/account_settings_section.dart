part of 'account_screen.dart';

extension _AccountSettingsSection on _AccountScreenState {
  String _formatSyncTime(DateTime dt) {
    final local = dt.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    final dd = local.day.toString().padLeft(2, '0');
    final mo = local.month.toString().padLeft(2, '0');
    return '$hh:$mm · $dd/$mo/${local.year}';
  }

  Widget _buildCloudSyncCard() {
    if (!_viewModel.isSignedIn || widget.userSyncRepository == null) {
      return const SizedBox.shrink();
    }

    final colorScheme = Theme.of(context).colorScheme;
    final primary = colorScheme.primary;
    final isSyncing = _viewModel.isSyncing;
    final lastSyncedAt = _viewModel.lastSyncedAt;
    final hasError = _viewModel.lastSyncError != null;
    final mergedCoins = _viewModel.lastMergedCoins;

    final String statusText;
    if (isSyncing) {
      statusText = 'Đang đồng bộ dữ liệu tài khoản...';
    } else if (hasError) {
      statusText = 'Chưa thể đồng bộ lúc này. Dữ liệu trên máy vẫn được giữ.';
    } else if (lastSyncedAt != null) {
      statusText = 'Đồng bộ gần nhất: ${_formatSyncTime(lastSyncedAt)}';
    } else {
      statusText = 'Sẵn sàng đồng bộ hồ sơ, lịch sử xem và danh sách phim.';
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: primary.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                hasError
                    ? Icons.cloud_off_outlined
                    : (lastSyncedAt != null
                        ? Icons.cloud_done_outlined
                        : Icons.cloud_sync_outlined),
                color: hasError ? colorScheme.error : primary,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Đồng bộ đám mây',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    statusText,
                    style: TextStyle(
                      color: hasError
                          ? colorScheme.error
                          : AppTheme.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                  if (mergedCoins > 0) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Đã gộp +$mergedCoins Xu từ thiết bị vào tài khoản',
                      style: TextStyle(
                        color: primary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: isSyncing ? null : _viewModel.syncNow,
                    icon: const Icon(Icons.sync, size: 18),
                    label: Text(isSyncing ? 'Đang đồng bộ...' : 'Đồng bộ ngay'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAdminCard() {
    if (!_viewModel.isAdmin) {
      return const SizedBox.shrink();
    }
    final primary = Theme.of(context).colorScheme.primary;
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: primary.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            Icons.admin_panel_settings_outlined,
            color: primary,
          ),
        ),
        title: const Text(
          'Quản trị & Kiểm duyệt',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: const Text(
          'Kiểm duyệt đánh giá và theo dõi nguồn danh mục phim',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 13),
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push('/admin'),
      ),
    );
  }

  Widget _buildRewardsCard() {
    if (widget.coinRepository == null) {
      return const SizedBox.shrink();
    }
    final primary = Theme.of(context).colorScheme.primary;
    final balance = _viewModel.coinBalance;
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: primary.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            Icons.monetization_on_rounded,
            color: primary,
          ),
        ),
        title: Row(
          children: [
            const Expanded(
              child: Text(
                'Ví Xu & Đổi thưởng',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            if (balance != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: primary.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '$balance Xu',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: primary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
          ],
        ),
        subtitle: const Text(
          'Điểm danh hàng ngày, mở khóa tập phim và đổi ngày Premium',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 13),
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () async {
          await context.push('/rewards');
          if (mounted) {
            _viewModel.refreshCoinBalance();
          }
        },
      ),
    );
  }

  Widget _buildPlansCard() {
    final primary = Theme.of(context).colorScheme.primary;
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: primary.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            Icons.workspace_premium,
            color: primary,
          ),
        ),
        title: const Text(
          'Gói cước & Thanh toán',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: const Text(
          'Xem các gói nâng cấp, độ phân giải và giới hạn thiết bị',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 13),
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push('/plans'),
      ),
    );
  }

  Widget _buildSupportCard() {
    final primary = Theme.of(context).colorScheme.primary;
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: primary.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            Icons.support_agent_outlined,
            color: primary,
          ),
        ),
        title: const Text(
          'Hỗ trợ, Pháp lý & Bản quyền',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: const Text(
          'Gửi yêu cầu hỗ trợ, điều khoản sử dụng và khiếu nại bản quyền',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 13),
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push('/support'),
      ),
    );
  }

  Widget _buildAppearanceCard() {
    final s = _viewModel.settings;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Giao diện',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Nền đen OLED'),
              value: s.themeSurfaceMode == 'oled',
              onChanged: (value) => _viewModel.updateSettings(
                s.copyWith(themeSurfaceMode: value ? 'oled' : 'default'),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Ánh sáng nền rạp phim'),
              value: s.ambientCinemaGlow,
              onChanged: (value) => _viewModel.updateSettings(
                s.copyWith(ambientCinemaGlow: value),
              ),
            ),
            if (PlatformInfo.isWindows)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Thu gọn xuống khay hệ thống khi thu nhỏ'),
                value: s.minimizeToTray,
                onChanged: (value) => _viewModel.updateSettings(
                  s.copyWith(minimizeToTray: value),
                ),
              ),
            const SizedBox(height: 8),
            const Text(
              'Màu nhấn',
              style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final preset in AppTheme.accentPresets)
                  ChoiceChip(
                    avatar: CircleAvatar(
                      radius: 7,
                      backgroundColor: preset.primary,
                    ),
                    label: Text(preset.label),
                    selected: s.accentColorKey == preset.key,
                    onSelected: (_) => _viewModel.updateSettings(
                      s.copyWith(accentColorKey: preset.key),
                    ),
                  ),
              ],
            ),
            const Divider(height: 24),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Gu phim yêu thích',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        s.tasteGenres.isEmpty
                            ? 'Chưa chọn thể loại yêu thích cho mục Dành cho bạn.'
                            : s.tasteGenres
                                .map(HomeTastePicker.labelForSlug)
                                .join(', '),
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  onPressed: _openEditTasteGenresDialog,
                  icon: const Icon(Icons.auto_awesome_outlined, size: 17),
                  label: const Text('Chỉnh sửa gu phim'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOfflineDownloadSettingsCard() {
    final s = _viewModel.settings;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Tải ngoại tuyến',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Chất lượng tải xuống',
              style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final q in const ['auto', '480p', '720p', '1080p'])
                  ChoiceChip(
                    label: Text(q == 'auto' ? 'Tự động' : q),
                    selected: s.downloadQuality == q,
                    onSelected: (_) => _viewModel.updateSettings(
                      s.copyWith(downloadQuality: q),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Chỉ tải qua Wi-Fi'),
              value: s.downloadOnWifiOnly,
              onChanged: (value) => _viewModel.updateSettings(
                s.copyWith(downloadOnWifiOnly: value),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Tải thông minh (tự tải tập kế tiếp)'),
              value: s.smartDownloadsEnabled,
              onChanged: (value) => _viewModel.updateSettings(
                s.copyWith(smartDownloadsEnabled: value),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPlaybackAndSubtitleSettingsCard() {
    final s = _viewModel.settings;
    final colors = AppThemeColors.of(context);
    final effectiveFontSize =
        (_draftSubtitleFontSize ?? s.subtitleFontSize).clamp(14.0, 36.0);
    final effectiveBgOpacity =
        (_draftSubtitleBgOpacity ?? s.subtitleBgOpacity).clamp(0.0, 1.0);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Cài đặt phát & Phụ đề',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 14),
            const Text(
              'Âm thanh / Phụ đề ưu tiên',
              style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final opt in const [
                  (key: 'vietsub', label: 'Vietsub'),
                  (key: 'thuyet-minh', label: 'Thuyết minh'),
                  (key: 'long-tieng', label: 'Lồng tiếng'),
                ])
                  ChoiceChip(
                    label: Text(opt.label),
                    selected: s.preferredServerLanguage == opt.key,
                    onSelected: (_) => _viewModel.updateSettings(
                      s.copyWith(preferredServerLanguage: opt.key),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            const Text(
              'Chất lượng mặc định',
              style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final q in AppSettings.allowedQualities)
                  ChoiceChip(
                    label: Text(q == 'auto' ? 'Tự động' : q),
                    selected: s.defaultQuality == q,
                    onSelected: (_) => _viewModel.updateSettings(
                      s.copyWith(defaultQuality: q),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Tự động phát tập tiếp theo'),
              value: s.autoPlayNext,
              onChanged: (value) => _viewModel.updateSettings(
                s.copyWith(autoPlayNext: value),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Tự động bỏ qua tóm tắt'),
              value: s.autoSkipRecap,
              onChanged: (value) => _viewModel.updateSettings(
                s.copyWith(autoSkipRecap: value),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Lồng tiếng AI đa giọng nhân vật'),
              value: s.multiSpeakerDubbing,
              onChanged: (value) => _viewModel.updateSettings(
                s.copyWith(multiSpeakerDubbing: value),
              ),
            ),
            const Divider(height: 24),
            Text(
              'Cỡ chữ phụ đề: ${effectiveFontSize.round()}',
              style:
                  const TextStyle(fontSize: 13, color: AppTheme.textSecondary),
            ),
            TvFriendlySlider(
              builder: (context, focusNode) => Slider(
                focusNode: focusNode,
                value: effectiveFontSize,
                min: 14,
                max: 36,
                divisions: 11,
                onChanged: (value) => _updateState(
                  () => _draftSubtitleFontSize = value,
                ),
                onChangeEnd: (value) {
                  _updateState(() => _draftSubtitleFontSize = null);
                  _viewModel.updateSettings(
                    _viewModel.settings.copyWith(subtitleFontSize: value),
                  );
                },
              ),
            ),
            Text(
              'Độ mờ nền phụ đề: ${(effectiveBgOpacity * 100).round()}%',
              style:
                  const TextStyle(fontSize: 13, color: AppTheme.textSecondary),
            ),
            TvFriendlySlider(
              builder: (context, focusNode) => Slider(
                focusNode: focusNode,
                value: effectiveBgOpacity,
                min: 0,
                max: 1,
                divisions: 10,
                onChanged: (value) => _updateState(
                  () => _draftSubtitleBgOpacity = value,
                ),
                onChangeEnd: (value) {
                  _updateState(() => _draftSubtitleBgOpacity = null);
                  _viewModel.updateSettings(
                    _viewModel.settings.copyWith(subtitleBgOpacity: value),
                  );
                },
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final swatch in const [
                  (hex: 0xFFFFFFFF, label: 'Trắng'),
                  (hex: 0xFFEAB308, label: 'Vàng'),
                  (hex: 0xFF38BDF8, label: 'Xanh dương'),
                ])
                  ChoiceChip(
                    label: Text(swatch.label),
                    selected: s.subtitleColorHex == swatch.hex,
                    onSelected: (_) => _viewModel.updateSettings(
                      s.copyWith(subtitleColorHex: swatch.hex),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
              decoration: BoxDecoration(
                color: colors.background,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppTheme.borderSubtle),
              ),
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Color(
                      0xFF000000 | (s.subtitleBackgroundColorHex & 0x00FFFFFF),
                    ).withValues(alpha: effectiveBgOpacity),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: _buildSubtitlePreviewLine(
                    text: 'Ví dụ phụ đề hiển thị khi xem phim',
                    fontSize: effectiveFontSize,
                    colorHex: s.subtitleColorHex,
                    fontFamilyKey: s.subtitleFontFamily,
                    edgeStyle: s.subtitleEdgeStyle,
                    outlineEnabled: s.subtitleOutlineEnabled,
                  ),
                ),
              ),
            ),
            const Divider(height: 24),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _confirmClearWatchHistory,
                  icon: const Icon(Icons.history_toggle_off, size: 18),
                  label: const Text('Xóa lịch sử xem'),
                ),
                OutlinedButton.icon(
                  onPressed: _confirmClearSearchHistory,
                  icon: const Icon(Icons.manage_search, size: 18),
                  label: const Text('Xóa lịch sử tìm kiếm'),
                ),
                OutlinedButton.icon(
                  onPressed: _openServerSettingsDialog,
                  icon: const Icon(Icons.dns_outlined, size: 18),
                  label: const Text('Kết nối nâng cao'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  (String, List<String>) _resolveSubtitlePreviewFont(String family) {
    return switch (family.trim().toLowerCase()) {
      'serif' => ('Georgia', const <String>['Times New Roman', 'serif']),
      'rounded' => (
          'BeVietnamPro',
          const <String>['ui-rounded', 'Segoe UI', 'sans-serif'],
        ),
      'mono' => ('Consolas', const <String>['Courier New', 'monospace']),
      _ => ('BeVietnamPro', const <String>['sans-serif']),
    };
  }

  Widget _buildSubtitlePreviewLine({
    required String text,
    required double fontSize,
    required int colorHex,
    required String fontFamilyKey,
    required String edgeStyle,
    required bool outlineEnabled,
  }) {
    final (fontFamily, fontFallback) =
        _resolveSubtitlePreviewFont(fontFamilyKey);
    final baseStyle = TextStyle(
      fontSize: fontSize,
      height: 1.35,
      fontFamily: fontFamily,
      fontFamilyFallback: fontFallback,
    );
    final textColor = Color(colorHex);
    final normalizedEdge = edgeStyle.trim().toLowerCase();
    final effectiveEdge =
        (!outlineEnabled && normalizedEdge == 'outline') ? 'none' : normalizedEdge;

    return switch (effectiveEdge) {
      'none' => Text(
          text,
          textAlign: TextAlign.center,
          style: baseStyle.copyWith(color: textColor),
        ),
      'shadow' => Text(
          text,
          textAlign: TextAlign.center,
          style: baseStyle.copyWith(
            color: textColor,
            shadows: const [
              Shadow(
                color: Color(0xE6000000),
                offset: Offset(1.5, 2.0),
                blurRadius: 4.0,
              ),
            ],
          ),
        ),
      'raised' => Text(
          text,
          textAlign: TextAlign.center,
          style: baseStyle.copyWith(
            color: textColor,
            shadows: const [
              Shadow(
                color: Color(0x73FFFFFF),
                offset: Offset(-0.8, -0.8),
                blurRadius: 1.0,
              ),
              Shadow(
                color: Color(0xF0000000),
                offset: Offset(1.5, 2.0),
                blurRadius: 2.5,
              ),
            ],
          ),
        ),
      _ => Stack(
          alignment: Alignment.center,
          children: [
            Text(
              text,
              textAlign: TextAlign.center,
              style: baseStyle.copyWith(
                foreground: Paint()
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = 2.6
                  ..color = const Color(0xE6000000),
              ),
            ),
            Text(
              text,
              textAlign: TextAlign.center,
              style: baseStyle.copyWith(color: textColor),
            ),
          ],
        ),
    };
  }

  Future<void> _confirmClearWatchHistory() async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Xóa lịch sử xem?'),
        content: const Text(
          'Toàn bộ lịch sử và tiến trình xem trên hồ sơ hiện tại sẽ bị xóa.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.danger,
              foregroundColor: Colors.white,
            ),
            child: const Text('Xóa lịch sử'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _viewModel.clearWatchHistory();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Đã xóa lịch sử xem.')),
    );
  }

  Future<void> _confirmClearSearchHistory() async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Xóa lịch sử tìm kiếm?'),
        content: const Text(
          'Toàn bộ từ khóa tìm kiếm gần đây trên hồ sơ hiện tại sẽ bị xóa.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.danger,
              foregroundColor: Colors.white,
            ),
            child: const Text('Xóa lịch sử'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _viewModel.clearSearchHistory();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Đã xóa lịch sử tìm kiếm.')),
    );
  }

  Future<void> _handleExportBackup() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final rawJson = await _viewModel.exportUserBackupJson();
      if (!mounted) return;
      final stamp = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .split('.')
          .first;
      final fileName = 'sao-luu-du-lieu-$stamp.json';
      final bytes = Uint8List.fromList(utf8.encode(rawJson));
      final xFile = XFile.fromData(
        bytes,
        mimeType: 'application/json',
        name: fileName,
      );

      if (kIsWeb) {
        await xFile.saveTo(fileName);
        if (!mounted) return;
        messenger.showSnackBar(
          SnackBar(content: Text('Đã tải xuống tệp sao lưu $fileName.')),
        );
        return;
      }

      if (PlatformInfo.isAndroid) {
        final fallbackControl = widget.windowControl == null
            ? PlatformWindowService(registerCallbackHandler: false)
            : null;
        final windowControl = widget.windowControl ?? fallbackControl!;
        final bool saved;
        try {
          saved = await windowControl.saveJsonDocument(
            fileName: fileName,
            content: rawJson,
          );
        } finally {
          fallbackControl?.dispose();
        }
        if (!mounted) return;
        if (saved) {
          messenger.showSnackBar(
            const SnackBar(content: Text('Đã xuất tệp sao lưu thành công.')),
          );
          return;
        }
        await Clipboard.setData(ClipboardData(text: rawJson));
        if (!mounted) return;
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Đã sao chép dữ liệu sao lưu vào bộ nhớ tạm.'),
          ),
        );
        return;
      }

      if (PlatformInfo.isDesktop) {
        final location = await getSaveLocation(
          suggestedName: fileName,
          acceptedTypeGroups: const [
            XTypeGroup(label: 'JSON', extensions: ['json']),
          ],
        );
        if (location == null || location.path.isEmpty || !mounted) return;
        await xFile.saveTo(location.path);
        if (!mounted) return;
        messenger.showSnackBar(
          const SnackBar(content: Text('Đã xuất tệp sao lưu thành công.')),
        );
        return;
      }

      var shouldFallbackToClipboard = false;
      try {
        final location = await getSaveLocation(
          suggestedName: fileName,
          acceptedTypeGroups: const [
            XTypeGroup(label: 'JSON', extensions: ['json']),
          ],
        );
        if (location == null || location.path.isEmpty) {
          return;
        }
        await xFile.saveTo(location.path);
        if (!mounted) return;
        messenger.showSnackBar(
          const SnackBar(content: Text('Đã xuất tệp sao lưu thành công.')),
        );
        return;
      } on UnimplementedError {
        shouldFallbackToClipboard = true;
      } on UnsupportedError {
        shouldFallbackToClipboard = true;
      } on MissingPluginException {
        shouldFallbackToClipboard = true;
      }

      if (!shouldFallbackToClipboard) return;
      await Clipboard.setData(ClipboardData(text: rawJson));
      if (!mounted) return;
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Đã sao chép dữ liệu sao lưu vào bộ nhớ tạm.'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text(formatUserError(e))));
    }
  }

  Future<void> _handleImportBackup() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'JSON',
            extensions: ['json'],
            mimeTypes: ['application/json', 'text/plain'],
          ),
        ],
      );
      if (file == null || !mounted) return;
      final bytes = await file.readAsBytes();
      final rawJson = utf8.decode(bytes);
      final importedCount = await _viewModel.importUserBackupJson(rawJson);
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('Đã khôi phục $importedCount mục dữ liệu')),
      );
      await _viewModel.load();
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text(formatUserError(e))));
    }
  }

  Widget _buildBackupRestoreCard() {
    final primary = Theme.of(context).colorScheme.primary;
    final busy = _viewModel.isExportingBackup || _viewModel.isImportingBackup;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.backup_outlined, color: primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Sao lưu & Khôi phục dữ liệu',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Xuất hoặc khôi phục cài đặt, danh sách đã lưu, bộ sưu tập và lịch sử xem của bạn.',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 13),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: busy ? null : _handleExportBackup,
                  icon: _viewModel.isExportingBackup
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.file_download_outlined, size: 18),
                  label: Text(
                    _viewModel.isExportingBackup
                        ? 'Đang xuất...'
                        : 'Xuất bản sao lưu',
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: busy ? null : _handleImportBackup,
                  icon: _viewModel.isImportingBackup
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.file_upload_outlined, size: 18),
                  label: Text(
                    _viewModel.isImportingBackup
                        ? 'Đang khôi phục...'
                        : 'Khôi phục từ tệp',
                  ),
                ),
                TextButton.icon(
                  onPressed: busy ? null : _openPasteBackupDialog,
                  icon: const Icon(Icons.content_paste_go_outlined, size: 18),
                  label: const Text('Dán dữ liệu sao lưu'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openUpdateDownloadUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return;
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Không thể mở trang tải bản cập nhật.')),
      );
    }
  }

  Widget _buildAppVersionCard() {
    final versionLabel =
        _viewModel.appVersion ?? AppUpdateService.defaultFallbackVersion;
    final updateInfo = _viewModel.latestUpdateInfo;
    final pwaService = widget.pwaInstallService ?? PwaInstallService.shared;
    final primary = Theme.of(context).colorScheme.primary;
    final messenger = ScaffoldMessenger.of(context);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.system_update_alt_rounded,
                  color: primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Thông tin ứng dụng',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Phiên bản $versionLabel',
                        style: const TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _viewModel.isCheckingUpdate
                      ? null
                      : _viewModel.checkForUpdates,
                  icon: _viewModel.isCheckingUpdate
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Kiểm tra cập nhật'),
                ),
              ],
            ),
            ValueListenableBuilder<bool>(
              valueListenable: pwaService.canInstall,
              builder: (context, canInstall, _) {
                if (!canInstall) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      onPressed: () async {
                        final outcome = await pwaService.triggerInstall();
                        if (!mounted) return;
                        if (outcome == 'accepted') {
                          messenger.showSnackBar(
                            const SnackBar(
                              content: Text('Đang cài đặt ứng dụng...'),
                            ),
                          );
                        }
                      },
                      icon: const Icon(Icons.install_mobile_rounded, size: 18),
                      label: const Text('Cài ứng dụng'),
                    ),
                  ),
                );
              },
            ),
            if (updateInfo != null && updateInfo.hasUpdate) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Đã có phiên bản mới ${updateInfo.latestVersion}',
                      style: TextStyle(
                        color: primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: () =>
                        _openUpdateDownloadUrl(updateInfo.releaseUrl),
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: const Text('Tải bản mới'),
                  ),
                ],
              ),
            ] else if (_viewModel.hasCheckedForUpdate &&
                _viewModel.updateErrorMessage == null) ...[
              const SizedBox(height: 10),
              const Text(
                'Bạn đang sử dụng phiên bản mới nhất.',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 13,
                ),
              ),
            ],
            if (_viewModel.updateErrorMessage != null) ...[
              const SizedBox(height: 10),
              Text(
                _viewModel.updateErrorMessage!,
                style: const TextStyle(
                  color: AppTheme.danger,
                  fontSize: 13,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
