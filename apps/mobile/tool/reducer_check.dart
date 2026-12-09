// Dependency-free smoke check for hosts that have Dart but not a Flutter engine.
// Relative imports let this execute before pub get creates a package graph.
// ignore_for_file: avoid_relative_lib_imports
import '../lib/event_reducer.dart';
import '../lib/models.dart';

void main() {
  final timeline = SessionTimeline('check');
  BridgeEvent event(int seq, String type, JsonMap payload) =>
      BridgeEvent(seq: seq, sessionId: 'check', type: type, payload: payload);
  timeline.addUser('local', 'hello');
  timeline.apply(event(1, 'user_message', {'text': 'hello'}));
  timeline.apply(event(2, 'text_delta', {'text': 'a'}));
  timeline.apply(event(3, 'assistant_message', {'text': 'answer'}));
  timeline.apply(event(4, 'result', {'text': 'answer'}));
  if (timeline.entries.length != 2 ||
      timeline.entries.last.text != 'answer' ||
      timeline.apply(event(3, 'text_delta', {'text': 'duplicate'}))) {
    throw StateError('Reducer replay contract failed');
  }
  // ignore: avoid_print
  print(
    'Reducer smoke check passed: optimistic reconciliation, streaming, replay dedup.',
  );
}
