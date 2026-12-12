// Flutter 3.35 compatibility: retain the pre-extraction Material entrypoint.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../localization.dart';
import '../models.dart';
import '../theme.dart';
import '../workspace_controller.dart';
import 'model_connection.dart';
import 'runtime_setup_card.dart';

/// First-run guide (2.2): 1 install the runtime, 2 connect a model,
/// 3 choose the interface, then the first session is created and opened.
class OnboardingSteps extends StatefulWidget {
  const OnboardingSteps({
    super.key,
    required this.controller,
    required this.onCreated,
  });
  final WorkspaceController controller;

  /// Called after step 3 created the first session.
  final VoidCallback onCreated;
  @override
  State<OnboardingSteps> createState() => _OnboardingStepsState();
}

class _OnboardingStepsState extends State<OnboardingSteps> {
  final form = GlobalKey<FormState>();
  late final ModelConnectionDraft draft = ModelConnectionDraft(c.profile);
  late String draftProfileId = c.profile.id;
  bool saving = false, editingModel = false;
  WorkspaceController get c => widget.controller;

  bool get runtimeDone =>
      c.connected || !c.needsLocalSetup || c.runtime['healthy'] == true;
  bool get modelDone =>
      !editingModel &&
      c.profile.credential.isNotEmpty &&
      c.profile.model.isNotEmpty;

  Future<void> _saveModel() async {
    if (saving || !form.currentState!.validate()) return;
    setState(() => saving = true);
    try {
      if (!(await testModelConnection(context, c, draft)).proceed) return;
      await c.saveModelConnection(draft.applyTo(c.profile));
      if (mounted) setState(() => editingModel = false);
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
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _start(SessionMode mode) async {
    await c.setDefaultMode(mode);
    await c.createSession('', c.profile.cwd, mode);
    if (c.session != null) widget.onCreated();
  }

  @override
  Widget build(BuildContext context) {
    if (draftProfileId != c.profile.id) {
      draftProfileId = c.profile.id;
      draft.load(c.profile);
      editingModel = false;
    }
    return Column(
      key: const ValueKey('onboarding'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Step(
          number: 1,
          title: tr(context, 'Install the runtime'),
          done: runtimeDone,
          summary: c.needsLocalSetup
              ? tr(context, 'Runtime ready')
              : tr(context, 'Remote Bridge'),
          child: RuntimeSetupCard(controller: c),
        ),
        _Step(
          number: 2,
          title: tr(context, 'Connect a model'),
          done: modelDone,
          summary:
              '${protocolLabel(context, c.profile.protocol)} · '
              '${c.profile.model}',
          onEdit: () => setState(() {
            draft.load(c.profile);
            editingModel = true;
          }),
          child: Form(
            key: form,
            child: Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ModelConnectionFields(controller: c, draft: draft),
                  const SizedBox(height: 6),
                  FilledButton(
                    key: const ValueKey('onboarding-save-model'),
                    onPressed: saving ? null : _saveModel,
                    child: Text(
                      saving
                          ? tr(context, 'Saving…')
                          : tr(context, 'Save and continue'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        _Step(
          number: 3,
          title: tr(context, 'Choose the interface'),
          done: false,
          enabled: modelDone && (c.connected || runtimeDone),
          child: !c.connected
              ? Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      key: const ValueKey('onboarding-connect'),
                      onPressed:
                          c.connection == BridgeConnection.disconnected &&
                              !c.busy
                          ? c.connect
                          : null,
                      icon: const Icon(Icons.link, size: 18),
                      label: Text(
                        c.connection == BridgeConnection.disconnected
                            ? tr(context, 'Connect')
                            : tr(context, 'Connecting…'),
                      ),
                    ),
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _ModeCard(
                        key: const ValueKey('start-desktop'),
                        icon: Icons.chat_bubble_outline,
                        title: tr(context, 'Desktop'),
                        description: tr(
                          context,
                          'Chat with Claude; approve edits and commands with a tap.',
                        ),
                        preferred: c.profile.defaultMode == SessionMode.desktop,
                        onTap: c.busy
                            ? null
                            : () => _start(SessionMode.desktop),
                      ),
                      const SizedBox(height: 10),
                      _ModeCard(
                        key: const ValueKey('start-cli'),
                        icon: Icons.terminal,
                        title: 'CLI',
                        description: tr(
                          context,
                          'The original Claude Code terminal, with a shortcut key bar.',
                        ),
                        preferred: c.profile.defaultMode == SessionMode.cli,
                        onTap: c.busy ? null : () => _start(SessionMode.cli),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        tr(
                          context,
                          'You can switch between the graphical interface and CLI at any time; the conversation is shared.',
                        ),
                        style: const TextStyle(
                          fontSize: 12,
                          color: GoColors.muted,
                          height: 1.5,
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    draft.dispose();
    super.dispose();
  }
}

class _Step extends StatelessWidget {
  const _Step({
    required this.number,
    required this.title,
    required this.done,
    required this.child,
    this.summary,
    this.onEdit,
    this.enabled = true,
  });
  final int number;
  final String title;
  final String? summary;
  final bool done, enabled;
  final Widget child;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            CircleAvatar(
              radius: 12,
              backgroundColor: done
                  ? GoColors.green.withValues(alpha: .2)
                  : GoColors.amber.withValues(alpha: enabled ? .2 : .08),
              child: done
                  ? const Icon(Icons.check, size: 14, color: GoColors.green)
                  : Text(
                      '$number',
                      style: TextStyle(
                        fontSize: 12,
                        color: enabled ? GoColors.amber : GoColors.muted,
                      ),
                    ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: enabled || done ? null : GoColors.muted,
                    ),
                  ),
                  if (done && summary != null)
                    Text(
                      summary!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        color: GoColors.muted,
                      ),
                    ),
                ],
              ),
            ),
            if (done && onEdit != null)
              TextButton(onPressed: onEdit, child: Text(tr(context, 'Edit'))),
          ],
        ),
        if (!done && enabled) child,
      ],
    ),
  );
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    required this.preferred,
    required this.onTap,
  });
  final IconData icon;
  final String title, description;
  final bool preferred;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: preferred ? GoColors.amber : GoColors.border),
    ),
    child: InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Row(
          children: [
            Icon(icon, size: 28, color: GoColors.amber),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    description,
                    style: const TextStyle(
                      fontSize: 12,
                      color: GoColors.muted,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right, color: GoColors.muted),
          ],
        ),
      ),
    ),
  );
}
