import 'dart:async';
import 'dart:math';

// Flutter 3.35 compatibility: retain the pre-extraction Material entrypoint.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../localization.dart';
import '../models.dart';
import '../theme.dart';
import '../workspace_controller.dart';
import 'runtime_setup_card.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.controller});
  final WorkspaceController controller;
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  final form = GlobalKey<FormState>();
  final Map<String, TextEditingController> fields = {};
  final Set<String> visibleSecrets = {};
  late String profileId;
  late ConnectionProfile loadedProfile;
  bool managedModeEdited = false;
  String authType = 'api-key', permissionMode = 'default';
  bool saving = false,
      advanced = false,
      managedRuntime = false,
      autoStartRuntime = false;
  WorkspaceController get c => widget.controller;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load(c.profile);
  }

  void _load(ConnectionProfile p) {
    profileId = p.id;
    loadedProfile = p;
    managedModeEdited = false;
    managedRuntime = p.managedRuntime;
    autoStartRuntime = p.autoStartRuntime;
    advanced = !p.managedRuntime && p.bridgeToken.isNotEmpty;
    authType = p.authType;
    permissionMode = p.permissionMode;
    final data = {
      ...p.toPublicJson(),
      'bridgeToken': p.bridgeToken,
      'credential': p.credential,
      'phoneToken': p.phoneToken,
    };
    for (final key in [
      'name',
      'bridgeUrl',
      'bridgeToken',
      'baseUrl',
      'credential',
      'model',
      'cwd',
      'claudeExecutable',
      'rootfsPath',
      'bridgePath',
      'nodePath',
      'prootPath',
      'phoneToken',
    ]) {
      fields.putIfAbsent(key, TextEditingController.new).text =
          data[key] as String? ?? '';
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(c.refreshNative());
  }

  String value(String key) => fields[key]!.text.trim();
  bool get effectiveManagedRuntime =>
      !managedModeEdited && profileId == c.profile.id
      ? c.profile.managedRuntime
      : managedRuntime;

  String _preserveRuntimeValue(String key, String original, String current) =>
      profileId == c.profile.id && value(key) == original
      ? current
      : value(key);

  ConnectionProfile _profile() => ConnectionProfile(
    id: profileId,
    name: value('name'),
    bridgeUrl: _preserveRuntimeValue(
      'bridgeUrl',
      loadedProfile.bridgeUrl,
      c.profile.bridgeUrl,
    ),
    bridgeToken: _preserveRuntimeValue(
      'bridgeToken',
      loadedProfile.bridgeToken,
      c.profile.bridgeToken,
    ),
    baseUrl: value('baseUrl'),
    authType: authType,
    credential: value('credential'),
    model: value('model'),
    cwd: value('cwd'),
    claudeExecutable: value('claudeExecutable'),
    permissionMode: permissionMode,
    rootfsPath: value('rootfsPath'),
    bridgePath: value('bridgePath'),
    nodePath: value('nodePath'),
    prootPath: value('prootPath'),
    phoneToken: _preserveRuntimeValue(
      'phoneToken',
      loadedProfile.phoneToken,
      c.profile.phoneToken,
    ),
    managedRuntime: effectiveManagedRuntime,
    autoStartRuntime:
        effectiveManagedRuntime &&
        (profileId == c.profile.id
            ? c.profile.autoStartRuntime
            : autoStartRuntime),
  );
  Future<bool> _save({bool connect = false}) async {
    if (c.managedBusy || saving || !form.currentState!.validate()) return false;
    setState(() => saving = true);
    try {
      await c.saveProfile(_profile());
      if (connect) await c.connect();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              connect
                  ? (c.connected
                        ? tr(context, 'Connected to bridge')
                        : tr(context, 'Profile saved · see connection status'))
                  : tr(context, 'Profile saved securely'),
            ),
          ),
        );
      }
      return true;
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              tr(
                context,
                'Profile was not saved. Check secure storage availability.',
              ),
            ),
          ),
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  String _token() {
    final random = Random.secure();
    return List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) => Scaffold(
      appBar: AppBar(
        title: Text(tr(context, 'Settings')),
        actions: [
          TextButton(
            onPressed: saving || c.managedBusy ? null : () => _save(),
            child: Text(tr(context, 'Save')),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: Form(
            key: form,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
              children: [
                Text(
                  tr(context, 'Make it your workspace.'),
                  style: const TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -.7,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  tr(context, 'Your bridge. Your model. Your device.'),
                  style: const TextStyle(color: GoColors.muted, height: 1.5),
                ),
                const SizedBox(height: 24),
                InputDecorator(
                  decoration: InputDecoration(
                    labelText: tr(context, 'Language'),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      key: const ValueKey('language-selector'),
                      value: c.languageCode,
                      isExpanded: true,
                      items: const [
                        DropdownMenuItem(value: 'zh', child: Text('简体中文')),
                        DropdownMenuItem(value: 'en', child: Text('English')),
                      ],
                      onChanged: (code) {
                        if (code != null) unawaited(c.setLanguage(code));
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        isExpanded: true,
                        key: ValueKey('profile:$profileId'),
                        initialValue: c.profiles.any((p) => p.id == profileId)
                            ? profileId
                            : null,
                        decoration: InputDecoration(
                          labelText: tr(context, 'Saved profile'),
                        ),
                        items: c.profiles
                            .map(
                              (p) => DropdownMenuItem(
                                value: p.id,
                                child: Text(p.name),
                              ),
                            )
                            .toList(),
                        onChanged: saving || c.managedBusy
                            ? null
                            : (id) async {
                                if (id == null) return;
                                final selected = c.profiles.firstWhere(
                                  (p) => p.id == id,
                                );
                                await c.selectProfile(selected);
                                if (mounted) setState(() => _load(selected));
                              },
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filledTonal(
                      tooltip: tr(context, 'New profile'),
                      onPressed: saving || c.managedBusy
                          ? null
                          : () => setState(() {
                              _load(
                                ConnectionProfile(
                                  id: const Uuid().v4(),
                                  name: tr(context, 'New workspace'),
                                  bridgeToken: _token(),
                                  phoneToken: _token(),
                                ),
                              );
                            }),
                      icon: const Icon(Icons.add),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                _field('name', tr(context, 'Profile name'), required: true),
                if (!advanced || effectiveManagedRuntime)
                  RuntimeSetupCard(
                    controller: c,
                    onInstall: () async {
                      if (!await _save()) return;
                      await c.installAndStartManagedRuntime();
                      if (mounted) setState(() => _load(c.profile));
                    },
                  ),
                SwitchListTile.adaptive(
                  key: const ValueKey('advanced-settings'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    tr(context, 'Advanced connection and runtime settings'),
                  ),
                  subtitle: Text(
                    tr(
                      context,
                      'Remote Bridge or an existing manual installation',
                    ),
                  ),
                  value: advanced,
                  onChanged: c.managedBusy
                      ? null
                      : (value) => setState(() => advanced = value),
                ),
                if (advanced) ...[
                  if (c.bootstrap.ready || c.profile.managedRuntime)
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        tr(context, 'Use built-in runtime for this profile'),
                      ),
                      value: effectiveManagedRuntime,
                      onChanged: c.managedBusy
                          ? null
                          : (value) => setState(() {
                              managedModeEdited = true;
                              managedRuntime = value;
                            }),
                    ),
                  _section(
                    tr(context, 'CONNECTION'),
                    tr(
                      context,
                      'The bridge must already be running, or start it below.',
                    ),
                  ),
                  _field(
                    'bridgeUrl',
                    tr(context, 'Bridge URL'),
                    hint: 'http://127.0.0.1:8765',
                    url: true,
                  ),
                  _field(
                    'bridgeToken',
                    tr(context, 'Bridge token'),
                    secret: true,
                    required: true,
                    generate: true,
                  ),
                  Text(
                    tr(
                      context,
                      'Tokens are sent in Authorization headers, never URL query strings.',
                    ),
                    style: const TextStyle(
                      fontSize: 12,
                      color: GoColors.muted,
                      height: 1.5,
                    ),
                  ),
                ],
                _section(
                  tr(context, 'MODEL & RELAY'),
                  tr(
                    context,
                    'A saved credential is applied to the bridge on Connect.',
                  ),
                ),
                _field(
                  'baseUrl',
                  tr(context, 'Anthropic-compatible base URL'),
                  hint: 'https://api.anthropic.com',
                  url: true,
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: DropdownButtonFormField<String>(
                    isExpanded: true,
                    key: ValueKey('auth:$profileId:$authType'),
                    initialValue: authType,
                    decoration: InputDecoration(
                      labelText: tr(context, 'Relay authentication'),
                    ),
                    items: [
                      DropdownMenuItem(
                        value: 'api-key',
                        child: Text(tr(context, 'API key · x-api-key')),
                      ),
                      DropdownMenuItem(
                        value: 'bearer',
                        child: Text(tr(context, 'Auth token · Bearer')),
                      ),
                    ],
                    onChanged: (value) => setState(() => authType = value!),
                  ),
                ),
                _field(
                  'credential',
                  authType == 'bearer'
                      ? tr(context, 'Relay auth token')
                      : tr(context, 'Relay API key'),
                  secret: true,
                ),
                _field(
                  'model',
                  tr(context, 'Model identifier'),
                  required: true,
                ),
                _field(
                  'cwd',
                  tr(context, 'Default workspace path'),
                  required: true,
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: DropdownButtonFormField<String>(
                    isExpanded: true,
                    key: ValueKey('permission:$profileId:$permissionMode'),
                    initialValue: permissionMode,
                    decoration: InputDecoration(
                      labelText: tr(context, 'Tool permissions'),
                    ),
                    items: [
                      DropdownMenuItem(
                        value: 'default',
                        child: Text(tr(context, 'Ask for permission')),
                      ),
                      DropdownMenuItem(
                        value: 'acceptEdits',
                        child: Text(tr(context, 'Accept file edits')),
                      ),
                    ],
                    onChanged: (value) =>
                        setState(() => permissionMode = value!),
                  ),
                ),
                if (advanced) ...[
                  _field(
                    'claudeExecutable',
                    tr(context, 'Claude executable (optional)'),
                    hint: '/usr/local/bin/claude',
                  ),
                ],
                const SizedBox(height: 4),
                FilledButton.icon(
                  onPressed: saving || c.busy || c.managedBusy
                      ? null
                      : () => _save(
                          connect:
                              !c.needsLocalSetup || c.profile.managedRuntime,
                        ),
                  icon: const Icon(Icons.link),
                  label: Text(
                    saving
                        ? tr(context, 'Saving…')
                        : tr(
                            context,
                            c.needsLocalSetup && !c.profile.managedRuntime
                                ? 'Save model settings'
                                : 'Save & connect',
                          ),
                  ),
                ),
                _section(
                  tr(context, 'PHONE CAPABILITIES'),
                  tr(
                    context,
                    'Access is granted through Android system dialogs. Root is independent of Desktop / CLI mode.',
                  ),
                ),
                _capability(
                  tr(context, 'Accessibility'),
                  tr(context, 'UI tree, gestures and global keys'),
                  'accessibility',
                  Icons.touch_app_outlined,
                  tr(context, 'Open settings'),
                  () => c.nativeAction('openAccessibilitySettings'),
                ),
                _capability(
                  tr(context, 'Screen capture'),
                  tr(context, 'Accessibility screenshot or MediaProjection'),
                  'screenshot',
                  Icons.screenshot_outlined,
                  tr(context, 'Request'),
                  () => c.nativeAction('requestScreenCapture'),
                ),
                _capability(
                  'Shizuku',
                  tr(context, 'Optional shell-identity UserService'),
                  'shizuku',
                  Icons.developer_mode_outlined,
                  tr(context, 'Request'),
                  () => c.nativeAction('requestShizuku'),
                ),
                _capability(
                  tr(context, 'Root service'),
                  tr(context, 'Optional Android host root · not PRoot root'),
                  'root',
                  Icons.admin_panel_settings_outlined,
                  tr(context, 'Request'),
                  () => c.nativeAction('requestRoot'),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: c.refreshNative,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: Text(tr(context, 'Refresh capabilities')),
                  ),
                ),
                if (advanced) ...[
                  _section(
                    tr(context, 'LOCAL RUNTIME'),
                    tr(
                      context,
                      'Use an existing Ubuntu / PRoot installation. No runtime or Claude binary is silently downloaded.',
                    ),
                  ),
                  _field(
                    'phoneToken',
                    tr(context, 'Phone RPC token'),
                    secret: true,
                    required: true,
                    generate: true,
                  ),
                  _field(
                    'rootfsPath',
                    tr(context, 'Ubuntu rootfs path (optional)'),
                    hint: '/data/user/0/…/ubuntu',
                  ),
                  _field(
                    'bridgePath',
                    tr(context, 'Compiled bridge entry path'),
                    hint: '/workspace/packages/bridge/dist/main.js',
                  ),
                  _field(
                    'nodePath',
                    tr(context, 'Node executable (optional)'),
                    hint: '/usr/bin/node',
                  ),
                  _field(
                    'prootPath',
                    tr(context, 'PRoot executable (optional)'),
                  ),
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: GoColors.panel,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.circle,
                              size: 8,
                              color: c.runtime['healthy'] == true
                                  ? GoColors.green
                                  : GoColors.muted,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              c.runtime['healthy'] == true
                                  ? tr(context, 'Runtime ready')
                                  : c.runtime['running'] == true
                                  ? tr(context, 'Runtime starting')
                                  : tr(context, 'Runtime stopped'),
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        if (c.runtime['message'] is String) ...[
                          const SizedBox(height: 8),
                          Text(
                            tr(context, c.runtime['message'] as String),
                            style: const TextStyle(
                              fontSize: 12,
                              color: GoColors.muted,
                              height: 1.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: c.busy || saving || c.managedBusy
                            ? null
                            : () async {
                                if (await _save()) await c.startLocalRuntime();
                              },
                        icon: const Icon(Icons.play_arrow),
                        label: Text(tr(context, 'Start phone RPC + runtime')),
                      ),
                      OutlinedButton(
                        onPressed: c.busy || c.managedBusy
                            ? null
                            : () => c.nativeAction('stopRuntime'),
                        child: Text(tr(context, 'Stop runtime')),
                      ),
                      OutlinedButton(
                        onPressed: c.busy || saving || c.managedBusy
                            ? null
                            : () async {
                                if (await _save()) {
                                  await c.nativeAction('startPhoneRpc', {
                                    'token': c.profile.phoneToken,
                                    'port': 8766,
                                  });
                                }
                              },
                        child: Text(tr(context, 'Start phone RPC only')),
                      ),
                      TextButton(
                        onPressed: c.busy || c.managedBusy
                            ? null
                            : () => c.nativeAction('stopPhoneRpc'),
                        child: Text(tr(context, 'Stop phone RPC')),
                      ),
                    ],
                  ),
                ],
                if (c.error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Text(
                      tr(context, c.error!),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                        height: 1.5,
                      ),
                    ),
                  ),
                const SizedBox(height: 28),
                const Divider(),
                const SizedBox(height: 12),
                const Text(
                  'Claude Code Go',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  tr(
                    context,
                    'Independent client · protocol v1 · 0.2.0\nIncludes an offline runtime. Native capabilities and model compatibility require device verification.',
                  ),
                  style: const TextStyle(
                    fontSize: 12,
                    color: GoColors.muted,
                    height: 1.6,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _section(String title, String subtitle) => Padding(
    padding: const EdgeInsets.only(top: 26, bottom: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.8,
            color: GoColors.amber,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          subtitle,
          style: const TextStyle(
            fontSize: 12,
            height: 1.6,
            color: GoColors.muted,
          ),
        ),
      ],
    ),
  );
  Widget _field(
    String key,
    String label, {
    bool secret = false,
    bool required = false,
    bool url = false,
    bool generate = false,
    String? hint,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: TextFormField(
      key: ValueKey('setting-field-$key'),
      controller: fields[key],
      obscureText: secret && !visibleSecrets.contains(key),
      autocorrect: !secret && !url,
      enableSuggestions: !secret,
      keyboardType: url ? TextInputType.url : TextInputType.text,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: secret ? const Icon(Icons.lock_outline, size: 18) : null,
        suffixIcon: secret
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (generate)
                    IconButton(
                      tooltip: tr(context, 'Generate token'),
                      onPressed: () => fields[key]!.text = _token(),
                      icon: const Icon(Icons.refresh, size: 18),
                    ),
                  IconButton(
                    tooltip: visibleSecrets.contains(key)
                        ? tr(context, 'Hide secret')
                        : tr(context, 'Show secret'),
                    onPressed: () => setState(() {
                      if (visibleSecrets.contains(key)) {
                        visibleSecrets.remove(key);
                      } else {
                        visibleSecrets.add(key);
                      }
                    }),
                    icon: Icon(
                      visibleSecrets.contains(key)
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: 18,
                    ),
                  ),
                ],
              )
            : null,
      ),
      validator: (text) {
        final value = text?.trim() ?? '';
        if (required && value.isEmpty) {
          return tr(context, 'Enter {label}', {'label': label});
        }
        if (url && !(key == 'baseUrl' && value.isEmpty)) {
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
        }
        return null;
      },
    ),
  );
  Widget _capability(
    String title,
    String subtitle,
    String key,
    IconData icon,
    String action,
    Future<void> Function() onTap,
  ) {
    final enabled = c.capabilities[key] == true;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(
              icon,
              size: 22,
              color: enabled ? GoColors.green : GoColors.muted,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    enabled
                        ? tr(context, 'Available · {subtitle}', {
                            'subtitle': subtitle,
                          })
                        : tr(context, 'Not active · {subtitle}', {
                            'subtitle': subtitle,
                          }),
                    style: const TextStyle(
                      fontSize: 11,
                      color: GoColors.muted,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            TextButton(onPressed: c.busy ? null : onTap, child: Text(action)),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final field in fields.values) {
      field.dispose();
    }
    super.dispose();
  }
}
