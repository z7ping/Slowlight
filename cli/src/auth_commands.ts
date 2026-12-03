import { setTimeout as delay } from 'node:timers/promises';
import type { Command } from 'commander';
import { SlowlightError, type SlowlightApi } from './api.js';
import { CliSession, credentialsFrom } from './cli_session.js';

type Profile = { id: number; username: string; nickname?: string };

async function profile(api: SlowlightApi): Promise<Profile> {
  const { body } = await api.callRoute('GET', '/api/auth/profile');
  const account = body as Partial<Profile> | null;
  if (!account || !Number.isSafeInteger(account.id) || typeof account.username !== 'string') {
    throw new Error('无法确认 Slowlight 登录账号。');
  }
  return { id: account.id!, username: account.username, nickname: account.nickname };
}

async function passwordLogin(session: CliSession) {
  if (!process.stdin.isTTY || !process.stderr.isTTY) {
    throw new Error('密码登录需要交互式终端。自动化请使用集成令牌。');
  }
  const { input, password } = await import('@inquirer/prompts');
  const options = { output: process.stderr };
  const username = (await input({ message: 'Slowlight 用户名或邮箱', required: true }, options)).trim();
  if (!username) throw new Error('请输入 Slowlight 用户名或邮箱。');
  const secret = await password({ message: 'Slowlight 密码' }, options);
  if (!secret) throw new Error('请输入 Slowlight 密码。');
  const response = await session.publicApi.callRoute('POST', '/api/auth/login', { username, password: secret })
    .catch((error: unknown) => {
      if (error instanceof SlowlightError && error.httpStatus === 401) {
        throw new Error('登录失败，请检查 Slowlight 账号、密码及密码登录状态。');
      }
      throw error;
    });
  return credentialsFrom(response.body);
}

async function githubLogin(session: CliSession, browser: boolean) {
  const path = '/api/auth/github/poll';
  const { body } = await session.publicApi.callRoute('POST', '/api/auth/github/start', { platform: 'desktop' });
  const grant = body as {
    authorization_url?: string; session_id?: string; poll_token?: string; expires_in?: number;
  } | null;
  if (!grant?.authorization_url || !grant.session_id || !grant.poll_token ||
      typeof grant.expires_in !== 'number' || !Number.isFinite(grant.expires_in) || grant.expires_in <= 0) {
    throw new Error('Slowlight 未返回有效的 GitHub 授权会话。');
  }
  const url = new URL(grant.authorization_url);
  if (url.origin !== 'https://github.com' || url.pathname !== '/login/oauth/authorize' ||
      url.username || url.password || url.hash) {
    throw new Error('Slowlight 返回的 GitHub 授权地址无效。');
  }
  const deadline = Date.now() + grant.expires_in * 1000;
  console.error('请在浏览器中完成 GitHub 授权，CLI 将自动确认结果。');
  console.error(url.href);
  if (browser) {
    try {
      const { default: open } = await import('open');
      const child = await open(url.href);
      child.on('error', () => console.error('无法打开浏览器，请手动打开上述链接。'));
    } catch {
      console.error('无法打开浏览器，请手动打开上述链接。');
    }
  }
  const poll = { session_id: grant.session_id, poll_token: grant.poll_token };
  while (Date.now() < deadline) {
    let result: Awaited<ReturnType<SlowlightApi['callRoute']>>;
    try {
      result = await session.publicApi.callRoute('POST', path, { ...poll, mode: 'reliable' });
    } catch (error) {
      if (error instanceof SlowlightError) {
        if (error.httpStatus === 503) {
          throw new Error('Slowlight 云端暂时无法完成 GitHub 授权。已设置 Slowlight 密码时，可运行 slowlight-cli login --password。');
        }
        if (error.httpStatus === 410) break;
        if (error.code === 'write_unconfirmed' && !error.httpStatus) {
          await delay(2000);
          continue;
        }
      }
      throw error;
    }
    const state = result.body as { status?: string } | null;
    if (state?.status === 'complete') {
      return {
        credentials: credentialsFrom(state),
        ack: () => session.publicApi.callRoute('POST', path, { ...poll, mode: 'ack' }),
      };
    }
    if (state?.status !== 'pending') throw new Error('Slowlight 返回了无效的 GitHub 授权状态。');
    await delay(2000);
  }
  throw new Error('GitHub 授权已超时，请重新运行 slowlight-cli login。');
}

