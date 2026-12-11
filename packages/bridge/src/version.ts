// Keep in sync with the root package.json version; test/bridge.test.ts asserts it.
// A literal (instead of importing package.json) survives both tsc and the esbuild runtime bundle.
export const BRIDGE_VERSION = '0.2.1';
