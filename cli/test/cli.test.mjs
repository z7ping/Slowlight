import assert from 'node:assert/strict';
import { execFile, spawn } from 'node:child_process';
import { createServer } from 'node:http';
import { once } from 'node:events';
import { createInterface } from 'node:readline';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { mcpRoutes, mcpToolName } from '../dist/mcp_routes.js';

const run = promisify(execFile);
const entry = fileURLToPath(new URL('../dist/index.js', import.meta.url));
const token = 'test-session';
const task = { id: 42, title: '整理课程素材', is_completed: false };
const review = {
  facts: { task_created: 1, task_completed: 0, habit_checked: 0, habit_total: 0, focus_minutes: 0 },
  patterns: { task_delta: 0, habit_delta: 0, focus_delta: 0 },
  questions: [{ content: '今天有什么进展？' }],
};

async function withServer(context, handler) {
  const server = createServer(handler);
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  context.after(() => new Promise((resolve, reject) => {
    server.close(error => error ? reject(error) : resolve());
  }));
  const env = {
    ...process.env,
    SLOWLIGHT_URL: `http://127.0.0.1:${server.address().port}`,
    SLOWLIGHT_TOKEN: token,
  };
  return {
    command: (args, overrides = {}) => run(process.execPath, [entry, ...args], {
      env: { ...env, ...overrides },
    }),
    env,
  };
}

test('三个命令使用正式路由，支持 JSON 和可读输出', async context => {
  const requests = [];
  const { command } = await withServer(context, async (req, res) => {
    const chunks = [];
    for await (const chunk of req) chunks.push(chunk);
    const body = Buffer.concat(chunks).toString();
    requests.push([req.method, req.url, req.headers.authorization, body]);
    res.setHeader('Content-Type', 'application/json');
    switch (req.url) {
      case '/api/tasks/today': res.end('null'); break;
      case '/api/inbox': res.writeHead(201).end(JSON.stringify(task)); break;
      case '/api/review/today': res.end(JSON.stringify(review)); break;
      default: res.writeHead(404).end();
    }
  });

  const today = await command(['today', '--json']);
  const added = await command(['inbox', 'add', task.title, '--json']);
  const reviewed = await command(['review', 'today', '--json']);
  assert.deepEqual(JSON.parse(today.stdout), []);
  assert.deepEqual(JSON.parse(added.stdout), task);
  assert.deepEqual(JSON.parse(reviewed.stdout), review);
  assert.equal(today.stderr + added.stderr + reviewed.stderr, '');
  assert.deepEqual(requests, [
    ['GET', '/api/tasks/today', `Bearer ${token}`, ''],
    ['POST', '/api/inbox', `Bearer ${token}`, JSON.stringify({ title: task.title })],
    ['GET', '/api/review/today', `Bearer ${token}`, ''],
  ]);
  assert.match((await command(['review', 'today'])).stdout, /今天有什么进展/);
});

test('写入连接断开时报告结果未确认，且只发一次请求', async context => {
  let writes = 0;
  const { command } = await withServer(context, async (req, res) => {
    for await (const _chunk of req) { /* 等待接收完整请求 */ }
    writes++;
    res.destroy();
  });
  await assert.rejects(command(['inbox', 'add', task.title, '--json']), error => {
    assert.equal(error.code, 1);
    assert.equal(error.stdout, '');
    assert.match(error.stderr, /结果未确认/);
    return true;
  });
  assert.equal(writes, 1);
});

test('认证失败、缺少配置与重定向使用非零退出码，且错误输出不包含令牌', async context => {
  const requests = [];
  const { command } = await withServer(context, (req, res) => {
    requests.push(req.url);
    if (req.url === '/api/tasks/today') {
      res.writeHead(401).end(JSON.stringify({ error: token }));
    } else {
      res.writeHead(307, { Location: '/secret-destination' }).end();
    }
  });

  for (const [args, overrides, message] of [
    [['today', '--json'], {}, /HTTP 401/],
    [['today'], { SLOWLIGHT_TOKEN: '' }, /SLOWLIGHT_TOKEN/],
    [['inbox', 'add', task.title], {}, /重定向/],
  ]) {
    await assert.rejects(command(args, overrides), error => {
      assert.equal(error.code, 1);
      assert.equal(error.stdout, '');
      assert.match(error.stderr, message);
      assert.ok(!error.stderr.includes(token));
      return true;
    });
  }
  assert.deepEqual(requests, ['/api/tasks/today', '/api/inbox']);
});

