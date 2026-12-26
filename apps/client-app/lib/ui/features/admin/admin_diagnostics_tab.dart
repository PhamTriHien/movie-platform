part of 'admin_screen.dart';

extension _AdminDiagnosticsTab on _AdminScreenState {
  String _formatUptime(int totalSeconds) {
    if (totalSeconds <= 0) return '0s';
    final days = totalSeconds ~/ 86400;
    final hours = (totalSeconds % 86400) ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    if (days > 0) return '${days}d ${hours}h ${minutes}m';
    if (hours > 0) return '${hours}h ${minutes}m ${seconds}s';
    if (minutes > 0) return '${minutes}m ${seconds}s';
    return '${seconds}s';
  }

  String _formatBytesMb(int bytes) {
    final mb = bytes / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }

  Color _circuitStateColor(String state, ColorScheme colorScheme) {
    switch (state.toLowerCase()) {
      case 'open':
        return colorScheme.error;
      case 'half-open':
        return colorScheme.primary;
      default:
        return AppTheme.success;
    }
  }

  Color _routeLatencyColor(int p95Ms, ColorScheme colorScheme) {
    if (p95Ms >= 1000) return colorScheme.error;
    if (p95Ms >= 400) return colorScheme.primary;
    return AppTheme.success;
  }

  Future<void> _handleResetCircuits({String? providerKey}) async {
    final err = await _viewModel.resetCircuits(providerKey: providerKey);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          err ??
              (providerKey == null
                  ? 'Đã đặt lại toàn bộ mạch nguồn.'
                  : 'Đã đặt lại mạch nguồn "$providerKey".'),
        ),
      ),
    );
  }

  Future<void> _handleResetCache() async {
    final err = await _viewModel.resetCache();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(err ?? 'Đã xóa cache tổng hợp và HLS prewarm.'),
      ),
    );
  }

  Widget _buildDiagnosticsTab() {
    final diag = _viewModel.diagnostics;
    final routeMetrics = _viewModel.httpRouteMetrics;
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1040),
        child: RefreshIndicator(
          onRefresh: _viewModel.loadDiagnostics,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Trạng thái hệ thống',
                        style:
                            Theme.of(context).textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                      ),
                      if (diag != null) ...[
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: (diag.status == 'ok'
                                    ? AppTheme.success
                                    : AppTheme.danger)
                                .withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: diag.status == 'ok'
                                  ? AppTheme.success
                                  : AppTheme.danger,
                            ),
                          ),
                          child: Text(
                            diag.status.toUpperCase(),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: diag.status == 'ok'
                                  ? AppTheme.success
                                  : AppTheme.danger,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _viewModel.isLoadingDiagnostics
                            ? null
                            : _viewModel.loadDiagnostics,
                        icon: _viewModel.isLoadingDiagnostics
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.refresh, size: 18),
                        label: const Text('Tải lại'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _viewModel.isResettingAllCircuits
                            ? null
                            : () => _handleResetCircuits(),
                        icon: _viewModel.isResettingAllCircuits
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.restart_alt, size: 18),
                        label: const Text('Đặt lại mạch nguồn'),
                      ),
                      FilledButton.icon(
                        onPressed: _viewModel.isResettingCache
                            ? null
                            : _handleResetCache,
                        icon: _viewModel.isResettingCache
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(
                                Icons.cleaning_services_outlined,
                                size: 18,
                              ),
                        label: const Text('Xóa cache tổng hợp'),
                      ),
                    ],
                  ),
                ],
              ),
              if (_viewModel.diagnosticsError != null) ...[
                const SizedBox(height: 12),
                Text(
                  _viewModel.diagnosticsError!,
                  style: const TextStyle(color: AppTheme.danger),
                ),
              ],
              if (diag == null) ...[
                const SizedBox(height: 24),
                Center(
                  child: _viewModel.isLoadingDiagnostics
                      ? const CircularProgressIndicator()
                      : const Text(
                          'Chưa có dữ liệu chẩn đoán hệ thống.',
                          style: TextStyle(color: AppTheme.textSecondary),
                        ),
                ),
              ] else ...[
                const SizedBox(height: 14),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    _AdminMetricTile(
                      label: 'Trạng thái máy chủ',
                      value: diag.status.toUpperCase(),
                    ),
                    _AdminMetricTile(
                      label: 'Uptime',
                      value: _formatUptime(diag.uptimeSeconds),
                    ),
                    _AdminMetricTile(
                      label: 'Bộ nhớ (RSS / Heap)',
                      value:
                          '${diag.rssMb.toStringAsFixed(1)} / ${diag.heapUsedMb.toStringAsFixed(1)} MB',
                    ),
                    _AdminMetricTile(
                      label: 'HTTP p95 / Avg',
                      value:
                          '${diag.httpMetrics.p95Ms} ms / ${diag.httpMetrics.avgMs.toStringAsFixed(1)} ms',
                    ),
                    _AdminMetricTile(
                      label: 'HTTP Requests / Lỗi',
                      value:
                          '${diag.httpMetrics.requests} (${(diag.httpMetrics.errorRate * 100).toStringAsFixed(2)}%)',
                    ),
                    _AdminMetricTile(
                      label: 'SSE Active (Conn / Users)',
                      value:
                          '${diag.sse.activeConnections} / ${diag.sse.activeUsers}',
                    ),
                    _AdminMetricTile(
                      label: 'HLS Prewarm Cache',
                      value:
                          '${diag.hlsPrewarm.playlists} PL · ${diag.hlsPrewarm.segments} seg (${_formatBytesMb(diag.hlsPrewarm.segmentBytes)})',
                    ),
                    _AdminMetricTile(
                      label: 'Playback Leases',
                      value: '${diag.activePlaybackLeases}',
                    ),
                  ],
                ),
                if (diag.checks.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  Text(
                    'Kết nối dịch vụ hạ tầng',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final entry in diag.checks.entries)
                        Chip(
                          avatar: Icon(
                            entry.value.ok
                                ? Icons.check_circle_outline
                                : (entry.value.configured
                                    ? Icons.error_outline
                                    : Icons.remove_circle_outline),
                            size: 16,
                            color: entry.value.ok
                                ? AppTheme.success
                                : (entry.value.configured
                                    ? AppTheme.danger
                                    : AppTheme.textSecondary),
                          ),
                          label: Text(
                            entry.value.latencyMs != null
                                ? '${entry.key} (${entry.value.latencyMs}ms)'
                                : entry.key,
                          ),
                        ),
                    ],
                  ),
                ],
                if (routeMetrics.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Text(
                    'Độ trễ HTTP theo tuyến API (${routeMetrics.length})',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const SizedBox(height: 10),
                  Card(
                    color: colors.surface,
                    clipBehavior: Clip.antiAlias,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        headingRowColor: WidgetStatePropertyAll(
                          colors.surfaceElevated,
                        ),
                        columns: const [
                          DataColumn(label: Text('Tuyến API')),
                          DataColumn(label: Text('Requests'), numeric: true),
                          DataColumn(label: Text('Lỗi'), numeric: true),
                          DataColumn(label: Text('Avg'), numeric: true),
                          DataColumn(label: Text('p95'), numeric: true),
                        ],
                        rows: [
                          for (final route in routeMetrics)
                            DataRow(
                              cells: [
                                DataCell(
                                  Text(
                                    route.route,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    '${route.count}',
                                    style: AppTheme.tabularFigures,
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    '${route.errorCount}',
                                    style: AppTheme.tabularFigures.copyWith(
                                      color: route.errorCount > 0
                                          ? AppTheme.danger
                                          : AppTheme.textPrimary,
                                    ),
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    '${route.avgMs.toStringAsFixed(1)} ms',
                                    style: AppTheme.tabularFigures,
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    '${route.p95Ms} ms',
                                    style: AppTheme.tabularFigures.copyWith(
                                      fontWeight: FontWeight.w700,
                                      color: _routeLatencyColor(
                                        route.p95Ms,
                                        colorScheme,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                Text(
                  'Sức khỏe mạch nguồn phát (${diag.providers.length})',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 10),
                if (diag.providers.isEmpty)
                  Card(
                    color: colors.surface,
                    child: const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text(
                        'Chưa ghi nhận lưu lượng mạch nguồn phát.',
                        style: TextStyle(color: AppTheme.textSecondary),
                      ),
                    ),
                  )
                else
                  Card(
                    color: colors.surface,
                    clipBehavior: Clip.antiAlias,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        headingRowColor: WidgetStatePropertyAll(
                          colors.surfaceElevated,
                        ),
                        columns: const [
                          DataColumn(label: Text('Nguồn')),
                          DataColumn(label: Text('Trạng thái')),
                          DataColumn(label: Text('EMA Latency')),
                          DataColumn(label: Text('Thành công'), numeric: true),
                          DataColumn(label: Text('Lỗi'), numeric: true),
                          DataColumn(label: Text('Thao tác')),
                        ],
                        rows: [
                          for (final provider in diag.providers)
                            DataRow(
                              cells: [
                                DataCell(
                                  Text(
                                    provider.providerKey,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                DataCell(
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: _circuitStateColor(
                                        provider.state,
                                        colorScheme,
                                      ).withValues(alpha: 0.16),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: _circuitStateColor(
                                          provider.state,
                                          colorScheme,
                                        ),
                                      ),
                                    ),
                                    child: Text(
                                      provider.state,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: _circuitStateColor(
                                          provider.state,
                                          colorScheme,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    provider.emaLatencyMs != null
                                        ? '${provider.emaLatencyMs} ms'
                                        : '-',
                                    style: AppTheme.tabularFigures,
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    '${provider.successes}',
                                    style: AppTheme.tabularFigures,
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    '${provider.failures}',
                                    style: AppTheme.tabularFigures.copyWith(
                                      color: provider.failures > 0
                                          ? AppTheme.danger
                                          : AppTheme.textPrimary,
                                    ),
                                  ),
                                ),
                                DataCell(
                                  TextButton.icon(
                                    onPressed: _viewModel.isResettingCircuit(
                                      provider.providerKey,
                                    )
                                        ? null
                                        : () => _handleResetCircuits(
                                              providerKey: provider.providerKey,
                                            ),
                                    icon: _viewModel.isResettingCircuit(
                                      provider.providerKey,
                                    )
                                        ? const SizedBox(
                                            width: 14,
                                            height: 14,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Icon(
                                            Icons.restart_alt,
                                            size: 16,
                                          ),
                                    label: const Text('Đặt lại mạch nguồn'),
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
