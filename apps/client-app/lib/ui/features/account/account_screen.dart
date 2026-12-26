import 'dart:convert';

import 'package:file_selector/file_selector.dart';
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
import '../../../data/services/platform_window_service.dart';
import '../../../data/services/pwa_install_service.dart';
import '../../../domain/models/app_settings.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../../domain/ports/window_control_port.dart';
import '../../core/app_brand_logo.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/proxied_image_url.dart';
import '../../core/skeleton_box.dart';
import '../../core/tv_focus_utils.dart';
import '../../core/user_error_formatter.dart';
import '../home/home_taste_picker.dart';
import 'account_view_model.dart';

part 'account_auth_card.dart';
part 'account_devices_section.dart';
part 'account_dialogs.dart';
part 'account_profiles_section.dart';
part 'account_settings_section.dart';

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
    this.windowControl,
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
  final WindowControlPort? windowControl;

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
  double? _draftSubtitleFontSize;
  double? _draftSubtitleBgOpacity;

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
      windowControl: widget.windowControl,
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

  void _updateState(VoidCallback fn) {
    if (!mounted) return;
    setState(fn);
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
                    _buildGuestAuthCard(),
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
                    _buildBackupRestoreCard(),
                    const SizedBox(height: 16),
                    _buildAppVersionCard(),
                  ],
                ),
              ),
            );
          } else {
            body = Center(
              key: const ValueKey('account-signed-in'),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 960),
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    _buildSignedInProfileCard(),
                    if (_viewModel.errorMessage != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        _viewModel.errorMessage!,
                        style: const TextStyle(color: AppTheme.danger),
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
                    _buildBackupRestoreCard(),
                    const SizedBox(height: 14),
                    _buildAppVersionCard(),
                    const SizedBox(height: 22),
                    ..._buildDevicesSection(),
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