const integrationToken = 'sl_int_test-token';
const knownRequestId = 'f1f2d3c4-a1b2-4c3d-8e9f-a0b1c2d3e4f5';

test('集成写入断开时保留请求 ID，手动重试发送原 ID', async context => {
  const seen = [];
  const { command } = await withServer(context, async (req, res) => {
    for await (const _chunk of req) { /* 等待完整请求 */ }
    const id = req.headers['idempotency-key'];
    seen.push(id);
    if (seen.length === 1) {
      res.destroy();
      return;
    }
    res.writeHead(201, { 'Content-Type': 'application/json' }).end(JSON.stringify({
      id: task.id, title: task.title, request_id: id, status: 'replayed',
    }));
  });
  const env = { SLOWLIGHT_TOKEN: integrationToken };
  await assert.rejects(command(['inbox', 'add', task.title, '--json'], env), error => {
    assert.match(seen[0], /^[0-9a-f-]{36}$/);
    assert.ok(error.stderr.includes(seen[0]));
    assert.equal(error.stdout, '');
    return true;
  });
  const { stdout } = await command(['inbox', 'add', task.title, '--request-id', seen[0], '--json'], env);
  assert.equal(JSON.parse(stdout).status, 'replayed');
  assert.equal(seen[0], seen[1]);
  await assert.rejects(command(['inbox', 'add', task.title, '--request-id', knownRequestId]), /集成令牌/);
  assert.equal(seen.length, 2);
});

test('令牌签发和撤销丢失回执或返回 500 时不盲目重试', async context => {
  const seen = [];
  const { command } = await withServer(context, async (req, res) => {
    let raw = '';
    for await (const chunk of req) raw += chunk;
    seen.push({ method: req.method, body: raw ? JSON.parse(raw) : null });
    if (seen.length === 1) res.destroy();
    else res.writeHead(500).end();
  });
  const env = { SLOWLIGHT_SESSION_TOKEN: 'management-session' };
  // Signing has its own recovery contract: reconcile the exact request ID.
  for (let i = 0; i < 2; i++) {
    await assert.rejects(command(['tokens', 'create', 'Codex', '--inbox-write', '--json'], env), error => {
      assert.equal(seen.length, i + 1);
      const id = seen[i].body.issue_request_id;
      assert.match(id, /^[0-9a-f-]{36}$/);
      assert.equal(error.stdout, '');
      assert.match(error.stderr, /签发结果未确认/);
      assert.match(error.stderr, /tokens list --json 核对 issue_request_id/);
      assert.ok(error.stderr.includes('--request-id ' + id));
      assert.ok(!error.stderr.includes('management-session'));
      return true;
    });
  }
  // Revocation retains the generic uncertain-write recovery contract.
  await assert.rejects(command(['tokens', 'revoke', '2'], env), error => {
    assert.equal(error.stdout, '');
    assert.match(error.stderr, /写入结果未确认/);
    assert.match(error.stderr, /先查询核对，不要盲目重试/);
    return true;
  });
  assert.deepEqual(seen.map(request => request.method), ['POST', 'POST', 'DELETE']);
});

test('令牌管理使用独立会话凭据，签发、列表、撤销保持输出契约', async context => {
  const responses = [];
  const record = {
    id: 2, name: 'Codex', scopes: ['tasks:read', 'review:read', 'inbox:write'],
    expires_at: '2030-01-01T00:00:00Z', revoked_at: null,
  };
  const { command } = await withServer(context, async (req, res) => {
    let raw = '';
    for await (const chunk of req) raw += chunk;
    responses.push([req.method, req.url, req.headers.authorization, raw ? JSON.parse(raw) : null]);
    res.setHeader('Content-Type', 'application/json');
    if (req.method === 'POST') res.writeHead(201).end(JSON.stringify({ ...record, token: integrationToken, issue_request_id: JSON.parse(raw).issue_request_id }));
    if (req.method === 'GET') res.end(JSON.stringify([record]));
    if (req.method === 'DELETE') res.writeHead(204).end();
  });
  const env = { SLOWLIGHT_SESSION_TOKEN: 'management-session' };
  assert.equal(JSON.parse((await command(['tokens', 'create', 'Codex', '--inbox-write', '--json'], env)).stdout).token, integrationToken);
  assert.deepEqual(JSON.parse((await command(['tokens', 'list', '--json'], env)).stdout), [record]);
  assert.match((await command(['tokens', 'revoke', '2'], env)).stdout, /已撤销/);
  assert.deepEqual(responses, [
    ['POST', '/api/auth/integration-tokens', 'Bearer management-session', { name: 'Codex', inbox_write: true, issue_request_id: responses[0][3].issue_request_id }],
    ['GET', '/api/auth/integration-tokens', 'Bearer management-session', null],
    ['DELETE', '/api/auth/integration-tokens/2', 'Bearer management-session', null],
  ]);
});

