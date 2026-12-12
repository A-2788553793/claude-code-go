// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../localization.dart';
import '../models.dart';
import '../workspace_controller.dart';

String failureTitle(BuildContext context, JsonMap info) {
  final code = info['code']?.toString() ?? 'UNKNOWN';
  final labels =
      failureLabels[info['category'] ?? code] ?? failureLabels['UNKNOWN']!;
  return "${code.replaceFirst('HTTP_', 'HTTP ')} · ${tr(context, labels.$1)}";
}

class FailureCard extends StatelessWidget {
  const FailureCard({
    super.key,
    required this.info,
    this.controller,
    this.settings,
    this.prompt = '',
  });
  final JsonMap info;
  final WorkspaceController? controller;
  final VoidCallback? settings;
  final String prompt;
  @override
  Widget build(BuildContext context) {
    final c = controller;
    final labels =
        failureLabels[info['category'] ?? info['code']] ??
        failureLabels['UNKNOWN']!;
    final details = prettyJson(info);
    final previous = c?.session?.previousModel;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              failureTitle(context, info),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            Text(tr(context, labels.$2)),
            if (info['attempt'] is int)
              Text(
                tr(context, 'Retries · {n}', {
                  'n': (info['attempt'] as int) - 1,
                }),
              ),
            ExpansionTile(
              title: Text(tr(context, 'Details')),
              children: [
                SelectableText(details),
                IconButton(
                  icon: const Icon(Icons.copy),
                  onPressed: () =>
                      Clipboard.setData(ClipboardData(text: details)),
                ),
              ],
            ),
            Wrap(
              children: [
                if (c != null && prompt.isNotEmpty)
                  TextButton(
                    onPressed: () => c.sendMessage(prompt),
                    child: Text(tr(context, 'Retry')),
                  ),
                if (settings != null)
                  TextButton(
                    onPressed: settings,
                    child: Text(tr(context, 'Go to settings')),
                  ),
                if (previous != null &&
                    (['HTTP_400', 'HTTP_404'].contains(info['code']) ||
                        info['message'].toString().contains('model')))
                  TextButton(
                    onPressed: () => c?.changeSession(model: previous),
                    child: Text(tr(context, 'Restore previous model')),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
