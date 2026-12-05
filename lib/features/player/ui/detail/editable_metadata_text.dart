import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:aetheria/core/providers/ui_theme_provider.dart';
import 'package:aetheria/core/widgets/aether_pressable.dart';
import 'package:aetheria/core/widgets/aether_text_field.dart';
import 'package:aetheria/core/widgets/aether_toast.dart';

/// A line of text that turns into a text field when clicked.
///
/// Enter or losing focus saves through [onSave]; Escape cancels. When
/// [onSave] throws, the reason is shown and the old value is restored.
class EditableMetadataText extends StatefulWidget {
  const EditableMetadataText({
    super.key,
    required this.value,
    required this.emptyText,
    required this.style,
    required this.onSave,
    this.tooltip,
  });

  final String value;

  /// Shown, dimmed, while [value] is empty.
  final String emptyText;
  final TextStyle style;
  final String? tooltip;
  final Future<void> Function(String value) onSave;

  @override
  State<EditableMetadataText> createState() => _EditableMetadataTextState();
}

class _EditableMetadataTextState extends State<EditableMetadataText> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.value,
  );
  final FocusNode _focusNode = FocusNode();
  bool _isHovered = false;
  bool _isEditing = false;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_handleFocusChanged);
  }

  @override
  void didUpdateWidget(covariant EditableMetadataText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isEditing && oldWidget.value != widget.value) {
      _controller.text = widget.value;
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_handleFocusChanged);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _handleFocusChanged() {
    if (_isEditing && !_focusNode.hasFocus && !_isSaving) {
      _commit();
    }
  }

  static const _borderWidth = 1.5;
  static const _contentPadding = EdgeInsets.symmetric(
    horizontal: AetherSpace.sm,
    vertical: AetherSpace.xxs,
  );

  void _startEditing() {
    if (_isEditing) return;
    setState(() {
      _isEditing = true;
      _controller.text = widget.value;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_isEditing) return;
      _focusNode.requestFocus();
      _controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _controller.text.length,
      );
    });
  }

  void _stopEditing() {
    setState(() => _isEditing = false);
    if (_focusNode.hasFocus) {
      _focusNode.unfocus();
    }
  }

  void _cancel() {
    _controller.text = widget.value;
    _stopEditing();
  }

  Future<void> _commit() async {
    if (_isSaving) return;
    setState(() => _isSaving = true);
    try {
      await widget.onSave(_controller.text.trim());
    } catch (e) {
      if (mounted) {
        showAetherToast(
          context,
          message: '保存失败: $e',
          kind: AetherToastKind.error,
        );
        _controller.text = widget.value;
      }
    }
    if (!mounted) return;
    setState(() => _isSaving = false);
    _stopEditing();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      _cancel();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final cfg = context.tokens;
    final value = widget.value.trim();
    final radius = BorderRadius.circular(AetherRadius.sm);

    final Widget content;
    if (_isEditing) {
      // Do not wrap the active TextField in AetherPressable or SelectionArea:
      // AetherPressable would draw a second mismatched focus ring and intercept
      // taps, while SelectionArea's mouse gesture recognizer steals focus on
      // clicks held past kPressTimeout (100 ms).
      content = TapRegion(
        groupId: EditableText,
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _handleKey,
          child: AnimatedContainer(
            duration: AetherMotion.duration(context, AetherMotion.press),
            decoration: BoxDecoration(
              color: cfg.bgHover,
              borderRadius: radius,
              border: Border.all(
                color: cfg.borderFocus,
                width: _borderWidth,
              ),
            ),
            child: AetherTextField.plain(
              controller: _controller,
              focusNode: _focusNode,
              textAlign: TextAlign.left,
              enabled: !_isSaving,
              onSubmitted: (_) => _commit(),
              style: widget.style,
              contentPadding: _contentPadding,
            ),
          ),
        ),
      );
    } else {
      final pressable = AetherPressable(
        pressScale: 1,
        borderRadius: radius,
        cursor: SystemMouseCursors.text,
        onTap: _startEditing,
        tooltip: widget.tooltip,
        child: AnimatedContainer(
          duration: AetherMotion.duration(context, AetherMotion.press),
          padding: _contentPadding,
          decoration: BoxDecoration(
            color: _isHovered ? cfg.bgHover : Colors.transparent,
            borderRadius: radius,
            border: Border.all(
              color: Colors.transparent,
              width: _borderWidth,
            ),
          ),
          child: value.isEmpty
              ? SelectionContainer.disabled(
                  child: Text(
                    widget.emptyText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: widget.style.copyWith(color: cfg.textTertiary),
                  ),
                )
              : Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: widget.style,
                ),
        ),
      );
      content = value.isEmpty ? pressable : SelectionArea(child: pressable);
    }

    return MouseRegion(
      cursor: SystemMouseCursors.text,
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: content,
    );
  }
}
