import { z } from 'zod';

export const uuid = z.string().uuid();
export const modeSchema = z.enum(['desktop', 'cli']);
export const sessionSchema = z.object({
  id: uuid, title: z.string(), cwd: z.string(), mode: modeSchema,
  status: z.enum(['idle', 'running', 'error']), claudeSessionId: uuid.optional(),
  createdAt: z.string(), updatedAt: z.string(),
});
export type Session = z.infer<typeof sessionSchema>;
export type Mode = Session['mode'];
export interface BridgeEvent { seq: number; sessionId: string; type: string; payload: Record<string, unknown>; ts: string }
export const eventSchema = z.object({seq: z.number().int().positive(), sessionId: uuid,
  type: z.string(), payload: z.record(z.string(), z.unknown()), ts: z.string()});
export class BridgeError extends Error {
  constructor(public code: string, message: string, public statusCode = 400) { super(message); }
}
export function object(value: unknown): Record<string, unknown> {
  return value !== null && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {};
}
