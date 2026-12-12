import { z } from 'zod';

export const uuid = z.string().uuid();
export const modeSchema = z.enum(['desktop', 'cli']);
export const permissionSchema = z.enum(['default','acceptEdits','plan','auto','bypassPermissions']);
export const sessionSchema = z.object({
  permissionMode: permissionSchema.optional(), model: z.string().optional(), previousModel: z.string().optional(),
  id: uuid, title: z.string(), cwd: z.string(), mode: modeSchema,
  status: z.enum(['idle', 'running', 'error']), claudeSessionId: uuid.optional(),
  // False while the Claude session ID is only allocated and no transcript has been saved yet.
  claudeSessionConfirmed: z.boolean().optional(),
  // True while the title still follows the first user message (no explicit title given).
  autoTitle: z.boolean().optional(),
  // Set while a CLI runs: transcript size at launch, so its turns can be imported into the timeline afterwards.
  transcriptStarted: z.number().optional(),
  transcriptEnded: z.number().optional(),
  transcriptOffset: z.number().int().nonnegative().optional(),
  createdAt: z.string(), updatedAt: z.string(),
});
export type Session = z.infer<typeof sessionSchema>;
export type Mode = Session['mode'];
export interface BridgeEvent { seq: number; sessionId: string; type: string; payload: Record<string, unknown>; ts: string }
export const eventSchema = z.object({seq: z.number().int().positive(), sessionId: uuid,
  type: z.string(), payload: z.record(z.string(), z.unknown()), ts: z.string()});
export class BridgeError extends Error {
  constructor(public code: string, message: string, public statusCode = 400, public field?: string) { super(message); }
}
/** Shared by the Bridge and the Flutter app (apps/mobile/lib/models.dart). */
export const DEFAULT_MODEL = 'claude-sonnet-5-5';
export function object(value: unknown): Record<string, unknown> {
  return value !== null && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {};
}
