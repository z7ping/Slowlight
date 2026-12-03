import { readFileSync } from 'node:fs';
import type { Command } from 'commander';
import { SlowlightApi } from './api.js';
import { apiRoutes, routeCommand, routePath } from './routes.js';

type Options = {
  query?: string[];
  queryFile?: string;
  bodyFile?: string;
  confirm?: boolean;
  timeout?: string;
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

export function registerApiCommands(program: Command): void {
  const api = program.command('api').description('完整服务端 API 命令');
  api.command('list')
    .description('列出当前版本所有路由、命令及授权方式')
    .option('--json', '输出 JSON')
    .action(({ json }: { json?: boolean }) => {
      const items = apiRoutes.map(route => {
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
  for (const route of apiRoutes) {
    const { group, action, params } = routeCommand(route);
    let resource = groups.get(group);
    if (!resource) {
      resource = api.command(group).description(group + ' API');
      groups.set(group, resource);
    }
    const callback = route.path === '/api/auth/github/callback';
    const sessionInbox = route.method === 'POST' && route.path === '/api/inbox';
    const command = resource.command(action)
      .description(route.method + ' ' + route.path + ' [' + (sessionInbox ? 'session; integration: inbox add' : route.mcpScope?.startsWith('mcp:') ? 'session; MCP: ' + route.mcpScope : route.auth) + ']')
      .option('--query <key=value>', '查询参数（可重复；敏感参数使用文件）', collect, [])
      .option('--query-file <file>', '查询参数 JSON 对象；- 表示标准输入')
      .option('--timeout <seconds>', '请求超时秒数（1–600，默认 8）', '8')
      .option('--json', '输出 JSON（默认）');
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
      const mode = sessionInbox || route.auth === 'session' || route.mcpScope?.startsWith('mcp:')
        ? 'session'
        : route.auth === 'public' ? 'public'
          : process.env.SLOWLIGHT_SESSION_TOKEN?.trim() ? 'session' : 'business';
      const client = new SlowlightApi(process.env, mode);
      const body = options.bodyFile ? readObject(options.bodyFile) : undefined;
      const result = await client.callRoute(route.method, path, body, callback, timeout * 1000);
      console.log(JSON.stringify(result));
    });
  }
}
