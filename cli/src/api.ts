import type { HttpMethod } from './routes.js';

export type Task = { id: number; title: string; is_completed: boolean; due_date?: string | null };
export type Review = {
  facts: {
    task_created: number;
    task_completed: number;
    habit_checked: number;
    habit_total: number;
    focus_minutes: number;
  };
  patterns: { task_delta: number; habit_delta: number; focus_delta: number };
  questions: { content: string }[] | null;
};

export type InboxReceipt = {
  id: number;
  title: string;
  request_id: string;
  status: 'created' | 'replayed';
};
type TokenMetadata = {
  id: number;
  name: string;
  scopes: string[];
  created_at: string;
  expires_at: string;
  revoked_at: string | null;
};

export const requestIdPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const integrationPrefix = 'sl_int_';

export class SlowlightError extends Error {
  constructor(message: string, readonly code: string, readonly httpStatus?: number) {
    super(message);
  }
}

type RequestOptions = {
  method?: HttpMethod;
  raw?: boolean;
  absolutePath?: boolean;
  allowCallbackRedirect?: boolean;
  timeoutMs?: number;
  body?: object;
  requestId?: string;
  inboxWrite?: boolean;
  signal?: AbortSignal;
};

export class SlowlightApi {
  private readonly baseUrl: string;
  private readonly token: string;
  private readonly rootUrl: string;

