import { z } from 'zod';
import type { PhoneReply } from './client.js';

const coordinate = z.number().int().min(0).max(32767);
export const phoneTools = {
  phone_capabilities: { description: 'Read actual Android accessibility, screenshot, Shizuku and root availability.', schema: z.object({}) },
  phone_ui_tree: { description: 'Observe Android accessibility nodes. Use generation-bound nodeId for subsequent actions; refresh after navigation.', schema: z.object({}) },
  phone_screenshot: { description: 'Capture current screen and return a PNG image. Protected windows may be unavailable.', schema: z.object({}) },
  phone_app_list: { description: 'List launchable applications visible to Android PackageManager.', schema: z.object({query:z.string().max(200).optional()}) },
  phone_tap: { description: 'Tap a node from the latest tree, or screenshot pixel coordinates. Never retry an unknown action without observing.', schema: z.object({nodeId:z.string().max(200).optional(),x:coordinate.optional(),y:coordinate.optional()}).refine(p=>Boolean(p.nodeId) !== (p.x !== undefined && p.y !== undefined), 'Provide nodeId or x/y exclusively') },
  phone_swipe: { description: 'Perform one accessibility gesture in current screen pixels.', schema: z.object({x1:coordinate,y1:coordinate,x2:coordinate,y2:coordinate,durationMs:z.number().int().min(100).max(2000).default(400)}) },
  phone_input: { description: 'Set text on an editable node, or focused input. Not keyboard-event injection.', schema: z.object({nodeId:z.string().max(200).optional(),text:z.string().max(16000)}) },
  phone_key: { description: 'Perform one Android global navigation action.', schema: z.object({key:z.enum(['back','home','recents','notifications'])}) },
  phone_open_app: { description: 'Open a launchable installed Android package using a system intent.', schema: z.object({packageName:z.string().regex(/^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)+$/).max(240)}) },
  phone_shell: { description: 'Run a bounded noninteractive Android command through a separately enabled Shizuku or Root service. Outcome unknown is never retried.', schema: z.object({command:z.string().min(1).max(2048),channel:z.enum(['shizuku','root']),timeoutMs:z.number().int().min(100).max(60000).default(30000)}) },
} as const;
export type ToolName = keyof typeof phoneTools;
export function mcpResult(reply: PhoneReply) {
  if (!reply.ok) return {isError:true,content:[{type:'text' as const,text:JSON.stringify({error:reply.error ?? {code:'NATIVE_ERROR',message:'Native action failed'},channel:reply.channel,taskId:reply.taskId,callId:reply.callId})}]};
  const result = reply.result ?? {};
  if (typeof result.base64 === 'string') {
    if (result.mimeType !== 'image/png' || !/^[A-Za-z0-9+/]*={0,2}$/.test(result.base64) || result.base64.length < 4) {
      return {isError:true,content:[{type:'text' as const,text:'Invalid native screenshot encoding'}]};
    }
    return {content:[{type:'image' as const,data:result.base64,mimeType:'image/png'},{type:'text' as const,text:JSON.stringify({channel:reply.channel,taskId:reply.taskId,callId:reply.callId,width:result.width,height:result.height})}]};
  }
  return {content:[{type:'text' as const,text:JSON.stringify({channel:reply.channel,taskId:reply.taskId,callId:reply.callId,...result})}]};
}
