type Task = { id: number; title: string; is_completed: boolean };
type Review = {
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

export class SlowlightApi {
  private readonly baseUrl: string;
  private readonly token: string;

  constructor(env: NodeJS.ProcessEnv) {
    const endpoint = env.SLOWLIGHT_URL?.trim();
    const token = env.SLOWLIGHT_TOKEN?.trim();
    if (!endpoint || !token) {
      throw new Error('请设置 SLOWLIGHT_URL 和 SLOWLIGHT_TOKEN。');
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
    this.token = token;
  }

  async todayTasks(): Promise<Task[]> {
    const tasks = await this.request<Task[] | null>('/tasks/today');
    if (tasks !== null && !Array.isArray(tasks)) {
      throw new Error('今日任务响应格式有误。');
    }
    return tasks ?? [];
  }

  async addToInbox(title: string): Promise<Task> {
    const task = await this.request<Task>('/inbox', { title });
    if (!Number.isSafeInteger(task?.id) || task.id < 1) {
      throw new Error('写入结果未确认，请先检查收集箱再重试。');
    }
    return task;
  }

  async todayReview(): Promise<Review> {
    const review = await this.request<Review>('/review/today');
    if (!review?.facts || !review.patterns || !(review.questions === null || Array.isArray(review.questions))) {
      throw new Error('今日回顾响应格式有误。');
    }
    return review;
  }

  private async request<T>(path: string, body?: { title: string }): Promise<T> {
    const writing = body !== undefined;
    const unknown = '写入结果未确认，请先检查收集箱再重试。';
    let response: Response;
    try {
      response = await fetch(`${this.baseUrl}${path}`, {
        method: writing ? 'POST' : 'GET',
        headers: {
          Accept: 'application/json',
          Authorization: `Bearer ${this.token}`,
          ...(writing ? { 'Content-Type': 'application/json' } : {}),
        },
        body: writing ? JSON.stringify(body) : undefined,
        redirect: 'manual',
        signal: AbortSignal.timeout(8000),
      });
    } catch {
      throw new Error(writing ? unknown : '无法连接 Slowlight 或请求超时。');
    }
    if (response.status === 401 || response.status === 403) {
      throw new Error(`认证失败或权限不足（HTTP ${response.status}）。`);
    }
    if (response.status >= 300 && response.status < 400) {
      throw new Error('服务器返回重定向，请检查 SLOWLIGHT_URL。');
    }
    if (response.status !== (writing ? 201 : 200)) {
      throw new Error(writing && (response.ok || response.status >= 500)
        ? unknown
        : `Slowlight 请求失败（HTTP ${response.status}）。`);
    }
    try {
      return await response.json() as T;
    } catch {
      throw new Error(writing ? unknown : '无法读取 Slowlight 的 JSON 响应。');
    }
  }
}
