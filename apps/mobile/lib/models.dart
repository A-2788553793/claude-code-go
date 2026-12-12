import 'dart:convert';

typedef JsonMap = Map<String, dynamic>;

JsonMap objectMap(Object? value) => value is Map
    ? value.map((key, value) => MapEntry(key.toString(), value))
    : <String, dynamic>{};

String prettyJson(Object? value) =>
    const JsonEncoder.withIndent('  ').convert(value);

enum SessionMode { desktop, cli }

/// Must match DEFAULT_MODEL in packages/bridge/src/types.ts.
const defaultModel = 'claude-sonnet-5-5';
const officialBaseUrl = 'https://api.anthropic.com';
const officialOpenAiBaseUrl = 'https://api.openai.com';

/// Upstream wire formats the Bridge can speak (see packages/bridge/src/config.ts).
const apiProtocols = ['anthropic', 'openai-chat', 'openai-responses'];
bool isOpenAiProtocol(String protocol) => protocol != 'anthropic';

/// Relay documentation often gives `https://host/v1`; every protocol appends
/// `/v1/...` itself, so the address is stored without a trailing `/v1` or `/`.
String normalizeBaseUrl(String value) {
  var url = value.trim();
  for (var previous = ''; previous != url;) {
    previous = url;
    url = url
        .replaceFirst(RegExp(r'/+$'), '')
        .replaceFirst(RegExp(r'/v1$', caseSensitive: false), '');
  }
  return url;
}

/// Official endpoint used when the address field is left blank.
String officialUrlFor(String protocol) =>
    isOpenAiProtocol(protocol) ? officialOpenAiBaseUrl : officialBaseUrl;

/// Normalized address, falling back to the official endpoint of [protocol].
String effectiveBaseUrl(String baseUrl, String protocol) {
  final base = normalizeBaseUrl(baseUrl);
  return base.isEmpty ? officialUrlFor(protocol) : base;
}

/// The upstream URL the Bridge finally calls for [protocol], shown as a preview.
String upstreamRequestUrl(String baseUrl, String protocol) {
  final path = switch (protocol) {
    'openai-chat' => '/v1/chat/completions',
    'openai-responses' => '/v1/responses',
    _ => '/v1/messages',
  };
  return '${effectiveBaseUrl(baseUrl, protocol)}$path';
}

/// Titles older Bridges or clients stored when the user left the name blank.
const _placeholderTitles = {'', 'New session', 'Untitled session'};

class GoSession {
  const GoSession({
    required this.id,
    required this.title,
    required this.cwd,
    required this.mode,
    required this.status,
    this.model,
    this.previousModel,
    this.permissionMode,
    this.claudeSessionId,
    this.autoTitle = false,
    this.createdAt = '',
    this.updatedAt = '',
  });
  factory GoSession.fromJson(JsonMap json) => GoSession(
    id: json['id'] as String,
    title: json['title'] as String? ?? '',
    cwd: json['cwd'] as String? ?? '',
    mode: json['mode'] == 'cli' ? SessionMode.cli : SessionMode.desktop,
    status: json['status'] as String? ?? 'idle',
    model: json['model'] as String?,
    previousModel: json['previousModel'] as String?,
    permissionMode: json['permissionMode'] as String?,
    claudeSessionId: json['claudeSessionId'] as String?,
    autoTitle: json['autoTitle'] == true,
    createdAt: json['createdAt'] as String? ?? '',
    updatedAt: json['updatedAt'] as String? ?? '',
  );
  final String id, title, cwd, status, createdAt, updatedAt;
  final SessionMode mode;
  final String? model, previousModel, permissionMode, claudeSessionId;
  final bool autoTitle;

  /// False when the title is blank or a legacy hard-coded placeholder.
  bool get hasTitle => !_placeholderTitles.contains(title.trim());

  /// Local `MM-dd HH:mm` of [createdAt], or empty when it cannot be parsed.
  String get createdLabel {
    final time = DateTime.tryParse(createdAt)?.toLocal();
    if (time == null) return '';
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }

