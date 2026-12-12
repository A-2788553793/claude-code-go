import 'dart:async';

// Flutter 3.35 compatibility: retain the pre-extraction Material entrypoint.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../bridge_client.dart';
import '../localization.dart';
import '../models.dart';
import '../theme.dart';
import '../workspace_controller.dart';
import 'file_explorer.dart';
import 'message_cards.dart';
import 'session_controls.dart';
import 'failure_card.dart';
import 'onboarding.dart';
import 'settings_screen.dart';
import 'terminal_pane.dart';

/// Display title: the Bridge title, else "Session · MM-dd HH:mm" (3.4).
String sessionTitle(BuildContext context, GoSession session) {
  if (session.hasTitle) return session.title;
  final created = session.createdLabel;
  return created.isEmpty
      ? tr(context, 'Untitled session')
      : tr(context, 'Session · {time}', {'time': created});
}

class WorkspaceScreen extends StatefulWidget {
  const WorkspaceScreen({super.key, required this.controller});
  final WorkspaceController controller;
  @override
  State<WorkspaceScreen> createState() => _WorkspaceScreenState();
}

class _WorkspaceScreenState extends State<WorkspaceScreen> {
  final scaffoldKey = GlobalKey<ScaffoldState>();
  final composer = TextEditingController();
  bool _dispatching = false, _dismissed = false;
  Future<List<JsonMap>>? _catalog;
  String? _draftSession;
  final _drafts = <String, String>{};
  final composerFocus = FocusNode();
  final scroll = ScrollController();
  bool follow = true;
  String marker = '';
  WorkspaceController get c => widget.controller;
  @override
  void initState() {
    super.initState();
    scroll.addListener(() {
      if (scroll.hasClients) {
        follow = scroll.position.maxScrollExtent - scroll.offset < 160;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final sessionKey = '${c.profile.id}:${c.selectedSessionId}';
    if (_draftSession != sessionKey) {
      if (_draftSession != null) _drafts[_draftSession!] = composer.text;
      _draftSession = sessionKey;
      _catalog = null;
      _dismissed = false;
      composer.value = TextEditingValue(text: _drafts[sessionKey] ?? '');
    }
    final next =
        '${c.selectedSessionId}:${c.timeline?.lastSeq}:${c.timeline?.entries.length}';
    if (marker != next) {
      final switched = !marker.startsWith('${c.selectedSessionId}:');
      marker = next;
      if (follow || switched) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && scroll.hasClients) {
            scroll.jumpTo(scroll.position.maxScrollExtent);
            follow = true;
          }
        });
      }
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 1000;
        return Scaffold(
          key: scaffoldKey,
          drawer: wide
              ? null
              : Drawer(
                  backgroundColor: GoColors.background,
                  child: SafeArea(child: _sidebar()),
                ),
          appBar: AppBar(
            leading: wide
                ? Padding(padding: const EdgeInsets.all(12), child: _logo(24))
                : null,
            title: const Text(
              'Claude Code Go',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                letterSpacing: -.5,
              ),
            ),
            actions: [
              IconButton(
                tooltip: tr(context, 'Workspace files'),
                onPressed: c.connected && c.session != null ? _files : null,
                icon: const Icon(Icons.folder_outlined, size: 21),
              ),
              IconButton(
                tooltip: tr(context, 'New session'),
                onPressed: c.connected && !c.busy ? _create : null,
                icon: const Icon(Icons.add_box_outlined, size: 21),
              ),
              IconButton(
                tooltip: tr(context, 'Settings'),
                onPressed: _settings,
                icon: const Icon(Icons.tune_outlined, size: 21),
              ),
              const SizedBox(width: 6),
            ],
          ),
          body: Row(
            children: [
              if (wide) ...[
                SizedBox(width: 270, child: _sidebar()),
                const VerticalDivider(width: 1),
              ],
              Expanded(
                child: Column(
                  children: [
                    _connectionBar(),
                    if (c.error != null) _errorBanner(),
                    if (c.session != null) _sessionHeader(),
                    if (c.busy) const LinearProgressIndicator(minHeight: 2),
                    Expanded(
                      child: c.switching != null
                          ? Center(
                              child: Text(
                                tr(
                                  context,
                                  c.switching == SessionMode.desktop
                                      ? 'Returning to graphical mode…'
                                      : 'Starting CLI…',
                                ),
                              ),
                            )
                          : c.session == null
                          ? _welcome()
                          : c.session!.mode == SessionMode.cli
                          ? c.client != null &&
                                    c.connection !=
                                        BridgeConnection.disconnected
                                ? TerminalPane(
                                    key: ValueKey(
                                      '${c.profile.id}:${c.session!.id}',
                                    ),
                                    client: c.client!,
                                    sessionId: c.session!.id,
                                  )
                                : _offlineTerminal()
                          : _conversation(),
                    ),
                    if (c.session?.mode == SessionMode.cli)
                      Padding(
                        padding: const EdgeInsets.all(6),
                        child: Text(
                          tr(
                            context,
                            'Shift+Tab changes permissions. Use /model to switch models.',
                          ),
                          style: const TextStyle(
                            fontSize: 11,
                            color: GoColors.muted,
                          ),
                        ),
                      ),
                    if (c.session?.mode == SessionMode.desktop) ...[
                      if (c.sending ||
                          (c.connected && c.executionStatus == 'running'))
                        _activity(),
                      _suggestions(),
                      _composer(),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _activity() {
    final timeline = c.timeline;
    final failure = timeline?.failure;
    final label = failure != null
        ? tr(context, '{error} · retry {n}…', {
            'error': failureTitle(context, failure),
            'n': failure['attempt'],
          })
        : switch (timeline?.activity) {
            'compacting' => tr(context, 'Compacting context…'),
            'writing' => tr(context, 'Writing…'),
            'thinking' || null => tr(context, 'Thinking…'),
            final tool => tr(context, 'Running {tool}…', {'tool': tool}),
          };
    return ActivityLine(label: label, start: timeline?.started);
  }

  Widget _logo(double size) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: GoColors.amber.withValues(alpha: .14),
      borderRadius: BorderRadius.circular(size * .3),
    ),
    child: Icon(Icons.code, size: size * .68, color: GoColors.amber),
  );

  Widget _connectionBar() {
    final connecting =
        c.connection == BridgeConnection.connecting ||
        c.connection == BridgeConnection.reconnecting;
    final label = switch (c.connection) {
      BridgeConnection.connected => tr(context, 'Connected'),
      BridgeConnection.connecting => tr(context, 'Connecting…'),
      BridgeConnection.reconnecting => tr(context, 'Reconnecting…'),
      BridgeConnection.disconnected => tr(context, 'Not connected'),
    };
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 6, 12, 8),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: GoColors.border)),
      ),
      child: Row(
        children: [
          if (connecting)
            const SizedBox(
              width: 8,
              height: 8,
              child: CircularProgressIndicator(strokeWidth: 1.5),
            )
          else
            Icon(
              Icons.circle,
              size: 7,
              color: c.connected ? GoColors.green : GoColors.muted,
            ),
          const SizedBox(width: 9),
          Text(
            label,
            style: const TextStyle(fontSize: 11, color: GoColors.muted),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              c.profile.name,
              style: const TextStyle(fontSize: 11, color: GoColors.muted),
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(48, 34),
              visualDensity: VisualDensity.compact,
            ),
            onPressed: c.managedBusy
                ? null
                : c.connected || connecting
                ? () => c.disconnect()
                : () {
                    if (c.profile.bridgeToken.isEmpty) {
                      _settings();
                    } else {
                      unawaited(c.connect());
                    }
                  },
            child: Text(
              c.connected || connecting
                  ? tr(context, 'Disconnect')
                  : tr(context, 'Connect'),
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _errorBanner() => Material(
    color: Theme.of(context).colorScheme.errorContainer.withValues(alpha: .25),
    child: Padding(
      padding: const EdgeInsets.only(left: 18),
      child: Row(
        children: [
          const Icon(Icons.info_outline, size: 18, color: GoColors.amber),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                c.localizedError(c.languageCode)!,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, height: 1.5),
              ),
            ),
          ),
          IconButton(
            tooltip: tr(context, 'Dismiss error'),
            onPressed: c.dismissError,
            icon: const Icon(Icons.close, size: 18),
          ),
        ],
      ),
    ),
  );

  Widget _sessionHeader() => Padding(
    padding: const EdgeInsets.fromLTRB(20, 14, 18, 12),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                sessionTitle(context, c.session!),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                c.session!.cwd,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 10,
                  color: GoColors.muted,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Tooltip(
          message: tr(
            context,
            'Switch interface · stops current execution before resuming',
          ),
          child: SegmentedButton<SessionMode>(
            showSelectedIcon: false,
            style: SegmentedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              textStyle: const TextStyle(fontSize: 11),
            ),
            segments: [
              ButtonSegment(
                value: SessionMode.desktop,
                icon: const Icon(Icons.chat_bubble_outline, size: 15),
                label: Text(tr(context, 'Desktop')),
              ),
              const ButtonSegment(
                value: SessionMode.cli,
                icon: Icon(Icons.terminal, size: 15),
                label: Text('CLI'),
              ),
            ],
            selected: {c.session!.mode},
            onSelectionChanged: c.connected && !c.busy
                ? (modes) => c.switchMode(modes.first)
                : null,
          ),
        ),
      ],
    ),
  );

  Widget _sidebar() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 24),
        child: Row(
          children: [
            _logo(38),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    c.session?.model ?? c.profile.model,
                    key: const ValueKey('sidebar-model'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    tr(context, '{status} · {profile}', {
                      'status': c.connected
                          ? tr(context, 'Connected')
                          : tr(context, 'Not connected'),
                      'profile': c.profile.name,
                    }),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 10, color: GoColors.muted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: FilledButton.tonalIcon(
          onPressed: c.connected && !c.busy
              ? () {
                  _closeDrawer();
                  unawaited(_create());
                }
              : null,
          icon: const Icon(Icons.add, size: 18),
          label: Text(tr(context, 'New session')),
        ),
      ),
      const SizedBox(height: 26),
      Padding(
        padding: const EdgeInsets.only(left: 22, right: 12),
        child: Row(
          children: [
            Expanded(
              child: Text(
                tr(context, 'SESSIONS'),
                style: const TextStyle(
                  fontSize: 10,
                  letterSpacing: 1.8,
                  color: GoColors.muted,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            IconButton(
              tooltip: tr(context, 'Refresh sessions'),
              visualDensity: VisualDensity.compact,
              onPressed: c.connected && !c.busy ? c.refreshSessions : null,
              icon: const Icon(Icons.refresh, size: 17),
            ),
          ],
        ),
      ),
      Expanded(
        child: c.sessions.isEmpty
            ? Padding(
                padding: const EdgeInsets.all(22),
                child: Text(
                  tr(
                    context,
                    'Your sessions will appear here after connecting.',
                  ),
                  style: const TextStyle(
                    color: GoColors.muted,
                    fontSize: 12,
                    height: 1.6,
                  ),
                ),
              )
            : ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                itemCount: c.sessions.length,
                itemBuilder: (context, index) {
                  final session = c.sessions[index];
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      selected: session.id == c.selectedSessionId,
                      selectedTileColor: GoColors.panel,
                      leading: Icon(
                        session.mode == SessionMode.cli
                            ? Icons.terminal
                            : Icons.chat_bubble_outline,
                        size: 18,
                      ),
                      minLeadingWidth: 20,
                      title: Text(
                        sessionTitle(context, session),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13),
                      ),
                      subtitle: Text(
                        session.status == 'running'
                            ? tr(context, 'Working…')
                            : session.cwd,
                        style: const TextStyle(
                          fontSize: 10,
                          color: GoColors.muted,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: c.connected
                          ? () {
                              _closeDrawer();
                              unawaited(c.selectSession(session.id));
                            }
                          : null,
                      onLongPress: c.connected && !c.busy
                          ? () => _sessionActions(session)
                          : null,
                    ),
                  );
                },
              ),
      ),
      const Divider(height: 1),
      ListTile(
        leading: const Icon(Icons.tune_outlined, size: 20),
        title: Text(c.profile.name, style: const TextStyle(fontSize: 13)),
        subtitle: Text(
          c.profile.model,
          style: const TextStyle(fontSize: 10, color: GoColors.muted),
          maxLines: 1,
        ),
        trailing: const Icon(Icons.chevron_right, size: 18),
        onTap: () {
          _closeDrawer();
          _settings();
        },
      ),
      const SizedBox(height: 12),
    ],
  );

  Widget _welcome() {
    // Until the first session exists, the welcome page is the 3-step guide.
    final guide = !c.connected || c.sessions.isEmpty;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 530),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (guide) ...[
                OnboardingSteps(
                  controller: c,
                  onCreated: () => composerFocus.requestFocus(),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _settings,
                    icon: const Icon(Icons.tune, size: 18),
                    label: Text(tr(context, 'Set up connection')),
                  ),
                ),
              ] else ...[
                Align(alignment: Alignment.centerLeft, child: _logo(48)),
                const SizedBox(height: 20),
                Text(
                  tr(context, 'Ready. Create a new session.'),
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  c.profile.model,
                  style: const TextStyle(fontSize: 12, color: GoColors.muted),
                ),
                const SizedBox(height: 24),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    onPressed: c.busy ? null : _create,
                    icon: const Icon(Icons.add, size: 18),
                    label: Text(tr(context, 'Create a session')),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _offlineTerminal() => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.terminal, size: 36, color: GoColors.muted),
        const SizedBox(height: 14),
        Text(
          tr(context, 'Connect to resume the terminal'),
          style: const TextStyle(color: GoColors.muted),
        ),
        const SizedBox(height: 14),
        OutlinedButton(
          onPressed: c.connect,
          child: Text(tr(context, 'Connect')),
        ),
      ],
    ),
  );

  Widget _conversation() {
    final entries = c.timeline?.entries ?? [];
    if (entries.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.auto_awesome_outlined,
                color: GoColors.amber,
                size: 32,
              ),
              const SizedBox(height: 18),
              Text(
                tr(context, 'What are we building?'),
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w500,
                  letterSpacing: -.5,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                tr(context, 'Claude will work in {path}', {
                  'path': c.session!.cwd,
                }),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: GoColors.muted,
                  fontSize: 13,
                  height: 1.6,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 880),
        child: Scrollbar(
          controller: scroll,
          child: ListView.builder(
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
            itemCount: entries.length,
            itemBuilder: (context, index) => MessageCard(
              key: ValueKey(entries[index].id),
              entry: entries[index],
              controller: c,
              settings: _settings,
              enabled: c.connected && !c.busy,
              onApproval: (allow, updatedInput) =>
                  c.approve(entries[index], allow, updatedInput: updatedInput),
            ),
          ),
        ),
      ),
    );
  }

  Widget _composer() => SafeArea(
    top: false,
    child: Align(
      alignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 880),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                decoration: BoxDecoration(
                  color: GoColors.surface,
                  border: Border.all(color: GoColors.border),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
                  child: Column(
                    children: [
                      Shortcuts(
                        shortcuts: const {
                          SingleActivator(
                            LogicalKeyboardKey.enter,
                            control: true,
                          ): _SendIntent(),
                        },
                        child: Actions(
                          actions: {
                            _SendIntent: CallbackAction<_SendIntent>(
                              onInvoke: (_) {
                                unawaited(_send());
                                return null;
                              },
                            ),
                          },
                          child: TextField(
                            key: const ValueKey('message-composer'),
                            controller: composer,
                            onChanged: (value) {
                              if (!value.startsWith('/')) _catalog = null;
                              if (_dismissed) {
                                setState(() => _dismissed = false);
                              }
                            },
                            focusNode: composerFocus,
                            minLines: 1,
                            maxLines: 6,
                            keyboardType: TextInputType.multiline,
                            enabled:
                                c.connected &&
                                !c.sending &&
                                c.executionStatus != 'running',
                            style: const TextStyle(fontSize: 14, height: 1.6),
                            decoration: InputDecoration(
                              hintText: c.connected
                                  ? tr(
                                      context,
                                      'Ask Claude to build something…',
                                    )
                                  : tr(context, 'Connect to send a message'),
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              disabledBorder: InputBorder.none,
                              fillColor: Colors.transparent,
                              contentPadding: const EdgeInsets.only(
                                top: 14,
                                bottom: 12,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          Expanded(child: SessionControls(controller: c)),
                          if (c.executionStatus == 'running')
                            IconButton.filledTonal(
                              tooltip: tr(context, 'Interrupt execution'),
                              onPressed: c.busy || !c.connected
                                  ? null
                                  : c.interrupt,
                              icon: const Icon(Icons.stop, size: 18),
                            )
                          else
                            IconButton.filled(
                              tooltip: tr(context, 'Send message'),
                              onPressed: c.connected && !c.sending
                                  ? _send
                                  : null,
                              icon: c.sending
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.arrow_upward, size: 19),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: Text(
                      c.executionStatus == 'running'
                          ? tr(
                              context,
                              'Claude is working · interrupt any time',
                            )
                          : tr(context, 'Tool permissions stay in your hands'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10,
                        color: GoColors.muted,
                      ),
                    ),
                  ),
                  if (c.timeline?.costUsd != null)
                    Text(
                      '  ·  USD ${c.timeline!.costUsd!.toStringAsFixed(4)}',
                      style: const TextStyle(
                        fontSize: 10,
                        color: GoColors.muted,
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );

  static final _command = RegExp(
    r'^/([\p{L}\p{N}_:-]*)(?:\s+([\s\S]*))?$',
    unicode: true,
  );

  List<JsonMap> get _builtins => [
    {'name': 'help', 'description': tr(context, 'Show available commands')},
    {
      'name': 'model',
      'description': tr(context, 'Switch model'),
      'argumentHint': tr(context, '[model]'),
    },
    {
      'name': 'rename',
      'description': tr(context, 'Rename this session'),
      'argumentHint': tr(context, '<title>'),
    },
    {
      'name': 'clear',
      'description': tr(context, 'Clear context and keep history'),
    },
  ];

  Future<List<JsonMap>> _loadCommands() async {
    final remote = await c.client!.commands(c.selectedSessionId!);
    if (!mounted) return [];
    final commands = _builtins;
    for (final item in remote) {
      if (commands.any((e) => e['name'] == item['name'])) continue;
      commands.add(
        item['name'] == 'compact'
            ? {
                ...item,
                'description': tr(context, 'Summarize the conversation'),
                'argumentHint': tr(context, '[instructions]'),
              }
            : item,
      );
    }
    return commands;
  }

  String _usage(JsonMap item) =>
      "/${item['name']} ${item['argumentHint'] ?? ''}".trim();
  String _description(JsonMap item) => item['terminal'] == true
      ? tr(context, 'Switch to CLI to use this command')
      : item['description'] as String? ?? '';

  Widget _suggestions() => ValueListenableBuilder(
    valueListenable: composer,
    builder: (context, value, _) {
      if (_dismissed ||
          !c.connected ||
          c.executionStatus == 'running' ||
          c.sending ||
          !_command.hasMatch(value.text) ||
          value.text.contains(RegExp(r'\s'))) {
        return const SizedBox.shrink();
      }
      final prefix = value.text.substring(1).toLowerCase();
      return FutureBuilder<List<JsonMap>>(
        key: ValueKey(_draftSession),
        future: _catalog ??= _loadCommands(),
        builder: (context, snapshot) {
          final choices = (snapshot.data ?? _builtins)
              .where(
                (item) =>
                    item['name'].toString().toLowerCase().startsWith(prefix),
              )
              .toList();
          if (choices.isEmpty) return const SizedBox.shrink();
          return ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 880,
              maxHeight:
                  (MediaQuery.sizeOf(context).height -
                      MediaQuery.viewInsetsOf(context).bottom) *
                  .30,
            ),
            child: Material(
              color: GoColors.surface,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: ListView.builder(
                      padding: EdgeInsets.zero,
                      shrinkWrap: true,
                      itemCount: choices.length,
                      itemBuilder: (context, i) {
                        final item = choices[i];
                        return ListTile(
                          dense: true,
                          title: Text(_usage(item)),
                          subtitle: Text(_description(item)),
                          onTap: () {
                            final text = "/${item['name']} ";
                            composer.value = TextEditingValue(
                              text: text,
                              selection: TextSelection.collapsed(
                                offset: text.length,
                              ),
                            );
                            composerFocus.requestFocus();
                          },
                        );
                      },
                    ),
                  ),
                  IconButton(
                    onPressed: () => setState(() => _dismissed = true),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );

  Future<bool> _confirmCommand(String title, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr(ctx, title)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr(ctx, 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr(ctx, action)),
            ),
          ],
        ),
      ) ??
      false;

  Future<bool> _dispatch(String id, String text) async {
    final match = _command.firstMatch(text);
    if (match == null) return c.sendMessage(text);
    final name = match[1]!, args = match[2]?.trim() ?? '';
    final client = c.client;
    bool active() =>
        mounted &&
        c.client == client &&
        id == c.selectedSessionId &&
        c.session?.mode == SessionMode.desktop &&
        c.connected &&
        c.executionStatus != 'running';
    void warn(String message) => ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
    List<JsonMap> choices;
    try {
      choices = await _loadCommands();
    } catch (e) {
      if (mounted && active()) {
        warn(
          tr(
            context,
            e is BridgeException && e.statusCode == 404
                ? 'Update the Bridge to use commands.'
                : 'Unable to load commands.',
          ),
        );
      }
      return false;
    }
    if (!mounted || !active()) return false;
    final item = choices.where((e) => e['name'] == name).firstOrNull;
    if (item == null) {
      if (await _confirmCommand(
            'Command not found',
            'Send as a regular message',
          ) &&
          active()) {
        return c.sendMessage(text);
      }
      return false;
    }
    if (item['terminal'] == true) {
      if (await _confirmCommand(
            'Switch to CLI to use this command',
            'Switch to CLI',
          ) &&
          active()) {
        await c.switchMode(SessionMode.cli);
      }
      return false;
    }
    if ((['help', 'clear'].contains(name) && args.isNotEmpty) ||
        (name == 'rename' && args.isEmpty) ||
        (['model', 'rename'].contains(name) &&
            (args.length > 200 || args.contains(RegExp(r'[\r\n]'))))) {
      warn(tr(context, 'Usage: {usage}', {'usage': _usage(item)}));
      return false;
    }
    if (name == 'help') {
      await showModalBottomSheet<void>(
        context: context,
        builder: (ctx) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(title: Text(tr(ctx, 'Available commands'))),
              for (final option in choices)
                ListTile(
                  title: Text(_usage(option)),
                  subtitle: Text(_description(option)),
                ),
            ],
          ),
        ),
      );
      return true;
    }
    if (name == 'model' && args.isEmpty) {
      final model = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        builder: (_) => ModelMenu(controller: c),
      );
      if (model == null || !active()) return false;
      return c.runCommand(id, '/model $model');
    }
    if (name == 'clear' &&
        (!await _confirmCommand('Clear context?', 'Clear context') ||
            !active())) {
      return false;
    }
    return c.runCommand(id, text, confirmed: name == 'clear');
  }

  Future<void> _send() async {
    final text = composer.text, id = c.selectedSessionId;
    if (id == null ||
        text.trim().isEmpty ||
        _dispatching ||
        c.sending ||
        !c.connected ||
        c.executionStatus == 'running') {
      return;
    }
    _dispatching = true;
    try {
      if (await _dispatch(id, text) &&
          mounted &&
          c.selectedSessionId == id &&
          composer.text == text) {
        _catalog = null;
        composer.clear();
        composerFocus.requestFocus();
      }
    } finally {
      _dispatching = false;
    }
  }

  void _settings() {
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => SettingsScreen(controller: c)),
      ),
    );
  }

  void _files() {
    if (c.client == null || c.session == null) return;
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => FileExplorer(
            controller: c,
            client: c.client!,
            session: c.session!,
          ),
        ),
      ),
    );
  }

  void _closeDrawer() {
    scaffoldKey.currentState?.closeDrawer();
  }

  Future<void> _create() async {
    final result =
        await showDialog<({String title, String cwd, SessionMode mode})>(
          context: context,
          builder: (_) => _CreateSessionDialog(
            cwd: c.profile.cwd,
            mode: c.profile.defaultMode,
          ),
        );
    if (result != null) {
      await c.createSession(result.title, result.cwd, result.mode);
      await c.setDefaultMode(result.mode);
    }
  }

  /// Long-press menu of a session: rename or delete (3.4).
  Future<void> _sessionActions(GoSession session) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                sessionTitle(context, session),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            ListTile(
              key: const ValueKey('session-rename'),
              leading: const Icon(Icons.edit_outlined),
              title: Text(tr(context, 'Rename')),
              onTap: () => Navigator.pop(context, 'rename'),
            ),
            ListTile(
              key: const ValueKey('session-delete'),
              leading: Icon(
                Icons.delete_outline,
                color: Theme.of(context).colorScheme.error,
              ),
              title: Text(tr(context, 'Delete')),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'rename') {
      final title = await showDialog<String>(
        context: context,
        builder: (_) => _RenameSessionDialog(
          initial: session.hasTitle ? session.title : '',
        ),
      );
      if (title != null && title.trim().isNotEmpty) {
        await c.renameSession(session.id, title);
      }
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr(context, 'Delete this session?')),
        content: Text(
          tr(
            context,
            'Its conversation history is removed from this device. This cannot be undone.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr(context, 'Cancel')),
          ),
          FilledButton(
            key: const ValueKey('confirm-delete-session'),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr(context, 'Delete')),
          ),
        ],
      ),
    );
    if (confirmed == true) await c.deleteSession(session.id);
  }

  @override
  void dispose() {
    composer.dispose();
    composerFocus.dispose();
    scroll.dispose();
    super.dispose();
  }
}