  constructor(env: NodeJS.ProcessEnv, mode: 'business' | 'session' | 'integration' | 'public' = 'business') {
    const endpoint = env.SLOWLIGHT_URL?.trim();
    const tokenVariable = mode === 'session' ? 'SLOWLIGHT_SESSION_TOKEN' : 'SLOWLIGHT_TOKEN';
    const token = mode === 'public' ? '' : env[tokenVariable]?.trim();
    if (!endpoint || (mode !== 'public' && !token)) {
      throw new Error(mode === 'public' ? '请设置 SLOWLIGHT_URL。' : `请设置 SLOWLIGHT_URL 和 ${tokenVariable}。`);
    }
    if (mode === 'session' && token?.startsWith(integrationPrefix)) {
      throw new Error('此操作需要账户会话 JWT，不能使用集成令牌。');
    }
    if (mode === 'integration' && !token?.startsWith(integrationPrefix)) {
      throw new Error('MCP 需要在 SLOWLIGHT_TOKEN 中配置集成令牌。');
    }
    if (!URL.canParse(endpoint)) {
      throw new Error('SLOWLIGHT_URL 必须是有效的服务器地址。');
    }
    const url = new URL(endpoint);
    if (url.username || url.password || url.search || url.hash) {
      throw new Error('SLOWLIGHT_URL 不允许包含内嵌凭据、查询参数或片段。');
    }
    const loopback = ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname);
    if (url.protocol !== 'https:' && !(loopback && url.protocol === 'http:')) {
      throw new Error('SLOWLIGHT_URL 必须使用 HTTPS，本机测试可使用回环 HTTP。');
    }
    const path = url.pathname.replace(/\/+$/, '');
    this.baseUrl = `${url.origin}${path.endsWith('/api') ? path : `${path}/api`}`;
    this.rootUrl = this.baseUrl.slice(0, -4);
    this.token = token ?? '';
  }

  get usesIntegrationToken(): boolean {
    return this.token.startsWith(integrationPrefix);
  }

  async todayTasks(signal?: AbortSignal): Promise<Task[]> {
    const tasks = await this.request<Task[] | null>('/tasks/today', { signal });
    if (tasks !== null && !Array.isArray(tasks)) {
      throw new SlowlightError('今日任务响应格式有误。', 'invalid_response');
    }
    return tasks ?? [];
  }

  async addToInbox(title: string, requestId: string, signal?: AbortSignal): Promise<InboxReceipt>;
  async addToInbox(title: string, requestId?: string, signal?: AbortSignal): Promise<Task | InboxReceipt>;
  async addToInbox(title: string, requestId?: string, signal?: AbortSignal): Promise<Task | InboxReceipt> {
    if (requestId !== undefined && (!this.usesIntegrationToken || !requestIdPattern.test(requestId))) {
      throw new SlowlightError('安全重试需要集成令牌和 UUID 格式的请求 ID。', 'invalid_request_id');
    }
    if (this.usesIntegrationToken && !requestId) {
      throw new SlowlightError('集成写入需要请求 ID。', 'invalid_request_id');
    }

    const task = await this.request<Task | InboxReceipt>('/inbox', {
      method: 'POST', body: { title }, requestId, inboxWrite: true, signal,
    });
    if (!Number.isSafeInteger(task?.id) || task.id < 1 ||
        (requestId && (!('request_id' in task) || task.request_id !== requestId.toLowerCase() ||
          (task.status !== 'created' && task.status !== 'replayed') ||
          task.title !== title.trim()))) {
      throw this.unknownInboxWrite(requestId);
    }
    return task;
  }

  async todayReview(signal?: AbortSignal): Promise<Review> {
    const review = await this.request<Review>('/review/today', { signal });
    if (!review?.facts || !review.patterns || !(review.questions === null || Array.isArray(review.questions))) {
      throw new SlowlightError('今日回顾响应格式有误。', 'invalid_response');
    }
    return review;
  }

  async createToken(name: string, inboxWrite: boolean, scopes: string[] = []): Promise<TokenMetadata & { token: string }> {
    const result = await this.request<TokenMetadata & { token: string }>('/auth/integration-tokens', {
      method: 'POST', body: { name, inbox_write: inboxWrite, ...(scopes.length ? { scopes } : {}) },
    });
    if (!result?.token?.startsWith(integrationPrefix) || !Number.isSafeInteger(result.id)) {
      throw new SlowlightError('签发结果未确认。请先列出令牌并核对名称。', 'invalid_response');
    }
    return result;
  }

  async listTokens(): Promise<TokenMetadata[]> {
    const tokens = await this.request<TokenMetadata[]>('/auth/integration-tokens');
    if (!Array.isArray(tokens)) {
      throw new SlowlightError('令牌列表响应格式有误。', 'invalid_response');
    }
    return tokens;
  }

  async revokeToken(id: string): Promise<void> {
    await this.request<void>(`/auth/integration-tokens/${encodeURIComponent(id)}`, { method: 'DELETE' });
  }

  // Full API mode: return the actual HTTP status and payload, not a
  // domain-level success assertion. Paths are supplied by the route catalog.
  async callRoute(method: HttpMethod, path: string, body?: object,
      allowCallbackRedirect = false, timeoutMs = 8000, signal?: AbortSignal): Promise<{ status: number; body: unknown; location?: string }> {
    return this.request(path, {
      method, body, raw: true, absolutePath: true, allowCallbackRedirect, timeoutMs, signal,
    });
  }

  private unknownInboxWrite(requestId?: string, status?: number): SlowlightError {
    const next = requestId
      ? `请在 7 天内用原始标题和请求 ID ${requestId} 重试，CLI 可传 --request-id ${requestId}。`
      : '请先检查收集箱再重试。';
    return new SlowlightError(`写入结果未确认。${next}`, 'write_unconfirmed', status);
  }

  private async request<T>(path: string, options: RequestOptions = {}): Promise<T> {
    const { method = 'GET', body, requestId, inboxWrite, signal, raw, absolutePath, allowCallbackRedirect, timeoutMs = 8000 } = options;
    const unknownWrite = () => new SlowlightError('写入结果未确认，请先查询核对，不要盲目重试。', 'write_unconfirmed');
    const mutates = method !== 'GET' || allowCallbackRedirect;
    const expected = method === 'GET' ? 200 : method === 'POST' ? 201 : 204;
    const timeout = AbortSignal.timeout(timeoutMs);
    let response: Response;
    try {
      response = await fetch(`${absolutePath ? this.rootUrl : this.baseUrl}${path}`, {
        method,
        headers: {
          Accept: 'application/json',
          ...(this.token ? { Authorization: `Bearer ${this.token}` } : {}),
          ...(body ? { 'Content-Type': 'application/json' } : {}),
          ...(requestId ? { 'Idempotency-Key': requestId } : {}),
        },
        body: body ? JSON.stringify(body) : undefined,
        redirect: 'manual',
        signal: signal ? AbortSignal.any([timeout, signal]) : timeout,
      });
    } catch {
      if (inboxWrite) throw this.unknownInboxWrite(requestId);
      if (raw && mutates) throw unknownWrite();
      throw new SlowlightError('无法连接 Slowlight 或请求超时。', 'network_error');
    }
    const status = response.status;
    if (raw && allowCallbackRedirect && status >= 300 && status < 400) {
      await response.body?.cancel().catch(() => {});
      return { status, body: null, location: response.headers.get('location') ?? undefined } as T;
    }
    if (raw && response.ok) {
      try {
        const text = await response.text();
        const payload = text && response.headers.get('content-type')?.includes('json')
          ? JSON.parse(text) as unknown : text || null;
        return { status, body: payload } as T;
      } catch {
        if (mutates) throw unknownWrite();
        throw new SlowlightError('无法读取 Slowlight 响应。', 'invalid_response', status);
      }
    }
    if (raw || status !== expected) {
      await response.body?.cancel().catch(() => {});
      if (status === 401) {
        throw new SlowlightError('认证失败、凭据已到期或已撤销（HTTP 401）。', 'unauthorized', status);
      }
      if (status === 403) {
        throw new SlowlightError('权限不足（HTTP 403）。', 'forbidden', status);
      }
      if (status === 409 && requestId) {
        throw new SlowlightError(`请求 ID ${requestId} 已用于不同标题，请核对原请求（HTTP 409）。`, 'request_conflict', status);
      }
      if (status >= 300 && status < 400) {
        throw new SlowlightError('服务器返回重定向，请检查 SLOWLIGHT_URL。', 'redirect', status);
      }
      if (raw && mutates && status >= 500) throw unknownWrite();
      if (inboxWrite && (response.ok || status >= 500)) {
        throw this.unknownInboxWrite(requestId, status);
      }
      throw new SlowlightError(`Slowlight 请求失败（HTTP ${status}）。`, 'http_error', status);
    }
    if (expected === 204) return undefined as T;
    try {
      return await response.json() as T;
    } catch {
      if (inboxWrite) throw this.unknownInboxWrite(requestId, status);
      throw new SlowlightError('无法读取 Slowlight 的 JSON 响应。', 'invalid_response');
    }
  }
}
