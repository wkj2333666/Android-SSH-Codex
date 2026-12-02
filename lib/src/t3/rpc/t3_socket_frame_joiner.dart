final class T3SocketFrameJoiner {
  static const _partPrefix = '\u001e';
  final _pending = StringBuffer();

  bool get hasPendingPart => _pending.isNotEmpty;

  String? add(String frame) {
    if (frame.startsWith(_partPrefix)) {
      _pending.write(frame.substring(_partPrefix.length));
      return null;
    }
    if (!hasPendingPart) return frame;
    _pending.write(frame);
    final whole = _pending.toString();
    reset();
    return whole;
  }

  void reset() => _pending.clear();
}
