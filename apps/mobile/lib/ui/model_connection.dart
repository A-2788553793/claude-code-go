import 'dart:async';

// Flutter 3.35 compatibility: retain the pre-extraction Material entrypoint.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../localization.dart';
import '../model_catalog.dart';
import 'failure_card.dart';
import '../models.dart';
import '../theme.dart';
import '../workspace_controller.dart';

/// Editable model connection (protocol, address, key, models) shared by the
/// settings page and the onboarding wizard.
class ModelConnectionDraft extends ChangeNotifier {
  ModelConnectionDraft(ConnectionProfile profile) {
    for (final field in [baseUrl, credential, model, smallModel]) {
      field.addListener(notifyListeners);
    }
    baseUrl.addListener(() {
      if (_modelsAt != normalizeBaseUrl(baseUrl.text)) models = [];
      final address = effectiveBaseUrl(baseUrl.text, protocol);
      if (address != _address && credential.text.isNotEmpty) {
        _resetService();
      }
      _address = address;
    });
    load(profile);
  }
  final baseUrl = TextEditingController(),
      credential = TextEditingController(),
      model = TextEditingController(),
      smallModel = TextEditingController();
  String protocol = 'anthropic', authType = 'api-key';
  String _modelsAt = '', _address = '';
  List<String> models = [];
  bool fetching = false, secretVisible = false;

  /// Kind of the last model-list failure, or null after a success.
  ModelCatalogFailure? failure;
  JsonMap? diagnostic;

  /// English template of the last model-list failure (see [errorParameters]).
  String? fetchError;
  Map<String, Object?> errorParameters = const {};

  void load(ConnectionProfile p) {
    protocol = p.protocol;
    _address = effectiveBaseUrl(p.baseUrl, protocol);
    baseUrl.text = p.baseUrl;
    credential.text = p.credential;
    model.text = p.model;
    smallModel.text = p.smallModel;
    authType = p.authType;
    secretVisible = false;
    failure = null;
    diagnostic = null;
    _modelsAt = normalizeBaseUrl(p.baseUrl);
    models = List.of(p.models);
    fetchError = null;
    notifyListeners();
  }

  void _resetService() {
    secretVisible = false;
    credential.clear();
    model.clear();
    smallModel.clear();
    models = [];
    fetchError = 'Enter the API key and model again for this service.';
    diagnostic = null;
    failure = null;
  }

  void setProtocol(String value) {
    if (protocol == value) return;
    final base = normalizeBaseUrl(baseUrl.text);
    final crossService = isOpenAiProtocol(protocol) != isOpenAiProtocol(value);
    final official = base.isEmpty || base == officialUrlFor(protocol);
    protocol = value;
    if (crossService) {
      authType = isOpenAiProtocol(value) ? 'bearer' : 'api-key';
      _resetService();
    }
    if (official) baseUrl.text = officialUrlFor(value);
    _address = effectiveBaseUrl(baseUrl.text, protocol);
    notifyListeners();
  }

  void setAuthType(String value) {
    authType = value;
    notifyListeners();
  }

  void toggleSecret() {
    secretVisible = !secretVisible;
    notifyListeners();
  }

  void setFetchError(String template) {
    fetchError = template;
    errorParameters = const {};
    notifyListeners();
  }

  /// Saves the picked models; an empty main model takes the first one.
  void setModels(List<String> chosen) {
    _modelsAt = normalizeBaseUrl(baseUrl.text);
    models = chosen;
    if (model.text.trim().isEmpty && chosen.isNotEmpty) {
      model.text = chosen.first;
    }
    notifyListeners();
  }

  /// [profile] with this draft's model connection; the address is normalized.
  ConnectionProfile applyTo(ConnectionProfile profile) => profile.copyWith(
    baseUrl: normalizeBaseUrl(baseUrl.text),
    protocol: protocol,
    authType: authType,
    credential: credential.text.trim(),
    model: model.text.trim(),
    smallModel: smallModel.text.trim(),
    models: models,
  );

