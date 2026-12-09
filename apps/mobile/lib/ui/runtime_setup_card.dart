// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../localization.dart';
import '../theme.dart';
import '../workspace_controller.dart';

/// One action installs the offline APK payload and starts the authenticated bridge.
class RuntimeSetupCard extends StatelessWidget {
  const RuntimeSetupCard({
    super.key,
    required this.controller,
    this.onInstall,
    this.onModelSettings,
  });
  final WorkspaceController controller;
  final Future<void> Function()? onInstall;
  final VoidCallback? onModelSettings;

  String _size(int bytes) =>
      '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final status = c.bootstrap;
    final phase = switch (status.state) {
      'checking' => 'Checking storage and package',
      'extracting' => 'Extracting built-in runtime',
      'verifying' => 'Verifying installed files',
      'ready' =>
        c.managedStarting
            ? 'Starting and checking bridge health'
            : c.runtime['healthy'] == true
            ? 'Runtime ready'
            : 'Built-in runtime installed',
      'cancelled' => 'Installation cancelled',
      'error' => 'Installation failed',
      _ => 'Built-in runtime is ready to install',
    };
    return Card(
      key: const ValueKey('runtime-setup-card'),
      margin: const EdgeInsets.symmetric(vertical: 12),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr(context, 'Run independently on your phone'),
              style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              tr(
                context,
                'Install the runtime included in this app. No terminal, separate download or manual tokens required.',
              ),
              style: const TextStyle(color: GoColors.muted, height: 1.5),
            ),
            const SizedBox(height: 16),
            Text(
              tr(context, phase),
              key: const ValueKey('bootstrap-phase'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            if (status.installedVersion != null)
              Text(
                tr(context, 'Installed version: {version}', {
                  'version': status.installedVersion!,
                }),
              ),
            if (status.installing) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(value: status.progress),
              if (status.progress != null)
                Text(
                  tr(context, 'Current phase: {percent}%', {
                    'percent': (status.progress! * 100).round(),
                  }),
                ),
            ],
            if (c.managedStarting && status.ready) ...[
              const SizedBox(height: 10),
              const LinearProgressIndicator(),
            ],
            if (status.totalBytes > 0)
              Text(
                tr(context, 'Processed: {done} / {total}', {
                  'done': _size(status.bytes),
                  'total': _size(status.totalBytes),
                }),
              ),
            if (status.requiredBytes != null)
              Text(
                tr(context, 'Required storage: {size}', {
                  'size': _size(status.requiredBytes!),
                }),
              ),
            if (status.availableBytes != null)
              Text(
                tr(context, 'Available storage: {size}', {
                  'size': _size(status.availableBytes!),
                }),
              ),
            if (status.requiredBytes == null && !status.ready)
              Text(
                tr(
                  context,
                  'Storage requirements are checked before extraction.',
                ),
                style: const TextStyle(color: GoColors.muted, fontSize: 12),
              ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  key: const ValueKey('install-and-start'),
                  onPressed: c.managedBusy || c.busy || c.connected
                      ? null
                      : onInstall ?? c.installAndStartManagedRuntime,
                  icon: Icon(
                    status.ready ? Icons.play_arrow : Icons.install_mobile,
                  ),
                  label: Text(
                    tr(
                      context,
                      c.managedBusy
                          ? 'Setting up…'
                          : status.ready
                          ? 'Start built-in runtime'
                          : (status.state == 'error' ||
                                status.state == 'cancelled')
                          ? 'Retry installation'
                          : 'Install and start',
                    ),
                  ),
                ),
                if (c.managedBusy && status.installing)
                  OutlinedButton(
                    key: const ValueKey('cancel-runtime-install'),
                    onPressed: c.cancellingInstall
                        ? null
                        : c.cancelRuntimeInstall,
                    child: Text(
                      tr(
                        context,
                        c.cancellingInstall
                            ? 'Cancelling…'
                            : 'Cancel installation',
                      ),
                    ),
                  ),
                if (onModelSettings != null)
                  TextButton(
                    onPressed: onModelSettings,
                    child: Text(tr(context, 'Model settings')),
                  ),
              ],
            ),
            if (c.profile.managedRuntime)
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                key: const ValueKey('runtime-auto-start'),
                title: Text(tr(context, 'Start automatically when app opens')),
                value: c.profile.autoStartRuntime,
                onChanged: c.managedBusy ? null : c.setAutoStartRuntime,
              ),
            if (c.managedDiagnostic != null || status.errorCode != null)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(tr(context, 'Runtime diagnostics')),
                children: [
                  SelectableText(c.managedDiagnostic ?? status.errorCode!),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
