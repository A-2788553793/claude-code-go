import 'bridge_client.dart';
import 'localization.dart';

/// English templates (translated in l10n/translations.dart) for the error codes
/// the Bridge returns as `{error:{code,message,field?}}`
/// (packages/bridge/src/server.ts). Raw Bridge messages are English-only and
/// never say which field failed, so known codes are shown from these instead.
const bridgeErrorTemplates = <String, String>{
  'UNKNOWN_COMMAND': 'Command not found',
  'CLI_ONLY': 'Switch to CLI to use this command',
  'INVALID_COMMAND': 'Check the command arguments.',
  'IMPORT_PENDING': 'CLI history is incomplete. Try again after syncing.',
  'MODEL_UNAVAILABLE': 'Model switching is unavailable.',
  'MODE_UNAVAILABLE': 'This connection does not support this mode.',
  'AUTH_REQUIRED':
      'The Bridge rejected the access token. Restart the runtime or check the Bridge token.',
  'ORIGIN_DENIED': 'The Bridge only accepts requests from this device.',
  'VALIDATION_ERROR': 'The request was rejected as invalid.',
  'BAD_REQUEST': 'The request was rejected as invalid.',
  'CONFIG_REQUIRED':
      'The model connection is not configured. Enter the API key in Settings, then connect again.',
  'CONFIG_WRITE_FAILED':
      'The Bridge could not save the settings. Check free storage and retry.',
  'SESSION_NOT_FOUND':
      'This session no longer exists. Refresh the session list.',
  'EXECUTOR_BUSY':
      'This session is busy. Wait for the current task or interface switch to finish.',
  'WRONG_MODE': 'This action is not available in the current interface.',
  'EXECUTOR_STOP_TIMEOUT':
      'The previous task has not stopped yet. Try again shortly.',
  'APPROVAL_NOT_FOUND': 'This permission request is no longer pending.',
  'PTY_UNAVAILABLE':
      'The terminal is not available in this runtime. Use the graphical interface.',
  'PATH_DENIED': 'The path is outside the workspace.',
  'INVALID_WORKSPACE': 'The workspace path must be an existing directory.',
  'FILE_LIMIT': 'The file is too large to display (over 512 KiB).',
  'BINARY_FILE': 'Binary files are not displayed.',
  'DIRECTORY_LIMIT': 'The folder has too many entries to display.',
  'FILE_TYPE': 'Only regular files can be opened.',
  'NOT_FOUND': 'The path does not exist.',
  'STATE_LOCKED': 'Another Bridge is using the same data. Stop it, then retry.',
  'CLI_LIMIT': 'Too many terminals are open. Close a CLI session, then retry.',
  'TERMINAL_FAILED': 'The terminal could not start.',
  'TERMINAL_NOT_READY': 'The terminal is still starting. Try again shortly.',
  'ADAPTER_FAILED':
      'The protocol adapter could not start. Check the protocol and API address.',
  'INTERNAL_ERROR':
      'The Bridge hit an internal error. Retry, or restart the runtime.',
};

/// Template for VALIDATION_ERROR when the Bridge names the invalid input.
const invalidFieldTemplate = '{field} is invalid. Check it and try again.';

/// Labels for input names the Bridge reports in `error.field`.
const bridgeFieldLabels = <String, String>{
  'baseUrl': 'API address',
  'protocol': 'Protocol',
  'authType': 'Authentication',
  'credential': 'API key',
  'model': 'Model',
  'smallModel': 'Helper model',
  'claudeExecutable': 'Claude executable',
  'permissionMode': 'Tool permissions',
  'title': 'Session name',
  'cwd': 'Workspace path',
  'mode': 'Interface',
  'text': 'Message',
  'path': 'Path',
};

/// Localized text for an error [code] (and VALIDATION_ERROR [field]);
/// unknown codes fall back to translating the original [message].
String localizeBridgeError(
  String languageCode, {
  required String message,
  String? code,
  String? field,
}) {
  if (code == 'VALIDATION_ERROR' && field != null && field.isNotEmpty) {
    final root = field.split('.').first;
    final label = bridgeFieldLabels[root];
    return translate(languageCode, invalidFieldTemplate, {
      'field': label == null ? field : translate(languageCode, label),
    });
  }
  final template = code == null ? null : bridgeErrorTemplates[code];
  return translate(languageCode, template ?? message);
}

/// Localized text for any error object surfaced by Bridge calls.
String describeError(String languageCode, Object error) =>
    error is BridgeException
    ? localizeBridgeError(
        languageCode,
        message: error.message,
        code: error.code,
        field: error.field,
      )
    : translate(languageCode, error.toString());
