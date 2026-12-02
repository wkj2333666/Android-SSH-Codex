import 'dart:convert';

import 'package:android_ssh_codex/src/t3/rpc/t3_socket_frame_joiner.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late T3SocketFrameJoiner joiner;

  setUp(() => joiner = T3SocketFrameJoiner());

  test('passes a complete frame through unchanged', () {
    const frame = '{"_tag":"Pong"}';
    expect(joiner.add(frame), frame);
    expect(joiner.hasPendingPart, isFalse);
  });

  test('joins multiple UTF-8 text frames containing emoji', () {
    final parts = [
      '\u001e[{"_tag":"Chunk","requestId":"1","values":["您好',
      '\u001e🧑🏽‍💻',
      '，世界"]}]',
    ].map((part) => utf8.decode(utf8.encode(part))).toList();

    expect(joiner.add(parts[0]), isNull);
    expect(joiner.hasPendingPart, isTrue);
    expect(joiner.add(parts[1]), isNull);
    expect(joiner.hasPendingPart, isTrue);
    expect(jsonDecode(joiner.add(parts[2])!), [
      {
        '_tag': 'Chunk',
        'requestId': '1',
        'values': ['您好🧑🏽‍💻，世界'],
      },
    ]);
    expect(joiner.hasPendingPart, isFalse);
    expect(joiner.add('{"_tag":"Pong"}'), '{"_tag":"Pong"}');
  });

  test('reset discards an unfinished message', () {
    expect(joiner.add('\u001e{"_tag":"'), isNull);
    joiner.reset();
    expect(joiner.hasPendingPart, isFalse);
    expect(joiner.add('{"_tag":"Pong"}'), '{"_tag":"Pong"}');
  });
}
