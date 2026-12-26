part of 'watch_screen.dart';

extension _WatchOverlayPanels on _WatchScreenState {
  Widget _buildSideOverlayPanel(
    BuildContext context,
    Size screenSize,
    _WatchOverlayPanel panel,
  ) {
    final panelWidth = (panel == _WatchOverlayPanel.community ||
            panel == _WatchOverlayPanel.watchParty)
        ? math.min(410.0, screenSize.width * 0.9)
        : math.min(350.0, screenSize.width * 0.86);
    final Widget body = switch (panel) {
      _WatchOverlayPanel.episodes => _buildEpisodesPanelContent(),
      _WatchOverlayPanel.community => _buildCommunityPanelContent(),
      _WatchOverlayPanel.watchParty => _buildWatchPartyPanelContent(),
      _WatchOverlayPanel.subtitles => _buildSubtitlesPanelContent(),
      _WatchOverlayPanel.aiDub => _buildAiDubPanelContent(),
      _WatchOverlayPanel.settings => _buildSettingsPanelContent(),
      _WatchOverlayPanel.none => const SizedBox.shrink(),
    };

    final colors = AppThemeColors.of(context);
    return RepaintBoundary(
      key: ValueKey(panel),
      child: SizedBox(
        width: panelWidth,
        height: double.infinity,
        child: Material(
          color: colors.surface.withValues(alpha: 0.96),
          child: DecoratedBox(
            decoration: const BoxDecoration(
              border: Border(left: BorderSide(color: Colors.white12)),
            ),
            child: SafeArea(
              left: false,
              child: body,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPanelHeader({required String title, String? badge}) {
    final colors = AppThemeColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 10, 12),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                ),
                if (badge != null) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      badge,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: colors.primary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          IconButton(
            tooltip: 'Đóng',
            onPressed: _closePanel,
            icon: const Icon(Icons.close, size: 20, color: AppTheme.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildEpisodesPanelContent() {
    final episodes = _viewModel.detail?.allEpisodes ?? const <EpisodeItem>[];
    final currentEp = _viewModel.currentEpisode;
    final trimmedFilter = _episodeFilter.trim().toLowerCase();
    final filtered = trimmedFilter.isEmpty
        ? episodes
        : episodes
            .where(
              (ep) =>
                  '${ep.episodeNumber}'.contains(trimmedFilter) ||
                  ep.title.toLowerCase().contains(trimmedFilter),
            )
            .toList(growable: false);

    final useRanges =
        trimmedFilter.isEmpty && episodes.length > _WatchScreenState._episodeRangeSize;
    final rangeCount =
        useRanges ? (episodes.length / _WatchScreenState._episodeRangeSize).ceil() : 1;
    final safeRangeIndex =
        _selectedEpisodeRangeIndex.clamp(0, rangeCount > 0 ? rangeCount - 1 : 0);

    final isFilteredCapped = trimmedFilter.isNotEmpty &&
        !_episodesFilterExpanded &&
        filtered.length > _WatchScreenState._episodeRangeSize;
    final visibleEpisodes = useRanges
        ? filtered.sublist(
            safeRangeIndex * _WatchScreenState._episodeRangeSize,
            ((safeRangeIndex + 1) * _WatchScreenState._episodeRangeSize).clamp(0, filtered.length),
          )
        : (isFilteredCapped
            ? filtered.take(_WatchScreenState._episodeRangeSize).toList(growable: false)
            : filtered);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPanelHeader(
          title: 'Danh sách tập',
          badge: currentEp != null
              ? '${currentEp.episodeNumber}/${episodes.length}'
              : '${episodes.length}',
        ),
        const Divider(height: 1, color: Colors.white12),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (episodes.length > 15) ...[
                TextField(
                  onChanged: (value) {
                    _setViewState(() {
                      _episodeFilter = value;
                      _episodesFilterExpanded = false;
                    });
                  },
                  decoration: const InputDecoration(
                    hintText: 'Tìm nhanh số tập...',
                    isDense: true,
                    prefixIcon: Icon(Icons.search, size: 18),
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (useRanges) ...[
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (var i = 0; i < rangeCount; i++)
                      ChoiceChip(
                        label: Text(
                          '${i * _WatchScreenState._episodeRangeSize + 1}–${((i + 1) * _WatchScreenState._episodeRangeSize).clamp(0, episodes.length)}',
                        ),
                        selected: safeRangeIndex == i,
                        onSelected: (_) {
                          _setViewState(() => _selectedEpisodeRangeIndex = i);
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              LayoutBuilder(
                builder: (context, constraints) {
                  const columns = 4;
                  const spacing = 8.0;
                  final tileWidth =
                      ((constraints.maxWidth - spacing * (columns - 1)) /
                              columns)
                          .clamp(56.0, 120.0);

                  return Wrap(
                    spacing: spacing,
                    runSpacing: spacing,
                    children: [
                      for (final ep in visibleEpisodes)
                        _EpisodeTileButton(
                          width: tileWidth,
                          episodeNumber: ep.episodeNumber,
                          selected: ep.id == currentEp?.id,
                          isLocked: _viewModel.isEpisodeLockedInList(ep),
                          isUnlockedByCoins:
                              _viewModel.isEpisodeUnlockedByCoins(ep),
                          onTap: () {
                            _viewModel.switchEpisode(ep);
                            _closePanel();
                          },
                        ),
                    ],
                  );
                },
              ),
              if (trimmedFilter.isNotEmpty &&
                  filtered.length > _WatchScreenState._episodeRangeSize) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () => _setViewState(
                    () => _episodesFilterExpanded = !_episodesFilterExpanded,
                  ),
                  icon: Icon(
                    _episodesFilterExpanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                  ),
                  label: Text(
                    _episodesFilterExpanded
                        ? 'Thu gọn'
                        : 'Xem thêm (${filtered.length - _WatchScreenState._episodeRangeSize} tập)',
                  ),
                ),
              ],
              if (_viewModel.capabilities.supportsNativeControls) ...[
                const Divider(height: 28, color: Colors.white12),
                _buildMomentsSection(),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMomentsSection() {
    final colors = AppThemeColors.of(context);
    return ListenableBuilder(
      listenable: _viewModel.momentsController,
      builder: (context, _) {
        final moments = _viewModel.momentsController.moments;
        final isSaving = _viewModel.momentsController.isSaving;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    moments.isNotEmpty
                        ? 'Khoảnh khắc đã ghim (${moments.length})'
                        : 'Khoảnh khắc đã ghim',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: isSaving ? null : _showSaveMomentDialog,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  icon: const Icon(Icons.bookmark_add_rounded, size: 16),
                  label: const Text('Ghim'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (moments.isEmpty)
              const Text(
                'Chưa có khoảnh khắc nào trong tập này.',
                style: TextStyle(
                  fontSize: 12,
                  color: AppTheme.textSecondary,
                ),
              )
            else
              Column(
                children: [
                  for (var i = 0; i < moments.length; i++) ...[
                    if (i > 0) const SizedBox(height: 6),
                    _buildMomentRow(colors, moments[i]),
                  ],
                ],
              ),
          ],
        );
      },
    );
  }

  Widget _buildMomentRow(AppThemeColors colors, TimestampMoment moment) {
    final thumb = buildMomentThumbnailWidget(moment.thumbnailPath);
    return Material(
      color: colors.surfaceElevated,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () {
          _viewModel.jumpToMoment(moment);
          _closePanel();
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppTheme.borderSubtle),
          ),
          child: Row(
            children: [
              if (thumb != null) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: thumb,
                ),
                const SizedBox(width: 10),
              ] else ...[
                Icon(
                  Icons.bookmark_rounded,
                  size: 18,
                  color: colors.primary,
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      formatDurationShort(moment.positionSeconds),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: colors.primary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (moment.note != null && moment.note!.isNotEmpty)
                      Text(
                        moment.note!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Xóa khoảnh khắc',
                visualDensity: VisualDensity.compact,
                onPressed: () => _viewModel.deleteMoment(moment.id),
                icon: const Icon(
                  Icons.delete_outline_rounded,
                  size: 18,
                  color: AppTheme.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCommunityPanelContent() {
    final total =
        (_viewModel.episodeCommentsResponse?.total ?? 0) +
        (_viewModel.reviewsResponse?.total ?? 0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPanelHeader(
          title: 'Bình luận & Đánh giá',
          badge: total > 0 ? '$total' : null,
        ),
        const Divider(height: 1, color: Colors.white12),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(14),
            children: [
              WatchCommunitySection(
                viewModel: _viewModel,
                compact: true,
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _buildWatchPartyReconnectingLabel() {
    final attempt = _viewModel.watchPartyReconnectAttempt;
    final delay = _viewModel.watchPartyReconnectDelaySeconds;
    if (attempt != null && attempt > 0 && delay != null && delay > 0) {
      return 'Đang kết nối lại (lần $attempt, thử sau ${delay}s)...';
    }
    if (attempt != null && attempt > 0) {
      return 'Đang kết nối lại (lần $attempt)...';
    }
    return 'Đang kết nối lại phòng xem chung...';
  }

  Widget _buildWatchPartyPanelContent() {
    final colors = AppThemeColors.of(context);
    final room = _viewModel.watchPartyRoom;
    final participants = _viewModel.watchPartyParticipants;
    final messages = _viewModel.watchPartyMessages;
    final connState = _viewModel.watchPartyConnectionState;
    final needsReconnectBanner = room != null &&
        (connState == WatchPartyConnectionState.reconnecting ||
            connState == WatchPartyConnectionState.disconnected ||
            !(widget.watchPartyRepository?.isConnected ?? true));
    if (messages.length > _lastPartyMessageCount) {
      _lastPartyMessageCount = messages.length;
      _scrollPartyChatToBottom();
    } else if (messages.length < _lastPartyMessageCount) {
      _lastPartyMessageCount = messages.length;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPanelHeader(
          title: 'Xem chung',
          badge: room != null ? '${participants.length} người' : null,
        ),
        const Divider(height: 1, color: Colors.white12),
        if (room == null)
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text(
                  'Tạo phòng xem chung hoặc nhập mã phòng từ bạn bè để đồng bộ phát phim và trò chuyện trực tiếp.',
                  style: TextStyle(
                    fontSize: 13,
                    color: AppTheme.textSecondary,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 14),
                FilledButton.icon(
                  onPressed: _viewModel.isWatchPartyConnecting
                      ? null
                      : () => _viewModel.createWatchParty(),
                  icon: _viewModel.isWatchPartyConnecting
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.add_circle_outline, size: 18),
                  label: const Text('Tạo phòng xem chung'),
                ),
                const Divider(height: 28, color: Colors.white12),
                TextField(
                  controller: _partyCodeController,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'Mã phòng (6 ký tự)',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _viewModel.isWatchPartyConnecting
                      ? null
                      : () => _viewModel.joinWatchParty(
                            code: _partyCodeController.text,
                          ),
                  icon: const Icon(Icons.login_rounded, size: 18),
                  label: const Text('Tham gia phòng'),
                ),
                if (_viewModel.watchPartyErrorMessage != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _viewModel.watchPartyErrorMessage!,
                    style: const TextStyle(color: Colors.redAccent, fontSize: 13),
                  ),
                ],
              ],
            ),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (needsReconnectBanner) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0x2BF59E0B),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0x66F59E0B)),
                    ),
                    child: Row(
                      children: [
                        if (connState == WatchPartyConnectionState.reconnecting)
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.amberAccent,
                            ),
                          )
                        else
                          const Icon(
                            Icons.wifi_off_rounded,
                            size: 16,
                            color: Colors.amberAccent,
                          ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            connState == WatchPartyConnectionState.reconnecting
                                ? _buildWatchPartyReconnectingLabel()
                                : 'Mất kết nối phòng xem chung',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: _viewModel.isWatchPartyConnecting
                              ? null
                              : _viewModel.reconnectWatchParty,
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            foregroundColor: colors.primary,
                          ),
                          child: const Text('Kết nối lại'),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.surfaceElevated,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppTheme.borderSubtle),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Mã phòng: ${room.code}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                color: AppTheme.primary,
                              ),
                            ),
                            Text(
                              _viewModel.watchPartyIsHost
                                  ? 'Vai trò: Chủ phòng'
                                  : 'Vai trò: Thành viên',
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppTheme.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Sao chép mã phòng',
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: room.code));
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Đã sao chép mã phòng xem chung.'),
                            ),
                          );
                        },
                        icon: const Icon(Icons.copy, size: 18),
                      ),
                      IconButton(
                        tooltip: 'Sao chép liên kết mời',
                        onPressed: () {
                          final inviteUrl = _buildWatchPartyInviteUrl(room.code);
                          Clipboard.setData(ClipboardData(text: inviteUrl));
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Đã sao chép liên kết mời xem chung.'),
                            ),
                          );
                        },
                        icon: const Icon(Icons.link_rounded, size: 18),
                      ),
                      TextButton(
                        onPressed: _viewModel.leaveWatchParty,
                        child: const Text(
                          'Rời phòng',
                          style: TextStyle(color: Colors.redAccent),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: const Text(
                          'Đồng bộ phát',
                          style: TextStyle(fontSize: 13),
                        ),
                        value: _viewModel.watchPartySyncEnabled,
                        onChanged: _viewModel.setWatchPartySyncEnabled,
                      ),
                    ),
                    if (_viewModel.watchPartyIsHost)
                      OutlinedButton(
                        onPressed: _viewModel.syncWatchPartyPlaybackNow,
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        child: const Text('Đồng bộ ngay'),
                      ),
                  ],
                ),
                if (participants.isNotEmpty)
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final p in participants)
                        if (_viewModel.watchPartyIsHost &&
                            !p.isHost &&
                            p.clientId.isNotEmpty)
                          PopupMenuButton<String>(
                            tooltip: 'Quản lý thành viên',
                            onSelected: (action) {
                              if (action == 'transfer') {
                                _viewModel.transferWatchPartyHost(p.clientId);
                              } else if (action == 'kick') {
                                _viewModel.kickWatchPartyParticipant(p.clientId);
                              }
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem<String>(
                                value: 'transfer',
                                child: Text('Chuyển quyền chủ phòng'),
                              ),
                              PopupMenuItem<String>(
                                value: 'kick',
                                child: Text(
                                  'Mời ra khỏi phòng',
                                  style: TextStyle(color: Colors.redAccent),
                                ),
                              ),
                            ],
                            child: Chip(
                              visualDensity: VisualDensity.compact,
                              label: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    p.displayName,
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                  const SizedBox(width: 2),
                                  const Icon(Icons.more_vert_rounded, size: 13),
                                ],
                              ),
                            ),
                          )
                        else
                          Chip(
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              p.isHost
                                  ? '${p.displayName} (Chủ)'
                                  : p.displayName,
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                    ],
                  ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final emoji in const ['🔥', '😂', '😮', '❤️', '👏', '😢'])
                      ActionChip(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        label: Text(emoji, style: const TextStyle(fontSize: 15)),
                        onPressed: () =>
                            _viewModel.sendWatchPartyReaction(emoji),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),
          Expanded(
            child: messages.isEmpty
                ? const Center(
                    child: Text(
                      'Chưa có tin nhắn. Hãy gửi lời chào!',
                      style: TextStyle(color: AppTheme.textSecondary),
                    ),
                  )
                : ListView.builder(
                    controller: _partyChatScrollController,
                    padding: const EdgeInsets.all(14),
                    itemCount: messages.length,
                    itemBuilder: (context, index) {
                      final m = messages[index];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.surfaceElevated,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: RichText(
                            text: TextSpan(
                              style: const TextStyle(
                                fontSize: 13,
                                color: AppTheme.textPrimary,
                              ),
                              children: [
                                TextSpan(
                                  text: '${m.senderName}: ',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    color: AppTheme.primary,
                                  ),
                                ),
                                TextSpan(text: m.text),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _partyChatController,
                    onSubmitted: (text) {
                      _viewModel.sendWatchPartyChat(text);
                      _partyChatController.clear();
                    },
                    decoration: const InputDecoration(
                      hintText: 'Nhắn tin trong phòng...',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  tooltip: 'Gửi',
                  onPressed: () {
                    _viewModel.sendWatchPartyChat(_partyChatController.text);
                    _partyChatController.clear();
                  },
                  icon: const Icon(Icons.send_rounded, size: 18),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  (String, List<String>) _resolvePreviewFontFamily(String family) {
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

  Widget _buildStyledPreviewLine({
    required String text,
    required double fontSize,
    required int colorHex,
    required String fontFamilyKey,
    required String edgeStyle,
    required FontWeight fontWeight,
  }) {
    final (fontFamily, fontFallback) = _resolvePreviewFontFamily(fontFamilyKey);
    final baseStyle = TextStyle(
      height: 1.32,
      fontSize: fontSize,
      fontWeight: fontWeight,
      fontFamily: fontFamily,
      fontFamilyFallback: fontFallback,
    );
    final textColor = Color(colorHex);
    return switch (edgeStyle) {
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

  Widget _buildSubtitleLivePreviewBox(SubtitleStyleConfig style) {
    final bgColor =
        Color(0xFF000000 | (style.backgroundColorHex & 0x00FFFFFF));
    final bgOpacity = style.backgroundOpacity.clamp(0.0, 1.0);
    final previewPrimarySize = (style.fontSize * 0.72).clamp(11.0, 24.0);
    final previewSecondarySize =
        (previewPrimarySize * _viewModel.secondarySubtitleScale.clamp(0.5, 1.5))
            .clamp(9.5, 22.0);
    final showSecondary = _viewModel.secondarySubtitle != null;
    final normalizedEdge = style.edgeStyle.trim().toLowerCase();
    final effectiveEdge =
        (!style.outlineEnabled && normalizedEdge == 'outline')
            ? 'none'
            : normalizedEdge;

    return Container(
      height: showSecondary ? 104 : 78,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.borderSubtle),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFF1A2233),
            Color(0xFF0E131D),
            Color(0xFF1B1926),
          ],
        ),
      ),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showSecondary) ...[
              DecoratedBox(
                decoration: BoxDecoration(
                  color: bgColor.withValues(alpha: bgOpacity * 0.9),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  child: _buildStyledPreviewLine(
                    text: 'The cinema lights slowly dimmed.',
                    fontSize: previewSecondarySize,
                    colorHex: _viewModel.secondarySubtitleColorHex,
                    fontFamilyKey: style.fontFamily,
                    edgeStyle: effectiveEdge,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(height: 5),
            ],
            DecoratedBox(
              decoration: BoxDecoration(
                color: bgColor.withValues(alpha: bgOpacity),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                child: _buildStyledPreviewLine(
                  text: 'Ánh đèn rạp phim vừa vụt tắt.',
                  fontSize: previewPrimarySize,
                  colorHex: style.colorHex,
                  fontFamilyKey: style.fontFamily,
                  edgeStyle: effectiveEdge,
                  fontWeight: style.fontWeight,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSubtitlesPanelContent() {
    final subtitles = _viewModel.allSubtitles;
    final style = _viewModel.subtitleStyle;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPanelHeader(title: 'Phụ đề & Kiểu chữ'),
        const Divider(height: 1, color: Colors.white12),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: _buildSubtitleLivePreviewBox(style),
        ),
        const Divider(height: 1, color: Colors.white12),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('Tắt phụ đề'),
                    selected: _viewModel.selectedSubtitle == null,
                    onSelected: (_) => _viewModel.selectSubtitle(null),
                  ),
                  for (final sub in subtitles)
                    ChoiceChip(
                      label: Text(sub.label),
                      selected: _viewModel.selectedSubtitle?.id == sub.id,
                      onSelected: (_) => _viewModel.selectSubtitle(sub),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (_viewModel.offlineRecord == null)
                    OutlinedButton.icon(
                      onPressed: _viewModel.isSearchingSubtitles
                          ? null
                          : () async {
                              final tracks =
                                  await _viewModel.refreshAutoVietsub();
                              if (!mounted) return;
                              if (tracks.isEmpty) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'Chưa tìm thấy phụ đề có sẵn cho tập này. Bạn có thể nạp tệp hoặc liên kết ngoài.',
                                    ),
                                  ),
                                );
                              }
                            },
                      icon: Icon(
                        _viewModel.isSearchingSubtitles
                            ? Icons.hourglass_top_rounded
                            : Icons.auto_awesome_outlined,
                        size: 16,
                      ),
                      label: Text(
                        _viewModel.isSearchingSubtitles
                            ? 'Đang tìm Vietsub...'
                            : 'Tìm Vietsub tự động',
                      ),
                    ),
                  OutlinedButton.icon(
                    onPressed: _showExternalSubtitleDialog,
                    icon: const Icon(Icons.add_circle_outline, size: 16),
                    label: const Text('Nạp / dịch phụ đề'),
                  ),
                  if (_viewModel.offlineRecord == null &&
                      _viewModel.capabilities.supportsSubtitles &&
                      _viewModel.capabilities.supportsAiDubbing)
                    OutlinedButton.icon(
                      onPressed: _viewModel.isGeneratingAiSubtitles
                          ? null
                          : () => _viewModel.generateAutoVietsubFromAudio(),
                      icon: Icon(
                        _viewModel.isGeneratingAiSubtitles
                            ? Icons.graphic_eq_rounded
                            : Icons.record_voice_over_outlined,
                        size: 16,
                      ),
                      label: Text(
                        _viewModel.isGeneratingAiSubtitles
                            ? 'Đang tạo Vietsub AI...'
                            : 'Tạo Vietsub AI từ âm thanh',
                      ),
                    ),
                ],
              ),
              if (_viewModel.isGeneratingAiSubtitles ||
                  _viewModel.aiSubtitleStatusMessage != null) ...[
                const SizedBox(height: 10),
                if (_viewModel.isGeneratingAiSubtitles) ...[
                  LinearProgressIndicator(
                    minHeight: 3,
                    value: _viewModel.aiSubtitleProgress,
                  ),
                  const SizedBox(height: 6),
                ],
                if (_viewModel.aiSubtitleStatusMessage != null)
                  Text(
                    _viewModel.aiSubtitleStatusMessage!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                if (_viewModel.isGeneratingAiSubtitles) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: _viewModel.cancelAutoVietsub,
                      icon: const Icon(Icons.stop_circle_outlined, size: 16),
                      label: const Text('Hủy tạo Vietsub AI'),
                    ),
                  ),
                ],
                if (!_viewModel.isAiDubbingEnabled &&
                    (_viewModel.isGeneratingAiSubtitles ||
                        _viewModel.selectedSubtitle != null)) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.tonalIcon(
                      onPressed: () => _viewModel.toggleAiDubbing(true),
                      icon: const Icon(Icons.record_voice_over_outlined, size: 16),
                      label: const Text('Bật kèm lồng tiếng AI'),
                    ),
                  ),
                ],
              ],
              const Divider(height: 28, color: Colors.white12),
              const _PanelSectionLabel('Phụ đề phụ (Song ngữ)'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('Tắt'),
                    selected: _viewModel.secondarySubtitle == null,
                    onSelected: (_) =>
                        _viewModel.selectSecondarySubtitle(null),
                  ),
                  for (final sub in subtitles)
                    ChoiceChip(
                      label: Text(sub.label),
                      selected: _viewModel.secondarySubtitle?.url == sub.url,
                      onSelected: (_) =>
                          _viewModel.selectSecondarySubtitle(sub),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _viewModel.selectedSubtitle == null
                        ? null
                        : _showTranscriptSearchDialog,
                    icon: const Icon(Icons.search_rounded, size: 16),
                    label: const Text('Tìm lời thoại'),
                  ),
                  if (_viewModel.selectedSubtitle != null) ...[
                    for (final fmt in const ['srt', 'vtt'])
                      OutlinedButton.icon(
                        onPressed: () async {
                          final uri = _viewModel.buildSubtitleExportUri(
                            _viewModel.selectedSubtitle!,
                            format: fmt,
                          );
                          if (uri == null) {
                            if (!mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Không hỗ trợ tải xuống cho phụ đề này.',
                                ),
                              ),
                            );
                            return;
                          }
                          await launchUrl(
                            uri,
                            mode: LaunchMode.externalApplication,
                          );
                        },
                        icon: const Icon(Icons.download_rounded, size: 16),
                        label: Text('Tải phụ đề (.$fmt)'),
                      ),
                  ],
                  if (_viewModel.offlineRecord == null)
                    OutlinedButton.icon(
                      onPressed: _showStoryBibleDialog,
                      icon: const Icon(Icons.menu_book_outlined, size: 16),
                      label: const Text('Từ điển nhân vật'),
                    ),
                ],
              ),
              const Divider(height: 28, color: Colors.white12),
              const _PanelSectionLabel('Đồng bộ phụ đề'),
              const SizedBox(height: 10),
              TvFocusable(
                trackHover: false,
                borderRadius: BorderRadius.circular(8),
                onTap: _viewModel.selectedSubtitle == null ||
                        _viewModel.subtitleDelaySeconds.abs() < 0.01
                    ? null
                    : _viewModel.resetSubtitleDelay,
                builder: (context, isFocused, isHovered) => Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.surfaceElevated,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppTheme.borderSubtle),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _formatSubtitleDelay(_viewModel.subtitleDelaySeconds),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      if (_viewModel.subtitleDelaySeconds.abs() >= 0.01)
                        const Text(
                          '0s',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.primary,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  for (final step in const [
                    (delta: -0.5, label: '-0.5s'),
                    (delta: -0.1, label: '-0.1s'),
                    (delta: 0.1, label: '+0.1s'),
                    (delta: 0.5, label: '+0.5s'),
                  ]) ...[
                    if (step.delta != -0.5) const SizedBox(width: 6),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _viewModel.selectedSubtitle == null
                            ? null
                            : () => _viewModel.adjustSubtitleDelay(step.delta),
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          minimumSize: const Size(0, 34),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 6,
                          ),
                        ),
                        child: Text(
                          step.label,
                          maxLines: 1,
                          softWrap: false,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: (_viewModel.selectedSubtitle == null ||
                            _viewModel.isAutoSyncingSubtitles)
                        ? null
                        : _viewModel.autoSyncCurrentSubtitle,
                    icon: _viewModel.isAutoSyncingSubtitles
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.auto_fix_high_rounded, size: 16),
                    label: Text(
                      _viewModel.isAutoSyncingSubtitles
                          ? 'Đang căn lệch...'
                          : 'Tự căn lệch tự động',
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _viewModel.selectedSubtitle == null
                        ? null
                        : _viewModel.calibrateSubtitleDelayToCurrentLine,
                    icon: const Icon(Icons.hearing_rounded, size: 16),
                    label: const Text('Đang nghe câu này'),
                  ),
                ],
              ),
              if (_viewModel.subtitleAutoSyncMessage != null) ...[
                const SizedBox(height: 8),
                Text(
                  _viewModel.subtitleAutoSyncMessage!,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
              const Divider(height: 28, color: Colors.white12),
              const _PanelSectionLabel('Phông chữ'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final font in const [
                    (id: 'sans', label: 'Mặc định'),
                    (id: 'serif', label: 'Có chân'),
                    (id: 'rounded', label: 'Bo tròn'),
                    (id: 'mono', label: 'Đơn cách'),
                  ])
                    ChoiceChip(
                      label: Text(font.label),
                      selected: style.fontFamily == font.id,
                      onSelected: (_) {
                        _viewModel.updateSubtitleStyle(
                          style.copyWith(fontFamily: font.id),
                        );
                      },
                    ),
                ],
              ),
              const SizedBox(height: 14),
              const _PanelSectionLabel('Kiểu viền'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final edge in const [
                    (id: 'none', label: 'Không'),
                    (id: 'shadow', label: 'Bóng đổ'),
                    (id: 'outline', label: 'Viền đậm'),
                    (id: 'raised', label: 'Nổi'),
                  ])
                    ChoiceChip(
                      label: Text(edge.label),
                      selected: style.edgeStyle == edge.id,
                      onSelected: (_) {
                        _viewModel.updateSubtitleStyle(
                          style.copyWith(
                            edgeStyle: edge.id,
                            outlineEnabled: edge.id != 'none',
                          ),
                        );
                      },
                    ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                'Cỡ chữ: ${style.fontSize.round()}',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppTheme.textSecondary,
                ),
              ),
              TvFriendlySlider(
                builder: (context, focusNode) => Slider(
                  focusNode: focusNode,
                  value: style.fontSize.clamp(14.0, 36.0),
                  min: 14,
                  max: 36,
                  divisions: 11,
                  onChanged: (value) {
                    _viewModel.updateSubtitleStyle(
                      style.copyWith(fontSize: value),
                    );
                  },
                ),
              ),
              Text(
                'Độ mờ nền: ${(style.backgroundOpacity * 100).round()}%',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppTheme.textSecondary,
                ),
              ),
              TvFriendlySlider(
                builder: (context, focusNode) => Slider(
                  focusNode: focusNode,
                  value: style.backgroundOpacity.clamp(0.0, 1.0),
                  min: 0,
                  max: 1,
                  divisions: 10,
                  onChanged: (value) {
                    _viewModel.updateSubtitleStyle(
                      style.copyWith(backgroundOpacity: value),
                    );
                  },
                ),
              ),
              Text(
                'Vị trí phụ đề: ${style.bottomOffset.round()} px',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppTheme.textSecondary,
                ),
              ),
              TvFriendlySlider(
                builder: (context, focusNode) => Slider(
                  focusNode: focusNode,
                  value: style.bottomOffset.clamp(0.0, 120.0),
                  min: 0,
                  max: 120,
                  divisions: 12,
                  onChanged: (value) {
                    _viewModel.updateSubtitleStyle(
                      style.copyWith(bottomOffset: value),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
              const _PanelSectionLabel('Màu chữ phụ đề'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final swatch in const [
                    (hex: 0xFFFFFFFF, label: 'Trắng'),
                    (hex: 0xFFEAB308, label: 'Vàng'),
                    (hex: 0xFF38BDF8, label: 'Xanh dương'),
                    (hex: 0xFF4ADE80, label: 'Xanh lá'),
                  ])
                    ChoiceChip(
                      label: Text(swatch.label),
                      selected: style.colorHex == swatch.hex,
                      onSelected: (_) {
                        _viewModel.updateSubtitleStyle(
                          style.copyWith(colorHex: swatch.hex),
                        );
                      },
                    ),
                ],
              ),
              const SizedBox(height: 14),
              const _PanelSectionLabel('Màu nền phụ đề'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final bg in const [
                    (hex: 0x000000, label: 'Đen'),
                    (hex: 0x1E293B, label: 'Xám đậm'),
                    (hex: 0x0F172A, label: 'Xanh đêm'),
                    (hex: 0x271C19, label: 'Nâu tối'),
                  ])
                    ChoiceChip(
                      label: Text(bg.label),
                      selected:
                          (style.backgroundColorHex & 0x00FFFFFF) == bg.hex,
                      onSelected: (_) {
                        _viewModel.updateSubtitleStyle(
                          style.copyWith(backgroundColorHex: bg.hex),
                        );
                      },
                    ),
                ],
              ),
              const Divider(height: 28, color: Colors.white12),
              const _PanelSectionLabel('Cỡ & màu phụ đề phụ'),
              const SizedBox(height: 8),
              Text(
                'Tỷ lệ cỡ chữ phụ: ${(_viewModel.secondarySubtitleScale * 100).round()}%',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppTheme.textSecondary,
                ),
              ),
              TvFriendlySlider(
                builder: (context, focusNode) => Slider(
                  focusNode: focusNode,
                  value: _viewModel.secondarySubtitleScale.clamp(0.5, 1.5),
                  min: 0.5,
                  max: 1.5,
                  divisions: 10,
                  onChanged: (value) {
                    _viewModel.updateSecondarySubtitleStyle(scale: value);
                  },
                ),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final swatch in const [
                    (hex: 0xFFE2E8F0, label: 'Trắng bạc'),
                    (hex: 0xFFFDE047, label: 'Vàng nhạt'),
                    (hex: 0xFF7DD3FC, label: 'Xanh nhạt'),
                    (hex: 0xFFFFFFFF, label: 'Trắng'),
                  ])
                    ChoiceChip(
                      label: Text(swatch.label),
                      selected:
                          _viewModel.secondarySubtitleColorHex == swatch.hex,
                      onSelected: (_) {
                        _viewModel.updateSecondarySubtitleStyle(
                          colorHex: swatch.hex,
                        );
                      },
                    ),
                ],
              ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildAiDubPanelContent() {
    final dubEnabled = _viewModel.isAiDubbingEnabled;
    final dubState = _viewModel.aiDubState;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPanelHeader(
          title: 'Lồng tiếng AI',
          badge: dubEnabled && _viewModel.aiDubCueCount > 0
              ? '${_viewModel.aiDubCueCount} câu'
              : null,
        ),
        const Divider(height: 1, color: Colors.white12),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Bật lồng tiếng AI tiếng Việt',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  dubState == AiDubState.error && _viewModel.aiDubError != null
                      ? _viewModel.aiDubError!
                      : dubState == AiDubState.loading ||
                              _viewModel.isGeneratingAiSubtitles
                          ? (_viewModel.aiSubtitleStatusMessage ??
                              'Đang đồng bộ lời thoại...')
                          : dubEnabled &&
                                  !_viewModel.playerSnapshot.isPlaying &&
                                  _viewModel.aiDubCueCount > 0
                              ? 'Phim đang tạm dừng · bấm Phát để nghe lồng tiếng'
                              : dubEnabled && _viewModel.aiDubCueCount > 0
                                  ? 'Đang đọc theo phụ đề (${_viewModel.aiDubCueCount} câu thoại)'
                                  : 'Tự động đọc phụ đề tiếng Việt và giảm âm thanh gốc khi nói',
                  style: TextStyle(
                    fontSize: 12,
                    color: dubState == AiDubState.error
                        ? Colors.amberAccent
                        : AppTheme.textSecondary,
                  ),
                ),
                value: dubEnabled,
                onChanged: (val) => _viewModel.toggleAiDubbing(val),
              ),
              if (dubState == AiDubState.loading ||
                  _viewModel.isGeneratingAiSubtitles)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: LinearProgressIndicator(
                    minHeight: 3,
                    value: _viewModel.aiSubtitleProgress,
                  ),
                ),
              if (_viewModel.isGeneratingAiSubtitles) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _viewModel.cancelAutoVietsub,
                    icon: const Icon(Icons.stop_circle_outlined, size: 16),
                    label: const Text('Hủy tạo Vietsub AI'),
                  ),
                ),
              ],
              if (_viewModel.aiDubAutoplayBlocked) ...[
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  onPressed: _viewModel.unlockAiDubAudio,
                  icon: const Icon(Icons.volume_up_rounded, size: 18),
                  label: const Text('Bấm để bật âm thanh lồng tiếng'),
                ),
              ],
              RepaintBoundary(
                child: ListenableBuilder(
                  listenable: Listenable.merge([
                    _viewModel.aiDubActiveCueNotifier,
                    _viewModel.aiDubActiveSpeakerNotifier,
                  ]),
                  builder: (context, _) {
                    final activeText = _viewModel.aiDubActiveCueNotifier.value;
                    if (activeText == null || activeText.isEmpty) {
                      return const SizedBox.shrink();
                    }
                    final speaker =
                        _viewModel.aiDubActiveSpeakerNotifier.value?.trim() ??
                            '';
                    final colors = AppThemeColors.of(context);
                    return Container(
                      margin: const EdgeInsets.only(top: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: colors.surfaceElevated,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: colors.primary.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (speaker.isNotEmpty) ...[
                            _AiDubSpeakerBadge(label: speaker, compact: true),
                            const SizedBox(height: 6),
                          ],
                          Text(
                            activeText,
                            style: const TextStyle(
                              fontSize: 13,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              if (_viewModel.aiDubError != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0x33F59E0B),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0x66F59E0B)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        _viewModel.aiDubError!,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (dubState == AiDubState.error &&
                          _viewModel.selectedSubtitle != null) ...[
                        FilledButton.tonalIcon(
                          onPressed: () => _viewModel.toggleAiDubbing(true),
                          icon: const Icon(Icons.refresh_rounded, size: 16),
                          label: const Text('Thử lại lồng tiếng'),
                        ),
                        const SizedBox(height: 6),
                      ],
                      if (_viewModel.capabilities.supportsSubtitles &&
                          _viewModel.capabilities.supportsAiDubbing &&
                          _viewModel.offlineRecord == null) ...[
                        FilledButton.tonalIcon(
                          onPressed: _viewModel.isGeneratingAiSubtitles
                              ? null
                              : () => _viewModel.generateAutoVietsubFromAudio(
                                    autoEnableDub: true,
                                  ),
                          icon: const Icon(Icons.graphic_eq_rounded, size: 16),
                          label: const Text('Tạo Vietsub AI từ âm thanh'),
                        ),
                        const SizedBox(height: 6),
                      ],
                      OutlinedButton.icon(
                        onPressed: () =>
                            _showExternalSubtitleDialog(autoEnableDub: true),
                        icon: const Icon(Icons.subtitles_outlined, size: 16),
                        label: const Text('Nạp phụ đề ngoài'),
                      ),
                    ],
                  ),
                ),
              ],
              const Divider(height: 28, color: Colors.white12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text(
                  'Tự động phân giọng nhân vật',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Phân bổ giọng khác nhau theo từng nhân vật trong lời thoại',
                  style: TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                ),
                value: _viewModel.multiSpeakerDubbing,
                onChanged: _viewModel.toggleMultiSpeakerDubbing,
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Expanded(child: _PanelSectionLabel('Giọng đọc')),
                  OutlinedButton.icon(
                    onPressed: _viewModel.isPreviewingAiDubVoice
                        ? null
                        : () => _viewModel.previewAiDubVoice(
                              _viewModel.aiDubVoice,
                            ),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                    ),
                    icon: _viewModel.isPreviewingAiDubVoice
                        ? const SizedBox(
                            width: 13,
                            height: 13,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.volume_up_rounded, size: 15),
                    label: const Text(
                      'Nghe thử',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final voice in AiDubVoiceProfile.values)
                    ChoiceChip(
                      label: Text(voice.label),
                      selected: _viewModel.aiDubVoice == voice,
                      onSelected: (_) => _viewModel.setAiDubVoice(voice),
                    ),
                ],
              ),
              if (_viewModel.multiSpeakerDubbing &&
                  _viewModel.detectedDubSpeakers.isNotEmpty) ...[
                const SizedBox(height: 16),
                const _PanelSectionLabel('Giọng theo nhân vật'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final speaker in _viewModel.detectedDubSpeakers)
                      () {
                        final resolved = _viewModel
                            .resolveEffectiveVoiceForCue(speaker.sampleCue);
                        final hasOverride = _viewModel.speakerVoiceOverrides
                            .containsKey(speaker.speakerId);
                        final badgeColor = _speakerAccentColor(speaker.label);
                        return PopupMenuButton<String>(
                          tooltip: 'Đổi giọng cho ${speaker.label}',
                          onSelected: (selectedId) {
                            if (selectedId == '__auto__') {
                              _viewModel.setSpeakerVoiceOverride(
                                speaker.speakerId,
                                null,
                              );
                            } else {
                              final profile =
                                  AiDubVoiceProfile.fromId(selectedId);
                              if (profile != null) {
                                _viewModel.setSpeakerVoiceOverride(
                                  speaker.speakerId,
                                  profile,
                                );
                              }
                            }
                          },
                          itemBuilder: (_) => [
                            const PopupMenuItem<String>(
                              value: '__auto__',
                              child: Text('Tự động'),
                            ),
                            for (final v in AiDubVoiceProfile.values)
                              PopupMenuItem<String>(
                                value: v.id,
                                child: Text(v.label),
                              ),
                          ],
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: AppThemeColors.of(context).surfaceElevated,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: hasOverride
                                    ? badgeColor.withValues(alpha: 0.75)
                                    : AppTheme.borderSubtle,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    color: badgeColor,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '${speaker.label}: ${resolved.label}',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: AppTheme.textPrimary,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                const Icon(
                                  Icons.arrow_drop_down_rounded,
                                  size: 16,
                                  color: AppTheme.textSecondary,
                                ),
                              ],
                            ),
                          ),
                        );
                      }(),
                  ],
                ),
              ],
              const SizedBox(height: 16),
              const _PanelSectionLabel('Tốc độ đọc'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final speed in kAiDubSpeechRatePresets)
                    ChoiceChip(
                      label: Text(
                        '${speed == speed.roundToDouble() ? speed.toInt() : speed}x',
                      ),
                      selected: (_viewModel.aiDubSpeechRate - speed).abs() < 0.01,
                      onSelected: (_) => _viewModel.setAiDubSpeechRate(speed),
                    ),
                ],
              ),
              const Divider(height: 28, color: Colors.white12),
              Text(
                'Âm lượng giọng đọc: ${(_viewModel.aiDubVolume * 100).round()}%',
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppTheme.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              TvFriendlySlider(
                builder: (context, focusNode) => Slider(
                  focusNode: focusNode,
                  min: 0.2,
                  max: 1.0,
                  divisions: 8,
                  value: _viewModel.aiDubVolume.clamp(0.2, 1.0),
                  onChanged: _viewModel.setAiDubVolume,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Âm lượng gốc khi đọc: ${(_viewModel.aiDubOriginalDuckRatio * 100).round()}%',
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppTheme.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              TvFriendlySlider(
                builder: (context, focusNode) => Slider(
                  focusNode: focusNode,
                  min: 0.0,
                  max: 0.6,
                  divisions: 6,
                  value: _viewModel.aiDubOriginalDuckRatio.clamp(0.0, 0.6),
                  onChanged: _viewModel.setAiDubOriginalDuckRatio,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _showQualityUpgradePrompt(String label) async {
    await _runWithModalGuard(() async {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Chất lượng dành cho gói nâng cấp'),
          content: Text(
            'Tài khoản miễn phí hỗ trợ tối đa 720p. Nâng cấp gói Tiêu chuẩn hoặc Premium để mở khóa $label.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Đóng'),
            ),
            FilledButton(
              onPressed: () async {
                Navigator.of(dialogContext).pop();
                await context.push('/plans');
                if (mounted) {
                  await _viewModel.refreshEntitlementAndUnlocks();
                }
              },
              child: const Text('Xem gói cước'),
            ),
          ],
        ),
      );
    });
  }

  Widget _buildSettingsPanelContent() {
    final snapshot = _viewModel.playerSnapshot;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPanelHeader(title: 'Cài đặt phát'),
        const Divider(height: 1, color: Colors.white12),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (_viewModel.videoQualities.length > 1) ...[
                const _PanelSectionLabel('Chất lượng video'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final q in _viewModel.videoQualities)
                      ChoiceChip(
                        avatar: _viewModel.isQualityLocked(q)
                            ? const Icon(
                                Icons.lock_outline,
                                size: 15,
                                color: AppTheme.primary,
                              )
                            : null,
                        label: Text(
                          _viewModel.isQualityLocked(q)
                              ? '${q.label} · VIP'
                              : q.label,
                        ),
                        selected: q.id == _viewModel.selectedQualityId,
                        onSelected: (_) async {
                          final applied =
                              await _viewModel.selectVideoQuality(q.id);
                          if (!applied && mounted) {
                            _closePanel();
                            await _showQualityUpgradePrompt(q.label);
                          }
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 18),
              ],
              if (_viewModel.audioTracks.length > 1) ...[
                const _PanelSectionLabel('Âm thanh'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final track in _viewModel.audioTracks)
                      ChoiceChip(
                        label: Text(track.label),
                        selected: track.id == _viewModel.selectedAudioTrackId,
                        onSelected: (_) => _viewModel.selectAudioTrack(track.id),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
              ],
              const _PanelSectionLabel('Tốc độ phát'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final speed in const [0.75, 1.0, 1.25, 1.5, 2.0])
                    ChoiceChip(
                      label: Text('${speed}x'),
                      selected: (snapshot.playbackSpeed - speed).abs() < 0.01,
                      onSelected: (_) => _viewModel.setSpeed(speed),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              const _PanelSectionLabel('Tỷ lệ khung hình'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final preset in const [
                    (id: 'default', label: 'Mặc định'),
                    (id: '16:9', label: '16:9'),
                    (id: '4:3', label: '4:3'),
                    (id: '21:9', label: '21:9'),
                    (id: 'zoom', label: 'Phóng to'),
                  ])
                    ChoiceChip(
                      label: Text(preset.label),
                      selected: _viewModel.aspectRatioPreset == preset.id,
                      onSelected: (_) =>
                          _viewModel.setAspectRatioPreset(preset.id),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              const _PanelSectionLabel('Vòng lặp A-B'),
              const SizedBox(height: 8),
              if (_viewModel.abLoopStart != null || _viewModel.abLoopEnd != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    'A: ${_viewModel.abLoopStart != null ? formatDurationShort(_viewModel.abLoopStart!.inSeconds) : '--:--'}'
                    '  ·  B: ${_viewModel.abLoopEnd != null ? formatDurationShort(_viewModel.abLoopEnd!.inSeconds) : '--:--'}',
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppTheme.primary,
                      fontWeight: FontWeight.w700,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: _viewModel.setAbLoopPointA,
                    child: const Text('Đặt A'),
                  ),
                  OutlinedButton(
                    onPressed: _viewModel.setAbLoopPointB,
                    child: const Text('Đặt B'),
                  ),
                  OutlinedButton(
                    onPressed: (_viewModel.abLoopStart != null ||
                            _viewModel.abLoopEnd != null)
                        ? _viewModel.clearAbLoop
                        : null,
                    child: const Text('Xóa A-B'),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              ValueListenableBuilder<bool>(
                valueListenable: _viewModel.audioEqController.audioOnlyNotifier,
                builder: (context, isAudioOnly, _) => SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Chế độ chỉ nghe âm thanh'),
                  value: isAudioOnly,
                  onChanged: _viewModel.setAudioOnlyMode,
                ),
              ),
              const SizedBox(height: 10),
              const _PanelSectionLabel('Cải thiện âm thanh'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final mode in const [
                    (id: 'normal', label: 'Tiêu chuẩn'),
                    (id: 'loudness', label: 'Cân bằng giọng'),
                    (id: 'night', label: 'Ban đêm'),
                    (id: 'boost', label: 'Tăng âm lượng'),
                  ])
                    ChoiceChip(
                      label: Text(mode.label),
                      selected: _viewModel.audioEnhancementMode == mode.id,
                      onSelected: (_) =>
                          _viewModel.setAudioEnhancementMode(mode.id),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              ListenableBuilder(
                listenable: _viewModel.audioEqController,
                builder: (context, _) {
                  final eq = _viewModel.audioEqController;
                  final gains = eq.eqGainsDb;
                  final activePresetId = eq.activePresetId;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Expanded(
                            child: _PanelSectionLabel(
                              'Bộ cân bằng âm thanh 5 băng tần',
                            ),
                          ),
                          TextButton(
                            onPressed: eq.isFlat ? null : _viewModel.resetAudioEq,
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                            ),
                            child: const Text('Đặt lại'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final preset in WatchAudioEqController.presets)
                            ChoiceChip(
                              label: Text(preset.label),
                              selected: activePresetId == preset.id,
                              onSelected: (_) =>
                                  _viewModel.applyAudioEqPreset(preset),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      for (var i = 0;
                          i < WatchAudioEqController.bandLabels.length;
                          i++)
                        Row(
                          children: [
                            SizedBox(
                              width: 48,
                              child: Text(
                                WatchAudioEqController.bandLabels[i],
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppTheme.textSecondary,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                            Expanded(
                              child: TvFriendlySlider(
                                builder: (context, focusNode) => Slider(
                                  focusNode: focusNode,
                                  value: gains[i].clamp(-12.0, 12.0),
                                  min: -12.0,
                                  max: 12.0,
                                  divisions: 48,
                                  onChanged: (value) =>
                                      _viewModel.setAudioEqBandGain(i, value),
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 44,
                              child: Text(
                                '${gains[i] > 0.05 ? '+' : ''}${gains[i].toStringAsFixed(1)}',
                                textAlign: TextAlign.right,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.textPrimary,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                          ],
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 18),
              const _PanelSectionLabel('Hẹn giờ tắt'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final preset in SleepTimerPreset.values)
                    ChoiceChip(
                      label: Text(preset.label),
                      selected: _viewModel.sleepTimerPreset == preset,
                      onSelected: (_) => _viewModel.setSleepTimer(preset),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Tự động bỏ qua tóm tắt'),
                value: _viewModel.autoSkipRecap,
                onChanged: _viewModel.setAutoSkipRecap,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Tự động bỏ qua giới thiệu'),
                value: _viewModel.autoSkipIntro,
                onChanged: _viewModel.setAutoSkipIntro,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Tự động bỏ qua cuối phim (Outro)'),
                value: _viewModel.autoSkipOutro,
                onChanged: _viewModel.setAutoSkipOutro,
              ),
              if (_viewModel.hasNextEpisode) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Tự động chuyển tập tiếp theo'),
                  value: _viewModel.autoNextEnabled,
                  onChanged: _viewModel.setAutoNextEnabled,
                ),
                const SizedBox(height: 6),
                const _PanelSectionLabel('Đếm ngược chuyển tập'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final sec in AppSettings.allowedBingeCountdownSeconds)
                      ChoiceChip(
                        label: Text(sec == 0 ? 'Ngay lập tức' : '${sec}s'),
                        selected: _viewModel.bingeCountdownSeconds == sec,
                        onSelected: (_) =>
                            _viewModel.setBingeCountdownSeconds(sec),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Thông số phát'),
                value: _viewModel.statsOverlayVisible,
                onChanged: _viewModel.setStatsOverlayVisible,
              ),
              const Divider(height: 28, color: Colors.white12),
              _buildMomentsSection(),
              const Divider(height: 28, color: Colors.white12),
              if (_viewModel.offlineRecord == null)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.fast_forward_rounded),
                  title: const Text('Đánh dấu mốc Intro / Outro'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    _closePanel();
                    _showSkipMarkersDialog();
                  },
                ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.keyboard_outlined),
                title: const Text('Phím tắt trình phát'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  _closePanel();
                  _showShortcutsDialog();
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}
