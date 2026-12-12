// Flutter 3.35 compatibility: retain the pre-extraction Material entrypoint.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../bridge_client.dart';
import '../localization.dart';
import '../models.dart';
import '../theme.dart';
import '../workspace_controller.dart';

class FileExplorer extends StatefulWidget {
  const FileExplorer({
    super.key,
    required this.client,
    required this.session,
    this.initialPath = '',
    this.output = false,
    this.controller,
  });
  final bool output;
  final String initialPath;
  final WorkspaceController? controller;
  final BridgeClient client;
  final GoSession session;
  @override
  State<FileExplorer> createState() => _FileExplorerState();
}

class _FileExplorerState extends State<FileExplorer> {
  String path = '';
  String get root => widget.output ? '/output' : widget.session.cwd;
  Future<JsonMap> _list() => widget.output
      ? widget.controller!.native.invoke('listOutput', {'path': path})
      : widget.client.files(widget.session.id, path);
  late Future<JsonMap> result;
  @override
  void initState() {
    super.initState();
    path = widget.initialPath;
    result = _list();
  }

  void _open(String value) => setState(() {
    path = value;
    result = _list();
  });
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(tr(context, widget.output ? 'Deliverables' : 'Workspace')),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 18),
          child: Chip(
            label: Text(
              tr(context, 'READ ONLY'),
              style: const TextStyle(fontSize: 10),
            ),
          ),
        ),
      ],
    ),
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 18, 10),
          child: Row(
            children: [
              IconButton(
                tooltip: tr(context, 'Parent folder'),
                onPressed: path.isEmpty
                    ? null
                    : () {
                        final segments = path.split('/')..removeLast();
                        _open(segments.join('/'));
                      },
                icon: const Icon(Icons.arrow_upward, size: 18),
              ),
              Expanded(
                child: SelectableText(
                  '$root${path.isEmpty ? '' : '/$path'}',
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    color: GoColors.muted,
                  ),
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: FutureBuilder<JsonMap>(
            future: result,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      tr(context, snapshot.error.toString()),
                      textAlign: TextAlign.center,
                    ),
                  ),
                );
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final data = snapshot.data!;
              if (data['content'] is String) {
                return Scrollbar(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: SelectionArea(
                      child: Text(
                        data['content'] as String,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                          height: 1.7,
                        ),
                      ),
                    ),
                  ),
                );
              }
              final entries =
                  (data['entries'] as List? ?? []).map(objectMap).toList()
                    ..sort((a, b) {
                      if (a['isDirectory'] != b['isDirectory']) {
                        return a['isDirectory'] == true ? -1 : 1;
                      }
                      return (a['name'] as String).compareTo(
                        b['name'] as String,
                      );
                    });
              if (entries.isEmpty) {
                return Center(
                  child: Text(
                    tr(context, 'This directory is empty'),
                    style: const TextStyle(color: GoColors.muted),
                  ),
                );
              }
              return ListView.builder(
                itemCount: entries.length,
                itemBuilder: (context, index) {
                  final item = entries[index];
                  return ListTile(
                    leading: Icon(
                      item['isDirectory'] == true
                          ? Icons.folder_outlined
                          : Icons.insert_drive_file_outlined,
                      color: item['isDirectory'] == true
                          ? GoColors.amber
                          : GoColors.muted,
                    ),
                    title: Text(item['name'] as String),
                    trailing: item['isDirectory'] == true
                        ? const Icon(Icons.chevron_right)
                        : widget.controller?.profile.managedRuntime != true
                        ? null
                        : PopupMenuButton<String>(
                            onSelected: (method) =>
                                widget.controller?.nativeAction(method, {
                                  'path': '$root/${item['path']}',
                                }),
                            itemBuilder: (ctx) => [
                              PopupMenuItem(
                                value: 'openFile',
                                child: Text(tr(ctx, 'Open in another app')),
                              ),
                              PopupMenuItem(
                                value: 'shareFile',
                                child: Text(tr(ctx, 'Share')),
                              ),
                            ],
                          ),
                    onTap: () {
                      if (widget.output && item['isDirectory'] != true) {
                        widget.controller!.nativeAction('openFile', {
                          'path': "$root/${item['path']}",
                        });
                      } else {
                        _open(item['path'] as String);
                      }
                    },
                  );
                },
              );
            },
          ),
        ),
      ],
    ),
  );
}