class _SendIntent extends Intent {
  const _SendIntent();
}

class _RenameSessionDialog extends StatefulWidget {
  const _RenameSessionDialog({required this.initial});
  final String initial;
  @override
  State<_RenameSessionDialog> createState() => _RenameSessionDialogState();
}

class _RenameSessionDialogState extends State<_RenameSessionDialog> {
  late final title = TextEditingController(text: widget.initial);
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr(context, 'Rename session')),
    content: TextField(
      key: const ValueKey('rename-session-field'),
      controller: title,
      autofocus: true,
      maxLength: 200,
      decoration: InputDecoration(labelText: tr(context, 'Session name')),
      onSubmitted: (value) => Navigator.pop(context, value.trim()),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr(context, 'Cancel')),
      ),
      FilledButton(
        key: const ValueKey('confirm-rename-session'),
        onPressed: () => Navigator.pop(context, title.text.trim()),
        child: Text(tr(context, 'Save')),
      ),
    ],
  );
  @override
  void dispose() {
    title.dispose();
    super.dispose();
  }
}

class _CreateSessionDialog extends StatefulWidget {
  const _CreateSessionDialog({required this.cwd, required this.mode});
  final String cwd;
  final SessionMode mode;
  @override
  State<_CreateSessionDialog> createState() => _CreateSessionDialogState();
}

