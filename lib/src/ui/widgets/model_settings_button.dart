import 'package:flutter/material.dart';

class ModelSettingsButton extends StatelessWidget {
  const ModelSettingsButton({
    required this.label,
    required this.onPressed,
    this.agentLabel,
    this.buttonKey,
    super.key,
  });

  final String label;
  final String? agentLabel;
  final Key? buttonKey;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton(
          key: buttonKey,
          style: OutlinedButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 10),
          ),
          onPressed: onPressed,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.memory_outlined, size: 18),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (agentLabel case final agent?)
                      Text(agent, maxLines: 1, overflow: TextOverflow.ellipsis),
                    Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              const Icon(Icons.expand_more, size: 18),
            ],
          ),
        ),
      );
}
