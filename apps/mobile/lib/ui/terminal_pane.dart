import 'dart:async';
import 'dart:convert';

// Flutter 3.35 compatibility: retain the pre-extraction Material entrypoint.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';

import '../bridge_client.dart';
import '../bridge_errors.dart';
import '../localization.dart';
import '../models.dart';
import '../theme.dart';

class TerminalPane extends StatefulWidget {
  const TerminalPane({
    super.key,
    required this.client,
    required this.sessionId,
  });
  final BridgeClient client;
  final String sessionId;
  @override
  State<TerminalPane> createState() => _TerminalPaneState();
}

class _TerminalPaneState extends State<TerminalPane> {
  late final Terminal terminal;
  final FocusNode focus = FocusNode();
  BridgeSocket? socket;
  StreamSubscription<Object?>? subscription;
  Timer? retry, fallback;
  bool masked = true;
  void _startMask() {
    masked = true;
    fallback?.cancel();
    fallback = Timer(const Duration(seconds: 5), _ready);
  }

  void _ready() {
    fallback?.cancel();
    if (mounted && masked) setState(() => masked = false);
  }

  int generation = 0, attempts = 0, cols = 80, rows = 24;
  bool connected = false, exited = false, ctrl = false;
  String status = 'Starting terminal…';
  Map<String, Object?> statusParams = const {};
  bool rawStatus = false;
  @override
  void initState() {
    super.initState();
    terminal = Terminal(maxLines: 10000);
    terminal.onOutput = (data) {
      if (ctrl && data.length == 1) {
        final code = data.toUpperCase().codeUnitAt(0);
        if (code >= 64 && code <= 95) data = String.fromCharCode(code - 64);
        setState(() => ctrl = false);
      }
      _send(data);
    };
    terminal.onResize = (width, height, pixelWidth, pixelHeight) {
      cols = width;
      rows = height;
      if (connected) {
        socket?.send({'type': 'resize', 'cols': width, 'rows': height});
      }
    };
    unawaited(_connect());
  }

