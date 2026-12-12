// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../localization.dart';
import '../models.dart';
import '../storage.dart';
import '../workspace_controller.dart';

const modes = {
  'auto': (
    'Auto',
    'Use the official safety classifier. May cost extra.',
    Icons.auto_awesome,
  ),
  'default': (
    'Manual',
    'Ask before sensitive actions.',
    Icons.pan_tool_outlined,
  ),
  'acceptEdits': (
    'Accept edits',
    'Automatically approve file edits.',
    Icons.edit_outlined,
  ),
  'plan': ('Plan', 'Review a plan before making changes.', Icons.list_alt),
  'bypassPermissions': (
    'Bypass permissions',
    'Allow actions without individual approval.',
    Icons.warning_amber,
  ),
};
bool supportsAuto(String protocol, String address) =>
    protocol == 'anthropic' &&
    effectiveBaseUrl(address, protocol) == officialBaseUrl;
Future<bool> confirmMode(BuildContext context, String mode) async {
  if (mode != 'bypassPermissions') return true;
  final prefs = await SharedPreferences.getInstance();
  if (prefs.getBool('bypassAcknowledged') == true) return true;
  if (!context.mounted) return false;
  bool checked = false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(tr(ctx, 'Bypass permissions')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              tr(
                ctx,
                'Claude can run commands and delete files without asking. Only use this in a trusted environment.',
              ),
            ),
            CheckboxListTile(
              value: checked,
              onChanged: (b) => set(() => checked = b == true),
              title: Text(tr(ctx, 'I understand the risks')),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr(ctx, 'Cancel')),
          ),
          FilledButton(
            onPressed: checked ? () => Navigator.pop(ctx, true) : null,
            child: Text(tr(ctx, 'Confirm')),
          ),
        ],
      ),
    ),
  );
  if (ok == true) await prefs.setBool('bypassAcknowledged', true);
  return ok == true;
}

class SessionControls extends StatelessWidget {
  const SessionControls({super.key, required this.controller});
  final WorkspaceController controller;
  @override
  Widget build(BuildContext context) {
    final c = controller;
    final mode = c.session?.permissionMode ?? c.profile.permissionMode;
    final option = modes[mode] ?? modes['default']!;
    final color = mode == 'bypassPermissions'
        ? Colors.redAccent
        : mode == 'plan'
        ? Colors.blueAccent
        : null;
    final enabled = c.connected && !c.busy;
    return Row(
      children: [
        Flexible(
          child: TextButton.icon(
            icon: Icon(option.$3, color: color, size: 15),
            label: Text(
              tr(context, option.$1),
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: color),
            ),
            onPressed: enabled
                ? () async {
                    final id = c.selectedSessionId;
                    final selected = await showModalBottomSheet<String>(
                      context: context,
                      isScrollControlled: true,
                      builder: (_) => PermissionMenu(
                        current: mode,
                        auto:
                            !c.autoUnavailable &&
                            supportsAuto(c.profile.protocol, c.profile.baseUrl),
                      ),
                    );
                    if (selected != null &&
                        context.mounted &&
                        await confirmMode(context, selected) &&
                        id == c.selectedSessionId) {
                      await c.changeSession(permissionMode: selected);
                    }
                  }
                : null,
          ),
        ),
        Expanded(
          child: TextButton.icon(
            icon: const Icon(Icons.expand_more, size: 16),
            label: Text(
              c.session?.model ?? c.profile.model,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onPressed: enabled
                ? () async {
                    final id = c.selectedSessionId;
                    final model = await showModalBottomSheet<String>(
                      context: context,
                      isScrollControlled: true,
                      useSafeArea: true,
                      builder: (_) => ModelMenu(controller: c),
                    );
                    if (model != null && id == c.selectedSessionId) {
                      await c.changeSession(model: model);
                    }
                  }
                : null,
          ),
        ),
      ],
    );
  }
}

class PermissionMenu extends StatelessWidget {
  const PermissionMenu({super.key, required this.current, required this.auto});
  final String current;
  final bool auto;
  @override
  Widget build(BuildContext context) => SafeArea(
    child: ListView(
      shrinkWrap: true,
      children: [
        ListTile(
          title: Text(
            tr(context, 'Permissions · This session'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        for (final m in modes.entries)
          ListTile(
            enabled: m.key != 'auto' || auto,
            leading: Icon(
              m.value.$3,
              color: m.key == 'bypassPermissions'
                  ? Colors.redAccent
                  : m.key == 'plan'
                  ? Colors.blueAccent
                  : null,
            ),
            title: Text(tr(context, m.value.$1)),
            subtitle: Text(
              tr(
                context,
                m.key == 'auto' && !auto
                    ? 'This connection does not support this mode.'
                    : m.value.$2,
              ),
            ),
            trailing: m.key == current ? const Icon(Icons.check) : null,
            onTap: () => Navigator.pop(context, m.key),
          ),
      ],
    ),
  );
}

class ModelMenu extends StatefulWidget {
  const ModelMenu({super.key, required this.controller});
  final WorkspaceController controller;
  @override
  State<ModelMenu> createState() => _ModelMenuState();
}

class _ModelMenuState extends State<ModelMenu> {
  WorkspaceController get c => widget.controller;
  late List<String> all = {c.profile.model, ...c.profile.models}.toList();
  List<String> recent = [];
  String search = '';
  bool loading = false, failed = false;
  @override
  void initState() {
    super.initState();
    recentModels(c.profile).then((items) {
      if (mounted) setState(() => recent = items);
    });
    refresh();
  }

  Future<void> refresh() async {
    setState(() {
      loading = true;
      failed = false;
    });
    try {
      final values = await c.fetchModels(c.profile);
      if (mounted && values.isNotEmpty) setState(() => all = values);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Widget item(String m) => ListTile(
    title: Text(m),
    trailing: m == c.session?.model ? const Icon(Icons.check) : null,
    onTap: () => Navigator.pop(context, m),
  );
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          tr(
            context,
            'The first turn after switching may be slower and cost more.',
          ),
        ),
        Wrap(
          children: [
            TextButton(
              onPressed: loading ? null : refresh,
              child: Text(tr(context, 'Refresh list')),
            ),
            TextButton(
              onPressed: () async {
                final value = await showDialog<String>(
                  context: context,
                  builder: (ctx) {
                    String name = '';
                    return AlertDialog(
                      title: Text(tr(ctx, 'Enter model name')),
                      content: TextField(
                        autofocus: true,
                        onChanged: (v) => name = v.trim(),
                        onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, name),
                          child: Text(tr(ctx, 'Confirm')),
                        ),
                      ],
                    );
                  },
                );
                if (context.mounted && value != null && value.isNotEmpty) {
                  Navigator.pop(context, value);
                }
              },
              child: Text(tr(context, 'Enter model name')),
            ),
          ],
        ),
        if (loading) const LinearProgressIndicator(),
        if (failed)
          Text(tr(context, 'Cannot load models. Enter a model name manually.')),
        if (all.length > 10)
          TextField(
            decoration: InputDecoration(hintText: tr(context, 'Search models')),
            onChanged: (v) => setState(() => search = v.toLowerCase()),
          ),
        if (recent.isNotEmpty && search.isEmpty) ...[
          Text(tr(context, 'Recently used')),
          ...recent.map(item),
        ],
        Text(tr(context, 'All models')),
        ...all.where((m) => m.toLowerCase().contains(search)).map(item),
      ],
    ),
  );
}
