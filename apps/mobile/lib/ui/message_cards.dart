// Flutter 3.35 compatibility: retain the pre-extraction Material entrypoint.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

import '../localization.dart';
import '../models.dart';
import '../theme.dart';

// Only local fallback labels are translated; actual tool identifiers stay verbatim.
String _toolLabel(BuildContext context, String name) =>
    name == 'Tool' || name == 'Tool result' ? tr(context, name) : name;

typedef ApprovalCallback =
    Future<void> Function(bool allow, JsonMap? updatedInput);

class MessageCard extends StatelessWidget {
  const MessageCard({
    super.key,
    required this.entry,
    required this.onApproval,
    required this.enabled,
  });
  final ChatEntry entry;
  final ApprovalCallback onApproval;
  final bool enabled;
  @override
  Widget build(BuildContext context) => switch (entry.kind) {
    EntryKind.tool => ToolCard(entry: entry),
    EntryKind.approval => PermissionCard(
      entry: entry,
      onApproval: onApproval,
      enabled: enabled,
    ),
    EntryKind.notice => Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            entry.isError ? Icons.error_outline : Icons.info_outline,
            size: 16,
            color: entry.isError
                ? Theme.of(context).colorScheme.error
                : GoColors.muted,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SelectableText(
              tr(context, entry.text),
              style: const TextStyle(
                fontSize: 12,
                color: GoColors.muted,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    ),
    _ => _text(context),
  };
  Widget _text(BuildContext context) {
    final user = entry.kind == EntryKind.user;
    return Padding(
      padding: const EdgeInsets.only(bottom: 26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: user
                      ? GoColors.panel
                      : GoColors.amber.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  user ? Icons.person_outline : Icons.auto_awesome,
                  size: 15,
                  color: user ? GoColors.muted : GoColors.amber,
                ),
              ),
              const SizedBox(width: 9),
              Text(
                user ? tr(context, 'YOU') : 'CLAUDE',
                style: const TextStyle(
                  fontSize: 11,
                  letterSpacing: 1.5,
                  fontWeight: FontWeight.w700,
                  color: GoColors.muted,
                ),
              ),
              if (entry.state == 'streaming') ...[
                const SizedBox(width: 10),
                const SizedBox(
                  width: 10,
                  height: 10,
                  child: CircularProgressIndicator(strokeWidth: 1.5),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          MarkdownBody(
            data: entry.text,
            selectable: true,
            softLineBreak: true,
            styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context))
                .copyWith(
                  p: const TextStyle(
                    fontSize: 15,
                    height: 1.65,
                    color: GoColors.text,
                  ),
                  code: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 13,
                    color: GoColors.amber,
                  ),
                  codeblockDecoration: BoxDecoration(
                    color: GoColors.panel,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  blockquoteDecoration: const BoxDecoration(
                    border: Border(
                      left: BorderSide(color: GoColors.amber, width: 2),
                    ),
                  ),
                ),
          ),
          if (user &&
              entry.state != 'sent' &&
              entry.state != 'confirmed' &&
              entry.state.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                tr(context, entry.state),
                style: const TextStyle(fontSize: 11, color: GoColors.muted),
              ),
            ),
        ],
      ),
    );
  }
}

class ToolCard extends StatelessWidget {
  const ToolCard({super.key, required this.entry});
  final ChatEntry entry;
  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    child: ExpansionTile(
      shape: const Border(),
      collapsedShape: const Border(),
      leading: Icon(
        entry.isError
            ? Icons.error_outline
            : entry.state == 'running'
            ? Icons.pending_outlined
            : Icons.check_circle_outline,
        color: entry.isError
            ? Theme.of(context).colorScheme.error
            : GoColors.green,
        size: 20,
      ),
      title: Text(
        _toolLabel(context, entry.name),
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        entry.input['file_path']?.toString() ??
            entry.input['command']?.toString() ??
            tr(context, entry.state),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontSize: 11,
          color: GoColors.muted,
          fontFamily: 'monospace',
        ),
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ToolInput(input: entry.input),
              if (entry.result.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  tr(context, 'RESULT'),
                  style: const TextStyle(
                    fontSize: 10,
                    letterSpacing: 1.2,
                    color: GoColors.muted,
                  ),
                ),
                const SizedBox(height: 8),
                CodeBlock(text: entry.result),
              ],
            ],
          ),
        ),
      ],
    ),
  );
}

class CodeBlock extends StatelessWidget {
  const CodeBlock({super.key, required this.text, this.color});
  final String text;
  final Color? color;
  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(maxHeight: 380),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: GoColors.background,
      borderRadius: BorderRadius.circular(10),
    ),
    child: SingleChildScrollView(
      child: SelectableText(
        text,
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 12,
          height: 1.6,
          color: color ?? GoColors.text,
        ),
      ),
    ),
  );
}

