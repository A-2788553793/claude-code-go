import { readFileSync, existsSync, mkdirSync, writeFileSync, renameSync, openSync, closeSync, fsyncSync, unlinkSync } from 'node:fs';
import { randomUUID } from 'node:crypto';
import { resolve, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { z } from 'zod';
import { BridgeError, DEFAULT_MODEL, permissionSchema, type Session } from './types.js';
import { Diagnostics } from './diagnostics.js';
import { Redactor } from './security.js';
import type { ProtocolAdapter, AdapterOptions } from './protocol/index.js';

export const protocolSchema = z.enum(['anthropic', 'openai-chat', 'openai-responses']);
export type Protocol = z.infer<typeof protocolSchema>;
export const OFFICIAL_BASE_URL = 'https://api.anthropic.com';

/**
 * Relay documentation often gives `https://host/v1`; clients append `/v1/...` themselves,
 * so every protocol stores the address without a trailing `/v1` or `/`.
 */
export function normalizeBaseUrl(value: string): string {
  let url = value.trim();
  for (let previous = ''; previous !== url;) { previous = url; url = url.replace(/\/+$/, '').replace(/\/v1$/i, ''); }
  return url;
}
/** The upstream URL each protocol finally calls, shown as a preview in the app. */
export function requestUrl(baseUrl: string, protocol: Protocol): string {
  const path = protocol === 'openai-chat' ? '/v1/chat/completions' : protocol === 'openai-responses' ? '/v1/responses' : '/v1/messages';
  return normalizeBaseUrl(baseUrl) + path;
}

const baseUrlSchema = z.string().trim().max(2048).transform(normalizeBaseUrl).pipe(z.string().url().refine(value => {
  const u = new URL(value); return ['https:', 'http:'].includes(u.protocol) && !u.username && !u.password && !u.search && !u.hash;
}, 'Use an HTTP(S) base URL without credentials, query or fragment'));
const settingsShape = {
  baseUrl: baseUrlSchema,
  protocol: protocolSchema.default('anthropic'),
  authType: z.enum(['api-key', 'bearer']), model: z.string().trim().min(1).max(200),
  /** Background model for titles and summaries; empty means the main model. */
  smallModel: z.string().trim().max(200).optional().transform(value => value || undefined),
  claudeExecutable: z.string().trim().min(1).max(4096).optional(),
  permissionMode: permissionSchema.default('default'),
  localForward: z.boolean().default(true), confirmPhone: z.boolean().default(true),
};
/** OpenAI-compatible upstreams only accept Bearer credentials. */
const forceBearer = <T extends {protocol: Protocol; authType: 'api-key' | 'bearer'}>(value: T): T =>
  value.protocol === 'anthropic' ? value : {...value, authType: 'bearer'};
export const profileSchema = z.object(settingsShape).strict().transform(forceBearer);
export const configInputSchema = z.object({...settingsShape, credential: z.string().trim().min(1).max(16384)}).strict().transform(forceBearer);
export type Profile = z.output<typeof profileSchema>;
export type ConfigInput = z.input<typeof configInputSchema>;

/** Inherited variables that could redirect or re-authenticate the child CLI. */
export function isInheritedAuthKey(key: string): boolean {
  return /^ANTHROPIC_/i.test(key) || /^BRIDGE_/i.test(key) || /^CLAUDE_CODE_(USE_|.*(?:TOKEN|KEY|AUTH)|.*BYPASS|.*SKIP)/i.test(key) || key === 'CLAUDECODE';
}
export type AdapterStarter = (options: AdapterOptions) => Promise<ProtocolAdapter>;
const defaultStarter: AdapterStarter = async options => (await import('./protocol/index.js')).startProtocolAdapter(options);

export class ConfigManager {
  private profile: Profile;
  private credential?: string;
  private adapter?: ProtocolAdapter;
  private adapterStarting?: Promise<ProtocolAdapter>;
  readonly mcpPath: string;
  constructor(private stateDir: string, readonly redactor: Redactor, readonly env: NodeJS.ProcessEnv = process.env, mcpPath?: string,
    private startAdapter: AdapterStarter = defaultStarter) {
    this.mcpPath = mcpPath ? resolve(mcpPath) : fileURLToPath(new URL('../../phone-mcp/dist/index.js', import.meta.url));
    this.profile = this.withDefaultExecutable(profileSchema.parse(existsSync(this.path) ? JSON.parse(readFileSync(this.path, 'utf8')) : {
      baseUrl: OFFICIAL_BASE_URL, authType: 'api-key', model: DEFAULT_MODEL, permissionMode: 'default',
    }));
    for (const [key, value] of Object.entries(env)) if (/TOKEN|KEY|SECRET|PASSWORD|CREDENTIAL/i.test(key)) redactor.add(value);
  }
  private withDefaultExecutable(profile: Profile): Profile {
    // Managed APKs ship a native Linux CLI, not the SDK's optional bundled executable.
    // Keep its installation-provided default when clients update only model credentials.
    if (profile.claudeExecutable || !this.env.CLAUDE_EXECUTABLE) return profile;
    return {...profile, claudeExecutable: this.env.CLAUDE_EXECUTABLE};
  }
  private get path(): string { return join(this.stateDir, 'profile.json'); }
  publicProfile(): Profile { return {...this.profile}; }
  update(input: ConfigInput): Profile {
    const {credential, ...supplied} = configInputSchema.parse(input);
    const settings = this.withDefaultExecutable(supplied);
    this.redactor.add(credential);
    // Exclusive creation sets private permissions without the legacy path-based
    // chmod syscall. It also avoids reusing a stale or symlinked temporary file.
    const temp = this.path + '.' + randomUUID() + '.tmp';
    let created = false;
    try {
      mkdirSync(this.stateDir, {recursive: true, mode: 0o700});
      const fd = openSync(temp, 'wx', 0o600); created = true;
      try {writeFileSync(fd, JSON.stringify(settings) + '\n'); fsyncSync(fd);}
      finally {closeSync(fd);}
      renameSync(temp, this.path); created = false;
    } catch (error) {
      const code = (error as NodeJS.ErrnoException).code;
      const diagnostic = typeof code === 'string' && /^[A-Z][A-Z0-9_]{1,39}$/.test(code) ? code : 'UNKNOWN';
      // Only expose the errno: filesystem paths and submitted credentials are private.
      throw new BridgeError('CONFIG_WRITE_FAILED', 'Bridge profile could not be saved (' + diagnostic + ')', 500);
    } finally {if (created) {try {unlinkSync(temp);} catch { /* keep the original error */ }}}
    this.profile = settings; this.credential = credential;
    if (this.adapter) this.adapter.update(this.adapterOptions());
    return this.publicProfile();
  }
  readonly diagnostics = new Diagnostics();
  private adapterOptions(): Omit<AdapterOptions, 'fetch' | 'host'> {
    return {diagnostics: this.diagnostics, authType: this.profile.authType, protocol: this.profile.protocol, baseUrl: this.profile.baseUrl, credential: this.credential!};
  }
  /**
   * Starts (or reuses) the loopback protocol adapter that OpenAI-compatible profiles need.
   * Executors call this before building their environment.
   */
  async prepare(): Promise<void> {
    if (!this.credential) throw new BridgeError('CONFIG_REQUIRED', 'Submit profile credentials before starting an executor', 409);
    if (this.profile.protocol === 'anthropic' && !this.profile.localForward) return;
    if (this.adapter) { this.adapter.update(this.adapterOptions()); return; }
    this.adapterStarting ??= this.startAdapter(this.adapterOptions()).finally(() => { this.adapterStarting = undefined; });
    try { this.adapter = await this.adapterStarting; }
    catch (error) { throw new BridgeError('ADAPTER_FAILED', 'Local protocol adapter could not start: ' + (error instanceof Error ? error.message : String(error)), 500); }
    this.redactor.add(this.adapter.token);
    this.adapter.update(this.adapterOptions());
  }
  private sessionKeys = new Map<string,string>();
  revoke(id: string): void {
    this.adapter?.revoke?.(id);
    const key = this.sessionKeys.get(id);
    if (key) this.redactor.remove(key);
    this.sessionKeys.delete(id);
  }
  async close(): Promise<void> {
    const adapter = this.adapter ?? await this.adapterStarting?.catch(() => undefined);
    this.adapter = undefined;
    await adapter?.close();
  }
  /** Endpoint and credential the child CLI actually talks to. */
  private target(session?: Session): {baseUrl: string; key: 'ANTHROPIC_API_KEY' | 'ANTHROPIC_AUTH_TOKEN'; value: string} {
    if (!this.credential) throw new BridgeError('CONFIG_REQUIRED', 'Submit profile credentials before starting an executor', 409);
    if (this.profile.protocol === 'anthropic' && !this.profile.localForward) {
      return {baseUrl: this.profile.baseUrl, key: this.profile.authType === 'api-key' ? 'ANTHROPIC_API_KEY' : 'ANTHROPIC_AUTH_TOKEN', value: this.credential};
    }
    if (!this.adapter) throw new BridgeError('ADAPTER_FAILED', 'Local protocol adapter is not running', 500);
    let value = this.adapter.token;
    if (session && this.adapter.issue) {
      value = this.sessionKeys.get(session.id) ?? this.adapter.issue(session.id);
      this.sessionKeys.set(session.id,value);
      this.redactor.add(value);
    }
    return {baseUrl: this.adapter.url, key:'ANTHROPIC_API_KEY',value};
  }
  /** Model routing: relays often serve one model, so the CLI's Haiku/Sonnet/Opus aliases follow the profile. */
  private modelEnv(model = this.profile.model): Record<string, string> {
    const {smallModel, baseUrl, protocol} = this.profile;
    const official = protocol === 'anthropic' && baseUrl === OFFICIAL_BASE_URL;
    if (official && !smallModel) return {};
    const small = smallModel ?? model;
    return {
      ANTHROPIC_SMALL_FAST_MODEL: small, ANTHROPIC_DEFAULT_HAIKU_MODEL: small,
      ...(official ? {} : {ANTHROPIC_DEFAULT_SONNET_MODEL: model, ANTHROPIC_DEFAULT_OPUS_MODEL: model}),
    };
  }
  executionEnv(session?: Session): Record<string, string> {
    const target = this.target(session);
    const env: Record<string, string> = {};
    for (const [key, value] of Object.entries(this.env)) if (value !== undefined && !isInheritedAuthKey(key)) env[key] = value;
    return {...env, ...this.modelEnv(session?.model), ANTHROPIC_BASE_URL: target.baseUrl, [target.key]: target.value};
  }
  sdkEnv(session?: Session): Record<string, string | undefined> {
    // Explicit undefined values also clear keys if an SDK release merges process.env.
    const cleared: Record<string, undefined> = {};
    for (const key of new Set([...Object.keys(process.env), ...Object.keys(this.env)])) if (isInheritedAuthKey(key)) cleared[key] = undefined;
    return {...cleared, ...this.executionEnv(session)};
  }
  /** The phone MCP server is registered only when the Android RPC channel exists. */
  phoneMcp(): {type: 'stdio'; command: string; args: string[]; env: Record<string, string>} | undefined {
    if (!this.env.PHONE_RPC_TOKEN || !this.env.PHONE_RPC_URL || !existsSync(this.mcpPath)) return undefined;
    const env: Record<string, string> = {};
    for (const key of ['PHONE_RPC_URL', 'PHONE_RPC_TOKEN']) if (this.env[key]) env[key] = this.env[key]!;
    return {type: 'stdio', command: process.execPath, args: [this.mcpPath], env};
  }
  /**
   * Pre-answers the CLI's first-run prompts (theme, onboarding, custom key approval, folder trust)
   * so a fresh phone install opens straight into Claude Code. Only touches an isolated
   * CLAUDE_CONFIG_DIR, never the user's global ~/.claude.json, and keeps existing values.
   */
  seedCliConfig(cwd: string, env: Record<string, string>): void {
    const dir = this.env.CLAUDE_CONFIG_DIR;
    if (!dir) return;
    const path = join(dir, '.claude.json');
    let current: Record<string, unknown> = {};
    try { const parsed: unknown = JSON.parse(readFileSync(path, 'utf8')); if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) current = parsed as Record<string, unknown>; }
    catch (error) { if ((error as NodeJS.ErrnoException).code !== 'ENOENT' && existsSync(path)) return; }
    const object = (value: unknown) => value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {};
    const next: Record<string, unknown> = {...current, theme: current.theme ?? 'dark', hasCompletedOnboarding: true};
    const key = env.ANTHROPIC_API_KEY;
    if (key) {
      const responses = object(current.customApiKeyResponses), suffix = key.slice(-20);
      const approved = Array.isArray(responses.approved) ? responses.approved.filter((v): v is string => typeof v === 'string' && v !== suffix) : [];
      const rejected = Array.isArray(responses.rejected) ? responses.rejected.filter(v => v !== suffix) : [];
      next.customApiKeyResponses = {...responses, approved: [...approved.slice(-9), suffix], rejected};
    }
    const projects = object(current.projects);
    next.projects = {...projects, [cwd]: {...object(projects[cwd]), hasTrustDialogAccepted: true, hasCompletedProjectOnboarding: true}};
    if (JSON.stringify(next) === JSON.stringify(current)) return;
    try {
      mkdirSync(dir, {recursive: true, mode: 0o700});
      const temp = path + '.' + randomUUID() + '.tmp';
      writeFileSync(temp, JSON.stringify(next, null, 2) + '\n', {mode: 0o600, flag: 'wx'});
      renameSync(temp, path);
    } catch { /* first-run prompts remain answerable in the terminal */ }
  }
}
