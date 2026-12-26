import 'package:flutter/material.dart';

import 'app_transitions.dart';

class AppThemeColors extends ThemeExtension<AppThemeColors> {
  const AppThemeColors({
    required this.background,
    required this.surface,
    required this.surfaceElevated,
    required this.primary,
  });

  final Color background;
  final Color surface;
  final Color surfaceElevated;
  final Color primary;

  static const AppThemeColors defaultColors = AppThemeColors(
    background: AppTheme.background,
    surface: AppTheme.surface,
    surfaceElevated: AppTheme.surfaceElevated,
    primary: AppTheme.primary,
  );

  static AppThemeColors of(BuildContext context) {
    return Theme.of(context).extension<AppThemeColors>() ?? defaultColors;
  }

  @override
  AppThemeColors copyWith({
    Color? background,
    Color? surface,
    Color? surfaceElevated,
    Color? primary,
  }) {
    return AppThemeColors(
      background: background ?? this.background,
      surface: surface ?? this.surface,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      primary: primary ?? this.primary,
    );
  }

  @override
  AppThemeColors lerp(ThemeExtension<AppThemeColors>? other, double t) {
    if (other is! AppThemeColors) return this;
    return AppThemeColors(
      background: Color.lerp(background, other.background, t) ?? background,
      surface: Color.lerp(surface, other.surface, t) ?? surface,
      surfaceElevated:
          Color.lerp(surfaceElevated, other.surfaceElevated, t) ??
              surfaceElevated,
      primary: Color.lerp(primary, other.primary, t) ?? primary,
    );
  }
}

class AppAccentPreset {
  const AppAccentPreset({
    required this.key,
    required this.label,
    required this.primary,
    required this.secondary,
    required this.onPrimary,
  });

  final String key;
  final String label;
  final Color primary;
  final Color secondary;
  final Color onPrimary;
}

class AppTheme {
  const AppTheme._();

  static const Color background = Color(0xFF0B0D14);
  static const Color surface = Color(0xFF131724);
  static const Color surfaceElevated = Color(0xFF1B2133);
  static const Color primary = Color(0xFFEAB308);
  static const Color onPrimary = Color(0xFF0B0D14);
  static const Color accent = Color(0xFFF59E0B);
  static const Color textPrimary = Color(0xFFF8FAFC);
  static const Color textSecondary = Color(0xFF94A3B8);
  static const Color borderSubtle = Color(0x14FFFFFF);
  static const Color borderHighlight = Color(0x1FFFFFFF);
  static const Color navIndicator = Color(0x28EAB308);
  static const Color success = Color(0xFF22C55E);
  static const Color danger = Color(0xFFEF4444);
  static const Color scrim = Color(0x99000000);
  static const Color glassSurface = Color(0xEB101521);

  static const Color oledBackground = Color(0xFF000000);
  static const Color oledSurface = Color(0xFF0A0A0D);
  static const Color oledSurfaceElevated = Color(0xFF141419);

  static const List<AppAccentPreset> accentPresets = [
    AppAccentPreset(
      key: 'gold',
      label: 'Vàng',
      primary: Color(0xFFEAB308),
      secondary: Color(0xFFF59E0B),
      onPrimary: Color(0xFF0B0D14),
    ),
    AppAccentPreset(
      key: 'crimson',
      label: 'Đỏ',
      primary: Color(0xFFE50914),
      secondary: Color(0xFFF43F5E),
      onPrimary: Colors.white,
    ),
    AppAccentPreset(
      key: 'cyan',
      label: 'Xanh lam',
      primary: Color(0xFF06B6D4),
      secondary: Color(0xFF22D3EE),
      onPrimary: Color(0xFF0B0D14),
    ),
    AppAccentPreset(
      key: 'emerald',
      label: 'Ngọc lục bảo',
      primary: Color(0xFF10B981),
      secondary: Color(0xFF34D399),
      onPrimary: Color(0xFF0B0D14),
    ),
    AppAccentPreset(
      key: 'violet',
      label: 'Tím',
      primary: Color(0xFF8B5CF6),
      secondary: Color(0xFFA78BFA),
      onPrimary: Colors.white,
    ),
  ];