  /// Fetches the provider model list; null on failure ([fetchError] is set).
  Future<List<String>?> fetchModels(WorkspaceController c) async {
    diagnostic = null;
    fetching = true;
    fetchError = null;
    failure = null;
    notifyListeners();
    try {
      return await c.fetchModels(applyTo(c.profile));
    } on ModelCatalogException catch (e) {
      diagnostic = e.diagnostic;
      failure = e.failure;
      fetchError = e.template;
      errorParameters = e.parameters;
      return null;
    } catch (_) {
      failure = ModelCatalogFailure.network;
      fetchError = 'Cannot connect to the API address.';
      errorParameters = const {};
      return null;
    } finally {
      fetching = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    for (final field in [baseUrl, credential, model, smallModel]) {
      field.dispose();
    }
    super.dispose();
  }
}

/// The user's save decision is independent of the model-list probe result.
Future<({bool proceed, JsonMap? failure})> testModelConnection(
  BuildContext context,
  WorkspaceController c,
  ModelConnectionDraft draft,
) async {
  final timer = Stopwatch()..start();
  final models = await draft.fetchModels(c);
  if (models != null) return (proceed: true, failure: null);
  final failure = <String, dynamic>{
    'code': 'UNKNOWN',
    ...?draft.diagnostic,
    'elapsedMs': timer.elapsedMilliseconds,
    'time': DateTime.now().toUtc().toIso8601String(),
    'path': '/v1/models',
  };
  if (!context.mounted) return (proceed: false, failure: failure);

  final proceed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(tr(context, 'Connection test failed')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(tr(context, draft.fetchError!, draft.errorParameters)),
            FailureCard(info: failure),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(tr(context, 'Cancel')),
        ),
        TextButton(
          key: const ValueKey('save-anyway'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(tr(context, 'Save anyway')),
        ),
      ],
    ),
  );
  return (proceed: proceed == true, failure: failure);
}

String protocolLabel(BuildContext context, String protocol) =>
    switch (protocol) {
      'openai-chat' => 'OpenAI Chat Completions',
      'openai-responses' => 'OpenAI Responses',
      _ => tr(context, 'Anthropic (Claude official format)'),
    };

/// Paste from the clipboard into [field], trimming spaces and line breaks.
Future<String?> pasteInto(
  BuildContext context,
  TextEditingController field,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final pasted = tr(context, 'Pasted');
  final empty = tr(context, 'The clipboard has no text');
  ClipboardData? data;
  try {
    data = await Clipboard.getData(Clipboard.kTextPlain);
  } catch (_) {
    data = null;
  }
  final text = data?.text?.trim() ?? '';
  if (text.isEmpty) {
    messenger.showSnackBar(SnackBar(content: Text(empty)));
    return null;
  }
  field.text = text;
  field.selection = TextSelection.collapsed(offset: text.length);
  messenger.showSnackBar(SnackBar(content: Text(pasted)));
  return text;
}

