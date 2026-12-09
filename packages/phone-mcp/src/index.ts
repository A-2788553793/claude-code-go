#!/usr/bin/env node
import { Server } from '@modelcontextprotocol/sdk/server/index.js';
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js';
import { CallToolRequestSchema, ListToolsRequestSchema } from '@modelcontextprotocol/sdk/types.js';
import { zodToJsonSchema } from 'zod-to-json-schema';
import { PhoneClient, PhoneRpcError } from './client.js';
import { phoneTools, mcpResult, type ToolName } from './tools.js';

const client = new PhoneClient({url:process.env.PHONE_RPC_URL ?? 'http://127.0.0.1:8766/rpc',token:process.env.PHONE_RPC_TOKEN ?? '',taskId:process.env.PHONE_TASK_ID});
const server = new Server({name:'claude-code-go-phone',version:'0.1.0'},{capabilities:{tools:{}}});
server.setRequestHandler(ListToolsRequestSchema, async () => ({tools:Object.entries(phoneTools).map(([name, tool])=>({name,description:tool.description,inputSchema:zodToJsonSchema(tool.schema, {target:'jsonSchema7'}) as {type:'object'}}))}));
server.setRequestHandler(CallToolRequestSchema, async (request,extra) => {
  if (!Object.hasOwn(phoneTools,request.params.name)) return {isError:true,content:[{type:'text',text:'Unknown phone tool'}]};
  const name = request.params.name as ToolName;
  const parsed = phoneTools[name].schema.safeParse(request.params.arguments ?? {});
  if (!parsed.success) return {isError:true,content:[{type:'text',text:JSON.stringify({code:'INVALID_ARGUMENTS',issues:parsed.error.issues})}]};
  try { return mcpResult(await client.call(name,parsed.data,extra.signal)); }
  catch(error) { return {isError:true,content:[{type:'text',text:JSON.stringify({code:error instanceof PhoneRpcError?error.code:'PHONE_ERROR',message:error instanceof Error?error.message:'Phone RPC failed',outcomeUnknown:error instanceof PhoneRpcError && error.outcomeUnknown})}]}; }
});
await server.connect(new StdioServerTransport());
process.once('SIGTERM',()=>{ void server.close(); });
