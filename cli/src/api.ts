import { randomUUID } from 'node:crypto';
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
  record_source_id?: number;
  issue_request_id?: string;
  created_at: string;
  expires_at: string | null;
  last_used_at?: string | null;
  revoked_at: string | null;
};

export const requestIdPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const integrationPrefix = 'sl_int_';
const validExpiry = (value: unknown): value is string | null => value === null || (typeof value === 'string' && Number.isFinite(Date.parse(value)));

// Only forward known business errors. Legacy handlers sometimes include raw
// database errors or reflected input, so arbitrary server strings stay private.
const safeBusinessErrors = new Set([
  '起算日不能晚于已有最早记录', '已有记录，不能修改记录类型或单位',
  '集成写入缺少安全条件或稳定记录标识', '集成写入包含不支持的字段',
  '目标状态与预期状态相同', '完成状态参数无效', '撤销缺少原完成时间',
  '目标会话不存在、已变更或已结束，请核对当前状态',
  '其他设备已有活动专注，请重新核对', '会话已结束或不属于当前账号，请刷新',
  '已有进行中的工作或休息，请先核对状态', '当前阶段不存在或已变化，请重新核对',
  '清单关联任务已变化，请重新核对删除范围', '清单下有任务，删除任务须明确确认',
  '删除观察标签须核对四类关联数量', '集成令牌缺少观察标签关联操作权限',
  '标签关联已变化，请重新核对删除范围', '标签撤销未执行：关联或凭据已变化',
  '撤销未执行：原记录已变化或凭据失效', '任务日期已变化，无法撤销顺延',
  '级联删除须先核对任务数量', '集成令牌缺少关联任务权限',
  '任务标题不能为空', '清单不存在', '习惯不存在', '任务不存在', '标签不存在',
  '子任务不存在', '打卡记录不存在', '关联任务不存在', '观察标签不存在',
  '完成次数必须大于 0', '多次记录需要稳定的记录标识', '记录标识过长',
  'month 应为 YYYY-MM', '标签名称已存在', '无效的轨迹分页参数',
]);

async function businessError(response: Response): Promise<{ message: string; code?: string; date?: string } | undefined> {
  // Bound bytes even if the server omits Content-Length.
  const reader = response.body?.getReader();
  if (!reader) return undefined;
  try {
    const chunks: Uint8Array[] = [];
    let size = 0;
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > 16384) return undefined;
      chunks.push(value);
    }
    const body = JSON.parse(Buffer.concat(chunks).toString('utf8')) as { error?: unknown; code?: unknown; date?: unknown };
    if (response.status === 400 && body.code === 'habit_off_schedule' && typeof body.date === 'string' &&
        /^\d{4}-\d{2}-\d{2}$/.test(body.date)) {
      return { message: body.date + ' 没有安排打卡，确认后可以记录。', code: 'habit_off_schedule', date: body.date };
    }
    const recordErrors: Record<string, string> = {
      invalid_record: '记录参数无效', record_conflict: '记录版本或身份冲突，请先核对',
      knowledge_identity_conflict: '知识身份冲突：每篇使用独立稳定 external_id，不要只用日期；原请求重试沿用原 ID 和完整内容',
      record_deleted: '记录已删除，请由用户显式恢复', source_owned: '来源字段只读',
      source_disabled: '来源已停用', source_forbidden: '来源权限不足',
      source_token_inactive: '来源令牌已失效', record_not_found: '来源、记录或关联目标不可用',
    };
    if (typeof body.code === 'string' && Object.hasOwn(recordErrors, body.code)) {
      return {message: recordErrors[body.code], code:body.code};
    }
    if (typeof body.error === 'string' && safeBusinessErrors.has(body.error)) return { message: body.error };
    return undefined;
  } catch {
    return undefined;
  } finally {
    await reader.cancel().catch(() => {});
    reader.releaseLock();
  }
}

