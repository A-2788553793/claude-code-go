import 'package:flutter/services.dart';

import 'models.dart';

abstract interface class NativeGateway {
  Future<JsonMap> invoke(String method, [JsonMap? arguments]);
  Stream<JsonMap> get events;
}

class AndroidNativeGateway implements NativeGateway {
  static const _methods = MethodChannel('dev.claudecodego/native');
  static const _events = EventChannel('dev.claudecodego/events');
  @override
  Future<JsonMap> invoke(String method, [JsonMap? arguments]) async =>
      objectMap(await _methods.invokeMethod<Object?>(method, arguments));
  @override
  Stream<JsonMap> get events => _events.receiveBroadcastStream().map(objectMap);
}