async function appLogin(session: CliSession) {
  const { body } = await session.publicApi.callRoute('POST', '/api/auth/cli/start')
    .catch((error: unknown) => {
      if (error instanceof SlowlightError && error.httpStatus === 404) {
        throw new Error('当前服务端尚未开放客户端授权，可使用 slowlight-cli login --password 或浏览器登录。');
      }
      throw error;
    });
  const grant = body as { code?: string; poll_token?: string; expires_in?: number } | null;
  const challengePattern = /^[A-Za-z0-9_-]{43}$/;
  if (!grant?.code || !challengePattern.test(grant.code) ||
      !grant.poll_token || !challengePattern.test(grant.poll_token) ||
      typeof grant.expires_in !== 'number' || !Number.isFinite(grant.expires_in) || grant.expires_in <= 0) {
    throw new Error('Slowlight 未返回有效的 CLI 授权码。');
  }
  console.error('在已登录同一服务端的 Slowlight 客户端打开「设置 → 账号 → 授权命令行」，粘贴以下授权码。');
  console.error(grant.code);
  const deadline = Date.now() + grant.expires_in * 1000;
  while (Date.now() < deadline) {
    const result = await session.publicApi.callRoute('POST', '/api/auth/cli/poll', {
      code: grant.code, poll_token: grant.poll_token,
    }).catch((error: unknown) => {
      if (error instanceof SlowlightError && error.httpStatus === 410) {
        throw new Error('CLI 授权码已失效，请重新运行 slowlight-cli login --app。');
      }
      if (error instanceof SlowlightError && error.code === 'write_unconfirmed') {
        throw new Error('CLI 领取结果未确认，请重新运行 slowlight-cli login --app 获取新的授权码。');
      }
      throw error;
    });
    const state = result.body as { status?: string } | null;
    if (state?.status === 'complete') return credentialsFrom(state);
    if (state?.status !== 'pending') throw new Error('Slowlight 返回了无效的 CLI 授权状态。');
    await delay(2000);
  }
  throw new Error('CLI 授权已超时，请重新运行 slowlight-cli login --app。');
}

export function registerAuthCommands(program: Command): void {
  program.command('login')
    .description('登录 Slowlight 并将会话保存到系统凭据库')
    .option('--password', '使用 Slowlight 用户名和密码登录，与 --app 二选一')
    .option('--app', '使用已登录的 Slowlight 客户端授权')
    .option('--github', '使用 GitHub 浏览器授权')
    .option('--no-browser', '显示 GitHub 授权链接，手动打开浏览器')
    .action(async (options: { password?: boolean; app?: boolean; github?: boolean; browser: boolean }) => {
      const methods = [options.password, options.app, options.github].filter(Boolean);
      if (methods.length > 1) throw new Error('请选择一种登录方式。');
      let method = options.password ? 'password' : options.app ? 'app' : 'github';
      if (!methods.length && options.browser && process.stdin.isTTY && process.stderr.isTTY) {
        const { select } = await import('@inquirer/prompts');
        method = await select({
          message: '选择 Slowlight 登录方式',
          choices: [
            { name: '已登录的 Slowlight 客户端授权', value: 'app' },
            { name: 'Slowlight 账号密码', value: 'password' },
            { name: 'GitHub 网页授权', value: 'github' },
          ],
        }, { output: process.stderr });
      }
      const session = new CliSession();
      const login = method === 'password'
        ? { credentials: await passwordLogin(session), ack: undefined }
        : method === 'app'
          ? { credentials: await appLogin(session), ack: undefined }
          : await githubLogin(session, options.browser);
      const account = await profile(session.accountApi(login.credentials.token));
      await session.save(login.credentials);
      await login.ack?.().catch(() => {
        console.error('会话已保存，GitHub 授权回执未确认。');
      });
      console.log(`已登录 Slowlight · ${account.nickname || account.username}`);
    });

  program.command('status')
    .description('查询当前 Slowlight 账户会话')
    .option('--json', '输出 JSON')
    .action(async ({ json }: { json?: boolean }) => {
      const session = new CliSession();
      const token = process.env.SLOWLIGHT_SESSION_TOKEN?.trim();
      if (token && !process.env.SLOWLIGHT_URL?.trim()) throw new Error('使用 SLOWLIGHT_SESSION_TOKEN 时，请同时指定 SLOWLIGHT_URL。');
      const api = token ? session.accountApi(token) : await session.account();
      const account = api ? await profile(api) : undefined;
      if (json) console.log(JSON.stringify({ logged_in: Boolean(account), account }));
      else console.log(account ? `已登录 Slowlight · ${account.nickname || account.username}` : '尚未登录 Slowlight。');
    });

  program.command('logout')
    .description('撤销并移除本机保存的 Slowlight 会话')
    .action(async () => {
      const loggedOut = await new CliSession().logout();
      console.log(loggedOut ? '已退出本机 Slowlight 会话。' : '本机没有保存的 Slowlight 会话。');
      if (process.env.SLOWLIGHT_SESSION_TOKEN?.trim()) {
        console.error('环境变量 SLOWLIGHT_SESSION_TOKEN 仍有配置，由当前终端管理。');
      }
    });
}
