import 'dart:convert';

typedef JsonMap = Map<String, dynamic>;

JsonMap objectMap(Object? value) => value is Map
    ? value.map((key, value) => MapEntry(key.toString(), value))
    : <String, dynamic>{};

String prettyJson(Object? value) =>
    const JsonEncoder.withIndent('  ').convert(value);

enum SessionMode { desktop, cli }

class GoSession {
  const GoSession({
    required this.id,
    required this.title,
    required this.cwd,
    required this.mode,
    required this.status,
    this.claudeSessionId,
    this.createdAt = '',
    this.updatedAt = '',
  });
  factory GoSession.fromJson(JsonMap json) => GoSession(
    id: json['id'] as String,
    title: json['title'] as String? ?? 'Untitled session',
    cwd: json['cwd'] as String? ?? '',
    mode: json['mode'] == 'cli' ? SessionMode.cli : SessionMode.desktop,
    status: json['status'] as String? ?? 'idle',
    claudeSessionId: json['claudeSessionId'] as String?,
    createdAt: json['createdAt'] as String? ?? '',
    updatedAt: json['updatedAt'] as String? ?? '',
  );
  final String id, title, cwd, status, createdAt, updatedAt;
  final SessionMode mode;
  final String? claudeSessionId;
  GoSession withStatus(String value) => GoSession(
    id: id,
    title: title,
    cwd: cwd,
    mode: mode,
    status: value,
    claudeSessionId: claudeSessionId,
    createdAt: createdAt,
    updatedAt: updatedAt,
  );
}

class BridgeEvent {
  const BridgeEvent({
    required this.seq,
    required this.sessionId,
    required this.type,
    this.payload = const {},
    this.ts = '',
  });
  factory BridgeEvent.fromJson(JsonMap json) => BridgeEvent(
    seq: (json['seq'] as num).toInt(),
    sessionId: json['sessionId'] as String,
    type: json['type'] as String,
    payload: objectMap(json['payload']),
    ts: json['ts'] as String? ?? '',
  );
  final int seq;
  final String sessionId, type, ts;
  final JsonMap payload;
}

enum EntryKind { user, assistant, tool, approval, notice }

class ChatEntry {
  const ChatEntry({
    required this.id,
    required this.kind,
    this.text = '',
    this.name = '',
    this.input = const {},
    this.state = '',
    this.isError = false,
    this.requestId,
    this.result = '',
    this.seq = 0,
  });
  final String id, text, name, state, result;
  final EntryKind kind;
  final JsonMap input;
  final bool isError;
  final String? requestId;
  final int seq;
  ChatEntry copyWith({
    String? text,
    String? state,
    String? result,
    bool? isError,
    JsonMap? input,
  }) => ChatEntry(
    id: id,
    kind: kind,
    text: text ?? this.text,
    name: name,
    input: input ?? this.input,
    state: state ?? this.state,
    isError: isError ?? this.isError,
    requestId: requestId,
    result: result ?? this.result,
    seq: seq,
  );
}

class ConnectionProfile {
  const ConnectionProfile({
    required this.id,
    this.name = 'Local workspace',
    this.bridgeUrl = 'http://127.0.0.1:8765',
    this.bridgeToken = '',
    this.baseUrl = 'https://api.anthropic.com',
    this.authType = 'api-key',
    this.credential = '',
    this.model = 'claude-sonnet-4-5',
    this.cwd = '/workspace',
    this.claudeExecutable = '',
    this.permissionMode = 'default',
    this.rootfsPath = '',
    this.bridgePath = '',
    this.nodePath = '',
    this.prootPath = '',
    this.phoneToken = '',
    this.managedRuntime = false,
    this.autoStartRuntime = false,
  });
  final String id,
      name,
      bridgeUrl,
      bridgeToken,
      baseUrl,
      authType,
      credential,
      model,
      cwd,
      claudeExecutable,
      permissionMode,
      rootfsPath,
      bridgePath,
      nodePath,
      prootPath,
      phoneToken;
  final bool managedRuntime, autoStartRuntime;

  factory ConnectionProfile.fromJson(
    JsonMap json, {
    String bridgeToken = '',
    String credential = '',
    String phoneToken = '',
  }) => ConnectionProfile(
    id: json['id'] as String,
    name: json['name'] as String? ?? 'Workspace',
    bridgeUrl: json['bridgeUrl'] as String? ?? 'http://127.0.0.1:8765',
    bridgeToken: bridgeToken,
    baseUrl: json['baseUrl'] as String? ?? '',
    authType: json['authType'] as String? ?? 'api-key',
    credential: credential,
    model: json['model'] as String? ?? '',
    cwd: json['cwd'] as String? ?? '/workspace',
    claudeExecutable: json['claudeExecutable'] as String? ?? '',
    permissionMode: json['permissionMode'] as String? ?? 'default',
    rootfsPath: json['rootfsPath'] as String? ?? '',
    bridgePath: json['bridgePath'] as String? ?? '',
    nodePath: json['nodePath'] as String? ?? '',
    prootPath: json['prootPath'] as String? ?? '',
    phoneToken: phoneToken,
    managedRuntime: json['managedRuntime'] == true,
    autoStartRuntime: json['autoStartRuntime'] == true,
  );

  /// Only public preferences; credentials belong in the platform keystore.
  JsonMap toPublicJson() => {
    'id': id,
    'name': name,
    'bridgeUrl': bridgeUrl,
    'baseUrl': baseUrl,
    'authType': authType,
    'model': model,
    'cwd': cwd,
    'claudeExecutable': claudeExecutable,
    'permissionMode': permissionMode,
    'rootfsPath': rootfsPath,
    'bridgePath': bridgePath,
    'nodePath': nodePath,
    'prootPath': prootPath,
    'managedRuntime': managedRuntime,
    'autoStartRuntime': autoStartRuntime,
  };
  ConnectionProfile copyWith({
    String? bridgeUrl,
    String? bridgeToken,
    String? phoneToken,
    bool? managedRuntime,
    bool? autoStartRuntime,
  }) => ConnectionProfile.fromJson(
    {
      ...toPublicJson(),
      'bridgeUrl': ?bridgeUrl,
      'managedRuntime': ?managedRuntime,
      'autoStartRuntime': ?autoStartRuntime,
    },
    bridgeToken: bridgeToken ?? this.bridgeToken,
    credential: credential,
    phoneToken: phoneToken ?? this.phoneToken,
  );

  JsonMap bridgeConfig() => {
    'baseUrl': baseUrl.isEmpty ? 'https://api.anthropic.com' : baseUrl,
    'authType': authType,
    'credential': credential,
    'model': model,
    'permissionMode': permissionMode,
    if (claudeExecutable.isNotEmpty) 'claudeExecutable': claudeExecutable,
  };
  JsonMap runtimeConfig() => {
    'bridgeToken': bridgeToken,
    'phoneRpcToken': phoneToken,
    'phoneRpcPort': 8766,
    'port': Uri.parse(bridgeUrl).hasPort ? Uri.parse(bridgeUrl).port : 8765,
    if (rootfsPath.isNotEmpty) 'rootfsPath': rootfsPath,
    if (bridgePath.isNotEmpty) 'bridgePath': bridgePath,
    if (nodePath.isNotEmpty) 'nodePath': nodePath,
    if (prootPath.isNotEmpty) 'prootPath': prootPath,
  };
}
