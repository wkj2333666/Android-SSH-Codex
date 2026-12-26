import 'package:flutter/widgets.dart';

typedef T3ThreadLinkTarget = ({String? environmentId, String threadId});

final _whitespaceOrControl = RegExp(r'[\s\x00-\x1F\x7F-\x9F]');

T3ThreadLinkTarget? parseT3ThreadUri(String href) {
  const prefix = 't3-thread://';
  if (!href.toLowerCase().startsWith(prefix) ||
      _whitespaceOrControl.hasMatch(href)) {
    return null;
  }

  // Delegated thread IDs contain literal percent escapes such as %3A.
  final rest = href.substring(prefix.length);
  final body = rest.split('#').first.split('?').first;
  return switch (body.split('/')) {
    ['v2', final environmentId, final threadId]
        when environmentId.isNotEmpty && threadId.isNotEmpty =>
      (environmentId: environmentId, threadId: threadId),
    [final threadId] when threadId.isNotEmpty && threadId != 'v2' => (
        environmentId: null,
        threadId: threadId,
      ),
    _ => null,
  };
}

class T3ThreadLinkScope extends InheritedWidget {
  const T3ThreadLinkScope({
    required this.onOpen,
    required super.child,
    super.key,
  });

  final Future<void> Function(BuildContext context, T3ThreadLinkTarget target)
      onOpen;

  static T3ThreadLinkScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<T3ThreadLinkScope>();

  @override
  bool updateShouldNotify(T3ThreadLinkScope oldWidget) =>
      onOpen != oldWidget.onOpen;
}
