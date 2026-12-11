# xterm 4.0.0 patches

This directory contains the runtime source and MIT license from [xterm 4.0.0](https://pub.dev/packages/xterm/versions/4.0.0). The mobile app uses this copy via a path override.

1. **Keep private CSI commands out of SGR.** `lib/src/core/escape/parser.dart` ignores `CSI … m` commands with a private prefix. The Claude Code CLI emits `ESC [ > 4 m` (also defined with modes such as `ESC [ > 4 ; 2 m` for xterm's `modifyOtherKeys`). These commands must not underline or dim subsequent text. Ordinary SGR such as `ESC [ 4 m` still underlines text.
2. **Use normal software keyboard input.** `lib/src/terminal_view.dart` and `lib/src/ui/custom_text_edit.dart` pass `enableSuggestions` and `enableIMEPersonalizedLearning` through to Flutter, both defaulting to `true`. The mobile terminal already requests `TextInputType.text`. Autocorrect stays disabled so the keyboard does not automatically rewrite commands. This does not affect password and API-key fields elsewhere in the app.

Regression tests live in the app's `test/xterm_regression_test.dart`. When upgrading xterm, check whether upstream addresses these behaviors before reapplying the patches.
