import { readFileSync, existsSync, mkdirSync, writeFileSync, renameSync, openSync, closeSync, fsyncSync, unlinkSync } from 'node:fs';
import { randomUUID } from 'node:crypto';
import { resolve, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { z } from 'zod';
import { BridgeError } from './types.js';
import { Redactor } from './security.js';

export const profileSchema = z.object({
  baseUrl: z.string().url().max(2048).refine(value => { const u = new URL(value); return ['https:', 'http:'].includes(u.protocol) && !u.username && !u.password && !u.search && !u.hash; }, 'Use an HTTP(S) base URL without credentials, query or fragment'),
  authType: z.enum(['api-key', 'bearer']), model: z.string().trim().min(1).max(200),
  claudeExecutable: z.string().trim().min(1).max(4096).optional(),
  permissionMode: z.enum(['default', 'acceptEdits']).default('default'),
}).strict();
export const configInputSchema = profileSchema.extend({credential: z.string().min(1).max(16384)}).strict();
export type Profile = z.infer<typeof profileSchema>;
export type ConfigInput = z.infer<typeof configInputSchema>;
export class ConfigManager {
  private profile: Profile;
  private credential?: string;
  readonly mcpPath: string;
  constructor(private stateDir: string, readonly redactor: Redactor, readonly env: NodeJS.ProcessEnv = process.env, mcpPath?: string) {
    this.mcpPath = mcpPath ? resolve(mcpPath) : fileURLToPath(new URL('../../phone-mcp/dist/index.js', import.meta.url));
    this.profile = this.withDefaultExecutable(profileSchema.parse(existsSync(this.path) ? JSON.parse(readFileSync(this.path, 'utf8')) : {
      baseUrl: 'https://api.anthropic.com', authType: 'api-key', model: 'claude-sonnet-4-6', permissionMode: 'default',
    }));
    for (const [key, value] of Object.entries(env)) if (/TOKEN|KEY|SECRET|PASSWORD|CREDENTIAL/i.test(key)) redactor.add(value);
  }
  private withDefaultExecutable(profile: Profile): Profile {
    // Managed APKs ship a native Linux CLI, not the SDK's optional bundled executable.
    // Keep its installation-provided default when clients update only model credentials.
    if (profile.claudeExecutable || !this.env.CLAUDE_EXECUTABLE) return profile;
    return profileSchema.parse({...profile, claudeExecutable: this.env.CLAUDE_EXECUTABLE});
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
    return this.publicProfile();
  }
  executionEnv(): Record<string, string> {
    if (!this.credential) throw new BridgeError('CONFIG_REQUIRED', 'Submit profile credentials before starting an executor', 409);
    const env: Record<string, string> = {};
    for (const [key, value] of Object.entries(this.env)) {
      if (value === undefined || /^ANTHROPIC_/i.test(key) || /^BRIDGE_/i.test(key) || /^CLAUDE_CODE_(USE_|.*(?:TOKEN|KEY|AUTH)|.*BYPASS|.*SKIP)/i.test(key) || key === 'CLAUDECODE') continue;
      env[key] = value;
    }
    env.ANTHROPIC_BASE_URL = this.profile.baseUrl;
    env[this.profile.authType === 'api-key' ? 'ANTHROPIC_API_KEY' : 'ANTHROPIC_AUTH_TOKEN'] = this.credential;
    return env;
  }
  sdkEnv(): Record<string, string | undefined> {
    // Explicit undefined values also clear keys if an SDK release merges process.env.
    const env: Record<string, string | undefined> = {...this.executionEnv()};
    for (const key of new Set([...Object.keys(process.env), ...Object.keys(this.env)])) {
      if (/^ANTHROPIC_/i.test(key) || /^BRIDGE_/i.test(key) || /^CLAUDE_CODE_(USE_|.*(?:TOKEN|KEY|AUTH)|.*BYPASS|.*SKIP)/i.test(key) || key === 'CLAUDECODE') env[key] = undefined;
    }
    return {...env, ANTHROPIC_BASE_URL: this.profile.baseUrl,
      [this.profile.authType === 'api-key' ? 'ANTHROPIC_API_KEY' : 'ANTHROPIC_AUTH_TOKEN']: this.credential};
  }
  phoneMcp(): {type: 'stdio'; command: string; args: string[]; env: Record<string, string>} {
    const env: Record<string, string> = {};
    for (const key of ['PHONE_RPC_URL', 'PHONE_RPC_TOKEN']) if (this.env[key]) env[key] = this.env[key]!;
    return {type: 'stdio', command: process.execPath, args: [this.mcpPath], env};
  }
}
