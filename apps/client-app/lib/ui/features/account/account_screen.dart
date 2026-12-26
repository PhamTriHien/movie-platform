import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/platform/platform_info.dart';
import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/billing_repository.dart';
import '../../../data/repositories/coin_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../data/services/app_update_service.dart';
import '../../../data/services/pwa_install_service.dart';
import '../../../domain/models/app_settings.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../core/app_brand_logo.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/proxied_image_url.dart';
import '../../core/skeleton_box.dart';
import '../../core/tv_focus_utils.dart';
import 'account_view_model.dart';

class AccountScreen extends StatefulWidget {
  const AccountScreen({
    super.key,
    required this.authSession,
    required this.billingRepository,
    required this.settingsRepository,
    this.profileRepository,
    this.coinRepository,
    this.userSyncRepository,
    this.activityBus,
    this.consumePendingAuthError,
    this.appUpdateService,
    this.pwaInstallService,
  });

  final AuthSessionPort authSession;
  final BillingRepository billingRepository;
  final SettingsRepository settingsRepository;
  final ProfileRepository? profileRepository;
  final CoinRepository? coinRepository;
  final UserSyncRepository? userSyncRepository;
  final UserActivityBus? activityBus;
  final String? Function()? consumePendingAuthError;
  final AppUpdateService? appUpdateService;
  final PwaInstallService? pwaInstallService;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  late final AccountViewModel _viewModel;
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  final _nameController = TextEditingController();
  late final TextEditingController _serverUrlController;
  bool _isRegisterMode = false;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;
  bool _handledRecoveryPrompt = false;

