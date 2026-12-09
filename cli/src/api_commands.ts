import { readFileSync } from 'node:fs';
import { randomUUID } from 'node:crypto';
import { requestIdPattern } from './api.js';
import type { Command } from 'commander';
import { cliApi } from './cli_session.js';
import { apiRoutes, routeCommand, routePath, type ApiRoute } from './routes.js';

type Options = {
  query?: string[];
  queryFile?: string;
  bodyFile?: string;
  confirm?: boolean;
  timeout?: string;
  requestId?: string;
};

function collect(value: string, previous: string[]): string[] {
  return [...previous, value];
}

function readObject(file: string): Record<string, unknown> {
  let value: unknown;
  try {
    value = JSON.parse(readFileSync(file === '-' ? 0 : file, 'utf8'));
  } catch {
    throw new Error('无法读取 JSON 对象，请检查输入文件。');
  }
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    throw new Error('请求参数必须为 JSON 对象。');
  }
  return value as Record<string, unknown>;
}

function queryString(options: Options): string {
  const query = new URLSearchParams();
  const append = (key: string, value: unknown) => {
    if (!key || !['string', 'number', 'boolean'].includes(typeof value)) {
      throw new Error('查询参数必须为字符串、数字或布尔值。');
    }
    query.append(key, String(value));
  };
  if (options.queryFile) {
    for (const [key, value] of Object.entries(readObject(options.queryFile))) {
      for (const item of Array.isArray(value) ? value : [value]) append(key, item);
    }
  }
  for (const item of options.query ?? []) {
    const separator = item.indexOf('=');
    if (separator < 1) throw new Error('查询参数格式为 key=value。');
    append(item.slice(0, separator), item.slice(separator + 1));
  }
  const encoded = query.toString();
  return encoded ? '?' + encoded : '';
}

// Keep the account CLI on the same guarded business transitions as MCP.
// Other HTTP fields remain pass-through for compatibility.
function guardBusinessWrite(method: string, path: string, body: Record<string, unknown> | undefined): void {
  const data = body ?? {};
  if ((method === 'POST' && path === '/api/tasks') || (method === 'PUT' && path === '/api/tasks/:id')) {
    if ('is_cancelled' in data) throw new Error('任务取消状态须通过 tasks patch-cancellation 修改。');
    if ('is_completed' in data || 'completed_at' in data) throw new Error('任务完成状态须通过 tasks patch-complete 修改。');
  }
  if (path === '/api/tasks/:id/cancellation' &&
      (typeof data.is_cancelled !== 'boolean' || typeof data.expected_updated_at !== 'string')) {
    throw new Error('任务取消或恢复须提供目标状态和原更新时间。');
  }
  if (path === '/api/tasks/:id/complete') {
    if (typeof data.is_completed !== 'boolean' || typeof data.expected_completed !== 'boolean' ||
        data.is_completed === data.expected_completed ||
        (data.expected_completed && typeof data.expected_completed_at !== 'string')) {
      throw new Error('任务完成变更须提供目标状态、原状态及撤销时的原完成时间。');
    }
  }
  if (method === 'POST' && path === '/api/habits/:id/checkin') {
    const key = data.client_key;
    if (typeof key !== 'string' || key !== key.trim() || key.includes('\0') ||
        Buffer.byteLength(key) < 16 || Buffer.byteLength(key) > 64) {
      throw new Error('打卡须提供稳定 client_key（16–64 字节）。');
    }
  }
  if (path === '/api/sessions/start' && data.require_inactive !== true) {
    throw new Error('开始专注须明确设置 require_inactive=true。');
  }
  if (['/api/sessions/end', '/api/sessions/pause', '/api/sessions/resume'].includes(path)) {
    if (typeof data.session_id !== 'number' || !Number.isSafeInteger(data.session_id) || data.session_id <= 0 ||
        typeof data.expected_revision !== 'number' || !Number.isSafeInteger(data.expected_revision) || data.expected_revision < 0) {
      throw new Error('会话变更须提供会话 ID 和预期 revision。');
    }
  }
}