class ToolInput extends StatelessWidget {
  const ToolInput({super.key, required this.input});
  final JsonMap input;
  @override
  Widget build(BuildContext context) {
    final before = input['old_string'];
    final after = input['new_string'];
    if (before is String && after is String) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            input['file_path']?.toString() ?? tr(context, 'Proposed edit'),
            style: const TextStyle(fontSize: 12, color: GoColors.amber),
          ),
          const SizedBox(height: 10),
          DiffView(before: before, after: after),
        ],
      );
    }
    final patch = input['patch'] ?? input['diff'];
    if (patch is String) return DiffView(patch: patch);
    return CodeBlock(text: prettyJson(input));
  }
}

class DiffView extends StatelessWidget {
  const DiffView({super.key, this.before, this.after, this.patch});
  final String? before, after, patch;
  @override
  Widget build(BuildContext context) {
    final lines =
        patch?.split('\n') ??
        [
          ...?before?.split('\n').map((line) => '- $line'),
          ...?after?.split('\n').map((line) => '+ $line'),
        ];
    return Container(
      constraints: const BoxConstraints(maxHeight: 320),
      decoration: BoxDecoration(
        color: GoColors.background,
        borderRadius: BorderRadius.circular(10),
      ),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        child: SelectionArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: lines.map((line) {
              final add = line.startsWith('+');
              final remove = line.startsWith('-');
              return Container(
                color: add
                    ? const Color(0x152EAF56)
                    : remove
                    ? const Color(0x15FF6655)
                    : null,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 2,
                ),
                child: Text(
                  line,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    height: 1.5,
                    color: add
                        ? GoColors.green
                        : remove
                        ? const Color(0xFFE5A498)
                        : GoColors.muted,
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }
}

class PermissionCard extends StatefulWidget {
  const PermissionCard({
    super.key,
    required this.entry,
    required this.onApproval,
    required this.enabled,
  });
  final ChatEntry entry;
  final ApprovalCallback onApproval;
  final bool enabled;
  @override
  State<PermissionCard> createState() => _PermissionCardState();
}

class _PermissionCardState extends State<PermissionCard> {
  final Map<String, String> answers = {};
  bool submitting = false;
  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final questions = entry.input['questions'] as List? ?? [];
    final pending = entry.state == 'pending';
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: pending
              ? GoColors.amber.withValues(alpha: .5)
              : GoColors.border,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.shield_outlined,
                  color: GoColors.amber,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    pending
                        ? tr(context, 'Your permission')
                        : tr(context, 'Permission {state}', {
                            'state': tr(context, entry.state),
                          }),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                if (submitting)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _toolLabel(context, entry.name),
              style: const TextStyle(color: GoColors.muted, fontSize: 12),
            ),
            const SizedBox(height: 14),
            if (questions.isEmpty) ToolInput(input: entry.input),
            for (final raw in questions)
              ..._question(objectMap(raw), pending && widget.enabled),
            if (pending) ...[
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: widget.enabled && !submitting
                          ? () => _submit(false)
                          : null,
                      child: Text(tr(context, 'Deny')),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed:
                          widget.enabled &&
                              !submitting &&
                              questions.every(
                                (q) => (answers[objectMap(q)['question']] ?? '')
                                    .trim()
                                    .isNotEmpty,
                              )
                          ? () => _submit(true)
                          : null,
                      icon: const Icon(Icons.check, size: 18),
                      label: Text(
                        questions.isEmpty
                            ? tr(context, 'Allow once')
                            : tr(context, 'Send answer'),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _question(JsonMap data, bool enabled) {
    final text = data['question'] as String? ?? 'Question';
    final options = data['options'] as List? ?? [];
    final multi = data['multiSelect'] == true;
    return [
      Text(
        data['question'] is String ? text : tr(context, 'Question'),
        style: const TextStyle(height: 1.5),
      ),
      const SizedBox(height: 10),
      if (options.isNotEmpty)
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: options.map((raw) {
            final option = objectMap(raw);
            final label = option['label'] as String? ?? '';
            final selected = (answers[text] ?? '').split(', ').contains(label);
            return Tooltip(
              message: option['description'] as String? ?? label,
              child: FilterChip(
                label: Text(label),
                selected: selected,
                onSelected: enabled
                    ? (value) => setState(() {
                        if (!multi) {
                          answers[text] = value ? label : '';
                          return;
                        }
                        final values = (answers[text] ?? '')
                            .split(', ')
                            .where((v) => v.isNotEmpty)
                            .toSet();
                        if (value) {
                          values.add(label);
                        } else {
                          values.remove(label);
                        }
                        answers[text] = values.join(', ');
                      })
                    : null,
              ),
            );
          }).toList(),
        ),
      const SizedBox(height: 10),
      TextFormField(
        enabled: enabled,
        decoration: InputDecoration(
          labelText: tr(context, 'Or write your answer'),
        ),
        onChanged: (value) => setState(() => answers[text] = value),
      ),
      const SizedBox(height: 14),
    ];
  }

  Future<void> _submit(bool allow) async {
    setState(() => submitting = true);
    try {
      await widget.onApproval(
        allow,
        answers.isEmpty ? null : {...widget.entry.input, 'answers': answers},
      );
    } finally {
      if (mounted) setState(() => submitting = false);
    }
  }
}
