import type { Options } from '@anthropic-ai/claude-agent-sdk';
import { BridgeError } from './types.js';

export interface SdkQuery extends AsyncIterable<unknown> { supportedCommands?(): Promise<import("@anthropic-ai/claude-agent-sdk").SlashCommand[]>; setModel?(model: string): Promise<void>; setPermissionMode?(mode: NonNullable<import('./types.js').Session['permissionMode']>): Promise<unknown>; interrupt(): Promise<unknown>; close(): void }
export type QueryFactory = (params: {prompt: string; options: Options}) => SdkQuery | Promise<SdkQuery>;
export const officialQuery: QueryFactory = async params => { const sdk = await import('@anthropic-ai/claude-agent-sdk'); return sdk.query(params); };
export interface PtyProcess {
  write(data: string): void; resize(cols: number, rows: number): void; kill(signal?: string): void;
  onData(handler: (data: string) => void): {dispose(): void};
  onExit(handler: (event: {exitCode: number; signal?: number}) => void): {dispose(): void};
}
export interface PtySpawnOptions {cwd: string; env: Record<string, string>; cols: number; rows: number; name: string}
export type PtyFactory = (file: string, args: string[], options: PtySpawnOptions) => PtyProcess | Promise<PtyProcess>;
export async function loadPty(): Promise<PtyFactory> {
  try { const name: string = 'node-pty'; const module = await import(name) as {spawn: (file: string, args: string[], options: PtySpawnOptions) => PtyProcess}; return (file, args, options) => module.spawn(file, args, options); }
  catch { throw new BridgeError('PTY_UNAVAILABLE', 'Optional node-pty is not installed or its native module could not load', 503); }
}