export function registerApiCommands(program: Command, routes: readonly ApiRoute[] = apiRoutes): void {
  const api = program.command('api').description('完整服务端 API 命令');
  api.command('list')
    .description('列出当前版本所有路由、命令及授权方式')
    .option('--json', '输出 JSON')
    .action(({ json }: { json?: boolean }) => {
      const items = routes.map(route => {
        const { group, action, params } = routeCommand(route);
        return {
          ...route,
          command: ['api', group, action, ...params.map(p => '<' + p + '>')].join(' '),
        };
      });
      console.log(json ? JSON.stringify(items) : items.map(item =>
        item.command + '  ' + item.method + ' ' + item.path + '  [' + item.auth + ']'
      ).join('\n'));
    });

  const groups = new Map<string, Command>();
  for (const route of routes) {
    const { group, action, params } = routeCommand(route);
    let resource = groups.get(group);
    if (!resource) {
      resource = api.command(group).description(group + ' API');
      groups.set(group, resource);
    }
    const callback = route.path === '/api/auth/github/callback';
    const inboxCreate = route.method === 'POST' && route.path === '/api/inbox';
    const command = resource.command(action)
      .description(route.method + ' ' + route.path + ' [' + (route.mcpScope ? 'session or integration: ' + route.mcpScope : route.auth) + ']')
      .option('--query <key=value>', '查询参数（可重复；敏感参数使用文件）', collect, [])
      .option('--query-file <file>', '查询参数 JSON 对象；- 表示标准输入')
      .option('--timeout <seconds>', '请求超时秒数（1–600，默认 8）', '8')
      .option('--json', '输出 JSON（默认）');
    if (route.method === 'POST' && route.path === '/api/daily-knowledge') {
      command.addHelpText('after', '\n同一天可推送多篇。external_id 必须为每篇知识独立稳定的来源 ID（不要只用日期）；原请求重试沿用原 ID 和完整内容，409 时先核对身份，不自动改 ID 或覆盖。');
    }
    if (inboxCreate) command.option('--request-id <uuid>', '集成收集箱写入的稳定请求 ID');
    if (route.method !== 'GET') {
      command.option('--body-file <file>', '请求体 JSON 对象；- 表示标准输入');
    }
    if (route.method !== 'GET' || callback) {
      command.option('--confirm', '明确确认执行此操作');
    }
    for (const param of params) command.argument('<' + param + '>');
    command.action(async (...args: unknown[]) => {
      const values = args.slice(0, params.length) as string[];
      const options = args[params.length] as Options;
      if ((route.method !== 'GET' || callback) && !options.confirm) {
        throw new Error('此操作需要 --confirm；请核对目标和参数。');
      }
      if (options.bodyFile === '-' && options.queryFile === '-') {
        throw new Error('请求体和查询参数不能同时读取标准输入。');
      }
      if (callback && options.query?.length) {
        throw new Error('OAuth 回调的敏感参数必须使用 --query-file，勿放在命令行。');
      }
      const timeout = Number(options.timeout ?? '8');
      if (!Number.isInteger(timeout) || timeout < 1 || timeout > 600) {
        throw new Error('请求超时必须为 1 至 600 秒的整数。');
      }
      const path = routePath(route, values) + queryString(options);
      const mode = route.auth;
      if (mode === 'session' && process.env.SLOWLIGHT_TOKEN?.trim().startsWith('sl_int_') &&
          !process.env.SLOWLIGHT_SESSION_TOKEN?.trim()) {
        throw new Error('此接口仅允许账户会话。请清除 SLOWLIGHT_TOKEN 后使用登录会话，或显式设置 SLOWLIGHT_SESSION_TOKEN。');
      }
      const body = options.bodyFile ? readObject(options.bodyFile) : undefined;
      guardBusinessWrite(route.method, route.path, body);
      const client = await cliApi(process.env, mode);
      if (inboxCreate && client.usesIntegrationToken) {
        if (options.query?.length || options.queryFile || !body || Object.keys(body).some(key => key !== 'title') ||
            typeof body.title !== 'string' || !body.title.trim() || [...body.title.trim()].length > 500 || body.title.includes('\0')) {
          throw new Error('集成收集箱写入只接受有效 title，不接受查询参数或其他字段。');
        }
        if (options.requestId !== undefined && !requestIdPattern.test(options.requestId)) {
          throw new Error('请求 ID 必须为 UUID。');
        }
        const receipt = await client.addToInbox(body.title.trim(), (options.requestId ?? randomUUID()).toLowerCase(), undefined, timeout * 1000);
        console.log(JSON.stringify({ status: 201, body: receipt }));
        return;
      }
      if (options.requestId !== undefined) throw new Error('--request-id 仅用于集成令牌收集箱写入。');
      const result = await client.callRoute(route.method, path, body, callback, timeout * 1000);
      console.log(JSON.stringify(result));
    });
  }
}