test('MCP stdio 握手、工具返回和权限错误使用结构化结果', { timeout: 15000 }, async context => {
  let deny = false;
  const { env } = await withServer(context, async (req, res) => {
    res.setHeader('Content-Type', 'application/json');
    if (req.url === '/api/tasks/today') {
      res.writeHead(deny ? 401 : 200).end(JSON.stringify(deny ? { error: integrationToken } : [task]));
    } else if (req.url === '/api/tasks/42' && req.method === 'GET') {
      res.end(JSON.stringify(task));
    } else if (req.url === '/api/tasks/43') {
      res.end(JSON.stringify({ unexpected: true }));
    } else if (req.url === '/api/tasks/42/complete') {
      res.end(JSON.stringify({ message: 'wrong receipt' }));
    } else if (req.url === '/api/habits/43/checkin') {
      res.writeHead(400).end(JSON.stringify({ error: 'untrusted message', code: 'habit_off_schedule', date: '2026-12-03' }));
    } else if (req.url === '/api/habits/42/checkin') {
      res.writeHead(409).end(JSON.stringify({ error: '起算日不能晚于已有最早记录' }));
    } else if (req.url === '/api/review/today') {
      res.end(JSON.stringify(review));
    } else {
      res.writeHead(403).end(JSON.stringify({ error: integrationToken }));
    }
  });
  const child = spawn(process.execPath, [entry, 'mcp', 'serve'], {
    env: { ...env, SLOWLIGHT_TOKEN: integrationToken },
    stdio: ['pipe', 'pipe', 'pipe'],
  });
  context.after(() => { if (child.exitCode === null) child.kill(); });
  let stderr = '';
  child.stderr.setEncoding('utf8').on('data', chunk => { stderr += chunk; });
  const lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]();
  let sequence = 0;
  async function request(method, params) {
    const id = ++sequence;
    child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n');
    for (;;) {
      const line = await lines.next();
      assert.equal(line.done, false, 'stdio 提前结束');
      const message = JSON.parse(line.value);
      if (message.id === id) {
        assert.equal(message.error, undefined, JSON.stringify(message.error));
        return message.result;
      }
    }
  }
  const init = await request('initialize', {
    protocolVersion: '2025-11-25', capabilities: {}, clientInfo: { name: 'slowlight-test', version: '1' },
  });
  assert.equal(init.serverInfo.name, 'slowlight');
  child.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n');
  const inventory = await request('tools/list');
  assert.deepEqual(inventory.tools.map(tool => tool.name).sort(), mcpRoutes.map(mcpToolName).sort());
  assert.ok(inventory.tools.every(tool => tool.outputSchema.type === 'object'));
  const call = (name, args = {}) => request('tools/call', { name, arguments: args });
  assert.deepEqual((await call('get_today_tasks')).structuredContent.tasks, [{ ...task, due_date: null }]);
  assert.deepEqual((await call('get_today_review')).structuredContent, review);
  assert.deepEqual((await call('tasks_get', { id: 42 })).structuredContent, { status: 200, body: task });
  const malformed = await call('tasks_get', { id: 43 });
  assert.equal(malformed.isError, true);
  assert.equal(malformed.structuredContent.code, 'invalid_response');
  const unknownWrite = await call('tasks_patch_complete', { id: 42, confirm: true, body: { is_completed: true, expected_completed: false } });
  assert.equal(unknownWrite.isError, true);
  assert.equal(unknownWrite.structuredContent.code, 'write_unconfirmed');
  const conflict = await call('habits_post_checkin', { id: 42, confirm: true, body: { client_key: knownRequestId } });
  assert.equal(conflict.isError, true);
  assert.equal(conflict.structuredContent.code, 'conflict');
  assert.match(conflict.structuredContent.message, /起算日不能晚于已有最早记录/);
  const offSchedule = await call('habits_post_checkin', { id: 43, confirm: true, body: { client_key: knownRequestId } });
  assert.equal(offSchedule.isError, true);
  assert.equal(offSchedule.structuredContent.code, 'habit_off_schedule');
  assert.equal(offSchedule.structuredContent.date, '2026-12-03');
  assert.ok(!JSON.stringify(offSchedule).includes('untrusted message'));
  const scopedDenied = await call('habits_list');
  assert.equal(scopedDenied.isError, true);
  assert.equal(scopedDenied.structuredContent.http_status, 403);
  const denied = await call('add_to_inbox', { title: task.title, request_id: knownRequestId });
  assert.equal(denied.isError, true);
  assert.equal(denied.structuredContent.http_status, 403);
  assert.equal(denied.structuredContent.request_id, knownRequestId);
  deny = true;
  const revoked = await call('get_today_tasks');
  assert.equal(revoked.isError, true);
  assert.equal(revoked.structuredContent.http_status, 401);
  assert.ok(!JSON.stringify(revoked).includes(integrationToken));
  const closed = once(child, 'exit');
  child.stdin.end();
  assert.deepEqual(await closed, [0, null]);
  assert.equal(stderr, '');
});

