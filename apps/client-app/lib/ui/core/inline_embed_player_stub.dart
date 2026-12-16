import 'package:flutter/material.dart';

class InlineEmbedPlayer extends StatelessWidget {
  const InlineEmbedPlayer({
    super.key,
    required this.embedUrl,
    this.directFallbackUrl,
    this.hidden = false,
    this.onOpenExternal,
  });

  final String embedUrl;
  final String? directFallbackUrl;
  final bool hidden;
  final VoidCallback? onOpenExternal;

  @override
  Widget build(BuildContext context) {
    if (hidden) {
      return const ColoredBox(color: Colors.black);
    }

    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.open_in_browser,
                size: 32,
                color: Color(0xFFEAB308),
              ),
              const SizedBox(height: 10),
              const Text(
                'Thiết bị này chưa hỗ trợ phát trực tiếp nguồn nhúng',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Color(0xFFF8FAFC),
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (onOpenExternal != null) ...[
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: onOpenExternal,
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Mở trình duyệt'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
