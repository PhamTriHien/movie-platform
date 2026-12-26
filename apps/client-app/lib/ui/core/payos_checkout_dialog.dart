import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../domain/models/billing_models.dart';
import 'app_theme.dart';

class PayOsCheckoutDialog extends StatefulWidget {
  const PayOsCheckoutDialog({
    super.key,
    required this.title,
    required this.checkout,
    required this.onPollOrderStatus,
  });

  final String title;
  final PayOsCheckoutResponse checkout;
  final Future<PayOsOrderStatus?> Function(int orderCode) onPollOrderStatus;

  @override
  State<PayOsCheckoutDialog> createState() => _PayOsCheckoutDialogState();
}

class _PayOsCheckoutDialogState extends State<PayOsCheckoutDialog> {
  Timer? _pollTimer;
  String _statusText = 'Đang chờ xác nhận thanh toán...';
  bool _isTerminalFailure = false;
  bool _isChecking = false;

  @override
  void initState() {
    super.initState();
    _pollTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => _pollStatus(),
    );
  }

  Future<void> _pollStatus() async {
    if (_isChecking || !mounted) return;
    _isChecking = true;
    try {
      final result = await widget.onPollOrderStatus(widget.checkout.orderCode);
      if (!mounted || result == null) return;
      if (result.isPaid) {
        _pollTimer?.cancel();
        Navigator.of(context).pop(true);
        return;
      }
      if (result.isTerminalFailure) {
        _pollTimer?.cancel();
        setState(() {
          _isTerminalFailure = true;
          _statusText = 'Giao dịch đã bị hủy hoặc không thành công.';
        });
      }
    } finally {
      _isChecking = false;
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qrData = widget.checkout.qrCode?.trim() ?? '';
    return AlertDialog(
      title: Text(widget.title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Mã đơn hàng: ${widget.checkout.orderCode}'),
            const SizedBox(height: 6),
            Text(
              'Số tiền: ${formatCurrencyVnd(widget.checkout.amountVnd)}',
              style: TextStyle(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (widget.checkout.discountVnd > 0) ...[
              const SizedBox(height: 4),
              Text(
                'Đã giảm ${formatCurrencyVnd(widget.checkout.discountVnd)}'
                '${widget.checkout.voucherCode != null ? ' (Mã ${widget.checkout.voucherCode})' : ''}',
                style: const TextStyle(
                  color: Colors.greenAccent,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            if (qrData.isNotEmpty) ...[
              const SizedBox(height: 14),
              Center(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: QrImageView(
                    data: qrData,
                    version: QrVersions.auto,
                    size: 210,
                    backgroundColor: Colors.white,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                if (!_isTerminalFailure)
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  const Icon(
                    Icons.error_outline,
                    size: 16,
                    color: Colors.redAccent,
                  ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _statusText,
                    style: TextStyle(
                      fontSize: 13,
                      color: _isTerminalFailure
                          ? Colors.redAccent
                          : AppTheme.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Text(
              'Liên kết thanh toán VietQR:',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            SelectableText(
              widget.checkout.checkoutUrl,
              style: const TextStyle(
                fontSize: 13,
                color: AppTheme.textSecondary,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            Clipboard.setData(
              ClipboardData(text: widget.checkout.checkoutUrl),
            );
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Đã sao chép liên kết thanh toán.'),
              ),
            );
          },
          child: const Text('Sao chép'),
        ),
        FilledButton.icon(
          onPressed: () async {
            final uri = Uri.tryParse(widget.checkout.checkoutUrl);
            if (uri != null) {
              await launchUrl(uri, mode: LaunchMode.externalApplication);
            }
          },
          icon: const Icon(Icons.open_in_new, size: 18),
          label: const Text('Mở trang thanh toán'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Đóng'),
        ),
      ],
    );
  }
}