test('长期令牌签发使用明确有效期，永久列表正确显示', async context => {
  const requests = [];
  const record = {id: 7, name: 'agent', scopes: ['tasks:read'], expires_at: null, revoked_at: null};
  const { command } = await withServer(context, async (req, res) => {
    let raw = '';
    for await (const chunk of req) raw += chunk;
    requests.push(raw ? JSON.parse(raw) : null);
    res.writeHead(req.method === 'POST' ? 201 : 200, {'Content-Type':'application/json'});
    res.end(JSON.stringify(req.method === 'POST' ? {...record, issue_request_id: requests.at(-1).issue_request_id, expires_at: requests.at(-1).expires_in_days === 0 ? null : '2030-01-01T00:00:00Z', token: integrationToken} : [record]));
  });
  const env = { SLOWLIGHT_SESSION_TOKEN: 'management-session' };
  const result = JSON.parse((await command(['tokens','create','agent','--expires-in','never','--json'],env)).stdout);
  assert.equal(result.expires_at, null);
  assert.equal(requests[0].expires_in_days, 0);
  assert.match((await command(['tokens','list'],env)).stdout,/永久/);
  await command(['tokens','create','agent','--expires-in','365','--json'],env);
  assert.equal(requests[2].expires_in_days, 365);
  const id = '12345678-1234-4234-8234-123456789abc';
  await command(['tokens','create','agent','--no-default-reads','--scope','tasks:read','--request-id',id,'--json'],env);
  assert.equal(requests[3].include_default_reads,false);
  assert.equal(requests[3].issue_request_id,id);
  assert.deepEqual(requests[3].scopes,['tasks:read']);
});

test('签发响应丢失后保留稳定请求 ID；409 不再次显示明文', async context => {
  const id = '12345678-1234-4234-8234-123456789abc';
  const requests = [];
  const { command } = await withServer(context, async (req, res) => {
    let raw = '';
    for await (const chunk of req) raw += chunk;
    requests.push(JSON.parse(raw));
    if (requests.length === 1) { req.socket.destroy(); return; }
    res.writeHead(409, {'Content-Type':'application/json'}).end('{}');
  });
  const args = ['tokens','create','agent','--request-id',id];
  const env = {SLOWLIGHT_SESSION_TOKEN:'management-session'};
  for (let i=0;i<2;i++) {
    await assert.rejects(command(args,env), error => {
      assert.match(error.stderr, new RegExp(id));
      assert.ok(!error.stdout.includes('sl_int_'));
      return true;
    });
  }
  assert.equal(requests.length,2);
  assert.deepEqual(requests[0],requests[1]);
});
