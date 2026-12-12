import 'models.dart';

/// Pure state reducer, deliberately independent of Flutter and platform plugins.
/// Each session owns its own cursor; duplicate/replayed events are no-ops.
class SessionTimeline {
  SessionTimeline(this.sessionId);
  final String sessionId;
  int lastSeq = 0;
  String status = 'idle';
  double? costUsd;
  DateTime? started;
  String activity = 'thinking', lastPrompt = '';
  JsonMap? failure;
  final _thoughtStarts = <String, DateTime>{};

  void _failed(String id, JsonMap p) {
    final info = objectMap(p['failure']);
    _entries.add(
      ChatEntry(
        id: id,
        kind: EntryKind.failure,
        text: lastPrompt,
        isError: true,
        input: info.isNotEmpty
            ? info
            : failure ??
                  {'code': 'UNKNOWN', 'message': p['message'] ?? p['text']},
      ),
    );
    failure = null;
  }

  final List<ChatEntry> _entries = [];
  String? _streamId;
  bool _commandTurn = false;
  int _turnStartIndex = 0;
  List<ChatEntry> get entries => List.unmodifiable(_entries);

  void addUser(String id, String text) {
    if (_entries.any((entry) => entry.id == id)) return;
    _commandTurn = false;
    started = DateTime.now();
    activity = 'thinking';
    failure = null;
    lastPrompt = text;
    _turnStartIndex = _entries.length;
    _entries.add(
      ChatEntry(id: id, kind: EntryKind.user, text: text, state: 'sending'),
    );
  }

  void markUser(String id, String state) => _replace(
    id,
    (entry) =>
        entry.state == 'confirmed' ? entry : entry.copyWith(state: state),
  );
  void _replace(String id, ChatEntry Function(ChatEntry) update) {
    final index = _entries.indexWhere((entry) => entry.id == id);
    if (index >= 0) _entries[index] = update(_entries[index]);
  }

  void _notice(String id, String text, {bool error = false}) => _entries.add(
    ChatEntry(id: id, kind: EntryKind.notice, text: text, isError: error),
  );

  void historyGap() {
    if (!_entries.any((entry) => entry.id == 'history-gap')) {
      _notice(
        'history-gap',
        'Earlier events were pruned by the bridge. This view contains the retained history.',
      );
    }
  }

  void resolveApproval(String requestId, bool allow) {
    _replace(
      'approval:$requestId',
      (entry) => entry.copyWith(state: allow ? 'allowed' : 'denied'),
    );
  }

