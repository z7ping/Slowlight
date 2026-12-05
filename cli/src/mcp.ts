import { McpServer, type CallToolResult } from '@modelcontextprotocol/server';
import { serveStdio } from '@modelcontextprotocol/server/stdio';
import * as z from 'zod/v4';
import { requestIdPattern, SlowlightApi, SlowlightError } from './api.js';
import { additionalMcpRoutes, stagedRecordMcpRoutes, mcpRouteDefinition, mcpRequest } from './mcp_routes.js';

const noArguments = z.strictObject({});
const positiveId = z.int().positive();
const requestId = z.string().regex(requestIdPattern);
const tasksOutput = z.object({
  tasks: z.array(z.object({
    id: positiveId,
    title: z.string(),
    is_completed: z.boolean(),
    due_date: z.string().nullable(),
  })),
});
const reviewOutput = z.object({
  facts: z.looseObject({
    task_created: z.int(),
    task_completed: z.int(),
    habit_checked: z.int(),
    habit_total: z.int(),
    focus_minutes: z.int(),
  }),
  patterns: z.looseObject({ task_delta: z.int(), habit_delta: z.int(), focus_delta: z.int() }),
  questions: z.array(z.looseObject({ content: z.string() })).nullable(),
});
const inboxOutput = z.object({
  id: positiveId,
  title: z.string(),
  request_id: requestId,
  status: z.enum(['created', 'replayed']),
});

async function toolResult(
  action: () => Promise<NonNullable<CallToolResult['structuredContent']>>,
  id?: string,
): Promise<CallToolResult> {
  try {
    const result = await action();
    return { content: [{ type: 'text', text: JSON.stringify(result) }], structuredContent: result };
  } catch (error) {
    const known = error instanceof SlowlightError;
    const result = {
      code: known ? error.code : 'invalid_response',
      message: known ? error.message : '无法读取 Slowlight 返回的数据。',
      ...(known && error.httpStatus !== undefined ? { http_status: error.httpStatus } : {}),
      ...(known && error.date !== undefined ? { date: error.date } : {}),
      ...(id !== undefined ? { request_id: id } : {}),
    };
    return { isError: true, content: [{ type: 'text', text: JSON.stringify(result) }], structuredContent: result };
  }
}

export function serveMcp(version: string): void {
  const api = new SlowlightApi(process.env, 'integration');
  const handle = serveStdio(() => {
    const server = new McpServer({ name: 'slowlight', version });
    const readOnly = { readOnlyHint: true, openWorldHint: false };
    server.registerTool('get_today_tasks', {
      description: '读取 Slowlight 今日任务，含无日期和逾期未完成项。按账号时区计算。',
      inputSchema: noArguments,
      outputSchema: tasksOutput,
      annotations: readOnly,
    }, (_, context) => toolResult(async () => {
      const tasks = await api.todayTasks(context.mcpReq.signal);
      return tasksOutput.parse({
        tasks: tasks.map(({ id, title, is_completed, due_date }) => ({ id, title, is_completed, due_date: due_date ?? null })),
      });
    }));
    server.registerTool('get_today_review', {
      description: '读取 Slowlight 今日回顾的事实、变化和问题。',
      inputSchema: noArguments,
      outputSchema: reviewOutput,
      annotations: readOnly,
    }, (_, context) => toolResult(async () => reviewOutput.parse(await api.todayReview(context.mcpReq.signal))));
    server.registerTool('add_to_inbox', {
      description: '按用户要求向 Slowlight 收集箱提交一条任务。新提交使用新的 UUID。结果未知时必须在 7 天内沿用原 UUID 和原标题重试。',
      inputSchema: z.strictObject({
        title: z.string().trim().refine(
          value => value.length > 0 && [...value].length <= 500 && !value.includes('\0'),
          '标题须为 1 至 500 个字符且不能包含空字符。',
        ),
        request_id: requestId,
      }),
      outputSchema: inboxOutput,
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
    }, ({ title, request_id: id }, context) => toolResult(
      async () => inboxOutput.parse(await api.addToInbox(title, id, context.mcpReq.signal)),
      id,
    ));
    for (const route of process.env.SLOWLIGHT_RECORDS_PREVIEW === '1'
      ? [...additionalMcpRoutes, ...stagedRecordMcpRoutes] : additionalMcpRoutes) {
      const { name, ...definition } = mcpRouteDefinition(route);
      server.registerTool(name, definition, (args, context) => toolResult(async () => {
        const { path, body } = mcpRequest(route, args as Record<string, unknown>);
        const result = await api.callRoute(route.method, path, body, false, 8000, context.mcpReq.signal);
        const parsed = definition.outputSchema.safeParse(result);
        if (!parsed.success) {
          if (route.method !== 'GET') {
            throw new SlowlightError('写入回执格式不符，结果未确认；先查询核对，不要盲目重试。', 'write_unconfirmed', result.status);
          }
          throw new SlowlightError('服务端响应不符合业务契约。', 'invalid_response', result.status);
        }
        if (route.mcpScope === 'mcp:records:ingest') {
          const input = args as Record<string, unknown>;
          const expected = (input.body ?? input.query) as Record<string, unknown>;
          const receipt = parsed.data.body as { source_id?: number; external_id?: string; kind?: string; status?: string; deleted?: boolean };
          if (receipt.source_id !== input.id || receipt.external_id !== expected.external_id ||
              (route.method === 'PUT' && (receipt.kind !== expected.kind || receipt.deleted ||
                !['created','updated','unchanged'].includes(receipt.status ?? ''))) ||
              (route.method === 'GET' && !['found','deleted'].includes(receipt.status ?? ''))) {
            throw new SlowlightError('来源回执身份不符，先核对原记录。', route.method === 'GET' ? 'invalid_response' : 'write_unconfirmed', result.status);
          }
        }
        return parsed.data;
      }));
    }
    return server;
  }, { onerror: () => console.error('Slowlight MCP 传输错误。') });

  const close = () => {
    void handle.close().catch(() => {
      console.error('Slowlight MCP 关闭失败。');
      process.exitCode = 1;
    });
  };
  process.once('SIGINT', close);
  process.once('SIGTERM', close);
}
