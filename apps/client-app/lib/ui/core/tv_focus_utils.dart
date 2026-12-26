import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/platform/platform_info.dart';
import 'app_motion.dart';
import 'app_theme.dart';

typedef TvFocusableBuilder = Widget Function(
  BuildContext context,
  bool isFocused,
  bool isHovered,
);

class TvFocusable extends StatefulWidget {
  const TvFocusable({
    super.key,
    required this.onTap,
    required this.builder,
    this.focusNode,
    this.autofocus = false,
    this.borderRadius,
    this.focusBorderWidth = 2.5,
    this.focusBorderColor,
    this.scaleOnFocus = 1.0,
    this.scaleOnHover = 1.0,
    this.scaleOnPress = 0.97,
    this.ensureVisible = true,
    this.ensureVisibleAlignment = 0.4,
    this.semanticLabel,
    this.showFocusRing = true,
    this.cursor = SystemMouseCursors.click,
    this.trackHover = true,
  });

  final VoidCallback? onTap;
  final TvFocusableBuilder builder;
  final FocusNode? focusNode;
  final bool autofocus;
  final BorderRadius? borderRadius;
  final double focusBorderWidth;
  final Color? focusBorderColor;
  final double scaleOnFocus;
  final double scaleOnHover;
  final double scaleOnPress;
  final bool ensureVisible;
  final double ensureVisibleAlignment;
  final String? semanticLabel;
  final bool showFocusRing;
  final MouseCursor cursor;
  final bool trackHover;

  @override
  State<TvFocusable> createState() => _TvFocusableState();
}

class _TvFocusableState extends State<TvFocusable> {
  FocusNode? _ownedFocusNode;
  bool _isFocused = false;
  bool _isHovered = false;
  bool _isPressed = false;
  late final Map<Type, Action<Intent>> _activateActions =
      <Type, Action<Intent>>{
    ActivateIntent: CallbackAction<ActivateIntent>(
      onInvoke: (_) {
        widget.onTap?.call();
        return null;
      },
    ),
  };

  FocusNode get _effectiveFocusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  @override
  void didUpdateWidget(covariant TvFocusable oldWidget) {
    super.didUpdateWidget(oldWidget);
    final enabled = widget.onTap != null;
    if ((!widget.trackHover || !enabled) && _isHovered) {
      _isHovered = false;
    }
    if (!enabled && _isFocused) {
      _isFocused = false;
    }
  }

  @override
  void dispose() {
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  void _handleMouseEnter(PointerEnterEvent _) {
    if (!_isHovered) {
      setState(() => _isHovered = true);
    }
  }

  void _handleMouseExit(PointerExitEvent _) {
    if (_isHovered || _isPressed) {
      setState(() {
        _isHovered = false;
        _isPressed = false;
      });
    }
  }

  void _handleTapDown(TapDownDetails _) {
    if (widget.onTap == null) return;
    if (widget.scaleOnPress != 1.0 && !_isPressed) {
      setState(() => _isPressed = true);
    }
  }

  void _handleTapRelease() {
    if (_isPressed && mounted) {
      setState(() => _isPressed = false);
    }
  }

  void _handleFocusChange(bool focused) {
    if (_isFocused != focused) {
      setState(() => _isFocused = focused);
    }
    if (focused && widget.ensureVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_isFocused) return;
        if (Scrollable.maybeOf(context) == null) return;
        Scrollable.ensureVisible(
          context,
          alignment: widget.ensureVisibleAlignment,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        );
      });
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (widget.onTap == null || event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.gameButtonA ||
        key == LogicalKeyboardKey.space) {
      widget.onTap?.call();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final radius = widget.borderRadius ?? BorderRadius.circular(10);
    Widget content = widget.builder(context, _isFocused, _isHovered);

    if (widget.showFocusRing) {
      final showRing = _isFocused && enabled;
      final effectiveFocusColor =
          widget.focusBorderColor ?? Theme.of(context).colorScheme.primary;
      content = AnimatedContainer(
        duration: AppMotion.duration(context, AppMotion.fast),
        curve: AppMotion.easeOut,
        foregroundDecoration: showRing
            ? BoxDecoration(
                borderRadius: radius,
                border: Border.all(
                  color: effectiveFocusColor,
                  width: widget.focusBorderWidth,
                ),
                boxShadow: [
                  BoxShadow(
                    color: effectiveFocusColor.withValues(alpha: 0.28),
                    blurRadius: 10,
                    spreadRadius: 0.5,
                  ),
                ],
              )
            : BoxDecoration(
                borderRadius: radius,
                border: Border.all(
                  color: Colors.transparent,
                  width: widget.focusBorderWidth,
                ),
              ),
        child: content,
      );
    }

    if (widget.scaleOnPress != 1.0 ||
        widget.scaleOnHover != 1.0 ||
        widget.scaleOnFocus != 1.0) {
      final targetScale = !enabled
          ? 1.0
          : _isPressed
              ? widget.scaleOnPress
              : _isFocused
                  ? widget.scaleOnFocus
                  : _isHovered
                      ? widget.scaleOnHover
                      : 1.0;
      content = AnimatedScale(
        scale: targetScale,
        duration: AppMotion.duration(
          context,
          _isPressed ? AppMotion.instant : AppMotion.fast,
        ),
        curve: AppMotion.easeOut,
        child: content,
      );
    }

    final trackHover = widget.trackHover && enabled;
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.semanticLabel,
      child: Actions(
        actions: enabled ? _activateActions : const <Type, Action<Intent>>{},
        child: Focus(
          focusNode: _effectiveFocusNode,
          autofocus: widget.autofocus,
          canRequestFocus: enabled,
          skipTraversal: !enabled,
          onFocusChange: _handleFocusChange,
          onKeyEvent: _handleKeyEvent,
          child: MouseRegion(
            cursor: enabled ? widget.cursor : MouseCursor.defer,
            onEnter: trackHover ? _handleMouseEnter : null,
            onExit: trackHover ? _handleMouseExit : null,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: enabled ? _handleTapDown : null,
              onTapUp: enabled ? (_) => _handleTapRelease() : null,
              onTapCancel: enabled ? _handleTapRelease : null,
              onTap: widget.onTap,
              child: content,
            ),
          ),
        ),
      ),
    );
  }
}

