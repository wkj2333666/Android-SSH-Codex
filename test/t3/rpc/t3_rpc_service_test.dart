import 'package:android_ssh_codex/src/t3/rpc/t3_effect_rpc_client.dart';
import 'package:android_ssh_codex/src/t3/rpc/t3_rpc_errors.dart';
import 'package:android_ssh_codex/src/t3/rpc/t3_rpc_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 't3_effect_rpc_client_test.dart' show FakeRpcChannel, transportError;

void main() {
  late FakeRpcChannel channel;
  late T3RpcService service;

  setUp(() async {
    channel = FakeRpcChannel();
    final client = T3EffectRpcClient(channel);
    addTearDown(client.close);
    service = T3RpcService(client);
    await channel.ready;
  });

  test('sends frozen unary tags and payloads and returns JSON objects',
      () async {
    const command = {
      'type': 'run.interrupt',
      'commandId': 'command-id',
      'threadId': 'thread-id',
      'runId': 'run-id',
    };
    final responses = [
      service.serverProbe(),
      service.serverGetConfig(),
      service.dispatchCommand(command),
      service.forceStopThread('thread-id'),
    ];
    expect(channel.sent.map((message) => message['tag']), [
      'server.probe',
      'server.getConfig',
      'orchestration.dispatchCommand',
      'orchestration.forceStopThread',
    ]);
    expect(channel.sent.map((message) => message['payload']), [
      {},
      {},
      command,
      {'threadId': 'thread-id'},
    ]);

    const output = [
      {'serverTime': '2026-12-02T07:45:00.000Z'},
      {'environmentId': 'environment-id'},
      {'sequence': 42},
      {},
    ];
    channel.receive([
      for (var i = 0; i < output.length; i++)
        {
          '_tag': 'Exit',
          'requestId': '${i + 1}',
          'exit': {'_tag': 'Success', 'value': output[i]},
        },
    ]);
    expect(await Future.wait(responses), output);
  });

  test('requests the family for a thread', () async {
    final family = service.getThreadFamily('thread-1');
    final request = channel.sent.single;
    expect(request['tag'], 'orchestration.getThreadFamily');
    expect(request['payload'], {'threadId': 'thread-1'});

    const result = {'rootThreadId': 'thread-1'};
    channel.receive([
      {
        '_tag': 'Exit',
        'requestId': request['id'],
        'exit': {'_tag': 'Success', 'value': result},
      },
    ]);
    expect(await family, result);
  });

  test('mints an attachment upload slot and accepts a void delete', () async {
    const payload = {
      'type': 'file',
      'name': 'report.txt',
      'mimeType': 'text/plain',
      'sizeBytes': 4,
    };
    const slot = {
      'attachmentId': 'a-1',
      'relativeUrl': '/api/attachments/upload/a-1',
      'expiresAt': 12345,
    };

    final upload = service.attachmentsCreateUploadUrl(payload);
    final deletion = service.attachmentsDelete('a-1');
    expect(channel.sent.map((request) => request['tag']),
        ['attachments.createUploadUrl', 'attachments.delete']);
    expect(channel.sent.map((request) => request['payload']), [
      payload,
      {'attachmentId': 'a-1'}
    ]);
    channel.receive([
      {
        '_tag': 'Exit',
        'requestId': '1',
        'exit': {'_tag': 'Success', 'value': slot},
      },
      {
        '_tag': 'Exit',
        'requestId': '2',
        'exit': {'_tag': 'Success'},
      },
    ]);
    expect(await upload, slot);
    await deletion;
  });

  test('propagates application errors from both attachment RPCs', () async {
    final requests = {
      'attachments.createUploadUrl': service.attachmentsCreateUploadUrl({}),
      'attachments.delete': service.attachmentsDelete('a-1'),
    };
    final assertions = [
      for (final MapEntry(key: method, value: request) in requests.entries)
        expectLater(
          request,
          throwsA(isA<T3RpcException>()
              .having((error) => error.method, 'method', method)
              .having(
                  (error) => error.message, 'message', 'Attachment denied')),
        ),
    ];
    channel.receive([
      for (final request in channel.sent)
        {
          '_tag': 'Exit',
          'requestId': request['id'],
          'exit': {
            '_tag': 'Failure',
            'cause': [
              {
                '_tag': 'Fail',
                'error': {
                  '_tag': 'AttachmentError',
                  'message': 'Attachment denied'
                },
              },
            ],
          },
        },
    ]);
    await Future.wait(assertions);
  });

  test('uses true-only flags and full records for subscriptions', () async {
    final responses = [
      service.subscribeShell().toList(),
      service
          .subscribeShell(
            afterSequence: 0,
            requestCompletionMarker: false,
            omitIdleSubagents: false,
          )
          .toList(),
      service.subscribeThread('one', afterSequence: 42).toList(),
      service
          .subscribeThread(
            'two',
            requestCompletionMarker: false,
            acceptBoundedSnapshot: false,
          )
          .toList(),
    ];
    expect(channel.sent.map((message) => message['tag']), [
      'orchestration.subscribeShell',
      'orchestration.subscribeShell',
      'orchestration.subscribeThread',
      'orchestration.subscribeThread',
    ]);
    expect(channel.sent.map((message) => message['payload']), [
      {'requestCompletionMarker': true, 'omitIdleSubagents': true},
      {'afterSequence': 0},
      {
        'threadId': 'one',
        'afterSequence': 42,
        'requestCompletionMarker': true,
        'acceptBoundedSnapshot': true,
      },
      {'threadId': 'two'},
    ]);

    const item = {'type': 'synchronized', 'snapshotSequence': 42};
    for (var i = 0; i < responses.length; i++) {
      channel.receive([
        {
          '_tag': 'Chunk',
          'requestId': '${i + 1}',
          'values': [item],
        },
        {
          '_tag': 'Exit',
          'requestId': '${i + 1}',
          'exit': {'_tag': 'Success', 'value': null},
        },
      ]);
    }
    expect(await Future.wait(responses), List.filled(responses.length, [item]));
  });

  test('uses v0.1.17 request tags and exact payloads', () async {
    const secret = {
      'threadId': 'thread-1',
      'turnItemId': 'secret-1',
      'answer': {'type': 'decline'},
    };
    const feedback = {
      'threadId': 'thread-1',
      'turnItemId': 'feedback-1',
      'answer': 'send',
      'includeConversation': false,
    };
    const asset = {
      'resource': {'_tag': 'attachment', 'attachmentId': 'attachment-1'},
      'disposition': 'inline',
    };
    const mutation = {
      'type': 'project.update',
      'commandId': 'command-1',
      'projectId': 'project-1',
      'pinned': false,
    };
    final answerSecret = service.secretsAnswerRequest(secret);
    final answerFeedback = service.agentFeedbackAnswerRequest(feedback);
    final responses = [
      service.assetsCreateUrl(asset),
      service.getArchivedShellSnapshot(),
      service.getFullThreadDiff(threadId: 'thread-1', toTurnCount: 4),
      service.getTurnDiff(
        threadId: 'thread-1',
        fromTurnCount: 1,
        toTurnCount: 4,
        ignoreWhitespace: false,
      ),
      service.projectsCreateNew(name: 'Sample'),
      service.projectsMutate(mutation),
      service.searchThreads(query: 'test'),
      service.searchThreads(
        query: 'another',
        projectIds: ['project-1'],
        limit: 3,
        titlesOnly: false,
      ),
    ];
    expect(
      channel.sent.map((message) => [message['tag'], message['payload']]),
      [
        ['secrets.answerRequest', secret],
        ['agentFeedback.answerRequest', feedback],
        ['assets.createUrl', asset],
        ['orchestration.getArchivedShellSnapshot', {}],
        [
          'orchestration.getFullThreadDiff',
          {'threadId': 'thread-1', 'toTurnCount': 4},
        ],
        [
          'orchestration.getTurnDiff',
          {
            'threadId': 'thread-1',
            'fromTurnCount': 1,
            'toTurnCount': 4,
            'ignoreWhitespace': false,
          },
        ],
        [
          'projects.createNew',
          {'name': 'Sample'}
        ],
        ['projects.mutate', mutation],
        [
          'orchestration.searchThreads',
          {'query': 'test'}
        ],
        [
          'orchestration.searchThreads',
          {
            'query': 'another',
            'projectIds': ['project-1'],
            'limit': 3,
            'titlesOnly': false,
          },
        ],
      ],
    );

    final returned = [
      for (var i = 0; i < responses.length; i++) {'index': i},
    ];
    channel.receive([
      for (var i = 0; i < channel.sent.length; i++)
        {
          '_tag': 'Exit',
          'requestId': channel.sent[i]['id'],
          'exit': {'_tag': 'Success', if (i >= 2) 'value': returned[i - 2]},
        },
    ]);
    await Future.wait([answerSecret, answerFeedback]);
    expect(await Future.wait(responses), returned);
  });

  test('propagates application failures from both request answers', () async {
    final requests = {
      'secrets.answerRequest': service.secretsAnswerRequest({}),
      'agentFeedback.answerRequest': service.agentFeedbackAnswerRequest({}),
    };
    final assertions = [
      for (final MapEntry(:key, :value) in requests.entries)
        expectLater(
          value,
          throwsA(
            isA<T3RpcException>().having(
              (error) => error.method,
              'method',
              key,
            ),
          ),
        ),
    ];
    channel.receive([
      for (final request in channel.sent)
        {
          '_tag': 'Exit',
          'requestId': request['id'],
          'exit': {
            '_tag': 'Failure',
            'cause': [
              {
                '_tag': 'Fail',
                'error': {'_tag': 'RequestError', 'message': 'Request expired'},
              },
            ],
          },
        },
    ]);
    await Future.wait(assertions);
  });

  test('streams output objects and nullable prompt suggestions', () async {
    final output = service
        .subscribeCommandOutput(threadId: 'thread-1', itemId: 'item-1')
        .toList();
    final suggestions = service.subscribePromptSuggestion('thread-1').toList();
    expect(
      channel.sent.map((message) => [message['tag'], message['payload']]),
      [
        [
          'orchestration.subscribeCommandOutput',
          {'threadId': 'thread-1', 'itemId': 'item-1'},
        ],
        [
          'orchestration.subscribePromptSuggestion',
          {'threadId': 'thread-1'}
        ],
      ],
    );

    const frame = {
      'kind': 'append',
      'text': 'done',
      'truncated': false,
      'running': false,
    };
    const suggestion = {'runId': 'run-1', 'text': 'Review changes'};
    const chunks = [
      [frame],
      [null, suggestion, null],
    ];
    channel.receive([
      for (var i = 0; i < chunks.length; i++) ...[
        {
          '_tag': 'Chunk',
          'requestId': channel.sent[i]['id'],
          'values': chunks[i],
        },
        {
          '_tag': 'Exit',
          'requestId': channel.sent[i]['id'],
          'exit': {'_tag': 'Success'},
        },
      ],
    ]);
    expect(await output, [frame]);
    expect(await suggestions, [null, suggestion, null]);
  });

  test(
    'rejects malformed responses from the new object and stream RPCs',
    () async {
      final malformed = transportError(
        T3RpcTransportFailureReason.malformedFrame,
      );
      final assertions = [
        expectLater(service.getArchivedShellSnapshot(), throwsA(malformed)),
        expectLater(
          service.subscribeCommandOutput(
            threadId: 'thread-1',
            itemId: 'item-1',
          ),
          emitsInOrder([emitsError(malformed), emitsDone]),
        ),
        expectLater(
          service.subscribePromptSuggestion('thread-1'),
          emitsInOrder([emitsError(malformed), emitsDone]),
        ),
      ];
      channel.receive([
        for (final request in channel.sent.skip(1))
          {
            '_tag': 'Chunk',
            'requestId': request['id'],
            'values': [42],
          },
        for (final request in channel.sent)
          {
            '_tag': 'Exit',
            'requestId': request['id'],
            'exit': {'_tag': 'Success', 'value': null},
          },
      ]);
      await Future.wait(assertions);
    },
  );

  test('rejects non-object unary results and stream items', () async {
    final malformed =
        transportError(T3RpcTransportFailureReason.malformedFrame);
    final unary = expectLater(service.serverProbe(), throwsA(malformed));
    final stream = expectLater(
      service.subscribeShell(),
      emitsInOrder([emitsError(malformed), emitsDone]),
    );
    channel.receive([
      {
        '_tag': 'Exit',
        'requestId': '1',
        'exit': {'_tag': 'Success', 'value': []},
      },
      {
        '_tag': 'Chunk',
        'requestId': '2',
        'values': [123],
      },
      {
        '_tag': 'Exit',
        'requestId': '2',
        'exit': {'_tag': 'Success', 'value': null},
      },
    ]);
    await Future.wait([unary, stream]);
  });
}