class ModelConnectionFields extends StatelessWidget {
  const ModelConnectionFields({
    super.key,
    required this.controller,
    required this.draft,
  });
  final WorkspaceController controller;
  final ModelConnectionDraft draft;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: draft,
    builder: (context, _) {
      final openAi = isOpenAiProtocol(draft.protocol);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: DropdownButtonFormField<String>(
              key: ValueKey('setting-field-protocol:${draft.protocol}'),
              isExpanded: true,
              initialValue: draft.protocol,
              decoration: InputDecoration(labelText: tr(context, 'Protocol')),
              items: [
                for (final protocol in apiProtocols)
                  DropdownMenuItem(
                    value: protocol,
                    child: Text(protocolLabel(context, protocol)),
                  ),
              ],
              onChanged: (value) {
                if (value != null) draft.setProtocol(value);
              },
            ),
          ),
          if (openAi)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Text(
                tr(
                  context,
                  'Tool use by non-Claude models may be weaker; results on complex tasks vary by model.',
                ),
                style: const TextStyle(
                  fontSize: 12,
                  color: GoColors.amber,
                  height: 1.5,
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: TextFormField(
              key: const ValueKey('setting-field-baseUrl'),
              controller: draft.baseUrl,
              autocorrect: false,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: tr(context, 'API address (official or relay)'),
                hintText: officialUrlFor(draft.protocol),
                helperText: tr(context, 'Will request: {url}', {
                  'url': upstreamRequestUrl(draft.baseUrl.text, draft.protocol),
                }),
                helperMaxLines: 2,
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextButton(
                      key: const ValueKey('use-official-url'),
                      onPressed: () =>
                          draft.baseUrl.text = officialUrlFor(draft.protocol),
                      child: Text(tr(context, 'Official')),
                    ),
                    IconButton(
                      tooltip: tr(context, 'Paste'),
                      onPressed: () => pasteInto(context, draft.baseUrl),
                      icon: const Icon(Icons.content_paste, size: 18),
                    ),
                  ],
                ),
              ),
              validator: (text) {
                final value = normalizeBaseUrl(text ?? '');
                if (value.isEmpty) return null;
                final uri = Uri.tryParse(value);
                if (uri == null ||
                    !['http', 'https'].contains(uri.scheme) ||
                    uri.host.isEmpty ||
                    uri.userInfo.isNotEmpty ||
                    uri.hasQuery ||
                    uri.hasFragment) {
                  return tr(
                    context,
                    'Enter an http(s) URL without credentials, query or fragment',
                  );
                }
                return null;
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: DropdownButtonFormField<String>(
              isExpanded: true,
              key: ValueKey('auth:${draft.authType}'),
              initialValue: draft.authType,
              decoration: InputDecoration(
                labelText: tr(context, 'Authentication'),
              ),
              items: [
                DropdownMenuItem(
                  value: 'api-key',
                  child: Text(tr(context, 'API key · x-api-key')),
                ),
                DropdownMenuItem(
                  value: 'bearer',
                  child: Text(
                    tr(
                      context,
                      openAi ? 'API key · Bearer' : 'Auth token · Bearer',
                    ),
                  ),
                ),
              ],
              onChanged: (value) {
                if (value != null) draft.setAuthType(value);
              },
            ),
          ),
          _credential(context, openAi),
          _modelField(
            context,
            key: 'model',
            field: draft.model,
            label: tr(context, 'Default model for new sessions'),
            required: true,
          ),
          Row(
            children: [
              FilledButton.tonalIcon(
                key: const ValueKey('fetch-models'),
                onPressed: draft.fetching ? null : () => _fetch(context),
                icon: draft.fetching
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.cloud_download_outlined, size: 18),
                label: Text(tr(context, 'Fetch models')),
              ),
              const SizedBox(width: 10),
              if (draft.models.isNotEmpty)
                Expanded(
                  child: Text(
                    tr(context, '{count} models in list', {
                      'count': draft.models.length,
                    }),
                    style: const TextStyle(fontSize: 12, color: GoColors.muted),
                  ),
                ),
            ],
          ),
          if (draft.fetchError != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                tr(context, draft.fetchError!, draft.errorParameters),
                key: const ValueKey('fetch-models-error'),
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.error,
                  height: 1.5,
                ),
              ),
            ),
          const SizedBox(height: 14),
          _modelField(
            context,
            key: 'smallModel',
            field: draft.smallModel,
            label: tr(context, 'Helper model (optional)'),
            helper: tr(
              context,
              'Used for titles and summaries. Leave empty to use the main model.',
            ),
          ),
        ],
      );
    },
  );

  Widget _credential(BuildContext context, bool openAi) {
    final label = openAi || draft.authType == 'api-key'
        ? tr(context, 'API Key')
        : tr(context, 'Auth token');
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: TextFormField(
        key: const ValueKey('setting-field-credential'),
        controller: draft.credential,
        obscureText: !draft.secretVisible,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          labelText: label,
          helperText: tr(context, 'Paste the key without the Bearer prefix.'),
          helperMaxLines: 2,
          prefixIcon: const Icon(Icons.lock_outline, size: 18),
          suffixIcon: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                key: const ValueKey('paste-credential'),
                tooltip: tr(context, 'Paste'),
                onPressed: () => _pasteKey(context),
                icon: const Icon(Icons.content_paste, size: 18),
              ),
              IconButton(
                tooltip: draft.secretVisible
                    ? tr(context, 'Hide secret')
                    : tr(context, 'Show secret'),
                onPressed: draft.toggleSecret,
                icon: Icon(
                  draft.secretVisible
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 18,
                ),
              ),
            ],
          ),
        ),
        validator: (text) => (text?.trim() ?? '').isEmpty
            ? tr(context, 'Enter {label}', {'label': label})
            : null,
      ),
    );
  }

  Future<void> _pasteKey(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final question = tr(
      context,
      'This looks like an address. Put it in the API address field?',
    );
    final action = tr(context, 'Use as address');
    final text = await pasteInto(context, draft.credential);
    if (text == null ||
        !RegExp(r'^https?://', caseSensitive: false).hasMatch(text)) {
      return;
    }
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(question),
        action: SnackBarAction(
          label: action,
          onPressed: () {
            draft.baseUrl.text = text;
            draft.credential.clear();
          },
        ),
      ),
    );
  }

  Widget _modelField(
    BuildContext context, {
    required String key,
    required TextEditingController field,
    required String label,
    String? helper,
    bool required = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: TextFormField(
      key: ValueKey('setting-field-$key'),
      controller: field,
      autocorrect: false,
      decoration: InputDecoration(
        labelText: label,
        helperText: helper,
        helperMaxLines: 2,
        hintText: key == 'model' ? defaultModel : null,
        suffixIcon: draft.models.isEmpty
            ? null
            : PopupMenuButton<String>(
                key: ValueKey('choose-$key'),
                tooltip: tr(context, 'Choose model'),
                icon: const Icon(Icons.arrow_drop_down),
                onSelected: (value) => field.text = value,
                itemBuilder: (_) => [
                  for (final model in draft.models)
                    PopupMenuItem(value: model, child: Text(model)),
                ],
              ),
      ),
      validator: (text) => required && (text?.trim() ?? '').isEmpty
          ? tr(context, 'Enter {label}', {'label': label})
          : null,
    ),
  );

  Future<void> _fetch(BuildContext context) async {
    final available = await draft.fetchModels(controller);
    if (available == null || !context.mounted) return;
    if (available.isEmpty) {
      draft.setFetchError(
        'This address does not support listing models. Enter the model name manually.',
      );
      return;
    }
    final chosen = await showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      builder: (_) => ModelPickerSheet(
        available: available,
        selected: draft.models.toSet(),
      ),
    );
    if (chosen != null) draft.setModels(chosen);
  }
}

