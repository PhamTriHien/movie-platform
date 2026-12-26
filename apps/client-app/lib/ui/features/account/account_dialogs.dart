part of 'account_screen.dart';

extension _AccountDialogs on _AccountScreenState {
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
                  TvTextFieldEscape(
                    controller: pinController,
                    builder: (context, focusNode) => TextField(
                      focusNode: focusNode,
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
    final primary = Theme.of(context).colorScheme.primary;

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
                        TvTextFieldEscape(
                          controller: nameController,
                          builder: (context, focusNode) => TextField(
                            focusNode: focusNode,
                            controller: nameController,
                            maxLength: 32,
                            decoration: const InputDecoration(
                              labelText: 'Tên hồ sơ',
                              hintText: 'Ví dụ: Gia đình, Bé Na...',
                            ),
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
                                focusBorderColor: primary,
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
                        TvTextFieldEscape(
                          controller: pinController,
                          builder: (context, focusNode) => TextField(
                            focusNode: focusNode,
                            controller: pinController,
                            obscureText: true,
                            maxLength: 4,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'Mã PIN hồ sơ (tùy chọn, 4 chữ số)',
                            ),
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
                      final isKids = maxMaturity == ViewerProfile.maturityKids;
                      String? kidsPin;
                      if ((_viewModel.activeViewerProfile?.isKids ?? false) &&
                          !isKids &&
                          _viewModel.hasKidsPin) {
                        kidsPin = await _promptPinDialog(
                          title: 'Nhập mã PIN phụ huynh',
                          subtitle:
                              'Cần xác thực mã PIN phụ huynh để tạo hồ sơ mới ngoài chế độ trẻ em.',
                        );
                        if (kidsPin == null || !dialogContext.mounted) return;
                      }
                      final rawPin = pinController.text.trim();
                      final error = await _viewModel.createViewerProfile(
                        name: nameController.text,
                        isKids: isKids,
                        avatarColorHex: selectedColor,
                        maxMaturity: maxMaturity,
                        pin: rawPin.isEmpty ? null : rawPin,
                        kidsPin: kidsPin,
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
    final primary = Theme.of(context).colorScheme.primary;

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
                        TvTextFieldEscape(
                          controller: nameController,
                          builder: (context, focusNode) => TextField(
                            focusNode: focusNode,
                            controller: nameController,
                            maxLength: 32,
                            decoration: const InputDecoration(
                              labelText: 'Tên hồ sơ',
                            ),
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
                                focusBorderColor: primary,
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
                                String? currentPin;
                                if (hasProfilePin) {
                                  currentPin = await _promptPinDialog(
                                    title: 'Xác thực mã PIN hiện tại',
                                    subtitle:
                                        'Nhập mã PIN 4 chữ số hiện tại của hồ sơ "${target.name}" trước khi đổi.',
                                    confirmLabel: 'Tiếp tục',
                                  );
                                  if (currentPin == null ||
                                      !dialogContext.mounted) {
                                    return;
                                  }
                                } else if ((_viewModel
                                            .activeViewerProfile?.isKids ??
                                        false) &&
                                    !target.isKids &&
                                    _viewModel.hasKidsPin) {
                                  currentPin = await _promptPinDialog(
                                    title: 'Nhập mã PIN phụ huynh',
                                    subtitle:
                                        'Cần xác thực mã PIN phụ huynh để đặt khóa cho hồ sơ "${target.name}".',
                                    confirmLabel: 'Tiếp tục',
                                  );
                                  if (currentPin == null ||
                                      !dialogContext.mounted) {
                                    return;
                                  }
                                }
                                final newPin = await _promptPinDialog(
                                  title: hasProfilePin
                                      ? 'Đổi mã PIN hồ sơ'
                                      : 'Đặt mã PIN hồ sơ',
                                  subtitle: hasProfilePin
                                      ? 'Nhập mã PIN 4 chữ số mới cho hồ sơ "${target.name}".'
                                      : 'Nhập 4 chữ số để khóa khi chuyển vào hồ sơ "${target.name}".',
                                  confirmLabel: 'Lưu PIN',
                                );
                                if (newPin == null || !dialogContext.mounted) {
                                  return;
                                }
                                final err = await _viewModel.setViewerProfilePin(
                                  target.id,
                                  newPin,
                                  currentPin: currentPin,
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
                      if (target.isKids && !isKids && _viewModel.hasKidsPin) {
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
            child: TvTextFieldEscape(
              controller: _serverUrlController,
              builder: (context, focusNode) => TextField(
                focusNode: focusNode,
                controller: _serverUrlController,
                decoration: const InputDecoration(
                  labelText: 'Địa chỉ máy chủ',
                  hintText: 'http://localhost:4000',
                ),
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
                final error = await _viewModel
                    .updateApiBaseUrl(_serverUrlController.text);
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
                      TvTextFieldEscape(
                        controller: resetEmailController,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: resetEmailController,
                          keyboardType: TextInputType.emailAddress,
                          decoration: const InputDecoration(labelText: 'Email'),
                        ),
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
                      TvTextFieldEscape(
                        controller: displayNameController,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: displayNameController,
                          decoration: const InputDecoration(
                            labelText: 'Tên hiển thị',
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TvTextFieldEscape(
                        controller: avatarUrlController,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: avatarUrlController,
                          keyboardType: TextInputType.url,
                          decoration: const InputDecoration(
                            labelText: 'Liên kết ảnh đại diện',
                            hintText: 'https://...',
                          ),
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
                      TvTextFieldEscape(
                        controller: newPasswordController,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: newPasswordController,
                          obscureText: true,
                          decoration: const InputDecoration(
                            labelText: 'Mật khẩu mới',
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TvTextFieldEscape(
                        controller: confirmPasswordController,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: confirmPasswordController,
                          obscureText: true,
                          decoration: const InputDecoration(
                            labelText: 'Xác nhận mật khẩu mới',
                          ),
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
                      TvTextFieldEscape(
                        controller: confirmController,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: confirmController,
                          autofocus: true,
                          decoration: const InputDecoration(
                            labelText: 'Nhập XOA để xác nhận',
                          ),
                          onChanged: (_) => setDialogState(() {}),
                        ),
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
                      backgroundColor: AppTheme.danger,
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

  Future<void> _openEditTasteGenresDialog() async {
    final isKids = _viewModel.activeViewerProfile?.isKids ?? false;
    final availableOptions = isKids
        ? HomeTastePicker.options
            .where(
              (option) => isKidsSafeGenre(
                Genre(id: option.slug, slug: option.slug, name: option.label),
              ),
            )
            .toList(growable: false)
        : HomeTastePicker.options;
    final availableSlugs = availableOptions.map((o) => o.slug).toSet();
    final selected = _viewModel.settings.tasteGenres
        .map((g) => g.trim().toLowerCase())
        .where(availableSlugs.contains)
        .take(HomeTastePicker.maxSelection)
        .toList();
    final messenger = ScaffoldMessenger.of(context);
    var isSaving = false;

    await showAppDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final reachedLimit =
                selected.length >= HomeTastePicker.maxSelection;
            final primary = Theme.of(dialogContext).colorScheme.primary;
            return AlertDialog(
              title: const Text('Chỉnh sửa gu phim'),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Chọn tối đa 3 thể loại yêu thích để cá nhân hóa mục Dành cho bạn.',
                        style: TextStyle(
                          fontSize: 13,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final option in availableOptions)
                            FilterChip(
                              label: Text(option.label),
                              selected: selected.contains(option.slug),
                              onSelected: (isSaving ||
                                      (reachedLimit &&
                                          !selected.contains(option.slug)))
                                  ? null
                                  : (_) {
                                      setDialogState(() {
                                        if (selected.contains(option.slug)) {
                                          selected.remove(option.slug);
                                        } else if (selected.length <
                                            HomeTastePicker.maxSelection) {
                                          selected.add(option.slug);
                                        }
                                      });
                                    },
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Đã chọn ${selected.length}/${HomeTastePicker.maxSelection}',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: reachedLimit ? primary : AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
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
                          await _viewModel.updateSettings(
                            _viewModel.settings.copyWith(
                              tasteGenres: List<String>.unmodifiable(selected),
                              tastePickerDismissed: selected.isEmpty,
                            ),
                          );
                          if (!dialogContext.mounted) return;
                          Navigator.of(dialogContext).pop();
                          messenger.showSnackBar(
                            const SnackBar(
                              content: Text('Đã cập nhật gu phim yêu thích.'),
                            ),
                          );
                        },
                  child: Text(isSaving ? 'Đang lưu...' : 'Lưu gu phim'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _openPasteBackupDialog() async {
    final jsonController = TextEditingController();
    final messenger = ScaffoldMessenger.of(context);
    var isImporting = false;

    try {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              return AlertDialog(
                title: const Text('Khôi phục từ dữ liệu sao lưu'),
                content: SizedBox(
                  width: 440,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Dán nội dung bản sao lưu đã xuất trước đó để khôi phục dữ liệu.',
                        style: TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TvTextFieldEscape(
                        controller: jsonController,
                        multiline: true,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: jsonController,
                          minLines: 4,
                          maxLines: 8,
                          decoration: const InputDecoration(
                            labelText: 'Nội dung sao lưu',
                            alignLabelWithHint: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: isImporting
                        ? null
                        : () => Navigator.of(dialogContext).pop(),
                    child: const Text('Hủy'),
                  ),
                  FilledButton(
                    onPressed: isImporting
                        ? null
                        : () async {
                            final raw = jsonController.text.trim();
                            if (raw.isEmpty) {
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Vui lòng dán nội dung sao lưu.',
                                  ),
                                ),
                              );
                              return;
                            }
                            setDialogState(() => isImporting = true);
                            try {
                              final count =
                                  await _viewModel.importUserBackupJson(raw);
                              if (!dialogContext.mounted) return;
                              Navigator.of(dialogContext).pop();
                              messenger.showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Đã khôi phục $count mục dữ liệu',
                                  ),
                                ),
                              );
                              await _viewModel.load();
                            } catch (e) {
                              if (!dialogContext.mounted) return;
                              setDialogState(() => isImporting = false);
                              messenger.showSnackBar(
                                SnackBar(content: Text(formatUserError(e))),
                              );
                            }
                          },
                    child: Text(isImporting ? 'Đang khôi phục...' : 'Khôi phục'),
                  ),
                ],
              );
            },
          );
        },
      );
    } finally {
      jsonController.dispose();
    }
  }
}