  GoSession withStatus(String value) => GoSession(
    id: id,
    title: title,
    cwd: cwd,
    mode: mode,
    status: value,
    model: model,
    previousModel: previousModel,
    permissionMode: permissionMode,
    claudeSessionId: claudeSessionId,
    autoTitle: autoTitle,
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

enum EntryKind {
  cleared,
  user,
  assistant,
  tool,
  approval,
  notice,
  thinking,
  files,
  failure,
}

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
    this.baseUrl = officialBaseUrl,
    this.protocol = 'anthropic',
    String? authType,
    this.credential = '',
    this.model = defaultModel,
    this.smallModel = '',
    this.models = const [],
    this.cwd = '/workspace',
    this.claudeExecutable = '',
    this.permissionMode = 'default',
    this.localForward = true,
    this.confirmPhone = true,
    this.rootfsPath = '',
    this.bridgePath = '',
    this.nodePath = '',
    this.prootPath = '',
    this.phoneToken = '',
    this.managedRuntime = false,
    this.autoStartRuntime = false,
    this.defaultMode = SessionMode.desktop,
  }) : authType = authType ?? (protocol == 'anthropic' ? 'api-key' : 'bearer');
  final String id,
      name,
      bridgeUrl,
      bridgeToken,
      baseUrl,
      protocol,
      authType,
      credential,
      model,
      smallModel,
      cwd,
      claudeExecutable,
      permissionMode,
      rootfsPath,
      bridgePath,
      nodePath,
      prootPath,
      phoneToken;

  /// Models the user picked from the provider list; offered as suggestions.
  final List<String> models;
  final bool localForward, confirmPhone, managedRuntime, autoStartRuntime;

  /// Interface preselected for new sessions (chosen during onboarding).
  final SessionMode defaultMode;

  String get effectiveAuthType => authType;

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
    protocol: apiProtocols.contains(json['protocol'])
        ? json['protocol'] as String
        : 'anthropic',
    authType:
        json['authVersion'] != 2 &&
            apiProtocols.contains(json['protocol']) &&
            json['protocol'] != 'anthropic'
        ? 'bearer'
        : json['authType'] == 'bearer'
        ? 'bearer'
        : 'api-key',
    credential: credential,
    model: json['model'] as String? ?? defaultModel,
    smallModel: json['smallModel'] as String? ?? '',
    models: [
      for (final value in json['models'] as List? ?? const [])
        if (value is String && value.isNotEmpty) value,
    ],
    cwd: json['cwd'] as String? ?? '/workspace',
    claudeExecutable: json['claudeExecutable'] as String? ?? '',
    localForward: json['localForward'] != false,
    confirmPhone: json['confirmPhone'] != false,
    permissionMode: json['permissionMode'] as String? ?? 'default',
    rootfsPath: json['rootfsPath'] as String? ?? '',
    bridgePath: json['bridgePath'] as String? ?? '',
    nodePath: json['nodePath'] as String? ?? '',
    prootPath: json['prootPath'] as String? ?? '',
    phoneToken: phoneToken,
    managedRuntime: json['managedRuntime'] == true,
    autoStartRuntime: json['autoStartRuntime'] == true,
    defaultMode: json['defaultMode'] == 'cli'
        ? SessionMode.cli
        : SessionMode.desktop,
  );

  /// Only public preferences; credentials belong in the platform keystore.
  JsonMap toPublicJson() => {
    'id': id,
    'name': name,
    'bridgeUrl': bridgeUrl,
    'baseUrl': baseUrl,
    'protocol': protocol,
    'authVersion': 2,
    'authType': authType,
    'model': model,
    'smallModel': smallModel,
    'models': models,
    'cwd': cwd,
    'claudeExecutable': claudeExecutable,
    'localForward': localForward,
    'confirmPhone': confirmPhone,
    'permissionMode': permissionMode,
    'rootfsPath': rootfsPath,
    'bridgePath': bridgePath,
    'nodePath': nodePath,
    'prootPath': prootPath,
    'managedRuntime': managedRuntime,
    'autoStartRuntime': autoStartRuntime,
    'defaultMode': defaultMode.name,
  };
  ConnectionProfile copyWith({
    String? bridgeUrl,
    String? bridgeToken,
    String? phoneToken,
    String? credential,
    String? baseUrl,
    String? protocol,
    String? authType,
    String? model,
    String? smallModel,
    List<String>? models,
    bool? managedRuntime,
    bool? autoStartRuntime,
    SessionMode? defaultMode,
  }) => ConnectionProfile.fromJson(
    {
      ...toPublicJson(),
      'bridgeUrl': ?bridgeUrl,
      'baseUrl': ?baseUrl,
      'protocol': ?protocol,
      'authType':
          authType ??
          (protocol != null &&
                  isOpenAiProtocol(protocol) != isOpenAiProtocol(this.protocol)
              ? (isOpenAiProtocol(protocol) ? 'bearer' : 'api-key')
              : this.authType),
      'model': ?model,
      'smallModel': ?smallModel,
      'models': ?models,
      'managedRuntime': ?managedRuntime,
      'autoStartRuntime': ?autoStartRuntime,
      'defaultMode': ?defaultMode?.name,
    },
    bridgeToken: bridgeToken ?? this.bridgeToken,
    credential: credential ?? this.credential,
    phoneToken: phoneToken ?? this.phoneToken,
  );

  /// Body of PUT /v1/config (see packages/bridge/src/config.ts).
  JsonMap bridgeConfig() => {
    'baseUrl': effectiveBaseUrl(baseUrl, protocol),
    'protocol': protocol,
    'authType': effectiveAuthType,
    'credential': credential.trim(),
    'model': model,
    if (smallModel.trim().isNotEmpty) 'smallModel': smallModel.trim(),
    'localForward': localForward,
    'confirmPhone': confirmPhone,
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
