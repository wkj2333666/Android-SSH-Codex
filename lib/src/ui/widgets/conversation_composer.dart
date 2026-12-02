import 'package:flutter/material.dart';

class ConversationComposer extends StatelessWidget {
  const ConversationComposer({
    required this.settings,
    required this.input,
    required this.send,
    this.aboveInput = const [],
    this.attach,
    super.key,
  });

  final Widget settings;
  final Widget input;
  final Widget send;
  final List<Widget> aboveInput;
  final Widget? attach;

  @override
  Widget build(BuildContext context) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            settings,
            const Divider(height: 1),
            ...aboveInput,
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (attach case final button?) button,
                  Expanded(child: input),
                  const SizedBox(width: 8),
                  send,
                ],
              ),
            ),
          ],
        ),
      );
}

class ComposerSettingsBar extends StatelessWidget {
  const ComposerSettingsBar({
    required this.child,
    this.leading,
    this.trailing,
    super.key,
  });

  final Widget child;
  final Widget? leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            if (leading case final control?) control,
            Expanded(child: child),
            if (trailing case final control?) control,
          ],
        ),
      );
}

class ComposerTextField extends StatelessWidget {
  const ComposerTextField({
    required this.controller,
    required this.hint,
    this.focusNode,
    this.enabled = true,
    super.key,
  });

  final TextEditingController controller;
  final String hint;
  final FocusNode? focusNode;
  final bool enabled;

  @override
  Widget build(BuildContext context) => TextField(
        controller: controller,
        focusNode: focusNode,
        enabled: enabled,
        keyboardType: TextInputType.multiline,
        minLines: 1,
        maxLines: 5,
        textInputAction: TextInputAction.newline,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(
          hintText: hint,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 10,
          ),
        ),
      );
}