  bool apply(BridgeEvent event) {
    if (event.sessionId != sessionId || event.seq <= lastSeq) return false;
    final p = event.payload;
    final id = 'event:${event.seq}';
    final now = DateTime.tryParse(event.ts) ?? DateTime.now();
    switch (event.type) {
      case 'activity':
        activity = p['status']?.toString() ?? 'thinking';
      case 'upstream_error':
        failure = p;
      case 'approval_resolved':
        resolveApproval(p['requestId'].toString(), p['allow'] == true);
      case 'thinking_start':
        _finishStream();
        _thoughtStarts['thought:${p['key']}'] = now;
      case 'thinking_delta':
      case 'thinking_end':
        final key = 'thought:${p['key']}';
        final done = event.type == 'thinking_end';
        final text = p['text'] as String? ?? '';
        final start = _thoughtStarts[key] ?? now;
        if (!_entries.any((entry) => entry.id == key) && text.isNotEmpty) {
          _entries.add(
            ChatEntry(
              id: key,
              kind: EntryKind.thinking,
              seq: event.seq,
              input: {'start': start.toIso8601String()},
              state: 'running',
            ),
          );
        }
        _replace(
          key,
          (entry) => entry.copyWith(
            text: done && text.isNotEmpty ? text : entry.text + text,
            result: done && entry.result.isEmpty
                ? now.difference(start).inSeconds.clamp(0, 86400).toString()
                : entry.result,
            state: done ? 'complete' : 'running',
          ),
        );
        if (done) _thoughtStarts.remove(key);
      case 'generated_files':
        final paths = (p['paths'] as List? ?? [])
            .whereType<String>()
            .where(
              (path) => !path
                  .split(RegExp(r'[/\\]'))
                  .any((part) => part == 'node_modules' || part == '.git'),
            )
            .toSet();
        if (paths.isNotEmpty) {
          _entries.add(
            ChatEntry(
              id: id,
              kind: EntryKind.files,
              seq: event.seq,
              input: {
                'paths': [
                  ...paths.where((p) => p.startsWith('/output/')),
                  ...paths.where((p) => !p.startsWith('/output/')),
                ],
              },
            ),
          );
        }

      case 'context_cleared':
        _commandTurn = false;
        _finishStream();
        _closeApprovals();
        for (final key in _thoughtStarts.keys) {
          _replace(key, (e) => e.copyWith(state: 'complete'));
        }
        _thoughtStarts.clear();
        started = null;
        status = 'idle';
        failure = null;
        lastPrompt = '';
        activity = 'thinking';
        _entries.add(
          ChatEntry(id: id, kind: EntryKind.cleared, seq: event.seq),
        );
        _turnStartIndex = _entries.length;
      case 'context_compacted':
        _notice(id, 'Context compacted');
      case 'command_started':
      case 'user_message':
        _commandTurn = event.type == 'command_started';
        started = now;
        activity = 'thinking';
        failure = null;
        lastPrompt = _commandTurn ? '' : p['text']?.toString() ?? '';
        _finishStream();
        _closeApprovals();
        status = 'running';
        final text = p['text'] as String? ?? '';
        final optimistic = _entries.lastIndexWhere(
          (entry) =>
              entry.kind == EntryKind.user &&
              entry.text == text &&
              (entry.state == 'sending' ||
                  entry.state == 'sent' ||
                  entry.state.startsWith('Delivery unknown')),
        );
        if (optimistic >= 0) {
          _entries[optimistic] = _entries[optimistic].copyWith(
            state: 'confirmed',
          );
        } else {
          _turnStartIndex = _entries.length;
          _entries.add(
            ChatEntry(
              id: id,
              kind: EntryKind.user,
              text: text,
              state: 'confirmed',
              seq: event.seq,
            ),
          );
        }
      case 'text_delta':
        failure = null;
        activity = 'writing';
        final text = p['text'] as String? ?? '';
        if (_streamId == null) {
          _streamId = id;
          _entries.add(
            ChatEntry(
              id: id,
              kind: EntryKind.assistant,
              text: text,
              state: 'streaming',
              seq: event.seq,
            ),
          );
        } else {
          _replace(
            _streamId!,
            (entry) => entry.copyWith(text: entry.text + text),
          );
        }
        status = 'running';
      case 'command_output':
      case 'assistant_message':
        activity = 'thinking';
        failure = null;
        status = 'running';
        final text = p['text'] as String? ?? '';
        if ((_commandTurn || event.type == 'command_output') &&
            _entries
                .skip(_turnStartIndex)
                .any(
                  (e) =>
                      e.kind == EntryKind.assistant &&
                      e.id != _streamId &&
                      e.text == text,
                )) {
          _entries.removeWhere((e) => e.id == _streamId && e.text == text);
          _finishStream();
        } else if (_streamId != null) {
          // A complete SDK message is authoritative, not another delta.
          _replace(
            _streamId!,
            (entry) => entry.copyWith(text: text, state: 'complete'),
          );
          _streamId = null;
        } else if (text.isNotEmpty) {
          _entries.add(
            ChatEntry(
              id: id,
              kind: EntryKind.assistant,
              text: text,
              seq: event.seq,
            ),
          );
        }
      case 'tool_start':
        activity = p['name']?.toString() ?? 'Tool';
        failure = null;
        _finishStream();
        status = 'running';
        final toolId = p['id']?.toString() ?? id;
        if (!_entries.any((entry) => entry.id == 'tool:$toolId')) {
          _entries.add(
            ChatEntry(
              id: 'tool:$toolId',
              kind: EntryKind.tool,
              name: p['name'] as String? ?? 'Tool',
              input: objectMap(p['input']),
              state: 'running',
              seq: event.seq,
            ),
          );
        }
      case 'tool_result':
        activity = 'thinking';
        final toolId = 'tool:${p['id']}';
        final raw = p['content'];
        final result = raw is String ? raw : prettyJson(raw);
        if (_entries.any((entry) => entry.id == toolId)) {
          _replace(
            toolId,
            (entry) => entry.copyWith(
              result: result,
              state: 'complete',
              isError: p['isError'] == true,
            ),
          );
        } else {
          _entries.add(
            ChatEntry(
              id: toolId,
              kind: EntryKind.tool,
              name: 'Tool result',
              result: result,
              state: 'complete',
              isError: p['isError'] == true,
              seq: event.seq,
            ),
          );
        }
      case 'approval_request':
        _finishStream();
        status = 'running';
        final requestId = p['requestId'] as String? ?? id;
        _entries.add(
          ChatEntry(
            id: 'approval:$requestId',
            kind: EntryKind.approval,
            name: p['toolName'] as String? ?? 'Tool',
            requestId: requestId,
            input: objectMap(p['input']),
            state: 'pending',
            seq: event.seq,
          ),
        );
      case 'result':
        _finishStream();
        _closeApprovals();
        costUsd = (p['costUsd'] as num?)?.toDouble() ?? costUsd;
        status = p['isError'] == true ? 'error' : 'idle';
        final text = p['text'] as String?;
        // Result text often repeats the last complete assistant message.
        if (p['isError'] != true &&
            text != null &&
            text.isNotEmpty &&
            !_entries
                .skip(_turnStartIndex)
                .any(
                  (entry) =>
                      entry.kind == EntryKind.assistant && entry.text == text,
                )) {
          _entries.add(
            ChatEntry(
              id: id,
              kind: EntryKind.assistant,
              text: text,
              isError: p['isError'] == true,
              seq: event.seq,
            ),
          );
        }
        if (p['isError'] == true) {
          _failed(id, p);
        }
      case 'error':
        _finishStream();
        _closeApprovals();
        status = 'error';
        if (p['failure'] != null || failure != null) {
          _failed(id, p);
        } else {
          _notice(id, p['message'] as String? ?? 'Bridge error', error: true);
        }
      case 'status':
        status = p['status'] as String? ?? status;
        if (status != 'running') {
          _finishStream();
          _closeApprovals();
        }
      case 'system':
        if (!{'init', 'status'}.contains(p['message']?.toString().trim())) {
          _notice(id, p['message'] as String? ?? 'Bridge notification');
        }
      case 'session_updated':
        status = objectMap(p['session'])['status'] as String? ?? status;
      default:
        break;
    }
    if (status != 'running') {
      started = null;
      failure = null;
      for (final key in _thoughtStarts.keys) {
        _replace(
          key,
          (entry) => entry.copyWith(
            state: 'complete',
            result: now.difference(_thoughtStarts[key]!).inSeconds.toString(),
          ),
        );
      }
      _thoughtStarts.clear();
    } else {
      started ??= now;
    }
    lastSeq = event.seq;
    return true;
  }

  void _closeApprovals() {
    for (var i = 0; i < _entries.length; i++) {
      if (_entries[i].kind == EntryKind.approval &&
          _entries[i].state == 'pending') {
        _entries[i] = _entries[i].copyWith(state: 'expired');
      }
    }
  }

  void _finishStream() {
    if (_streamId != null) {
      _replace(_streamId!, (entry) => entry.copyWith(state: 'complete'));
    }
    _streamId = null;
  }
}