class TvFriendlySlider extends StatefulWidget {
  const TvFriendlySlider({
    super.key,
    required this.builder,
    this.focusNode,
    this.borderRadius,
  });

  final Widget Function(BuildContext context, FocusNode focusNode) builder;
  final FocusNode? focusNode;
  final BorderRadius? borderRadius;

  @override
  State<TvFriendlySlider> createState() => _TvFriendlySliderState();
}

class _TvFriendlySliderState extends State<TvFriendlySlider> {
  FocusNode? _ownedFocusNode;
  FocusNode? _attachedNode;
  FocusOnKeyEventCallback? _previousOnKeyEvent;
  bool _hasFocus = false;

  FocusNode get _effectiveFocusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _attach(_effectiveFocusNode);
  }

  @override
  void didUpdateWidget(covariant TvFriendlySlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = _effectiveFocusNode;
    if (!identical(next, _attachedNode)) {
      _detach();
      _attach(next);
    }
  }

  void _attach(FocusNode node) {
    _attachedNode = node;
    _previousOnKeyEvent = node.onKeyEvent;
    node.onKeyEvent = _handleKeyEvent;
    node.addListener(_handleFocusChanged);
    _hasFocus = node.hasFocus;
  }

  void _detach() {
    final node = _attachedNode;
    if (node != null) {
      node.removeListener(_handleFocusChanged);
      if (identical(node.onKeyEvent, _handleKeyEvent)) {
        node.onKeyEvent = _previousOnKeyEvent;
      }
    }
    _attachedNode = null;
    _previousOnKeyEvent = null;
  }

  void _handleFocusChanged() {
    final focused = _attachedNode?.hasFocus ?? false;
    if (mounted && _hasFocus != focused) {
      setState(() => _hasFocus = focused);
    }
  }

  @override
  void dispose() {
    _detach();
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent) {
      final TraversalDirection? direction;
      if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
        direction = TraversalDirection.up;
      } else if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
        direction = TraversalDirection.down;
      } else {
        direction = null;
      }
      if (direction != null) {
        _moveFocusInDirection(context, direction);
        return KeyEventResult.handled;
      }
    }
    final previous = _previousOnKeyEvent;
    if (previous != null) {
      return previous(node, event);
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final radius = widget.borderRadius ?? BorderRadius.circular(8);
    final primaryColor = Theme.of(context).colorScheme.primary;
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: _hasFocus
          ? BoxDecoration(
              borderRadius: radius,
              border: Border.all(
                color: primaryColor,
                width: 2,
              ),
            )
          : const BoxDecoration(),
      child: widget.builder(context, _effectiveFocusNode),
    );
  }
}