  static AppAccentPreset resolveAccentPreset(String accentColorKey) {
    final normalized = accentColorKey.trim().toLowerCase();
    for (final preset in accentPresets) {
      if (preset.key == normalized) {
        return preset;
      }
    }
    return accentPresets.first;
  }

  static const String fontFamily = 'BeVietnamPro';

  static const TextStyle tabularFigures = TextStyle(
    fontFeatures: [FontFeature.tabularFigures()],
  );

  static ThemeData dark({
    String surfaceMode = 'default',
    String accentColorKey = 'gold',
  }) {
    final isOled = surfaceMode.trim().toLowerCase() == 'oled';
    final accentPreset = resolveAccentPreset(accentColorKey);

    final bgColor = isOled ? oledBackground : background;
    final surfColor = isOled ? oledSurface : surface;
    final surfElevColor = isOled ? oledSurfaceElevated : surfaceElevated;
    final primaryColor = accentPreset.primary;
    final secondaryColor = accentPreset.secondary;
    final onPrimaryColor = accentPreset.onPrimary;
    final navIndicatorColor = accentPreset.key == 'gold'
        ? navIndicator
        : primaryColor.withValues(alpha: 0.18);

    final scheme = ColorScheme.dark(
      primary: primaryColor,
      onPrimary: onPrimaryColor,
      secondary: secondaryColor,
      onSecondary: onPrimaryColor,
      surface: surfColor,
      onSurface: textPrimary,
      outline: borderSubtle,
      error: danger,
      onError: Colors.white,
    );

    final shape10 = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
    );
    final menuShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: const BorderSide(color: borderHighlight),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      fontFamily: fontFamily,
      colorScheme: scheme,
      scaffoldBackgroundColor: bgColor,
      focusColor: primaryColor.withValues(alpha: 0.28),
      hoverColor: Colors.white.withValues(alpha: 0.08),
      extensions: <ThemeExtension<dynamic>>[
        AppThemeColors(
          background: bgColor,
          surface: surfColor,
          surfaceElevated: surfElevColor,
          primary: primaryColor,
        ),
      ],
      textTheme: const TextTheme(
        displaySmall: TextStyle(
          fontSize: 32,
          fontWeight: FontWeight.w800,
          height: 1.15,
          letterSpacing: -0.5,
          color: textPrimary,
        ),
        headlineMedium: TextStyle(
          fontSize: 24,
          fontWeight: FontWeight.w800,
          height: 1.2,
          letterSpacing: -0.3,
          color: textPrimary,
        ),
        headlineSmall: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          height: 1.25,
          letterSpacing: -0.2,
          color: textPrimary,
        ),
        titleLarge: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w700,
          height: 1.25,
          letterSpacing: -0.1,
          color: textPrimary,
        ),
        titleMedium: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          height: 1.3,
          color: textPrimary,
        ),
        titleSmall: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          height: 1.3,
          color: textPrimary,
        ),
        bodyLarge: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w400,
          height: 1.45,
          color: textPrimary,
        ),
        bodyMedium: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w400,
          height: 1.4,
          color: textPrimary,
        ),
        bodySmall: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w400,
          height: 1.35,
          color: textSecondary,
        ),
        labelLarge: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          height: 1.2,
          letterSpacing: 0.1,
          color: textPrimary,
        ),
        labelMedium: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          height: 1.2,
          color: textSecondary,
        ),
        labelSmall: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          height: 1.15,
          letterSpacing: 0.1,
          color: textSecondary,
        ),
      ).apply(fontFamily: fontFamily),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: AppFadeSlidePageTransitionsBuilder(),
          TargetPlatform.iOS: AppFadeSlidePageTransitionsBuilder(),
          TargetPlatform.macOS: AppFadeSlidePageTransitionsBuilder(),
          TargetPlatform.windows: AppFadeSlidePageTransitionsBuilder(),
          TargetPlatform.linux: AppFadeSlidePageTransitionsBuilder(),
          TargetPlatform.fuchsia: AppFadeSlidePageTransitionsBuilder(),
        },
      ),
      dividerTheme: const DividerThemeData(
        color: borderSubtle,
        thickness: 1,
      ),
      cardTheme: CardThemeData(
        color: surfColor,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: borderSubtle),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: bgColor,
        foregroundColor: textPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primaryColor,
          foregroundColor: onPrimaryColor,
          minimumSize: const Size(0, 44),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w700,
            letterSpacing: 0.1,
          ),
          shape: shape10,
        ).copyWith(
          side: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.focused)
                ? const BorderSide(color: Colors.white, width: 2.5)
                : BorderSide.none,
          ),
          overlayColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.focused)
                ? Colors.white.withValues(alpha: 0.16)
                : null,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: textPrimary,
          minimumSize: const Size(0, 44),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
          shape: shape10,
        ).copyWith(
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return BorderSide(color: primaryColor, width: 2.5);
            }
            if (states.contains(WidgetState.hovered)) {
              return BorderSide(
                color: primaryColor.withValues(alpha: 0.65),
                width: 1.5,
              );
            }
            return const BorderSide(color: Color(0x29FFFFFF));
          }),
          overlayColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.focused)
                ? primaryColor.withValues(alpha: 0.18)
                : null,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: primaryColor,
          minimumSize: const Size(0, 40),
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
        ).copyWith(
          shape: WidgetStatePropertyAll(shape10),
          side: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.focused)
                ? BorderSide(color: primaryColor, width: 2.0)
                : BorderSide.none,
          ),
          overlayColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.focused)
                ? primaryColor.withValues(alpha: 0.18)
                : null,
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          side: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.focused)
                ? BorderSide(color: primaryColor, width: 2.0)
                : BorderSide.none,
          ),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.focused)
                ? primaryColor.withValues(alpha: 0.18)
                : null,
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: surfElevColor,
        selectedColor: navIndicatorColor,
        disabledColor: surfColor,
        side: WidgetStateBorderSide.resolveWith((states) {
          if (states.contains(WidgetState.focused)) {
            return BorderSide(color: primaryColor, width: 2.2);
          }
          if (states.contains(WidgetState.selected)) {
            return BorderSide(color: primaryColor.withValues(alpha: 0.7));
          }
          return const BorderSide(color: borderSubtle);
        }),
        shape: shape10,
        labelStyle: const TextStyle(
          color: textPrimary,
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
        secondaryLabelStyle: TextStyle(
          color: primaryColor,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
        checkmarkColor: primaryColor,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surfElevColor,
        hintStyle: const TextStyle(color: textSecondary),
        labelStyle: const TextStyle(color: textSecondary),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: borderSubtle),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: borderSubtle),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: primaryColor, width: 2.2),
        ),
      ),
      listTileTheme: ListTileThemeData(
        shape: shape10,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surfColor,
        surfaceTintColor: Colors.transparent,
        indicatorColor: navIndicatorColor,
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.focused)) {
            return primaryColor.withValues(alpha: 0.24);
          }
          if (states.contains(WidgetState.hovered)) {
            return Colors.white.withValues(alpha: 0.08);
          }
          return null;
        }),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final active = states.contains(WidgetState.selected) ||
              states.contains(WidgetState.focused);
          return IconThemeData(
            color: active ? primaryColor : textSecondary,
          );
        }),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          final focused = states.contains(WidgetState.focused);
          return TextStyle(
            fontSize: 12,
            fontWeight:
                (selected || focused) ? FontWeight.w600 : FontWeight.w500,
            color: (selected || focused) ? primaryColor : textSecondary,
          );
        }),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: surfColor,
        useIndicator: true,
        indicatorColor: navIndicatorColor,
        indicatorShape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: primaryColor.withValues(alpha: 0.5),
            width: 1.5,
          ),
        ),
        selectedIconTheme: IconThemeData(color: primaryColor),
        unselectedIconTheme: const IconThemeData(color: textSecondary),
        selectedLabelTextStyle: TextStyle(
          color: primaryColor,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
        unselectedLabelTextStyle: const TextStyle(
          color: textSecondary,
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: primaryColor,
        secondaryActiveTrackColor: textSecondary.withValues(alpha: 0.45),
        inactiveTrackColor: Colors.white.withValues(alpha: 0.18),
        thumbColor: primaryColor,
        overlayColor: navIndicatorColor,
        trackHeight: 3.5,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: primaryColor,
        linearTrackColor: surfElevColor,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surfColor,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: borderSubtle),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surfColor,
        modalBackgroundColor: surfColor,
        surfaceTintColor: Colors.transparent,
        modalBarrierColor: scrim,
        showDragHandle: false,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
          side: BorderSide(color: borderHighlight),
        ),
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: primaryColor,
        unselectedLabelColor: textSecondary,
        indicatorColor: primaryColor,
        dividerColor: borderSubtle,
        labelStyle: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
        ),
        unselectedLabelStyle: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.focused)) {
            return primaryColor.withValues(alpha: 0.2);
          }
          if (states.contains(WidgetState.hovered)) {
            return Colors.white.withValues(alpha: 0.06);
          }
          return null;
        }),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surfElevColor,
        surfaceTintColor: Colors.transparent,
        textStyle: const TextStyle(color: textPrimary, fontSize: 14),
        shape: menuShape,
      ),
      dropdownMenuTheme: DropdownMenuThemeData(
        textStyle: const TextStyle(color: textPrimary, fontSize: 14),
        menuStyle: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(surfElevColor),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shape: WidgetStatePropertyAll(menuShape),
        ),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 450),
        textStyle: const TextStyle(
          color: textPrimary,
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
        decoration: BoxDecoration(
          color: surfElevColor,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: borderHighlight),
        ),
      ),
      scrollbarTheme: ScrollbarThemeData(
        radius: const Radius.circular(999),
        trackColor: const WidgetStatePropertyAll(Colors.transparent),
        thickness: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.dragged) ||
              states.contains(WidgetState.hovered)) {
            return 8.0;
          }
          return 5.0;
        }),
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.dragged) ||
              states.contains(WidgetState.hovered)) {
            return textSecondary.withValues(alpha: 0.7);
          }
          return Colors.white.withValues(alpha: 0.18);
        }),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          shape: WidgetStatePropertyAll(shape10),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return navIndicatorColor;
            }
            return surfElevColor;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return primaryColor;
            }
            return textPrimary;
          }),
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return BorderSide(color: primaryColor, width: 2.0);
            }
            if (states.contains(WidgetState.selected)) {
              return BorderSide(color: primaryColor.withValues(alpha: 0.65));
            }
            return const BorderSide(color: borderSubtle);
          }),
          textStyle: const WidgetStatePropertyAll(
            TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: surfElevColor,
        contentTextStyle: const TextStyle(color: textPrimary),
        behavior: SnackBarBehavior.floating,
        shape: shape10,
      ),
    );
  }
}

String formatDurationShort(int seconds) {
  if (seconds <= 0) return '00:00';
  final d = Duration(seconds: seconds);
  final hours = d.inHours;
  final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final secs = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:$minutes:$secs';
  }
  return '$minutes:$secs';
}

String formatCurrencyVnd(int amount) {
  final raw = amount.toString();
  final buffer = StringBuffer();
  for (var i = 0; i < raw.length; i++) {
    final reverseIndex = raw.length - i;
    buffer.write(raw[i]);
    if (reverseIndex > 1 && reverseIndex % 3 == 1) {
      buffer.write('.');
    }
  }
  return '${buffer.toString()} đ';
}
