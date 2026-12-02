import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { createServer } from 'node:http';
import { once } from 'node:events';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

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
  return (args, overrides = {}) => run(process.execPath, [entry, ...args], {
    env: { ...env, ...overrides },
  });
}

test('三个命令使用正式路由，支持 JSON 和可读输出', async context => {
  const requests = [];
  const command = await withServer(context, async (req, res) => {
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
  const command = await withServer(context, async (req, res) => {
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
  const command = await withServer(context, (req, res) => {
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