class TvTextFieldEscape extends StatefulWidget {
  const TvTextFieldEscape({
    super.key,
    required this.controller,
    required this.builder,
    this.focusNode,
    this.multiline = false,
    this.onEscape,
    this.onArrowUp,
    this.onArrowDown,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final bool multiline;
  final VoidCallback? onEscape;
  final VoidCallback? onArrowUp;
  final VoidCallback? onArrowDown;
  final Widget Function(BuildContext context, FocusNode focusNode) builder;

  @override
  State<TvTextFieldEscape> createState() => _TvTextFieldEscapeState();
}

class _TvTextFieldEscapeState extends State<TvTextFieldEscape> {
  FocusNode? _ownedFocusNode;
  FocusNode? _attachedNode;
  FocusOnKeyEventCallback? _previousOnKeyEvent;

  FocusNode get _effectiveFocusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _attach(_effectiveFocusNode);
  }

  @override
  void didUpdateWidget(covariant TvTextFieldEscape oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = _effectiveFocusNode;
    if (!identical(next, _attachedNode)) {
      _detach();
      _attach(next);
    }
  }

  void _attach(FocusNode node) {
    _attachedNode = node;
    _previousOnKeyEvent = node.onKeyEvent;
    node.onKeyEvent = _handleKeyEvent;
  }

  void _detach() {
    final node = _attachedNode;
    if (node != null && identical(node.onKeyEvent, _handleKeyEvent)) {
      node.onKeyEvent = _previousOnKeyEvent;
    }
    _attachedNode = null;
    _previousOnKeyEvent = null;
  }

  @override
  void dispose() {
    _detach();
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent) {
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.escape ||
          key == LogicalKeyboardKey.goBack ||
          key == LogicalKeyboardKey.browserBack) {
        if (widget.onEscape != null) {
          widget.onEscape!();
        } else {
          node.unfocus();
        }
        return KeyEventResult.handled;
      }

      if (!widget.multiline && key == LogicalKeyboardKey.arrowUp) {
        if (widget.onArrowUp != null) {
          widget.onArrowUp!();
        } else {
          _moveFocusInDirection(context, TraversalDirection.up);
        }
        return KeyEventResult.handled;
      }

      if (!widget.multiline && key == LogicalKeyboardKey.arrowDown) {
        if (widget.onArrowDown != null) {
          widget.onArrowDown!();
        } else {
          _moveFocusInDirection(context, TraversalDirection.down);
        }
        return KeyEventResult.handled;
      }

      final selection = widget.controller.selection;
      final atStart =
          !selection.isValid || (selection.isCollapsed && selection.baseOffset <= 0);
      final atEnd = !selection.isValid ||
          (selection.isCollapsed &&
              selection.baseOffset >= widget.controller.text.length);

      if (key == LogicalKeyboardKey.arrowLeft && atStart) {
        _moveFocusInDirection(context, TraversalDirection.left);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight && atEnd) {
        _moveFocusInDirection(context, TraversalDirection.right);
        return KeyEventResult.handled;
      }
    }

    final previous = _previousOnKeyEvent;
    if (previous != null) {
      return previous(node, event);
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return widget.builder(context, _effectiveFocusNode);
  }
}

bool _moveFocusInDirection(BuildContext context, TraversalDirection direction) {
  final intent = DirectionalFocusIntent(direction, ignoreTextFields: false);
  final action = Actions.maybeFind<DirectionalFocusIntent>(context);
  if (action != null && action.isEnabled(intent)) {
    final result = Actions.maybeInvoke<DirectionalFocusIntent>(context, intent);
    return result is bool ? result : true;
  }
  return FocusScope.of(context).focusInDirection(direction);
}

class TvOverscanGuard extends StatelessWidget {
  const TvOverscanGuard({
    super.key,
    required this.child,
    this.padding = defaultPadding,
    this.enabled,
    this.backgroundColor,
  });

  static const EdgeInsets defaultPadding =
      EdgeInsets.symmetric(horizontal: 40, vertical: 24);

  final Widget child;
  final EdgeInsetsGeometry padding;
  final bool? enabled;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    final active = enabled ?? PlatformInfo.isAndroidTv;
    if (!active) return child;
    return ColoredBox(
      color: backgroundColor ?? AppThemeColors.of(context).background,
      child: Padding(
        padding: padding,
        child: child,
      ),
    );
  }
}
