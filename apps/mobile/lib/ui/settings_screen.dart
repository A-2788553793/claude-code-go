import 'dart:async';
import 'dart:convert';
import 'dart:math';

// Flutter 3.35 compatibility: retain the pre-extraction Material entrypoint.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../localization.dart';
import '../models.dart';
import '../theme.dart';
import '../version.dart';
import '../workspace_controller.dart';
import 'model_connection.dart';
import 'runtime_setup_card.dart';
import 'session_controls.dart';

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
  int profileMenuResets = 0;
  JsonMap output = {};
  bool confirmPhone = true, localForward = true;
  Future<void> refreshOutput() async {
    try {
      final data = await c.native.invoke('outputStatus');
      if (mounted) setState(() => output = data);
    } catch (_) {
      return;
    }
  }

  String permissionMode = 'default';
  late final ModelConnectionDraft draft = ModelConnectionDraft(c.profile);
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

  Future<void> _openFolder() async {
    JsonMap mt = {};
    try {
      mt = await c.native.invoke('mtInfo');
    } catch (_) {
      // Older Android hosts have no MT integration.
    }
    if (!mounted) return;
    final icon = mt['icon'];
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheet) {
        String? warning;
        return StatefulBuilder(
          builder: (ctx, refresh) {
            Widget choice(
              String title,
              Widget leading,
              String target,
            ) => ListTile(
              leading: leading,
              title: Text(tr(ctx, title)),
              onTap: () async {
                try {
                  await c.native.invoke('openOutput', {'path': target});
                  if (ctx.mounted) Navigator.pop(ctx);
                } catch (_) {
                  if (ctx.mounted) {
                    refresh(
                      () => warning =
                          'Cannot open this folder. Choose another app.',
                    );
                  }
                }
              },
            );
            return SafeArea(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ListTile(
                      title: Text(
                        tr(ctx, 'Open with'),
                        style: Theme.of(ctx).textTheme.titleMedium,
                      ),
                    ),
                    if (warning != null)
                      ListTile(title: Text(tr(ctx, warning!))),
                    if (mt['installed'] == true)
                      choice(
                        'MT Manager',
                        icon is String
                            ? Image.memory(
                                base64Decode(icon),
                                width: 28,
                                height: 28,
                              )
                            : const Icon(Icons.folder),
                        'mt',
                      ),
                    choice(
                      'System file manager',
                      const Icon(Icons.folder_open),
                      'system',
                    ),
                    choice('Other apps', const Icon(Icons.apps), 'chooser'),
                    ListTile(
                      title: Text(tr(ctx, 'Cancel')),
                      onTap: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _delivery() => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Card(
      child: Column(
        children: [
          ListTile(
            title: Text(tr(context, 'Deliverables')),
            subtitle: Text(
              [
                'Download/Claude-code-go',
                tr(context, switch (output['mode']) {
                  'direct' => 'Save directly',
                  'private' =>
                    'Private storage only. Grant storage access to export.',
                  _ => 'One-way sync to Downloads',
                }),
                tr(
                  context,
                  'Restart Linux after permission changes. Without access, reinstalling may create duplicates and files from other apps are hidden.',
                ),
              ].join('\n'),
            ),
          ),
          Wrap(
            children: [
              if (output['permitted'] != true)
                TextButton(
                  onPressed: () async {
                    await c.nativeAction('requestStorage');
                    await refreshOutput();
                  },
                  child: Text(tr(context, 'Request access')),
                ),
              TextButton(
                onPressed: _openFolder,
                child: Text(tr(context, 'Open folder')),
              ),
            ],
          ),
        ],
      ),
    ),
  );
  Future<void> _requests() async {
    final client = c.client;
    if (client == null) return;
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => FutureBuilder<List<JsonMap>>(
        future: client.recentRequests(),
        builder: (ctx, snapshot) {
          if (snapshot.hasError) {
            return Center(child: Text(tr(ctx, 'Request failed')));
          }
          final items = snapshot.data;
          if (items == null) {
            return const Center(child: CircularProgressIndicator());
          }
          return SafeArea(
            child: ListView(
              children: [
                ListTile(
                  title: Text(
                    tr(ctx, '{total} requests · {failed} failed', {
                      'total': items.length,
                      'failed': items.where((e) => e['code'] != '').length,
                    }),
                  ),
                ),
                for (final r in items)
                  ListTile(
                    textColor: r['code'] == '' ? null : Colors.redAccent,
                    title: Text("${r['path']} · ${r['status']} ${r['code']}"),
                    subtitle: Text("${r['time']} · ${r['elapsedMs']} ms"),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _load(ConnectionProfile p) {
    profileId = p.id;
    loadedProfile = p;
    managedModeEdited = false;
    managedRuntime = p.managedRuntime;
    autoStartRuntime = p.autoStartRuntime;
    advanced = !p.managedRuntime && p.bridgeToken.isNotEmpty;
    permissionMode = p.permissionMode;
    confirmPhone = p.confirmPhone;
    localForward = p.localForward;
    unawaited(refreshOutput());
    draft.load(p);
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
    if (state == AppLifecycleState.resumed) {
      unawaited(refreshOutput());
      unawaited(c.refreshNative());
    }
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

  ConnectionProfile _profile() => draft.applyTo(_runtimeProfile());

  /// Everything except the model connection, which [draft] supplies.
  ConnectionProfile _runtimeProfile() => ConnectionProfile(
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
    cwd: value('cwd'),
    claudeExecutable: value('claudeExecutable'),
    permissionMode: permissionMode,
    confirmPhone: confirmPhone,
    localForward: localForward,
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
    defaultMode: loadedProfile.defaultMode,
  );

  /// Whether the form differs from the stored profile (or was never saved).
  bool get _dirty {
    ConnectionProfile? saved;
    for (final p in c.profiles) {
      if (p.id == profileId) saved = p;
    }
    if (saved == null) return true;
    String signature(ConnectionProfile p) => jsonEncode(
      {
        ...p.toPublicJson(),
        'baseUrl': normalizeBaseUrl(p.baseUrl),
        'credential': p.credential,
        'bridgeToken': p.bridgeToken,
        'phoneToken': p.phoneToken,
      }..removeWhere(
        (key, _) => const {
          'managedRuntime',
          'autoStartRuntime',
          'defaultMode',
        }.contains(key),
      ),
    );
    return signature(_profile()) != signature(saved);
  }

  /// Asks before unsaved edits are thrown away (3.3).
  Future<bool> _confirmDiscard() async {
    if (!_dirty) return true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr(context, 'Discard changes?')),
        content: Text(
          tr(context, 'Changes to this profile have not been saved.'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr(context, 'Keep editing')),
          ),
          FilledButton(
            key: const ValueKey('discard-changes'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr(context, 'Discard')),
          ),
        ],
      ),
    );
    return discard == true;
  }

  Future<bool> _save({bool connect = false, bool test = false}) async {
    if (c.managedBusy || saving || !form.currentState!.validate()) return false;
    setState(() => saving = true);
    try {
      if (test && !(await testModelConnection(context, c, draft)).proceed) {
        return false;
      }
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
      appBar: AppBar(title: Text(tr(context, 'Settings'))),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: Form(
            key: form,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
              children: [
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
                        key: ValueKey(
                          'profile:$profileId:${c.profiles.length}:$profileMenuResets',
                        ),
                        initialValue: profileId,
                        decoration: InputDecoration(
                          labelText: tr(context, 'Saved profile'),
                        ),
                        items: [
                          for (final p in c.profiles)
                            DropdownMenuItem(value: p.id, child: Text(p.name)),
                          // A new profile shows up before its first save (3.3).
                          if (!c.profiles.any((p) => p.id == profileId))
                            DropdownMenuItem(
                              value: profileId,
                              child: Text(tr(context, 'Unsaved profile')),
                            ),
                        ],
                        onChanged: saving || c.managedBusy
                            ? null
                            : (id) async {
                                if (id == null || id == profileId) return;
                                if (!await _confirmDiscard()) {
                                  // Rebuild the menu so it shows this profile again.
                                  if (mounted) {
                                    setState(() => profileMenuResets++);
                                  }
                                  return;
                                }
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
                          : () async {
                              final name = defaultProfileName(context);
                              if (!await _confirmDiscard() || !mounted) return;
                              setState(() {
                                _load(
                                  ConnectionProfile(
                                    id: const Uuid().v4(),
                                    name: name,
                                    bridgeToken: _token(),
                                    phoneToken: _token(),
                                  ),
                                );
                              });
                            },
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
                      // Installing needs no API key; save valid edits first.
                      if (_dirty && form.currentState!.validate()) {
                        await _save();
                      }
                      await c.installAndStartManagedRuntime();
                      if (mounted) setState(() => _load(c.profile));
                    },
                  ),
                _section(
                  tr(context, 'MODEL CONNECTION'),
                  tr(
                    context,
                    'Use the official API or any relay. Settings are applied when you connect.',
                  ),
                ),
                ModelConnectionFields(controller: c, draft: draft),
                ListenableBuilder(
                  listenable: draft,
                  builder: (ctx, _) => SwitchListTile(
                    title: Text(tr(ctx, 'Forward through local adapter')),
                    value: draft.protocol != 'anthropic' || localForward,
                    onChanged: draft.protocol != 'anthropic'
                        ? null
                        : (v) => setState(() => localForward = v),
                  ),
                ),
                SwitchListTile(
                  title: Text(tr(context, 'Always confirm phone actions')),
                  value: confirmPhone,
                  onChanged: (v) => setState(() => confirmPhone = v),
                ),
                if (c.connected)
                  ListTile(
                    leading: const Icon(Icons.history),
                    title: Text(tr(context, 'Recent requests')),
                    onTap: _requests,
                  ),
                if (effectiveManagedRuntime || c.needsLocalSetup) _delivery(),

                _field(
                  'cwd',
                  tr(context, 'Default workspace path'),
                  required: true,
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: DropdownButtonFormField<String>(
                    isExpanded: true,
                    key: ValueKey(
                      'permission:$profileId:$permissionMode:$profileMenuResets',
                    ),
                    initialValue: permissionMode,
                    decoration: InputDecoration(
                      labelText: tr(
                        context,
                        'Default permissions for new sessions',
                      ),
                    ),
                    items: [
                      for (final m in modes.entries)
                        DropdownMenuItem(
                          value: m.key,
                          enabled:
                              m.key != 'auto' ||
                              (!c.autoUnavailable &&
                                  supportsAuto(
                                    draft.protocol,
                                    draft.baseUrl.text,
                                  )),
                          child: Text(tr(context, m.value.$1)),
                        ),
                    ],
                    onChanged: (value) async {
                      if (value != null &&
                          await confirmMode(context, value) &&
                          mounted) {
                        setState(() => permissionMode = value);
                      } else if (mounted) {
                        setState(() => profileMenuResets++);
                      }
                    },
                  ),
                ),
                if (advanced) ...[
                  _field(
                    'claudeExecutable',
                    tr(context, 'Claude executable (optional)'),
                    hint: '/usr/local/bin/claude',
                  ),
                ],
                _section(
                  tr(context, 'PHONE CAPABILITIES'),
                  '${tr(context, 'These let the AI operate your phone. Accessibility and Screen capture are enough for most uses.')}\n'
                  '${tr(context, 'Access is granted through Android system dialogs. Root is independent of Desktop / CLI mode.')}',
                ),
                _capability(
                  tr(context, 'Accessibility'),
                  tr(
                    context,
                    'Lets the AI read the screen and tap, swipe and type for you',
                  ),
                  'accessibility',
                  Icons.touch_app_outlined,
                  tr(context, 'Open settings'),
                  () => c.nativeAction('openAccessibilitySettings'),
                  details: (
                    usage:
                        'Read buttons, text and input fields; tap, swipe and type; press Back, Home or Recent apps, or open notifications.',
                    setup:
                        'Find Claude Code Go in Android’s Accessibility settings and turn it on.',
                    caution:
                        'Without Accessibility, the AI cannot tap, swipe, type or take screenshots.',
                  ),
                ),
                _capability(
                  tr(context, 'Screen capture'),
                  tr(
                    context,
                    'Lets the AI take screenshots. On Android 11+ it turns on with Accessibility; no separate permission needed',
                  ),
                  'screenshot',
                  Icons.screenshot_outlined,
                  tr(context, 'Request'),
                  () => c.nativeAction('requestScreenCapture'),
                  details: (
                    usage:
                        'Show the AI what’s on screen, such as an icon or button without a text label.',
                    setup:
                        'On Android 11 or later, just turn on Accessibility. You do not need to request a separate permission.',
                    caution:
                        'Accessibility works on Android 10 and earlier, but screenshots do not. Protected screens in apps such as banking and payments may block capture.',
                  ),
                ),
                _capability(
                  'Shizuku',
                  tr(
                    context,
                    'Optional: run system commands with ADB-level access; needs the Shizuku app',
                  ),
                  'shizuku',
                  Icons.developer_mode_outlined,
                  tr(context, 'Request'),
                  () => c.nativeAction('requestShizuku'),
                  details: (
                    usage:
                        'Run commands with ADB debugging privileges, such as installing or uninstalling apps, changing system settings or checking system status.',
                    setup:
                        'Install Shizuku v13 or later, keep it running and grant access to this app in Shizuku.',
                    caution:
                        'This grants more access than a regular app has. Leave it off if you do not need system commands.',
                  ),
                ),
                _capability(
                  tr(context, 'Root service'),
                  tr(
                    context,
                    'Optional: run commands as root; requires a rooted phone',
                  ),
                  'root',
                  Icons.admin_panel_settings_outlined,
                  tr(context, 'Request'),
                  () => c.nativeAction('requestRoot'),
                  details: (
                    usage:
                        'Run commands with root, the highest level of access, which can change almost anything on the phone.',
                    setup:
                        'Your phone must already be rooted (for example, with Magisk). Allow access when prompted.',
                    caution:
                        'This is real Android root, not the simulated root in the app’s Linux environment. It grants the most access and carries the most risk. Leave it off unless you need it.',
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: c.refreshNative,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: Text(tr(context, 'Refresh capabilities')),
                  ),
                ),
                _section(
                  tr(context, 'ADVANCED'),
                  tr(
                    context,
                    'Remote Bridge or an existing manual installation',
                  ),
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
                      c.localizedError(c.languageCode)!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                        height: 1.5,
                      ),
                    ),
                  ),
                _section(tr(context, 'ABOUT'), ''),
                const Text(
                  'Claude Code Go',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  tr(context, 'Version {version}', {'version': appVersion}),
                  key: const ValueKey('about-version'),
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
      // The single primary action (3.1), reachable from every section.
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: FilledButton.icon(
            key: const ValueKey('save-settings'),
            onPressed: saving || c.busy || c.managedBusy
                ? null
                : () => _save(
                    test: true,
                    connect: !c.needsLocalSetup || c.profile.managedRuntime,
                  ),
            icon: const Icon(Icons.link),
            label: Text(
              saving
                  ? tr(context, 'Saving…')
                  : tr(
                      context,
                      c.needsLocalSetup && !c.profile.managedRuntime
                          ? 'Save'
                          : 'Save & connect',
                    ),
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
        if (subtitle.isNotEmpty) ...[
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
    Future<void> Function() onTap, {
    required ({String usage, String setup, String caution}) details,
  }) {
    final enabled = c.capabilities[key] == true;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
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
                        tr(
                          context,
                          enabled
                              ? 'Available · {subtitle}'
                              : 'Not active · {subtitle}',
                          {'subtitle': subtitle},
                        ),
                        style: const TextStyle(
                          fontSize: 11,
                          color: GoColors.muted,
                          height: 1.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 4,
              children: [
                IconButton(
                  tooltip: tr(context, 'About {capability}', {
                    'capability': title,
                  }),
                  icon: const Icon(Icons.info_outline),
                  onPressed: () => _showCapabilityDetails(title, details),
                ),
                TextButton(
                  onPressed: c.busy ? null : onTap,
                  child: Text(action),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showCapabilityDetails(
    String title,
    ({String usage, String setup, String caution}) details,
  ) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) {
      final textTheme = Theme.of(sheetContext).textTheme;
      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: textTheme.titleLarge),
              for (final (heading, body) in [
                ('What the AI can do', details.usage),
                ('What you need before enabling it', details.setup),
                ('Things to keep in mind', details.caution),
              ]) ...[
                const SizedBox(height: 16),
                Text(tr(sheetContext, heading), style: textTheme.titleSmall),
                const SizedBox(height: 4),
                Text(tr(sheetContext, body)),
              ],
            ],
          ),
        ),
      );
    },
  );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final field in fields.values) {
      field.dispose();
    }
    draft.dispose();
    super.dispose();
  }
}
