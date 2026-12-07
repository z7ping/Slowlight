#!/usr/bin/env node
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { Command, CommanderError, InvalidArgumentError } from 'commander';
import { requestIdPattern } from './api.js';
import { registerApiCommands } from './api_commands.js';
import { registerAuthCommands } from './auth_commands.js';
import { cliApi } from './cli_session.js';
import { apiRoutes } from './routes.js';
import { registerRecordImportCommand } from './record_import.js';

const { version } = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')) as { version: string };
const program = new Command()
  .name('slowlight-cli')
  .description('从终端访问 Slowlight 云端数据')
  .version(version)
  .exitOverride();

function output(data: unknown, json: boolean | undefined, text: () => string): void {
  console.log(json ? JSON.stringify(data) : text());
}

program.command('today')
  .description('查看今日、无日期及逾期未完成的任务')
  .option('--json', '输出 JSON')
  .action(async ({ json }: { json?: boolean }) => {
    const tasks = await (await cliApi(process.env)).todayTasks();
    output(tasks, json, () => tasks.length
      ? tasks.map(task => `${task.is_completed ? '[x]' : '[ ]'} #${task.id} ${task.title}`).join('\n')
      : '暂无任务。');
  });

const inbox = program.command('inbox').description('收集箱');
inbox.command('add')
  .description('快速创建一条收集箱任务')
  .argument('<title>', '任务标题', (value: string) => {
    const title = value.trim();
    if (!title || [...title].length > 500 || title.includes('\0')) {
      throw new InvalidArgumentError('任务标题须为 1 至 500 个字符。');
    }
    return title;
  })
  .option('--request-id <uuid>', '使用集成令牌时沿用原请求 ID', (value: string) => {
    if (!requestIdPattern.test(value)) throw new InvalidArgumentError('请求 ID 必须为 UUID。');
    return value.toLowerCase();
  })
  .option('--json', '输出 JSON')
  .action(async (title: string, options: { json?: boolean; requestId?: string }) => {
    const api = await cliApi(process.env);
    const requestId = options.requestId ?? (api.usesIntegrationToken ? randomUUID() : undefined);
    const task = await api.addToInbox(title, requestId);
    output(task, options.json, () => {
      if (!('request_id' in task)) return `已加入收集箱 #${task.id} ${task.title}`;
      const state = task.status === 'replayed' ? '原写入已确认' : '已加入收集箱';
      return `${state} #${task.id} ${task.title}\n请求 ID ${task.request_id}`;
    });
  });

const tokens = program.command('tokens').description('使用账户会话管理集成令牌');
tokens.command('create')
  .description('创建集成令牌（默认 30 天），明文仅显示一次')
  .argument('<name>', '令牌名称', (value: string) => {
    const name = value.trim();
    if (!name || [...name].length > 100 || name.includes('\0')) {
      throw new InvalidArgumentError('名称须为 1 至 100 个字符。');
    }
    return name;
  })
  .option('--expires-in <days|never>', '有效期：30、90、365 天或 never（永久）', (value: string) => {
    if (value === 'never') return 0;
    if (!['30', '90', '365'].includes(value)) throw new InvalidArgumentError('有效期必须为 30、90、365 或 never。');
    return Number(value);
  })
  .option('--no-default-reads', '不自动授予今日任务和今日回顾读取权限')
  .option('--request-id <uuid>', '签发请求 ID；核对或重试时保持不变', (value: string) => {
    if (!requestIdPattern.test(value)) throw new InvalidArgumentError('签发请求 ID 必须为 UUID。');
    return value.toLowerCase();
  })
  .option('--inbox-write', '同时授予收集箱写入权限')
  .option('--record-source <id>', '绑定来源 ID', (value: string) => {
    const id = Number(value);
    if (!/^[1-9][0-9]*$/.test(value) || !Number.isSafeInteger(id)) throw new InvalidArgumentError('来源 ID 必须是正整数。');
    return id;
  })
  .option('--scope <scope>', '增加业务权限，可重复；使用 tokens scopes 查看', (value: string, previous: string[]) => {
    if (!['tasks:read', 'review:read'].includes(value) && (!value.startsWith('mcp:') || !apiRoutes.some(route => route.mcpScope === value))) {
      throw new InvalidArgumentError('未知业务权限，请运行 tokens scopes。');
    }
    return [...previous, value];
  }, [])
  .option('--json', '输出 JSON，包含明文令牌')
  .action(async (name: string, { inboxWrite, json, scope, recordSource, expiresIn, defaultReads, requestId }: { inboxWrite?: boolean; json?: boolean; scope?: string[]; recordSource?: number; expiresIn?: number; defaultReads?: boolean; requestId?: string }) => {
    if (recordSource !== undefined && (inboxWrite || !scope?.includes('mcp:records:ingest'))) {
      throw new Error('来源令牌须绑定来源且授予 mcp:records:ingest，不可授予收集箱写入。');
    }
    if (scope?.includes('mcp:records:ingest') && recordSource === undefined) throw new Error('来源写入必须绑定 --record-source。');
    const token = await (await cliApi(process.env, 'session')).createToken(name, inboxWrite === true, scope ?? [], recordSource, expiresIn, defaultReads === false ? false : undefined, requestId);
    output(token, json, () => [
      `已创建集成令牌 #${token.id}，权限 ${token.scopes.join('、')}，有效期 ${token.expires_at ?? '永久'}`,
      '请立即妥善保存以下令牌，明文只显示一次。',
      token.token,
    ].join('\n'));
  });