  @override
  void didUpdateWidget(covariant TerminalPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.client != widget.client ||
        oldWidget.sessionId != widget.sessionId) {
      ++generation;
      retry?.cancel();
      unawaited(subscription?.cancel());
      unawaited(socket?.close());
      exited = false;
      unawaited(_connect());
    }
  }

  Future<void> _connect() async {
    _startMask();
    final current = ++generation;
    connected = false;
    if (mounted) {
      setState(() {
        rawStatus = false;
        statusParams = const {};
        status = attempts == 0
            ? 'Starting terminal…'
            : 'Reconnecting to the terminal…';
      });
    }
    try {
      final next = widget.client.terminalSocket(widget.sessionId);
      socket = next;
      // Terminal buffer is replayed by the server, so clear the previous view.
      // Input is never queued or replayed.
      terminal.write('\x1b[2J\x1b[3J\x1b[H');
      subscription = next.stream.listen(
        (raw) {
          if (!mounted || current != generation) return;
          try {
            final event = objectMap(jsonDecode(raw as String));
            if (event['type'] == 'starting') setState(_startMask);
            if (event['type'] == 'ready' ||
                event['type'] == 'exit' ||
                event['type'] == 'error') {
              _ready();
            }
            if (event['type'] == 'output') {
              final data = event['data'] as String? ?? '';
              if (data.startsWith('\x1b[?1049h')) {
                terminal.write('\x1b[2J\x1b[3J\x1b[H');
              }
              terminal.write(data);
            }
            if (event['type'] == 'exit') {
              exited = true;
              connected = false;
              setState(() {
                rawStatus = false;
                status = 'Process exited · code {code}';
                statusParams = {'code': event['exitCode']};
              });
            }
            if (event['type'] == 'error') {
              setState(() {
                final error = objectMap(event['error']);
                final code = error['code'] as String?;
                final message =
                    error['message'] as String? ?? event['message'] as String?;
                statusParams = const {};
                if (code != null && bridgeErrorTemplates.containsKey(code)) {
                  // Known Bridge codes have localized text.
                  rawStatus = false;
                  status = bridgeErrorTemplates[code]!;
                } else {
                  rawStatus = message != null;
                  status = message ?? 'Terminal error';
                }
              });
            }
          } catch (_) {
            setState(() {
              rawStatus = false;
              statusParams = const {};
              status = 'Invalid terminal frame ignored';
            });
          }
        },
        onError: (Object _) => _reconnect(current),
        onDone: () => _reconnect(current),
      );
      await next.ready;
      if (!mounted || current != generation) {
        await next.close();
        return;
      }
      setState(() {
        connected = true;
        attempts = 0;
        rawStatus = false;
        status = 'Terminal · {cols}×{rows}';
        statusParams = {'cols': cols, 'rows': rows};
      });
      next.send({'type': 'resize', 'cols': cols, 'rows': rows});
    } catch (_) {
      _reconnect(current);
    }
  }

  void _reconnect(int current) {
    if (!mounted ||
        current != generation ||
        exited ||
        retry?.isActive == true) {
      return;
    }
    setState(() {
      connected = false;
      rawStatus = false;
      statusParams = const {};
      status = 'Terminal disconnected · input paused';
    });
    final seconds = [1, 2, 4, 8, 16][attempts.clamp(0, 4)];
    attempts++;
    retry = Timer(Duration(seconds: seconds), () async {
      await subscription?.cancel();
      await socket?.close();
      if (mounted && current == generation) await _connect();
    });
  }

  /// Pastes clipboard text (bracketed when the CLI enabled it).
  Future<void> _paste() async {
    ClipboardData? data;
    try {
      data = await Clipboard.getData(Clipboard.kTextPlain);
    } catch (_) {
      data = null;
    }
    final text = data?.text ?? '';
    if (!mounted) return;
    if (text.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(tr(context, 'The clipboard has no text'))),
      );
      return;
    }
    terminal.paste(text);
    focus.requestFocus();
  }

  void _send(String data) {
    if (!connected || exited || masked) return;
    socket?.send({'type': 'input', 'data': data});
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      IgnorePointer(ignoring: masked, child: _terminal(context)),
      if (masked)
        ColoredBox(
          color: GoColors.background,
          child: Center(child: Text(tr(context, 'Starting CLI…'))),
        ),
    ],
  );
  Widget _terminal(BuildContext context) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        child: Row(
          children: [
            Icon(
              Icons.circle,
              size: 7,
              color: connected ? GoColors.green : GoColors.muted,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                rawStatus ? status : tr(context, status, statusParams),
                style: const TextStyle(fontSize: 11, color: GoColors.muted),
              ),
            ),
            const Text(
              'UTF-8',
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 10,
                color: GoColors.muted,
              ),
            ),
          ],
        ),
      ),
      Expanded(
        child: ColoredBox(
          color: GoColors.background,
          child: TerminalView(
            terminal,
            focusNode: focus,
            autofocus: true,
            backgroundOpacity: 0,
            keyboardType: TextInputType.text,
            deleteDetection: true,
            readOnly: !connected || exited,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            textStyle: const TerminalStyle(fontSize: 13, height: 1.4),
          ),
        ),
      ),
      const Divider(height: 1),
      SafeArea(
        top: false,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            children: [
              FilterChip(
                label: const Text('Ctrl'),
                selected: ctrl,
                onSelected: connected
                    ? (value) {
                        setState(() => ctrl = value);
                        focus.requestFocus();
                      }
                    : null,
              ),
              const SizedBox(width: 6),
              _key('Ctrl+C', '\x03'),
              _key('Esc', '\x1b'),
              _key('/', '/'),
              _key('Tab', '\t'),
              // Shift+Tab cycles Claude Code permission modes.
              _key('Shift+Tab', '\x1b[Z'),
              _key('Ctrl+R', '\x12'),
              _key('↑', '\x1b[A'),
              _key('↓', '\x1b[B'),
              _key('←', '\x1b[D'),
              _key('→', '\x1b[C'),
              _key('Enter', '\r'),
              IconButton(
                key: const ValueKey('terminal-paste'),
                tooltip: tr(context, 'Paste'),
                onPressed: connected ? _paste : null,
                icon: const Icon(Icons.content_paste),
              ),
              IconButton(
                tooltip: tr(context, 'Show keyboard'),
                onPressed: focus.requestFocus,
                icon: const Icon(Icons.keyboard_outlined),
              ),
            ],
          ),
        ),
      ),
    ],
  );
  Widget _key(String label, String value) => Padding(
    padding: const EdgeInsets.only(right: 6),
    child: OutlinedButton(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(44, 40),
        padding: const EdgeInsets.symmetric(horizontal: 12),
      ),
      onPressed: connected
          ? () {
              _send(value);
              focus.requestFocus();
            }
          : null,
      child: Text(
        tr(context, label),
        style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
      ),
    ),
  );
  @override
  void dispose() {
    ++generation;
    retry?.cancel();
    unawaited(subscription?.cancel());
    unawaited(socket?.close());
    fallback?.cancel();
    focus.dispose();
    super.dispose();
  }
}
