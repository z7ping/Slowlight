import { createHash } from 'node:crypto';
import { mkdir } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { SlowlightApi, SlowlightError } from './api.js';

const defaultUrl = 'https://todo.7ping.site';
type Mode = 'business' | 'session' | 'public';
type Credentials = { token: string; refresh_token: string };

export function credentialsFrom(value: unknown): Credentials {
  const credentials = value as Partial<Credentials> | null;
  if (typeof credentials?.token !== 'string' || !credentials.token ||
      typeof credentials.refresh_token !== 'string' || !credentials.refresh_token) {
    throw new Error('Slowlight 未返回完整的登录凭据。');
  }
  return { token: credentials.token, refresh_token: credentials.refresh_token };
}

function expiresSoon(token: string): boolean {
  try {
    const { exp } = JSON.parse(Buffer.from(token.split('.')[1], 'base64url').toString('utf8')) as { exp?: number };
    return typeof exp !== 'number' || exp <= Date.now() / 1000 + 60;
  } catch {
    return true;
  }
}

export class CliSession {
  readonly publicApi: SlowlightApi;
  private readonly endpoint: string;

  constructor(env: NodeJS.ProcessEnv = process.env) {
    this.publicApi = new SlowlightApi({ SLOWLIGHT_URL: env.SLOWLIGHT_URL || defaultUrl }, 'public');
    this.endpoint = this.publicApi.baseUrl;
  }

  private async entry() {
    try {
      const { AsyncEntry } = await import('@napi-rs/keyring');
      return new AsyncEntry('Slowlight CLI', this.endpoint);
    } catch {
      throw new Error('当前系统的凭据库不可用。请启用系统凭据库后重新登录。');
    }
  }

  private async read(): Promise<Credentials | undefined> {
    const entry = await this.entry();
    let value: string | null | undefined;
    try {
      value = await entry.getPassword();
    } catch {
      throw new Error('无法读取系统凭据库。请检查当前用户的凭据库是否可用。');
    }
    if (value) return credentialsFrom(JSON.parse(value));
  }

  private async store(credentials: Credentials): Promise<void> {
    try {
      await (await this.entry()).setPassword(JSON.stringify(credentials));
    } catch {
      throw new Error('无法保存 Slowlight 会话。请检查系统凭据库后重新登录。');
    }
  }

  private async locked<T>(action: () => Promise<T>): Promise<T> {
    const { default: lockfile } = await import('proper-lockfile');
    const directory = join(homedir(), '.slowlight');
    await mkdir(directory, { recursive: true, mode: 0o700 });
    const key = createHash('sha256').update(this.endpoint).digest('hex');
    const release = await lockfile.lock(join(directory, key), {
      realpath: false, stale: 30_000, retries: { retries: 45, minTimeout: 400, maxTimeout: 500 },
    }).catch(() => { throw new Error('另一个 Slowlight 进程正处理登录会话，请稍后重试。'); });
    try {
      return await action();
    } finally {
      await release();
    }
  }

  async save(credentials: Credentials): Promise<void> {
    await this.locked(() => this.store(credentials));
  }

  accountApi(token: string): SlowlightApi {
    return new SlowlightApi({ SLOWLIGHT_URL: this.endpoint, SLOWLIGHT_SESSION_TOKEN: token }, 'session');
  }

  async account(): Promise<SlowlightApi | undefined> {
    const current = await this.read();
    if (!current) return;
    if (!expiresSoon(current.token)) return this.accountApi(current.token);

    return this.locked(async () => {
      const saved = await this.read();
      if (!saved) return;
      if (!expiresSoon(saved.token)) return this.accountApi(saved.token);
      const response = await this.publicApi.callRoute('POST', '/api/auth/refresh', {
        refresh_token: saved.refresh_token,
      }).catch((error: unknown) => {
        if (error instanceof SlowlightError && error.httpStatus === 401) {
          throw new Error('Slowlight 会话已失效，请运行 slowlight-cli login 重新登录。');
        }
        throw new Error('Slowlight 会话续期未确认。请检查服务连接后重试。');
      });
      const next = credentialsFrom(response.body);
      await this.store(next);
      return this.accountApi(next.token);
    });
  }

  async logout(): Promise<boolean> {
    return this.locked(async () => {
      const saved = await this.read();
      if (!saved) return false;
      await this.publicApi.callRoute('POST', '/api/auth/logout', { refresh_token: saved.refresh_token })
        .catch(() => { throw new Error('云端退出未确认，本机仍保留会话，请稍后重试。'); });
      await (await this.entry()).deletePassword();
      return true;
    });
  }
}

export async function cliApi(env: NodeJS.ProcessEnv, mode: Mode = 'business'): Promise<SlowlightApi> {
  const endpoint = env.SLOWLIGHT_URL || defaultUrl;
  const settings = { ...env, SLOWLIGHT_URL: endpoint };
  if (mode === 'public') return new SlowlightApi(settings, mode);
  // A manually supplied credential may belong to a self-hosted deployment.
  if (mode === 'business' && env.SLOWLIGHT_TOKEN?.trim()) {
    return new SlowlightApi(env, mode);
  }
  if (env.SLOWLIGHT_SESSION_TOKEN?.trim()) return new SlowlightApi(env, 'session');
  const account = await new CliSession(settings).account();
  if (account) return account;
  throw new Error(mode === 'business'
    ? '请运行 slowlight-cli login 登录，或设置 SLOWLIGHT_TOKEN。'
    : '请运行 slowlight-cli login 登录，或设置 SLOWLIGHT_SESSION_TOKEN。');
}
