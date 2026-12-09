import 'dart:async';

// Flutter 3.35 compatibility: retain the pre-extraction Material entrypoint.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'localization.dart';

import 'native_gateway.dart';
import 'storage.dart';
import 'theme.dart';
import 'ui/workspace_screen.dart';
import 'workspace_controller.dart';

final workspaceProvider = Provider<WorkspaceController>((ref) {
  final controller = WorkspaceController(
    store: DeviceProfileStore(),
    native: AndroidNativeGateway(),
  );
  ref.onDispose(controller.dispose);
  unawaited(controller.initialize());
  return controller;
});

class ClaudeCodeGoApp extends StatelessWidget {
  const ClaudeCodeGoApp({super.key, this.controller});

  /// Injection keeps smoke tests independent of channels, preferences and network.
  final WorkspaceController? controller;
  @override
  Widget build(BuildContext context) {
    if (controller != null) return _app(controller!);
    return Consumer(
      builder: (context, ref, _) => _app(ref.watch(workspaceProvider)),
    );
  }

  Widget _app(WorkspaceController workspace) {
    return ListenableBuilder(
      listenable: workspace,
      builder: (context, _) => MaterialApp(
        title: 'Claude Code Go',
        debugShowCheckedModeBanner: false,
        locale: appLocale(workspace.languageCode),
        supportedLocales: supportedAppLocales,
        // Flutter 3.35 compatibility: the replacement material_ui package is
        // available only after the Material extraction in newer Flutter SDKs.
        // ignore: deprecated_member_use
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildGoTheme(),
        themeMode: ThemeMode.dark,
        home: workspace.initialized
            ? WorkspaceScreen(controller: workspace)
            : const Scaffold(body: Center(child: CircularProgressIndicator())),
      ),
    );
  }
}
