import 'dart:async';
import 'dart:convert';

// Flutter 3.35 compatibility: retain the pre-extraction Material entrypoint.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

import '../bridge_client.dart';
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
  Timer? retry;
  int generation = 0, attempts = 0, cols = 80, rows = 24;
  bool connected = false, exited = false, ctrl = false;
  String status = 'Connecting to PTY…';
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
    final current = ++generation;
    connected = false;
    if (mounted) {
      setState(() {
        rawStatus = false;
        statusParams = const {};
        status = attempts == 0
            ? 'Connecting to PTY…'
            : 'Reconnecting to existing PTY…';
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
            if (event['type'] == 'output') {
              terminal.write(event['data'] as String? ?? '');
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
                final message =
                    objectMap(event['error'])['message'] as String? ??
                    event['message'] as String?;
                rawStatus = message != null;
                statusParams = const {};
                status = message ?? 'PTY error';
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
        status = 'Live PTY · {cols}×{rows}';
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
      status = 'PTY disconnected · input paused';
    });
    final seconds = [1, 2, 4, 8, 16][attempts.clamp(0, 4)];
    attempts++;
    retry = Timer(Duration(seconds: seconds), () async {
      await subscription?.cancel();
      await socket?.close();
      if (mounted && current == generation) await _connect();
    });
  }

  void _send(String data) {
    if (!connected || exited) return;
    socket?.send({'type': 'input', 'data': data});
  }

  @override
  Widget build(BuildContext context) => Column(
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
              _key('Tab', '\t'),
              _key('↑', '\x1b[A'),
              _key('↓', '\x1b[B'),
              _key('←', '\x1b[D'),
              _key('→', '\x1b[C'),
              _key('Enter', '\r'),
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
    focus.dispose();
    super.dispose();
  }
}