  @override
  void initState() {
    super.initState();
    final updateService = widget.appUpdateService ?? AppUpdateService.shared;
    _viewModel = AccountViewModel(
      authSession: widget.authSession,
      billingRepository: widget.billingRepository,
      settingsRepository: widget.settingsRepository,
      profileRepository: widget.profileRepository,
      coinRepository: widget.coinRepository,
      userSyncRepository: widget.userSyncRepository,
      activityBus: widget.activityBus,
      loadAppVersion: updateService.getCurrentVersion,
      checkAppUpdate: () async {
        final info = await updateService.checkForUpdate();
        return (
          currentVersion: info.currentVersion,
          latestVersion: info.latestVersion,
          hasUpdate: info.hasUpdate,
          releaseUrl: info.releaseUrl,
          releaseNotes: info.releaseNotes,
        );
      },
    );
    final pendingError = widget.consumePendingAuthError?.call();
    if (pendingError != null && pendingError.trim().isNotEmpty) {
      _viewModel.setInitialError(pendingError);
      _viewModel.load(preserveError: true);
    } else {
      _viewModel.load();
    }
    _viewModel.addListener(_checkPendingPasswordRecovery);
    _serverUrlController = TextEditingController(text: _viewModel.apiBaseUrl);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkPendingPasswordRecovery();
    });
  }

  void _checkPendingPasswordRecovery() {
    if (!mounted || _handledRecoveryPrompt) return;
    if (_viewModel.isSignedIn && _viewModel.pendingPasswordRecovery) {
      _handledRecoveryPrompt = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _viewModel.clearPendingPasswordRecovery();
        _openChangePasswordDialog();
      });
    }
  }

  @override
  void dispose() {
    _viewModel.removeListener(_checkPendingPasswordRecovery);
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _nameController.dispose();
    _serverUrlController.dispose();
    _viewModel.dispose();
    super.dispose();
  }

  Future<void> _submitAuth() async {
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    if (email.isEmpty || password.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Vui lòng nhập đầy đủ email và mật khẩu.'),
        ),
      );
      return;
    }

    if (!email.contains('@') || !email.contains('.')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Vui lòng nhập địa chỉ email hợp lệ.'),
        ),
      );
      return;
    }

    if (_isRegisterMode) {
      if (password.length < 6) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Mật khẩu phải có ít nhất 6 ký tự.'),
          ),
        );
        return;
      }
      if (password != _confirmPasswordController.text) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Xác nhận mật khẩu không khớp.'),
          ),
        );
        return;
      }
      await _viewModel.signUp(
        email: email,
        password: password,
        displayName: _nameController.text.trim(),
      );
    } else {
      await _viewModel.signIn(email: email, password: password);
    }
  }

  Future<void> _signInWithProvider(String provider) async {
    await _viewModel.signInWithOAuthProvider(
      provider,
      openExternalUrl: (uri) => launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      ),
    );
    if (!mounted) return;
    if (PlatformInfo.isAndroid || PlatformInfo.isIOS) {
      final feedback = _viewModel.errorMessage ?? _viewModel.infoMessage;
      if (feedback != null && feedback.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(feedback)),
        );
      }
    }
  }

  Future<String?> _promptPinDialog({
    required String title,
    required String subtitle,
    String confirmLabel = 'Xác nhận',
  }) async {
    final pinController = TextEditingController();
    try {
      return await showAppDialog<String>(
        context: context,
        builder: (dialogContext) {
          return AlertDialog(
            title: Text(title),
            content: SizedBox(
              width: 340,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    subtitle,
                    style: const TextStyle(color: AppTheme.textSecondary),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: pinController,
                    obscureText: true,
                    maxLength: 4,
                    keyboardType: TextInputType.number,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'Mã PIN (4 chữ số)',
                    ),
                    onSubmitted: (val) =>
                        Navigator.of(dialogContext).pop(val.trim()),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Hủy'),
              ),
              FilledButton(
                onPressed: () =>
                    Navigator.of(dialogContext).pop(pinController.text.trim()),
                child: Text(confirmLabel),
              ),
            ],
          );
        },
      );
    } finally {
      pinController.dispose();
    }
  }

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

  Future<void> _openCreateViewerProfileDialog() async {
    final nameController = TextEditingController();
    final pinController = TextEditingController();
    var maxMaturity = ViewerProfile.maturityAdult;
    var selectedColor = 0xFFEAB308;
    const palette = [
      0xFFEAB308,
      0xFF38BDF8,
      0xFF34D399,
      0xFFF472B6,
      0xFFA78BFA,
    ];
    final messenger = ScaffoldMessenger.of(context);

    try {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              return AlertDialog(
                title: const Text('Thêm hồ sơ người xem'),
                content: SizedBox(
                  width: 380,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextField(
                          controller: nameController,
                          maxLength: 32,
                          decoration: const InputDecoration(
                            labelText: 'Tên hồ sơ',
                            hintText: 'Ví dụ: Gia đình, Bé Na...',
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Màu đại diện',
                          style: TextStyle(
                            fontSize: 13,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 10,
                          children: [
                            for (final colorHex in palette)
                              TvFocusable(
                                borderRadius: BorderRadius.circular(999),
                                focusBorderWidth: 2.5,
                                ensureVisible: false,
                                onTap: () => setDialogState(
                                  () => selectedColor = colorHex,
                                ),
                                builder: (_, _, _) => CircleAvatar(
                                  radius: 15,
                                  backgroundColor: Color(colorHex),
                                  child: selectedColor == colorHex
                                      ? const Icon(
                                          Icons.check,
                                          size: 16,
                                          color: Colors.black,
                                        )
                                      : null,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        const Text(
                          'Độ tuổi nội dung',
                          style: TextStyle(
                            fontSize: 13,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final tier in ViewerProfile.allowedMaturities)
                              ChoiceChip(
                                label: Text(_maturityLabel(tier)),
                                selected: maxMaturity == tier,
                                onSelected: (_) => setDialogState(
                                  () => maxMaturity = tier,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: pinController,
                          obscureText: true,
                          maxLength: 4,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Mã PIN hồ sơ (tùy chọn, 4 chữ số)',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: const Text('Hủy'),
                  ),
                  FilledButton(
                    onPressed: () async {
                      final rawPin = pinController.text.trim();
                      final error = await _viewModel.createViewerProfile(
                        name: nameController.text,
                        isKids: maxMaturity == ViewerProfile.maturityKids,
                        avatarColorHex: selectedColor,
                        maxMaturity: maxMaturity,
                        pin: rawPin.isEmpty ? null : rawPin,
                      );
                      if (!dialogContext.mounted) return;
                      if (error != null) {
                        messenger.showSnackBar(SnackBar(content: Text(error)));
                        return;
                      }
                      Navigator.of(dialogContext).pop();
                      messenger.showSnackBar(
                        const SnackBar(content: Text('Đã tạo hồ sơ mới.')),
                      );
                    },
                    child: const Text('Tạo hồ sơ'),
                  ),
                ],
              );
            },
          );
        },
      );
    } finally {
      nameController.dispose();
      pinController.dispose();
    }
  }

  Future<void> _openEditViewerProfileDialog(ViewerProfile target) async {
    final nameController = TextEditingController(text: target.name);
    var maxMaturity = target.isKids
        ? ViewerProfile.maturityKids
        : target.maxMaturity;
    var selectedColor = target.avatarColorHex;
    var hasProfilePin = target.hasPin;
    const palette = [
      0xFFEAB308,
      0xFF38BDF8,
      0xFF34D399,
      0xFFF472B6,
      0xFFA78BFA,
    ];
    final messenger = ScaffoldMessenger.of(context);

    try {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              return AlertDialog(
                title: const Text('Chỉnh sửa hồ sơ người xem'),
                content: SizedBox(
                  width: 380,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextField(
                          controller: nameController,
                          maxLength: 32,
                          decoration: const InputDecoration(
                            labelText: 'Tên hồ sơ',
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Màu đại diện',
                          style: TextStyle(
                            fontSize: 13,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 10,
                          children: [
                            for (final colorHex in palette)
                              TvFocusable(
                                borderRadius: BorderRadius.circular(999),
                                focusBorderWidth: 2.5,
                                ensureVisible: false,
                                onTap: () => setDialogState(
                                  () => selectedColor = colorHex,
                                ),
                                builder: (_, _, _) => CircleAvatar(
                                  radius: 15,
                                  backgroundColor: Color(colorHex),
                                  child: selectedColor == colorHex
                                      ? const Icon(
                                          Icons.check,
                                          size: 16,
                                          color: Colors.black,
                                        )
                                      : null,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        const Text(
                          'Độ tuổi nội dung',
                          style: TextStyle(
                            fontSize: 13,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final tier in ViewerProfile.allowedMaturities)
                              ChoiceChip(
                                label: Text(_maturityLabel(tier)),
                                selected: maxMaturity == tier,
                                onSelected: (_) => setDialogState(
                                  () => maxMaturity = tier,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        const Text(
                          'Khóa mã PIN hồ sơ',
                          style: TextStyle(
                            fontSize: 13,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: () async {
                                final newPin = await _promptPinDialog(
                                  title: hasProfilePin
                                      ? 'Đổi mã PIN hồ sơ'
                                      : 'Đặt mã PIN hồ sơ',
                                  subtitle:
                                      'Nhập 4 chữ số để khóa khi chuyển vào hồ sơ "${target.name}".',
                                  confirmLabel: 'Lưu PIN',
                                );
                                if (newPin == null || !dialogContext.mounted) {
                                  return;
                                }
                                final err = await _viewModel.setViewerProfilePin(
                                  target.id,
                                  newPin,
                                );
                                if (!dialogContext.mounted) return;
                                if (err != null) {
                                  messenger.showSnackBar(
                                    SnackBar(content: Text(err)),
                                  );
                                  return;
                                }
                                setDialogState(() => hasProfilePin = true);
                                messenger.showSnackBar(
                                  const SnackBar(
                                    content: Text('Đã lưu mã PIN hồ sơ.'),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.lock_outline, size: 16),
                              label: Text(
                                hasProfilePin ? 'Đổi mã PIN' : 'Đặt mã PIN',
                              ),
                            ),
                            if (hasProfilePin)
                              TextButton.icon(
                                onPressed: () async {
                                  final currentPin = await _promptPinDialog(
                                    title: 'Gỡ mã PIN hồ sơ',
                                    subtitle:
                                        'Nhập mã PIN 4 chữ số hiện tại để gỡ khóa.',
                                    confirmLabel: 'Gỡ PIN',
                                  );
                                  if (currentPin == null ||
                                      !dialogContext.mounted) {
                                    return;
                                  }
                                  final err =
                                      await _viewModel.setViewerProfilePin(
                                    target.id,
                                    null,
                                    currentPin: currentPin,
                                  );
                                  if (!dialogContext.mounted) return;
                                  if (err != null) {
                                    messenger.showSnackBar(
                                      SnackBar(content: Text(err)),
                                    );
                                    return;
                                  }
                                  setDialogState(() => hasProfilePin = false);
                                  messenger.showSnackBar(
                                    const SnackBar(
                                      content: Text('Đã gỡ mã PIN hồ sơ.'),
                                    ),
                                  );
                                },
                                icon: const Icon(
                                  Icons.lock_open_outlined,
                                  size: 16,
                                ),
                                label: const Text('Gỡ PIN'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: const Text('Hủy'),
                  ),
                  FilledButton(
                    onPressed: () async {
                      final isKids = maxMaturity == ViewerProfile.maturityKids;
                      String? pin;
                      if (target.isKids &&
                          !isKids &&
                          _viewModel.hasKidsPin) {
                        pin = await _promptPinDialog(
                          title: 'Nhập mã PIN phụ huynh',
                          subtitle:
                              'Cần xác thực mã PIN để tắt chế độ trẻ em.',
                        );
                        if (pin == null || !dialogContext.mounted) return;
                      }
                      final latestTarget = _viewModel.viewerProfiles
                          .cast<ViewerProfile?>()
                          .firstWhere(
                            (p) => p?.id == target.id,
                            orElse: () => target,
                          )!;
                      final error = await _viewModel.updateViewerProfile(
                        latestTarget,
                        name: nameController.text,
                        isKids: isKids,
                        avatarColorHex: selectedColor,
                        maxMaturity: maxMaturity,
                        pin: pin,
                      );
                      if (!dialogContext.mounted) return;
                      if (error != null) {
                        messenger.showSnackBar(SnackBar(content: Text(error)));
                        return;
                      }
                      Navigator.of(dialogContext).pop();
                      messenger.showSnackBar(
                        const SnackBar(content: Text('Đã cập nhật hồ sơ.')),
                      );
                    },
                    child: const Text('Lưu'),
                  ),
                ],
              );
            },
          );
        },
      );
    } finally {
      nameController.dispose();
    }
  }

  Future<void> _openManageKidsPinDialog() async {
    final hasPin = _viewModel.hasKidsPin;
    final messenger = ScaffoldMessenger.of(context);

    if (hasPin) {
      final currentPin = await _promptPinDialog(
        title: 'Gỡ mã PIN phụ huynh',
        subtitle: 'Nhập mã PIN 4 chữ số hiện tại để tắt bảo vệ.',
        confirmLabel: 'Gỡ mã PIN',
      );
      if (currentPin == null || !mounted) return;
      final error = await _viewModel.clearKidsPin(currentPin);
      messenger.showSnackBar(
        SnackBar(content: Text(error ?? 'Đã gỡ mã PIN phụ huynh.')),
      );
      return;
    }

    final newPin = await _promptPinDialog(
      title: 'Đặt mã PIN phụ huynh',
      subtitle: 'Nhập 4 chữ số dùng để khóa khi thoát chế độ trẻ em.',
      confirmLabel: 'Lưu mã PIN',
    );
    if (newPin == null || !mounted) return;
    final error = await _viewModel.setKidsPin(newPin);
    messenger.showSnackBar(
      SnackBar(content: Text(error ?? 'Đã thiết lập mã PIN phụ huynh.')),
    );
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

  Widget _buildAdminCard() {
    if (!_viewModel.isAdmin) {
      return const SizedBox.shrink();
    }
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: AppTheme.navIndicator,
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Icon(
            Icons.admin_panel_settings_outlined,
            color: AppTheme.primary,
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

  Future<void> _openServerSettingsDialog() async {
    _serverUrlController.text = _viewModel.apiBaseUrl;
    final messenger = ScaffoldMessenger.of(context);
    await showAppDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Cài đặt máy chủ'),
          content: SizedBox(
            width: 400,
            child: TextField(
              controller: _serverUrlController,
              decoration: const InputDecoration(
                labelText: 'Địa chỉ máy chủ',
                hintText: 'http://localhost:4000',
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: () async {
                final error =
                    await _viewModel.updateApiBaseUrl(_serverUrlController.text);
                if (!dialogContext.mounted) return;
                if (error != null) {
                  messenger.showSnackBar(SnackBar(content: Text(error)));
                  return;
                }
                Navigator.of(dialogContext).pop();
                messenger.showSnackBar(
                  const SnackBar(
                    content: Text('Đã cập nhật địa chỉ máy chủ.'),
                  ),
                );
                await _viewModel.load();
              },
              child: const Text('Lưu'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _openForgotPasswordDialog() async {
    final resetEmailController = TextEditingController(
      text: _emailController.text.trim(),
    );
    final messenger = ScaffoldMessenger.of(context);
    var isSubmitting = false;

    try {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              return AlertDialog(
                title: const Text('Quên mật khẩu'),
                content: SizedBox(
                  width: 400,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Nhập email tài khoản để nhận liên kết đặt lại mật khẩu.',
                        style: TextStyle(color: AppTheme.textSecondary),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: resetEmailController,
                        keyboardType: TextInputType.emailAddress,
                        decoration: const InputDecoration(labelText: 'Email'),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: isSubmitting
                        ? null
                        : () => Navigator.of(dialogContext).pop(),
                    child: const Text('Hủy'),
                  ),
                  FilledButton(
                    onPressed: isSubmitting
                        ? null
                        : () async {
                            final email = resetEmailController.text.trim();
                            if (email.isEmpty) {
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text('Vui lòng nhập email.'),
                                ),
                              );
                              return;
                            }
                            setDialogState(() => isSubmitting = true);
                            final error = await _viewModel
                                .sendPasswordResetEmail(email);
                            if (!dialogContext.mounted) return;
                            setDialogState(() => isSubmitting = false);
                            if (error != null) {
                              messenger.showSnackBar(
                                SnackBar(content: Text(error)),
                              );
                              return;
                            }
                            Navigator.of(dialogContext).pop();
                            messenger.showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Đã gửi email đặt lại mật khẩu. Vui lòng kiểm tra hộp thư.',
                                ),
                              ),
                            );
                          },
                    child: Text(isSubmitting ? 'Đang gửi...' : 'Gửi yêu cầu'),
                  ),
                ],
              );
            },
          );
        },
      );
    } finally {
      resetEmailController.dispose();
    }
  }

  Future<void> _openEditProfileDialog() async {
    final profile = _viewModel.profile;
    final displayNameController = TextEditingController(
      text: profile?.displayName ?? '',
    );
    final avatarUrlController = TextEditingController(
      text: profile?.avatarUrl ?? '',
    );
    final messenger = ScaffoldMessenger.of(context);
    var isSaving = false;

    try {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              return AlertDialog(
                title: const Text('Sửa hồ sơ'),
                content: SizedBox(
                  width: 420,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextField(
                        controller: displayNameController,
                        decoration: const InputDecoration(
                          labelText: 'Tên hiển thị',
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: avatarUrlController,
                        keyboardType: TextInputType.url,
                        decoration: const InputDecoration(
                          labelText: 'Liên kết ảnh đại diện',
                          hintText: 'https://...',
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: isSaving
                        ? null
                        : () => Navigator.of(dialogContext).pop(),
                    child: const Text('Hủy'),
                  ),
                  FilledButton(
                    onPressed: isSaving
                        ? null
                        : () async {
                            setDialogState(() => isSaving = true);
                            final error = await _viewModel.updateProfile(
                              displayName: displayNameController.text.trim(),
                              avatarUrl: avatarUrlController.text.trim(),
                            );
                            if (!dialogContext.mounted) return;
                            setDialogState(() => isSaving = false);
                            if (error != null) {
                              messenger.showSnackBar(
                                SnackBar(content: Text(error)),
                              );
                              return;
                            }
                            Navigator.of(dialogContext).pop();
                            messenger.showSnackBar(
                              const SnackBar(
                                content: Text('Đã cập nhật hồ sơ thành công.'),
                              ),
                            );
                          },
                    child: Text(isSaving ? 'Đang lưu...' : 'Lưu'),
                  ),
                ],
              );
            },
          );
        },
      );
    } finally {
      displayNameController.dispose();
      avatarUrlController.dispose();
    }
  }

  Future<void> _openChangePasswordDialog() async {
    final newPasswordController = TextEditingController();
    final confirmPasswordController = TextEditingController();
    final messenger = ScaffoldMessenger.of(context);
    var isSaving = false;

    try {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              return AlertDialog(
                title: const Text('Đổi mật khẩu'),
                content: SizedBox(
                  width: 400,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextField(
                        controller: newPasswordController,
                        obscureText: true,
                        decoration: const InputDecoration(
                          labelText: 'Mật khẩu mới',
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: confirmPasswordController,
                        obscureText: true,
                        decoration: const InputDecoration(
                          labelText: 'Xác nhận mật khẩu mới',
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: isSaving
                        ? null
                        : () => Navigator.of(dialogContext).pop(),
                    child: const Text('Hủy'),
                  ),
                  FilledButton(
                    onPressed: isSaving
                        ? null
                        : () async {
                            final next = newPasswordController.text;
                            final confirm = confirmPasswordController.text;
                            if (next.length < 6) {
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Mật khẩu mới phải có ít nhất 6 ký tự.',
                                  ),
                                ),
                              );
                              return;
                            }
                            if (next != confirm) {
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Xác nhận mật khẩu không khớp.',
                                  ),
                                ),
                              );
                              return;
                            }
                            setDialogState(() => isSaving = true);
                            final error = await _viewModel.changePassword(next);
                            if (!dialogContext.mounted) return;
                            setDialogState(() => isSaving = false);
                            if (error != null) {
                              messenger.showSnackBar(
                                SnackBar(content: Text(error)),
                              );
                              return;
                            }
                            Navigator.of(dialogContext).pop();
                            messenger.showSnackBar(
                              const SnackBar(
                                content: Text('Đã đổi mật khẩu thành công.'),
                              ),
                            );
                          },
                    child: Text(isSaving ? 'Đang cập nhật...' : 'Cập nhật'),
                  ),
                ],
              );
            },
          );
        },
      );
    } finally {
      newPasswordController.dispose();
      confirmPasswordController.dispose();
    }
  }

  Future<void> _confirmDeleteAccount() async {
    final confirmController = TextEditingController();
    final messenger = ScaffoldMessenger.of(context);
    var isDeleting = false;

    try {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              final canConfirm =
                  confirmController.text.trim().toUpperCase() == 'XOA';
              return AlertDialog(
                title: const Text('Xóa tài khoản'),
                content: SizedBox(
                  width: 400,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Thao tác này sẽ xóa vĩnh viễn dữ liệu tài khoản của bạn và không thể khôi phục. Nhập XOA vào ô bên dưới để xác nhận.',
                        style: TextStyle(color: AppTheme.textSecondary),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: confirmController,
                        autofocus: true,
                        decoration: const InputDecoration(
                          labelText: 'Nhập XOA để xác nhận',
                        ),
                        onChanged: (_) => setDialogState(() {}),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: isDeleting
                        ? null
                        : () => Navigator.of(dialogContext).pop(),
                    child: const Text('Hủy'),
                  ),
                  FilledButton(
                    onPressed: (!canConfirm || isDeleting)
                        ? null
                        : () async {
                            setDialogState(() => isDeleting = true);
                            final error = await _viewModel.deleteAccount();
                            if (!dialogContext.mounted) return;
                            setDialogState(() => isDeleting = false);
                            if (error != null) {
                              messenger.showSnackBar(
                                SnackBar(content: Text(error)),
                              );
                              return;
                            }
                            Navigator.of(dialogContext).pop();
                            messenger.showSnackBar(
                              const SnackBar(
                                content: Text('Tài khoản đã được xóa.'),
                              ),
                            );
                          },
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.redAccent,
                    ),
                    child: Text(isDeleting ? 'Đang xóa...' : 'Xác nhận xóa'),
                  ),
                ],
              );
            },
          );
        },
      );
    } finally {
      confirmController.dispose();
    }
  }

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
                color: AppTheme.navIndicator,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                hasError
                    ? Icons.cloud_off_outlined
                    : (lastSyncedAt != null
                        ? Icons.cloud_done_outlined
                        : Icons.cloud_sync_outlined),
                color: hasError ? Colors.amberAccent : AppTheme.primary,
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
                          ? Colors.amberAccent
                          : AppTheme.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                  if (mergedCoins > 0) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Đã gộp +$mergedCoins Xu từ thiết bị vào tài khoản',
                      style: const TextStyle(
                        color: AppTheme.primary,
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

  Widget _buildRewardsCard() {
    if (widget.coinRepository == null) {
      return const SizedBox.shrink();
    }
    final balance = _viewModel.coinBalance;
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: AppTheme.navIndicator,
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Icon(
            Icons.monetization_on_rounded,
            color: AppTheme.primary,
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
                  color: AppTheme.navIndicator,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '$balance Xu',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.primary,
                    fontFeatures: [FontFeature.tabularFigures()],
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
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: AppTheme.navIndicator,
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Icon(
            Icons.workspace_premium,
            color: AppTheme.primary,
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
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: AppTheme.navIndicator,
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Icon(
            Icons.support_agent_outlined,
            color: AppTheme.primary,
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
            const Divider(height: 24),
            Text(
              'Cỡ chữ phụ đề: ${s.subtitleFontSize.round()}',
              style: const TextStyle(fontSize: 13, color: AppTheme.textSecondary),
            ),
            Slider(
              value: s.subtitleFontSize.clamp(14.0, 36.0),
              min: 14,
              max: 36,
              divisions: 11,
              onChanged: (value) => _viewModel.updateSettings(
                s.copyWith(subtitleFontSize: value),
              ),
            ),
            Text(
              'Độ mờ nền phụ đề: ${(s.subtitleBgOpacity * 100).round()}%',
              style: const TextStyle(fontSize: 13, color: AppTheme.textSecondary),
            ),
            Slider(
              value: s.subtitleBgOpacity.clamp(0.0, 1.0),
              min: 0,
              max: 1,
              divisions: 10,
              onChanged: (value) => _viewModel.updateSettings(
                s.copyWith(subtitleBgOpacity: value),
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
                color: const Color(0xFF0A0D12),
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
                    color: Colors.black.withValues(alpha: s.subtitleBgOpacity),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'Ví dụ phụ đề hiển thị khi xem phim',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: s.subtitleFontSize,
                      color: Color(s.subtitleColorHex),
                      height: 1.35,
                    ),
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
                  onPressed: () async {
                    await _viewModel.clearWatchHistory();
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Đã xóa lịch sử xem.')),
                    );
                  },
                  icon: const Icon(Icons.history_toggle_off, size: 18),
                  label: const Text('Xóa lịch sử xem'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    await _viewModel.clearSearchHistory();
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Đã xóa lịch sử tìm kiếm.')),
                    );
                  },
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
    final colors = AppThemeColors.of(context);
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
                  color: colors.primary,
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
                      style: const TextStyle(
                        color: AppTheme.primary,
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
                  color: Colors.redAccent,
                  fontSize: 13,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Tài khoản'),
        actions: [
          IconButton(
            tooltip: 'Làm mới',
            onPressed: _viewModel.load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: _viewModel,
        builder: (context, _) {
          final Widget body;
          if (_viewModel.isLoading && !_viewModel.isSignedIn) {
            body = SkeletonPulseScope(
              key: const ValueKey('account-loading'),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: ListView(
                    padding: const EdgeInsets.all(24),
                    physics: const NeverScrollableScrollPhysics(),
                    children: const [
                      SkeletonBox(height: 36, width: 180, borderRadius: 8),
                      SizedBox(height: 18),
                      SkeletonBox(height: 54, borderRadius: 10),
                      SizedBox(height: 12),
                      SkeletonBox(height: 54, borderRadius: 10),
                      SizedBox(height: 18),
                      SkeletonBox(height: 44, borderRadius: 10),
                    ],
                  ),
                ),
              ),
            );
          } else if (!_viewModel.isSignedIn) {
            body = Center(
              key: const ValueKey('account-guest'),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 460),
                        child: Card(
                          clipBehavior: Clip.antiAlias,
                          child: AnimatedSize(
                            duration: AppMotion.duration(
                              context,
                              AppMotion.medium,
                            ),
                            curve: AppMotion.easeOut,
                            alignment: Alignment.topCenter,
                            child: Padding(
                              padding: const EdgeInsets.all(22),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      const AppBrandLogo(
                                        size: 40,
                                        borderRadius: 10,
                                        showBorder: true,
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: AppStateSwitcher(
                                          duration: AppMotion.fast,
                                          child: Align(
                                            key: ValueKey(_isRegisterMode),
                                            alignment: Alignment.centerLeft,
                                            child: Text(
                                              _isRegisterMode
                                                  ? 'Tạo tài khoản mới'
                                                  : 'Đăng nhập',
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .headlineSmall
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                const SizedBox(height: 18),
                                AutofillGroup(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      if (_isRegisterMode) ...[
                                        TvTextFieldEscape(
                                          controller: _nameController,
                                          builder: (context, focusNode) =>
                                              TextField(
                                            focusNode: focusNode,
                                            controller: _nameController,
                                            autofillHints: const [
                                              AutofillHints.name,
                                            ],
                                            textInputAction:
                                                TextInputAction.next,
                                            decoration: const InputDecoration(
                                              labelText: 'Tên hiển thị',
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 12),
                                      ],
                                      TvTextFieldEscape(
                                        controller: _emailController,
                                        builder: (context, focusNode) =>
                                            TextField(
                                          focusNode: focusNode,
                                          controller: _emailController,
                                          keyboardType:
                                              TextInputType.emailAddress,
                                          autofillHints: const [
                                            AutofillHints.email,
                                          ],
                                          textInputAction: TextInputAction.next,
                                          decoration: const InputDecoration(
                                            labelText: 'Email',
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 12),
                                      TvTextFieldEscape(
                                        controller: _passwordController,
                                        builder: (context, focusNode) =>
                                            TextField(
                                          focusNode: focusNode,
                                          controller: _passwordController,
                                          obscureText: _obscurePassword,
                                          autofillHints: [
                                            _isRegisterMode
                                                ? AutofillHints.newPassword
                                                : AutofillHints.password,
                                          ],
                                          textInputAction: _isRegisterMode
                                              ? TextInputAction.next
                                              : TextInputAction.done,
                                          onSubmitted: _isRegisterMode
                                              ? null
                                              : (_) => _submitAuth(),
                                          decoration: InputDecoration(
                                            labelText: 'Mật khẩu',
                                            suffixIcon: IconButton(
                                              tooltip: _obscurePassword
                                                  ? 'Hiện mật khẩu'
                                                  : 'Ẩn mật khẩu',
                                              onPressed: () {
                                                setState(() {
                                                  _obscurePassword =
                                                      !_obscurePassword;
                                                });
                                              },
                                              icon: Icon(
                                                _obscurePassword
                                                    ? Icons.visibility_outlined
                                                    : Icons
                                                        .visibility_off_outlined,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                      if (_isRegisterMode) ...[
                                        const SizedBox(height: 12),
                                        TvTextFieldEscape(
                                          controller:
                                              _confirmPasswordController,
                                          builder: (context, focusNode) =>
                                              TextField(
                                            focusNode: focusNode,
                                            controller:
                                                _confirmPasswordController,
                                            obscureText:
                                                _obscureConfirmPassword,
                                            autofillHints: const [
                                              AutofillHints.newPassword,
                                            ],
                                            textInputAction:
                                                TextInputAction.done,
                                            onSubmitted: (_) => _submitAuth(),
                                            decoration: InputDecoration(
                                              labelText: 'Xác nhận mật khẩu',
                                              suffixIcon: IconButton(
                                                tooltip: _obscureConfirmPassword
                                                    ? 'Hiện mật khẩu'
                                                    : 'Ẩn mật khẩu',
                                                onPressed: () {
                                                  setState(() {
                                                    _obscureConfirmPassword =
                                                        !_obscureConfirmPassword;
                                                  });
                                                },
                                                icon: Icon(
                                                  _obscureConfirmPassword
                                                      ? Icons
                                                          .visibility_outlined
                                                      : Icons
                                                          .visibility_off_outlined,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                if (!_isRegisterMode) ...[
                                  const SizedBox(height: 4),
                                  Align(
                                    alignment: Alignment.centerRight,
                                    child: TextButton(
                                      onPressed: _viewModel.isLoading
                                          ? null
                                          : _openForgotPasswordDialog,
                                      child: const Text('Quên mật khẩu?'),
                                    ),
                                  ),
                                ],
                                if (_viewModel.errorMessage != null) ...[
                                  const SizedBox(height: 12),
                                  Text(
                                    _viewModel.errorMessage!,
                                    style: const TextStyle(
                                      color: Colors.redAccent,
                                    ),
                                  ),
                                ],
                                if (_viewModel.infoMessage != null) ...[
                                  const SizedBox(height: 12),
                                  Text(
                                    _viewModel.infoMessage!,
                                    style: const TextStyle(
                                      color: Colors.greenAccent,
                                    ),
                                  ),
                                ],
                                if (_viewModel.unconfirmedEmail != null) ...[
                                  const SizedBox(height: 8),
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: TextButton.icon(
                                      onPressed: _viewModel.isLoading
                                          ? null
                                          : () => _viewModel
                                              .resendConfirmationEmail(),
                                      icon: const Icon(
                                        Icons.mark_email_read_outlined,
                                        size: 18,
                                      ),
                                      label:
                                          const Text('Gửi lại email xác nhận'),
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 18),
                                FilledButton(
                                  onPressed: _viewModel.isLoading
                                      ? null
                                      : _submitAuth,
                                  child: Text(
                                    _isRegisterMode ? 'Đăng ký' : 'Đăng nhập',
                                  ),
                                ),
                                const SizedBox(height: 8),
                                TextButton(
                                  onPressed: () {
                                    setState(() {
                                      _isRegisterMode = !_isRegisterMode;
                                      _confirmPasswordController.clear();
                                    });
                                  },
                                  child: Text(
                                    _isRegisterMode
                                        ? 'Đã có tài khoản? Đăng nhập'
                                        : 'Chưa có tài khoản? Đăng ký ngay',
                                  ),
                                ),
                                if (_viewModel
                                    .enabledOAuthProviders.isNotEmpty) ...[
                                  const SizedBox(height: 8),
                                  const Row(
                                    children: [
                                      Expanded(child: Divider()),
                                      Padding(
                                        padding: EdgeInsets.symmetric(
                                          horizontal: 12,
                                        ),
                                        child: Text(
                                          'hoặc',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: AppTheme.textSecondary,
                                          ),
                                        ),
                                      ),
                                      Expanded(child: Divider()),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  Row(
                                    children: [
                                      if (_viewModel.enabledOAuthProviders
                                          .contains('google'))
                                        Expanded(
                                          child: OutlinedButton.icon(
                                            onPressed: (_viewModel.isLoading ||
                                                    _viewModel.isOAuthPending)
                                                ? null
                                                : () => _signInWithProvider(
                                                    'google'),
                                            icon: const Icon(
                                              Icons.g_mobiledata,
                                              size: 22,
                                            ),
                                            label: const Text('Google'),
                                          ),
                                        ),
                                      if (_viewModel.enabledOAuthProviders
                                              .contains('google') &&
                                          _viewModel.enabledOAuthProviders
                                              .contains('github'))
                                        const SizedBox(width: 10),
                                      if (_viewModel.enabledOAuthProviders
                                          .contains('github'))
                                        Expanded(
                                          child: OutlinedButton.icon(
                                            onPressed: (_viewModel.isLoading ||
                                                    _viewModel.isOAuthPending)
                                                ? null
                                                : () => _signInWithProvider(
                                                    'github'),
                                            icon: const Icon(
                                              Icons.code,
                                              size: 18,
                                            ),
                                            label: const Text('GitHub'),
                                          ),
                                        ),
                                    ],
                                  ),
                                  if (_viewModel.isOAuthPending) ...[
                                    const SizedBox(height: 12),
                                    Container(
                                      padding: const EdgeInsets.all(12),
                                      decoration: BoxDecoration(
                                        color: AppTheme.surfaceElevated,
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: AppTheme.borderSubtle,
                                        ),
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          const Row(
                                            children: [
                                              SizedBox(
                                                width: 16,
                                                height: 16,
                                                child:
                                                    CircularProgressIndicator(
                                                  strokeWidth: 2,
                                                ),
                                              ),
                                              SizedBox(width: 10),
                                              Expanded(
                                                child: Text(
                                                  'Đang chờ xác thực trên trình duyệt...',
                                                  style: TextStyle(
                                                    fontSize: 13,
                                                    color: AppTheme.textPrimary,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 8),
                                          Wrap(
                                            alignment: WrapAlignment.end,
                                            spacing: 8,
                                            runSpacing: 4,
                                            children: [
                                              TextButton.icon(
                                                onPressed: _viewModel
                                                            .pendingOAuthUri ==
                                                        null
                                                    ? null
                                                    : () async {
                                                        final messenger =
                                                            ScaffoldMessenger
                                                                .of(context);
                                                        await Clipboard.setData(
                                                          ClipboardData(
                                                            text: _viewModel
                                                                .pendingOAuthUri
                                                                .toString(),
                                                          ),
                                                        );
                                                        if (!mounted) return;
                                                        messenger.showSnackBar(
                                                          const SnackBar(
                                                            content: Text(
                                                              'Đã sao chép liên kết đăng nhập.',
                                                            ),
                                                          ),
                                                        );
                                                      },
                                                icon: const Icon(
                                                  Icons.copy,
                                                  size: 16,
                                                ),
                                                label: const Text(
                                                  'Sao chép liên kết',
                                                ),
                                              ),
                                              TextButton(
                                                onPressed: () => _viewModel
                                                    .cancelPendingOAuth(),
                                                child: const Text('Hủy'),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ],
                            ),
                          ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    _buildViewerProfilesCard(),
                    if (widget.profileRepository != null)
                      const SizedBox(height: 16),
                    if (widget.coinRepository != null) ...[
                      _buildRewardsCard(),
                      const SizedBox(height: 16),
                    ],
                    _buildPlansCard(),
                    const SizedBox(height: 16),
                    _buildSupportCard(),
                    const SizedBox(height: 16),
                    _buildAppearanceCard(),
                    const SizedBox(height: 16),
                    _buildOfflineDownloadSettingsCard(),
                    const SizedBox(height: 16),
                    _buildPlaybackAndSubtitleSettingsCard(),
                    const SizedBox(height: 16),
                    _buildAppVersionCard(),
                  ],
                ),
              ),
            );
          } else {
            final profile = _viewModel.profile;
            body = Center(
              key: const ValueKey('account-signed-in'),
              child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              CircleAvatar(
                                radius: 22,
                                backgroundColor: AppTheme.navIndicator,
                                child: () {
                                  final avatarUrl = resolveDisplayImageUrl(
                                    profile?.avatarUrl,
                                    apiBaseUrl: widget.authSession.apiBaseUrl,
                                    maxWidth: kIsWeb ? 128 : null,
                                    maxHeight: kIsWeb ? 128 : null,
                                    fit: kIsWeb ? 'cover' : null,
                                  );
                                  if (avatarUrl == null) {
                                    return const Icon(
                                      Icons.person,
                                      color: AppTheme.primary,
                                    );
                                  }
                                  return ClipOval(
                                    child: Image.network(
                                      avatarUrl,
                                      width: 44,
                                      height: 44,
                                      fit: BoxFit.cover,
                                      cacheWidth: kIsWeb ? null : 128,
                                      filterQuality: FilterQuality.low,
                                      gaplessPlayback: true,
                                      errorBuilder: (_, _, _) => const Icon(
                                        Icons.person,
                                        color: AppTheme.primary,
                                      ),
                                    ),
                                  );
                                }(),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      profile?.displayName ??
                                          profile?.email ??
                                          _viewModel.currentEmail ??
                                          'Thành viên',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 16,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      profile?.email ?? '',
                                      style: const TextStyle(
                                        color: AppTheme.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              OutlinedButton(
                                onPressed: _viewModel.signOut,
                                child: const Text('Đăng xuất'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            children: [
                              OutlinedButton.icon(
                                onPressed: _openEditProfileDialog,
                                icon: const Icon(Icons.edit_outlined, size: 18),
                                label: const Text('Sửa hồ sơ'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _openChangePasswordDialog,
                                icon: const Icon(Icons.lock_reset, size: 18),
                                label: const Text('Đổi mật khẩu'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _viewModel.isLoading
                                    ? null
                                    : _confirmDeleteAccount,
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.redAccent,
                                ),
                                icon: const Icon(
                                  Icons.delete_forever_outlined,
                                  size: 18,
                                ),
                                label: const Text('Xóa tài khoản'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_viewModel.errorMessage != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      _viewModel.errorMessage!,
                      style: const TextStyle(color: Colors.redAccent),
                    ),
                  ],
                  const SizedBox(height: 14),
                  if (widget.userSyncRepository != null) ...[
                    _buildCloudSyncCard(),
                    const SizedBox(height: 14),
                  ],
                  _buildViewerProfilesCard(),
                  if (widget.profileRepository != null)
                    const SizedBox(height: 14),
                  if (_viewModel.isAdmin) ...[
                    _buildAdminCard(),
                    const SizedBox(height: 14),
                  ],
                  if (widget.coinRepository != null) ...[
                    _buildRewardsCard(),
                    const SizedBox(height: 14),
                  ],
                  _buildPlansCard(),
                  const SizedBox(height: 14),
                  _buildSupportCard(),
                  const SizedBox(height: 14),
                  _buildAppearanceCard(),
                  const SizedBox(height: 14),
                  _buildOfflineDownloadSettingsCard(),
                  const SizedBox(height: 14),
                  _buildPlaybackAndSubtitleSettingsCard(),
                  const SizedBox(height: 14),
                  _buildAppVersionCard(),
                  const SizedBox(height: 22),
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
                          color: device.deviceFingerprint ==
                                  _viewModel.currentFingerprint
                              ? AppTheme.primary
                              : AppTheme.textSecondary,
                        ),
                        title: Text(
                          device.deviceFingerprint ==
                                  _viewModel.currentFingerprint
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
                                style: TextStyle(color: Colors.redAccent),
                              )
                            : IconButton(
                                tooltip: 'Thu hồi thiết bị',
                                onPressed: () =>
                                    _viewModel.revokeDevice(device.id),
                                icon: const Icon(Icons.link_off),
                              ),
                      ),
                    ),
                ],
              ),
            ),
            );
          }

          return AppStateSwitcher(child: body);
        },
      ),
    );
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
