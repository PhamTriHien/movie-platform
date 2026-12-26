part of 'admin_screen.dart';

extension _AdminAnalyticsTab on _AdminScreenState {
  Widget _buildAnalyticsTab() {
    final summary = _viewModel.telemetrySummary;
    final logs = _viewModel.auditLogs;
    final isLoadingTab = _viewModel.isTabLoading(AdminViewModel.tabAnalytics) &&
        summary == null &&
        logs.isEmpty;

    if (isLoadingTab) {
      return const Center(child: CircularProgressIndicator());
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: RefreshIndicator(
          onRefresh: () => _viewModel.refreshTab(AdminViewModel.tabAnalytics),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (summary != null) ...[
                Text(
                  'Tổng quan chất lượng phát & vận hành (${summary.windowDays} ngày)',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    _AdminMetricTile(
                      label: 'Lượt bắt đầu xem',
                      value: '${summary.startupCount}',
                    ),
                    _AdminMetricTile(
                      label: 'Thời gian khởi phát TB',
                      value: summary.avgStartupMs != null
                          ? '${summary.avgStartupMs} ms'
                          : '-',
                    ),
                    _AdminMetricTile(
                      label: 'Tỷ lệ lỗi phát',
                      value: '${summary.errorRatePercent}%',
                    ),
                    _AdminMetricTile(
                      label: 'Lượt giật / đệm lại',
                      value: '${summary.rebufferCount}',
                    ),
                    _AdminMetricTile(
                      label: 'Hoàn tất xem',
                      value: '${summary.completeCount}',
                    ),
                    _AdminMetricTile(
                      label: 'Phòng xem chung',
                      value:
                          '${summary.activeWatchPartyRooms} (${summary.watchPartyParticipants} người)',
                    ),
                    _AdminMetricTile(
                      label: 'Báo cáo đang mở',
                      value: '${summary.openReportsCount}',
                    ),
                    _AdminMetricTile(
                      label: 'Mã ưu đãi / Phim thuê',
                      value:
                          '${summary.activeVouchersCount} / ${summary.activeRentalsCount}',
                    ),
                  ],
                ),
                if (summary.bySource.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Text(
                    'Độ ổn định theo nguồn phát',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const SizedBox(height: 8),
                  for (final src in summary.bySource)
                    Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        dense: true,
                        title: Text(
                          src.source,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          'Khởi phát: ${src.starts} · Giật/đệm: ${src.rebuffers} · Lỗi: ${src.errors}',
                          style: const TextStyle(color: AppTheme.textSecondary),
                        ),
                      ),
                    ),
                ],
              ] else
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    'Chưa có dữ liệu phân tích chất lượng phát.',
                    style: TextStyle(color: AppTheme.textSecondary),
                  ),
                ),
              const SizedBox(height: 20),
              Text(
                'Nhật ký thao tác quản trị (${logs.length})',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 8),
              if (logs.isEmpty)
                const Text(
                  'Chưa có nhật ký quản trị.',
                  style: TextStyle(color: AppTheme.textSecondary),
                )
              else
                for (final log in logs)
                  Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      dense: true,
                      title: Text(
                        '${log.action} · ${log.entityType}',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        '${log.createdAt.toLocal().toString().split('.').first}'
                        '${log.entityId != null ? ' · Mã ${log.entityId}' : ''}',
                        style: const TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}