export class SlowlightError extends Error {
  constructor(message: string, readonly code: string, readonly httpStatus?: number, readonly date?: string) {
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
  readonly baseUrl: string;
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

  async addToInbox(title: string, requestId: string, signal?: AbortSignal, timeoutMs?: number): Promise<InboxReceipt>;
  async addToInbox(title: string, requestId?: string, signal?: AbortSignal, timeoutMs?: number): Promise<Task | InboxReceipt>;
  async addToInbox(title: string, requestId?: string, signal?: AbortSignal, timeoutMs?: number): Promise<Task | InboxReceipt> {
    if (requestId !== undefined && (!this.usesIntegrationToken || !requestIdPattern.test(requestId))) {
      throw new SlowlightError('安全重试需要集成令牌和 UUID 格式的请求 ID。', 'invalid_request_id');
    }
    if (this.usesIntegrationToken && !requestId) {
      throw new SlowlightError('集成写入需要请求 ID。', 'invalid_request_id');
    }

    const task = await this.request<Task | InboxReceipt>('/inbox', {
      method: 'POST', body: { title }, requestId, inboxWrite: true, signal, timeoutMs,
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

  async createToken(name: string, inboxWrite: boolean, scopes: string[] = [], recordSourceId?: number, expiresInDays?: number, includeDefaultReads?: boolean, issueRequestId: string = randomUUID()): Promise<TokenMetadata & { token: string }> {
    if (!requestIdPattern.test(issueRequestId)) throw new Error('签发请求 ID 必须为 UUID。');
    issueRequestId = issueRequestId.toLowerCase();
    let result: TokenMetadata & { token: string };
    try {
      result = await this.request<TokenMetadata & { token: string }>('/auth/integration-tokens', {
      method: 'POST', body: { name, inbox_write: inboxWrite, ...(scopes.length ? { scopes } : {}), ...(recordSourceId === undefined ? {} : { record_source_id: recordSourceId }), ...(expiresInDays === undefined ? {} : { expires_in_days: expiresInDays }), ...(includeDefaultReads === undefined ? {} : { include_default_reads: includeDefaultReads }), issue_request_id: issueRequestId },
      });
    } catch (error) {
      if (error instanceof SlowlightError && error.httpStatus !== undefined && [400,401,403,404].includes(error.httpStatus)) throw error;
      throw new SlowlightError(`签发结果未确认或请求已签发。请运行 tokens list --json 核对 issue_request_id；必要时使用 --request-id ${issueRequestId} 重试，明文不会再次返回。`, 'write_unconfirmed');
    }
    if (!result?.token?.startsWith(integrationPrefix) || !Number.isSafeInteger(result.id) || result.id <= 0 || (recordSourceId !== undefined && result.record_source_id !== recordSourceId) ||
        result.issue_request_id !== issueRequestId || !validExpiry(result.expires_at) || (expiresInDays === 0 ? result.expires_at !== null : result.expires_at === null)) {
      throw new SlowlightError(`签发结果未确认。请先列出令牌并核对请求 ID ${issueRequestId}；重试使用 --request-id ${issueRequestId}。`, 'invalid_response');
    }
    return result;
  }

  async listTokens(): Promise<TokenMetadata[]> {
    const tokens = await this.request<TokenMetadata[]>('/auth/integration-tokens');
    if (!Array.isArray(tokens) || tokens.some(token => !token || !validExpiry(token.expires_at))) {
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
    const unknownWrite = (status?: number) => new SlowlightError(
      '写入结果未确认，请先查询核对，不要盲目重试。', 'write_unconfirmed', status,
    );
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
      if (mutates) throw unknownWrite();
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
      const detail = raw && status >= 400 && status < 500 ? await businessError(response) : undefined;
      if (!response.bodyUsed) await response.body?.cancel().catch(() => {});
      if (status === 401) {
        throw new SlowlightError('认证失败、凭据已到期或已撤销（HTTP 401）。', 'unauthorized', status);
      }
      if (status === 403) {
        throw new SlowlightError(detail ? detail.message + '（HTTP 403）。' : '权限不足（HTTP 403）。', 'forbidden', status);
      }
      if (status === 409 && requestId) {
        throw new SlowlightError(`请求 ID ${requestId} 已用于不同标题，请核对原请求（HTTP 409）。`, 'request_conflict', status);
      }
      if (status >= 300 && status < 400) {
        throw new SlowlightError('服务器返回重定向，请检查 SLOWLIGHT_URL。', 'redirect', status);
      }
      if (inboxWrite && (response.ok || status >= 500)) {
        throw this.unknownInboxWrite(requestId, status);
      }
      if (mutates && (status >= 500 || response.ok)) throw unknownWrite(status);
      const code = raw && status === 409 ? 'conflict' : raw && status === 400 ? 'invalid_request' : raw && status === 404 ? 'not_found' : 'http_error';
      throw new SlowlightError(detail ? `${detail.message}（HTTP ${status}）。` : `Slowlight 请求失败（HTTP ${status}）。`, detail?.code ?? code, status, detail?.date);
    }
    if (expected === 204) return undefined as T;
    try {
      return await response.json() as T;
    } catch {
      if (inboxWrite) throw this.unknownInboxWrite(requestId, status);
      if (mutates) throw unknownWrite(status);
      throw new SlowlightError('无法读取 Slowlight 的 JSON 响应。', 'invalid_response');
    }
  }
}