tokens.command('scopes')
  .description('列出可申请的集成权限及路由')
  .option('--json', '输出 JSON')
  .action(({ json }: { json?: boolean }) => {
    const scopes = [...new Set(apiRoutes.flatMap(route => route.mcpScope ? [route.mcpScope] : []))].sort();
    const data = scopes.map(scope => ({ scope, routes: apiRoutes.filter(route => route.mcpScope === scope).map(route => route.method + ' ' + route.path) }));
    output(data, json, () => data.map(item => item.scope + ': ' + item.routes.join(', ')).join('\n'));
  });
tokens.command('list')
  .description('列出当前账号的令牌元数据')
  .option('--json', '输出 JSON')
  .action(async ({ json }: { json?: boolean }) => {
    const list = await (await cliApi(process.env, 'session')).listTokens();
    output(list, json, () => list.length
      ? list.map(token => {
        const state = token.revoked_at ? '已撤销' : token.expires_at !== null && Date.parse(token.expires_at) <= Date.now() ? '已到期' : '有效';
        return `#${token.id} ${token.name} · ${state}${token.record_source_id ? ` · 来源 #${token.record_source_id}` : ''} · ${token.scopes.join('、')} · 有效期 ${token.expires_at ?? '永久'} · 最近授权 ${token.last_used_at ?? '暂无记录'}${token.issue_request_id ? ' · 签发请求 ' + token.issue_request_id : ''}`;
      }).join('\n')
      : '暂无集成令牌。');
  });
tokens.command('revoke')
  .description('撤销当前账号的指定令牌')
  .argument('<id>', '令牌 ID', (value: string) => {
    if (!/^[1-9][0-9]{0,18}$/.test(value)) throw new InvalidArgumentError('令牌 ID 必须是正整数。');
    return value;
  })
  .option('--json', '输出 JSON')
  .action(async (id: string, { json }: { json?: boolean }) => {
    await (await cliApi(process.env, 'session')).revokeToken(id);
    output({ id, status: 'revoked' }, json, () => `已撤销集成令牌 #${id}`);
  });

program.command('mcp').description('启动本机 MCP 集成')
  .command('serve')
  .description('以 stdio 运行 MCP 服务')
  .action(async () => {
    const { serveMcp } = await import('./mcp.js');
    serveMcp(version);
  });

const review = program.command('review').description('查看回顾');
review.command('today')
  .description('查看今日回顾')
  .option('--json', '输出 JSON')
  .action(async ({ json }: { json?: boolean }) => {
    const data = await (await cliApi(process.env)).todayReview();
    output(data, json, () => {
      const { facts, patterns, questions } = data;
      return [
        `任务：新增 ${facts.task_created} 项，完成 ${facts.task_completed} 项`,
        `习惯：已打卡 ${facts.habit_checked}/${facts.habit_total} 项`,
        `专注：${facts.focus_minutes} 分钟`,
        `较昨天变化：完成任务 ${patterns.task_delta} 项，习惯打卡 ${patterns.habit_delta} 项，专注 ${patterns.focus_delta} 分钟`,
        ...(questions ?? []).map(question => `思考：${question.content}`),
      ].join('\n');
    });
  });

registerAuthCommands(program);
registerApiCommands(program, apiRoutes);
registerRecordImportCommand(program);

try {
  await program.parseAsync(process.argv);
} catch (error) {
  if (error instanceof CommanderError) {
    process.exitCode = error.exitCode;
  } else {
    console.error(error instanceof Error ? error.message : 'Slowlight 命令执行失败。');
    process.exitCode = 1;
  }
}
