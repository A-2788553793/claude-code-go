import 'package:flutter_test/flutter_test.dart';
import 'package:claude_code_go/event_reducer.dart';
import 'package:claude_code_go/models.dart';

BridgeEvent event(int seq, String type, [JsonMap payload = const {}]) =>
    BridgeEvent(seq: seq, sessionId: 's1', type: type, payload: payload);

void main() {
  test(
    'clear closes streaming and approvals, and command output is replay safe',
    () {
      final state = SessionTimeline('s1');
      state.apply(event(1, 'user_message', {'text': 'old'}));
      state.apply(event(2, 'approval_request', {'requestId': 'r'}));
      state.apply(event(3, 'text_delta', {'text': 'partial'}));
      state.apply(event(4, 'context_cleared'));
      expect(state.apply(event(4, 'context_cleared')), isFalse);
      expect(state.entries[1].state, 'expired');
      expect(state.entries[2].state, 'complete');
      expect(state.entries.last.kind, EntryKind.cleared);
      expect(state.status, 'idle');
      expect(state.lastPrompt, isEmpty);
      state.apply(event(5, 'command_started', {'text': '/compact'}));
      state.apply(event(6, 'command_output', {'text': 'done'}));
      state.apply(event(7, 'text_delta', {'text': 'done'}));
      state.apply(event(8, 'assistant_message', {'text': 'done'}));
      state.apply(event(9, 'result', {'text': 'done'}));
      expect(state.entries.where((e) => e.text == 'done'), hasLength(1));
    },
  );

  test(
    'legacy noise, activity, streamed thoughts and files survive replay',
    () {
      final state = SessionTimeline('s1');
      state.apply(event(1, 'system', {'message': 'init'}));
      state.apply(event(2, 'system', {'message': 'status'}));
      state.apply(event(3, 'system', {'message': 'Replay gap'}));
      state.apply(event(4, 'user_message', {'text': 'create'}));
      state.apply(event(5, 'activity', {'status': 'compacting'}));
      expect(state.activity, 'compacting');
      state.apply(event(6, 'thinking_start', {'key': 'a'}));
      state.apply(event(7, 'thinking_delta', {'key': 'a', 'text': 'draft'}));
      state.apply(event(8, 'thinking_end', {'key': 'a', 'text': 'final'}));
      state.apply(event(9, 'thinking_start', {'key': 'hidden'}));
      state.apply(event(10, 'thinking_end', {'key': 'hidden'}));
      state.apply(
        event(11, 'upstream_error', {'code': 'HTTP_529', 'attempt': 1}),
      );
      state.apply(event(12, 'result', {'text': 'done'}));
      state.apply(
        event(13, 'generated_files', {
          'paths': [
            '/workspace/a',
            '/output/b',
            '/workspace/.git/index',
            '/workspace/node_modules/m',
            '/output/b',
          ],
        }),
      );
      expect(state.entries.map((e) => e.text), [
        'Replay gap',
        'create',
        'final',
        'done',
        '',
      ]);
      expect(state.entries.last.input['paths'], ['/output/b', '/workspace/a']);
      expect(state.failure, isNull);
      expect(state.started, isNull);
    },
  );
  test('only the last failure is displayed and the prompt is retained', () {
    final state = SessionTimeline('s1');
    state.apply(event(1, 'user_message', {'text': 'prompt'}));
    state.apply(event(2, 'upstream_error', {'code': 'HTTP_429', 'attempt': 1}));
    state.apply(event(3, 'upstream_error', {'code': 'HTTP_529', 'attempt': 2}));
    state.apply(event(4, 'result', {'isError': true, 'text': 'error text'}));
    expect(state.entries.length, 2);
    expect(state.entries.last.kind, EntryKind.failure);
    expect(state.entries.last.input['code'], 'HTTP_529');
    expect(state.entries.last.text, 'prompt');
  });

  test(
    'stream fragments merge, full messages replace, result does not repeat',
    () {
      final state = SessionTimeline('s1');
      expect(state.apply(event(1, 'text_delta', {'text': 'Hel'})), isTrue);
      state.apply(event(2, 'text_delta', {'text': 'lo'}));
      expect(state.entries.single.text, 'Hello');
      state.apply(event(3, 'assistant_message', {'text': 'Hello!'}));
      state.apply(event(4, 'result', {'text': 'Hello!', 'costUsd': 0.0123}));
      expect(state.entries, hasLength(1));
      expect(state.entries.single.text, 'Hello!');
      expect(state.entries.single.state, 'complete');
      expect(state.status, 'idle');
      expect(state.costUsd, 0.0123);
    },
  );
  test('replayed and obsolete-session events do not advance cursor', () {
    final state = SessionTimeline('s1');
    state.apply(event(2, 'text_delta', {'text': 'x'}));
    expect(state.apply(event(2, 'text_delta', {'text': 'x'})), isFalse);
    expect(state.apply(event(1, 'error', {'message': 'stale'})), isFalse);
    expect(
      state.apply(const BridgeEvent(seq: 500, sessionId: 'old', type: 'error')),
      isFalse,
    );
    expect(state.lastSeq, 2);
    expect(state.entries.single.text, 'x');
  });
  test('tools correlate result IDs, preserve diff input and errors', () {
    final state = SessionTimeline('s1');
    state.apply(
      event(1, 'tool_start', {
        'id': 't',
        'name': 'Edit',
        'input': {'file_path': 'a.dart', 'old_string': 'a', 'new_string': 'b'},
      }),
    );
    state.apply(
      event(2, 'tool_result', {
        'id': 't',
        'content': 'edit failed',
        'isError': true,
      }),
    );
    expect(state.entries, hasLength(1));
    expect(state.entries.single.input['new_string'], 'b');
    expect(state.entries.single.result, 'edit failed');
    expect(state.entries.single.isError, isTrue);
  });
  test('approvals have stable request IDs and resolve once', () {
    final state = SessionTimeline('s1');
    state.apply(
      event(1, 'approval_request', {
        'requestId': 'r',
        'toolName': 'Bash',
        'input': {'command': 'pwd'},
      }),
    );
    expect(state.entries.single.kind, EntryKind.approval);
    expect(state.entries.single.state, 'pending');
    state.resolveApproval('r', true);
    state.apply(event(1, 'approval_request', {'requestId': 'r'}));
    expect(state.entries.single.state, 'allowed');
  });
  test('user history reconciles optimistic send, including response race', () {
    final state = SessionTimeline('s1');
    state.addUser('local1', 'hello');
    state.apply(event(1, 'user_message', {'text': 'hello'}));
    state.markUser('local1', 'sent');
    expect(state.entries, hasLength(1));
    expect(state.entries.single.state, 'confirmed');
    state.apply(event(2, 'user_message', {'text': 'hello'}));
    expect(
      state.entries,
      hasLength(2),
      reason: 'a later identical user message is distinct',
    );
  });
  test('replayed user messages rebuild a cold timeline', () {
    final state = SessionTimeline('s1');
    state.apply(event(1, 'user_message', {'text': 'persist me'}));
    expect(state.entries.single.kind, EntryKind.user);
    expect(state.entries.single.text, 'persist me');
  });
  test('error ends a streaming message and history gap is shown once', () {
    final state = SessionTimeline('s1');
    state.apply(event(8, 'text_delta', {'text': 'partial'}));
    state.apply(event(9, 'error', {'message': 'model unavailable'}));
    state.historyGap();
    state.historyGap();
    expect(state.entries.where((e) => e.id == 'history-gap'), hasLength(1));
    expect(state.entries.first.state, 'complete');
    expect(state.status, 'error');
  });
  test('completed turn expires replayed pending approvals', () {
    final state = SessionTimeline('s1');
    state.apply(event(1, 'approval_request', {'requestId': 'old'}));
    state.apply(event(2, 'result'));
    expect(state.entries.single.state, 'expired');
  });
  test('identical result text in a new turn remains a distinct answer', () {
    final state = SessionTimeline('s1');
    state.apply(event(1, 'user_message', {'text': 'first'}));
    state.apply(event(2, 'result', {'text': 'Done'}));
    state.apply(event(3, 'user_message', {'text': 'again'}));
    state.apply(event(4, 'result', {'text': 'Done'}));
    expect(
      state.entries.where((entry) => entry.kind == EntryKind.assistant),
      hasLength(2),
    );
  });
  test('public profile serialization excludes all secrets', () {
    const profile = ConnectionProfile(
      id: 'p',
      bridgeToken: 'bridge-secret',
      credential: 'relay-secret',
      phoneToken: 'phone-secret',
    );
    final encoded = prettyJson(profile.toPublicJson());
    expect(encoded, isNot(contains('secret')));
    expect(profile.runtimeConfig()['phoneRpcToken'], 'phone-secret');
  });
}