class _CreateSessionDialogState extends State<_CreateSessionDialog> {
  final title = TextEditingController();
  late final TextEditingController cwd;
  final form = GlobalKey<FormState>();
  late SessionMode mode = widget.mode;
  @override
  void initState() {
    super.initState();
    cwd = TextEditingController(text: widget.cwd);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr(context, 'New session')),
    content: SizedBox(
      width: 420,
      child: SingleChildScrollView(
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                controller: title,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: tr(context, 'Session name (optional)'),
                  hintText: tr(context, 'Titled from your first message'),
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: cwd,
                decoration: InputDecoration(
                  labelText: tr(context, 'Workspace path'),
                ),
                validator: (value) =>
                    value == null || !value.trim().startsWith('/')
                    ? tr(context, 'Enter an absolute workspace path')
                    : null,
              ),
              const SizedBox(height: 20),
              SegmentedButton<SessionMode>(
                segments: [
                  ButtonSegment(
                    value: SessionMode.desktop,
                    label: Text(tr(context, 'Desktop')),
                    icon: const Icon(Icons.chat_bubble_outline, size: 17),
                  ),
                  const ButtonSegment(
                    value: SessionMode.cli,
                    label: Text('CLI'),
                    icon: Icon(Icons.terminal, size: 17),
                  ),
                ],
                selected: {mode},
                onSelectionChanged: (value) =>
                    setState(() => mode = value.first),
              ),
              const SizedBox(height: 14),
              Text(
                tr(
                  context,
                  'You can switch between the graphical interface and CLI at any time; the conversation is shared.',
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
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr(context, 'Cancel')),
      ),
      FilledButton(
        onPressed: () {
          if (form.currentState!.validate()) {
            Navigator.pop(context, (
              title: title.text.trim(),
              cwd: cwd.text.trim(),
              mode: mode,
            ));
          }
        },
        child: Text(tr(context, 'Create')),
      ),
    ],
  );
  @override
  void dispose() {
    title.dispose();
    cwd.dispose();
    super.dispose();
  }
}