/// Searchable multi-select of provider models (1.3).
class ModelPickerSheet extends StatefulWidget {
  const ModelPickerSheet({
    super.key,
    required this.available,
    required this.selected,
  });
  final List<String> available;
  final Set<String> selected;
  @override
  State<ModelPickerSheet> createState() => _ModelPickerSheetState();
}

class _ModelPickerSheetState extends State<ModelPickerSheet> {
  final search = TextEditingController();
  late final Set<String> selected = {...widget.selected};
  bool claudeOnly = false;

  List<String> get visible {
    final query = search.text.trim().toLowerCase();
    return [
      for (final id in widget.available)
        if ((!claudeOnly || id.toLowerCase().startsWith('claude')) &&
            (query.isEmpty || id.toLowerCase().contains(query)))
          id,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final shown = visible;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .75,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: TextField(
                  key: const ValueKey('model-search'),
                  controller: search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search, size: 18),
                    hintText: tr(context, 'Search models'),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilterChip(
                      label: Text(tr(context, 'claude-* only')),
                      selected: claudeOnly,
                      onSelected: (value) => setState(() => claudeOnly = value),
                    ),
                    TextButton(
                      onPressed: () => setState(() => selected.addAll(shown)),
                      child: Text(tr(context, 'Select all')),
                    ),
                    TextButton(
                      onPressed: () =>
                          setState(() => selected.removeAll(shown)),
                      child: Text(tr(context, 'Select none')),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: shown.length,
                  itemBuilder: (context, index) {
                    final id = shown[index];
                    return CheckboxListTile(
                      dense: true,
                      value: selected.contains(id),
                      title: Text(id, style: const TextStyle(fontSize: 13)),
                      onChanged: (value) => setState(() {
                        if (value == true) {
                          selected.add(id);
                        } else {
                          selected.remove(id);
                        }
                      }),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: FilledButton(
                  key: const ValueKey('confirm-models'),
                  onPressed: () => Navigator.pop(context, [
                    for (final id in widget.available)
                      if (selected.contains(id)) id,
                  ]),
                  child: Text(
                    tr(context, 'Add {count} models', {
                      'count': selected.length,
                    }),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }
}
