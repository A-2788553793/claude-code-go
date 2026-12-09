import 'models.dart';

/// Pure state reducer, deliberately independent of Flutter and platform plugins.
/// Each session owns its own cursor; duplicate/replayed events are no-ops.
class SessionTimeline {
  SessionTimeline(this.sessionId);
  final String sessionId;
  int lastSeq = 0;
  String status = 'idle';
  double? costUsd;
  final List<ChatEntry> _entries = [];
  String? _streamId;
  int _turnStartIndex = 0;
  List<ChatEntry> get entries => List.unmodifiable(_entries);

  void addUser(String id, String text) {
    if (_entries.any((entry) => entry.id == id)) return;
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
    switch (event.type) {
      case 'user_message':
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
      case 'assistant_message':
        status = 'running';
        final text = p['text'] as String? ?? '';
        if (_streamId != null) {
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
        if (text != null &&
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
          _notice('$id:error', 'Execution ended with an error.', error: true);
        }
      case 'error':
        _finishStream();
        _closeApprovals();
        status = 'error';
        _notice(id, p['message'] as String? ?? 'Bridge error', error: true);
      case 'status':
        status = p['status'] as String? ?? status;
        if (status != 'running') {
          _finishStream();
          _closeApprovals();
        }
      case 'system':
        _notice(id, p['message'] as String? ?? 'Bridge notification');
      case 'session_updated':
        status = objectMap(p['session'])['status'] as String? ?? status;
      default:
        break;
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
