import 'package:flutter/material.dart';

import '../../model/t3_thread_models.dart';
import '../../model/t3_turn_item.dart';

class T3UserInputCard extends StatefulWidget {
  const T3UserInputCard({
    required this.item,
    this.runtimeRequest,
    this.onRespond,
    this.onDismiss,
    super.key,
  });

  final T3UserInputRequestItem item;
  final T3RuntimeRequest? runtimeRequest;
  final Future<void> Function(
    String requestId,
    Map<String, List<String>> answers,
  )? onRespond;
  final Future<void> Function(String requestId)? onDismiss;

  @override
  State<T3UserInputCard> createState() => _T3UserInputCardState();
}

class _T3UserInputCardState extends State<T3UserInputCard> {
  final _selectedValues = <String, Set<String>>{};
  final _customAnswers = <String, TextEditingController>{};
  Object? _submission;
  String? _error;

  @override
  void didUpdateWidget(T3UserInputCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.requestId != widget.item.requestId) {
      _submission = null;
      _error = null;
      _selectedValues.clear();
      _disposeCustomAnswers();
    }
  }

  @override
  void dispose() {
    _disposeCustomAnswers();
    super.dispose();
  }

  void _disposeCustomAnswers() {
    for (final controller in _customAnswers.values) {
      controller.dispose();
    }
    _customAnswers.clear();
  }

  Future<void> _submit(
    String action,
    Future<void> Function() callback,
  ) async {
    if (_submission != null) return;
    final submission = Object();
    setState(() {
      _submission = submission;
      _error = null;
    });

    String? error;
    try {
      await callback();
    } catch (failure) {
      error = 'Could not $action user input. $failure';
    } finally {
      if (mounted && identical(_submission, submission)) {
        setState(() {
          _submission = null;
          _error = error;
        });
      }
    }
  }

  TextEditingController _customAnswer(_Question question) =>
      _customAnswers.putIfAbsent(
        question.id,
        () => TextEditingController(text: question.initialAnswer),
      );

  Map<String, List<String>>? _answers(List<_Question> questions) {
    final answers = <String, List<String>>{};
    for (final question in questions) {
      final text =
          question.allowCustomAnswer ? _customAnswer(question).text : '';
      final custom = question.initialAnswer == null ? text.trim() : text;
      if (custom.isNotEmpty) {
        answers[question.id] = [custom];
        continue;
      }

      if (question.optional && question.options.isEmpty) {
        answers[question.id] = [''];
        continue;
      }

      final selected = _selectedValues[question.id];
      final values = [
        for (final option in question.options)
          if (selected?.contains(option.value) == true) option.value,
      ];
      if (values.isNotEmpty || (question.multiSelect && !question.required)) {
        answers[question.id] = values;
      } else if (!question.optional) {
        return null;
      }
    }
    return answers;
  }

  Widget _question(_Question question, {required bool enabled}) {
    final selected = _selectedValues[question.id] ?? const <String>{};
    final custom = question.allowCustomAnswer ? _customAnswer(question) : null;

    return Column(
      key: ValueKey((widget.item.requestId, question.id)),
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text(
          question.header,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        Text(question.prompt),
        if (question.multiSelect)
          for (final option in question.options)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(option.label),
              subtitle: Text(option.description),
              value: selected.contains(option.value),
              onChanged: enabled
                  ? (checked) => setState(() {
                        custom?.clear();
                        _selectedValues[question.id] = {
                          ...selected.where((value) => value != option.value),
                          if (checked == true) option.value,
                        };
                      })
                  : null,
            )
        else if (question.options.isNotEmpty)
          RadioGroup<String>(
            groupValue: selected.firstOrNull,
            onChanged: (value) {
              if (enabled && value != null) {
                setState(() {
                  custom?.clear();
                  _selectedValues[question.id] = {value};
                });
              }
            },
            child: Column(
              children: [
                for (final option in question.options)
                  RadioListTile<String>(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    enabled: enabled,
                    value: option.value,
                    title: Text(option.label),
                    subtitle: Text(option.description),
                  ),
              ],
            ),
          ),
        if (custom != null)
          TextField(
            controller: custom,
            enabled: enabled,
            maxLines: null,
            onChanged: (text) => setState(() {
              if (text.trim().isNotEmpty) _selectedValues.remove(question.id);
            }),
            decoration: InputDecoration(
              labelText: question.options.isEmpty ? 'Answer' : 'Custom answer',
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final runtimeRequest = widget.runtimeRequest;
    final request =
        runtimeRequest?.id == item.requestId ? runtimeRequest : null;
    final recordedAnswers =
        item.questionAnswer?['answers'] as Map<String, Object?>?;
    final pending = request?.status == T3RuntimeRequestStatus.pending;
    final questions = item.questions.map(_Question.new).toList();
    final onRespond = widget.onRespond;
    final onDismiss = widget.onDismiss;
    final enabled = _submission == null;
    final dismissible = request?.responseCapability == 'message' ||
        item.responseMode == 'message';
    final canSubmit =
        pending && enabled && onRespond != null && _answers(questions) != null;
    final theme = Theme.of(context);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Text(item.title ?? 'User input', style: theme.textTheme.titleSmall),
            if (pending) ...[
              for (final question in questions)
                _question(question, enabled: enabled && onRespond != null),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilledButton(
                    onPressed: canSubmit
                        ? () async {
                            final answers = _answers(questions);
                            if (answers != null) {
                              await _submit(
                                'submit',
                                () => onRespond(item.requestId, answers),
                              );
                            }
                          }
                        : null,
                    child: const Text('Submit'),
                  ),
                  if (dismissible)
                    TextButton(
                      onPressed: enabled && onDismiss != null
                          ? () => _submit(
                                'dismiss',
                                () => onDismiss(item.requestId),
                              )
                          : null,
                      child: const Text('Dismiss'),
                    ),
                ],
              ),
              // T3 only accepts a dismissal for questions the agent can
              // continue without; the rest need an answer or a stopped turn.
              if (!dismissible)
                Text(
                  'The agent is waiting for this answer. '
                  'Answer it, or stop the turn.',
                  style: theme.textTheme.bodySmall,
                ),
            ] else ...[
              Chip(
                label: Text(switch (request?.status) {
                  T3RuntimeRequestStatus.expired => 'Expired',
                  T3RuntimeRequestStatus.cancelled => 'Cancelled',
                  _ => 'Resolved',
                }),
                visualDensity: VisualDensity.compact,
              ),
              for (final question in questions) ...[
                Text(question.prompt),
                if (question.answerLabel(request?.answers?[question.id] ??
                        recordedAnswers?[question.id])
                    case final answer?)
                  Text(answer, style: theme.textTheme.bodyMedium),
              ],
            ],
            if (_error case final error?)
              Semantics(
                liveRegion: true,
                child: Text(error,
                    style: TextStyle(color: theme.colorScheme.error)),
              ),
          ],
        ),
      ),
    );
  }
}

class _Question {
  _Question(this.json);

  final Map<String, Object?> json;

  String get id => json['id'] as String;
  String get header => json['header'] as String;
  String get prompt => json['question'] as String;
  bool get required => json['required'] == true;
  bool get optional => json['required'] == false;
  bool get multiSelect => json['multiSelect'] == true;
  bool get allowCustomAnswer => json['allowCustomAnswer'] != false;
  String? get initialAnswer => json['initialAnswer'] as String?;

  Iterable<({String label, String value, String description})>
      get options sync* {
    for (final option
        in (json['options'] as List<Object?>).cast<Map<String, Object?>>()) {
      final label = option['label'] as String;
      yield (
        label: label,
        value: option['value'] as String? ?? label,
        description: option['description'] as String,
      );
    }
  }

  String? answerLabel(Object? answer) {
    final values = switch (answer) {
      final String value => [value],
      final List<Object?> values => values.whereType<String>(),
      _ => const <String>[],
    };
    if (values.isEmpty) return null;
    final labels = {for (final option in options) option.value: option.label};
    return values.map((value) => labels[value] ?? value).join(', ');
  }
}
