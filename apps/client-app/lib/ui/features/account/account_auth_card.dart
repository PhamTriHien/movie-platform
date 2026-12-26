part of 'account_screen.dart';

extension _AccountAuthCard on _AccountScreenState {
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

  Widget _buildGuestAuthCard() {
    final colors = AppThemeColors.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Card(
          clipBehavior: Clip.antiAlias,
          child: AnimatedSize(
            duration: AppMotion.duration(context, AppMotion.medium),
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
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  AutofillGroup(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_isRegisterMode) ...[
                          TvTextFieldEscape(
                            controller: _nameController,
                            builder: (context, focusNode) => TextField(
                              focusNode: focusNode,
                              controller: _nameController,
                              autofillHints: const [AutofillHints.name],
                              textInputAction: TextInputAction.next,
                              decoration: const InputDecoration(
                                labelText: 'Tên hiển thị',
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],
                        TvTextFieldEscape(
                          controller: _emailController,
                          builder: (context, focusNode) => TextField(
                            focusNode: focusNode,
                            controller: _emailController,
                            keyboardType: TextInputType.emailAddress,
                            autofillHints: const [AutofillHints.email],
                            textInputAction: TextInputAction.next,
                            decoration: const InputDecoration(
                              labelText: 'Email',
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TvTextFieldEscape(
                          controller: _passwordController,
                          builder: (context, focusNode) => TextField(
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
                            onSubmitted:
                                _isRegisterMode ? null : (_) => _submitAuth(),
                            decoration: InputDecoration(
                              labelText: 'Mật khẩu',
                              suffixIcon: IconButton(
                                tooltip: _obscurePassword
                                    ? 'Hiện mật khẩu'
                                    : 'Ẩn mật khẩu',
                                onPressed: () => _updateState(
                                  () => _obscurePassword = !_obscurePassword,
                                ),
                                icon: Icon(
                                  _obscurePassword
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (_isRegisterMode) ...[
                          const SizedBox(height: 12),
                          TvTextFieldEscape(
                            controller: _confirmPasswordController,
                            builder: (context, focusNode) => TextField(
                              focusNode: focusNode,
                              controller: _confirmPasswordController,
                              obscureText: _obscureConfirmPassword,
                              autofillHints: const [AutofillHints.newPassword],
                              textInputAction: TextInputAction.done,
                              onSubmitted: (_) => _submitAuth(),
                              decoration: InputDecoration(
                                labelText: 'Xác nhận mật khẩu',
                                suffixIcon: IconButton(
                                  tooltip: _obscureConfirmPassword
                                      ? 'Hiện mật khẩu'
                                      : 'Ẩn mật khẩu',
                                  onPressed: () => _updateState(
                                    () => _obscureConfirmPassword =
                                        !_obscureConfirmPassword,
                                  ),
                                  icon: Icon(
                                    _obscureConfirmPassword
                                        ? Icons.visibility_outlined
                                        : Icons.visibility_off_outlined,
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
                      style: const TextStyle(color: AppTheme.danger),
                    ),
                  ],
                  if (_viewModel.infoMessage != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _viewModel.infoMessage!,
                      style: const TextStyle(color: Colors.greenAccent),
                    ),
                  ],
                  if (_viewModel.unconfirmedEmail != null) ...[
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: _viewModel.isLoading
                            ? null
                            : () => _viewModel.resendConfirmationEmail(),
                        icon: const Icon(
                          Icons.mark_email_read_outlined,
                          size: 18,
                        ),
                        label: const Text('Gửi lại email xác nhận'),
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  FilledButton(
                    onPressed: _viewModel.isLoading ? null : _submitAuth,
                    child: Text(_isRegisterMode ? 'Đăng ký' : 'Đăng nhập'),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: () {
                      _updateState(() {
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
                  if (_viewModel.enabledOAuthProviders.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    const Row(
                      children: [
                        Expanded(child: Divider()),
                        Padding(
                          padding: EdgeInsets.symmetric(horizontal: 12),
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
                        if (_viewModel.enabledOAuthProviders.contains('google'))
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: (_viewModel.isLoading ||
                                      _viewModel.isOAuthPending)
                                  ? null
                                  : () => _signInWithProvider('google'),
                              icon: const Icon(Icons.g_mobiledata, size: 22),
                              label: const Text('Google'),
                            ),
                          ),
                        if (_viewModel.enabledOAuthProviders
                                .contains('google') &&
                            _viewModel.enabledOAuthProviders.contains('github'))
                          const SizedBox(width: 10),
                        if (_viewModel.enabledOAuthProviders.contains('github'))
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: (_viewModel.isLoading ||
                                      _viewModel.isOAuthPending)
                                  ? null
                                  : () => _signInWithProvider('github'),
                              icon: const Icon(Icons.code, size: 18),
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
                          color: colors.surfaceElevated,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: AppTheme.borderSubtle),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Row(
                              children: [
                                SizedBox(
                                  width: 16,
                                  height: 16,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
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
                                  onPressed: _viewModel.pendingOAuthUri == null
                                      ? null
                                      : () async {
                                          final messenger =
                                              ScaffoldMessenger.of(context);
                                          await Clipboard.setData(
                                            ClipboardData(
                                              text: _viewModel.pendingOAuthUri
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
                                  icon: const Icon(Icons.copy, size: 16),
                                  label: const Text('Sao chép liên kết'),
                                ),
                                TextButton(
                                  onPressed: _viewModel.cancelPendingOAuth,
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
    );
  }

  Widget _buildSignedInProfileCard() {
    final profile = _viewModel.profile;
    final primary = Theme.of(context).colorScheme.primary;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 22,
                  backgroundColor: primary.withValues(alpha: 0.16),
                  child: () {
                    final avatarUrl = resolveDisplayImageUrl(
                      profile?.avatarUrl,
                      apiBaseUrl: widget.authSession.apiBaseUrl,
                      maxWidth: kIsWeb ? 128 : null,
                      maxHeight: kIsWeb ? 128 : null,
                      fit: kIsWeb ? 'cover' : null,
                    );
                    if (avatarUrl == null) {
                      return Icon(Icons.person, color: primary);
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
                        errorBuilder: (_, _, _) =>
                            Icon(Icons.person, color: primary),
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
                        style: const TextStyle(color: AppTheme.textSecondary),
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
                  onPressed:
                      _viewModel.isLoading ? null : _confirmDeleteAccount,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.danger,
                  ),
                  icon: const Icon(Icons.delete_forever_outlined, size: 18),
                  label: const Text('Xóa tài khoản'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
