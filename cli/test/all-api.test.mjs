import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { spawn } from 'node:child_process';
import { test } from 'node:test';
import { Command } from 'commander';
import { apiRoutes, recordRoutes, routeCommand, routePath } from '../dist/routes.js';
import { registerApiCommands } from '../dist/api_commands.js';
import { mcpRoutes, additionalMcpRoutes, recordMcpRoutes, mcpToolName, mcpRouteDefinition, mcpRequest } from '../dist/mcp_routes.js';

test('every registered server HTTP route has exactly one CLI command and the correct auth mode', () => {
  const go = readFileSync(new URL('../../server/cmd/main.go', import.meta.url), 'utf8');
  const expected = [...go.matchAll(/^\s*(r|api)\.(GET|POST|PUT|PATCH|DELETE)\("([^"]+)"([^\n]*)/gm)]
    .map(([, receiver, method, path, args]) => ({
      method,
      path: (receiver === 'api' ? '/api' : '') + path,
      auth: receiver === 'api' || args.includes('AuthMiddleware()') ? 'session'
        : args.includes('integrationTokens.Authorize') ? 'business' : 'public',
      ...(args.includes('integrationTokens.Authorize') ? {
        mcpScope: args.match(/Authorize\("([^"]+)"\)/)?.[1] ??
          ({ ScopeTasksRead: 'tasks:read', ScopeReviewRead: 'review:read', ScopeInboxWrite: 'inbox:write' })[args.match(/Authorize\(handler\.(\w+)\)/)?.[1]],
      } : {}),
    }));
  assert.ok(go.includes('handler.RegisterRecordCRUDRoutes('));
  assert.ok(go.includes('handler.RegisterRecordSourceRoutes('));
  for (const file of ['record_intents.go','record_config_api.go','record_source_api.go']) {
    const source = readFileSync(new URL('../../server/internal/handler/'+file,import.meta.url),'utf8');
    for(const [,method,path,args] of source.matchAll(/^\s*r\.(GET|POST|PUT|PATCH|DELETE)\("([^"]+)"([^\n]*)/gm)){
      const business=args.includes('tokens.Authorize');
      expected.push({method,path,auth:business?'business':'session',
        ...(business?{mcpScope:args.match(/Authorize\("([^"]+)"\)/)?.[1]??
          (args.includes('Authorize(ScopeRecordIngest)')?'mcp:records:ingest':undefined)}:{})});
    }
  }
  assert.ok(expected.length > 100);
  assert.deepEqual(apiRoutes, expected);
  const program = new Command();
  registerApiCommands(program);
  const api = program.commands.find(c => c.name() === 'api');
  const registered = api.commands.filter(c => c.name() !== 'list')
    .flatMap(group => group.commands.map(command => group.name() + ' ' + command.name()));
  const wanted = apiRoutes.map(route => {
    const { group, action, params } = routeCommand(route);
    assert.ok(!routePath(route, params.map(() => '123')).includes(':'));
    return group + ' ' + action;
  });
  assert.equal(new Set(wanted).size, wanted.length);
  assert.deepEqual(registered.sort(), wanted.sort());
});

test('path values cannot redirect a request to a different route', () => {
  const route = apiRoutes.find(r => r.path === '/api/tasks/:id' && r.method === 'GET');
  assert.equal(routePath(route, ['123']), '/api/tasks/123');
  for (const value of ['../auth/profile', '/', '\\', '.', '..', '']) {
    assert.throws(() => routePath(route, [value]));
  }
});

test('full commands preserve method, query, JSON body, auth and actual response', async t => {
  const received = [];
  const knowledge = new Map();
  const server = createServer(async (req, res) => {
    let body = '';
    for await (const chunk of req) body += chunk;
    received.push({ method: req.method, url: req.url, auth: req.headers.authorization, body });
    if (req.url === '/api/auth/github/callback?code=test') {
      res.writeHead(302, { location: '/done' }).end();
      return;
    }
    if (['Bearer sl_int_revoked', 'Bearer sl_int_denied'].includes(req.headers.authorization)) {
      res.writeHead(req.headers.authorization === 'Bearer sl_int_revoked' ? 401 : 403, {'content-type': 'application/json'}).end('{}');
      return;
    }
    if (req.method === 'POST' && req.url === '/api/inbox' && req.headers.authorization === 'Bearer sl_int_test') {
      res.writeHead(201, {'content-type': 'application/json'}).end(JSON.stringify({id:42,title:JSON.parse(body).title,request_id:req.headers['idempotency-key'],status:'created'}));
      return;
    }
    if (req.method === 'POST' && req.url === '/api/daily-knowledge') {
      const item = JSON.parse(body);
      const key = JSON.stringify([item.source,item.external_id]);
      const old = knowledge.get(key);
      if (old && JSON.stringify(old.item) !== JSON.stringify(item)) {
        res.writeHead(409, {'content-type':'application/json'}).end(JSON.stringify({code:'knowledge_identity_conflict',error:'private detail'}));
        return;
      }
      const id = old?.id ?? knowledge.size + 1;
      knowledge.set(key,{id,item});
      res.writeHead(old ? 200 : 201, {'content-type':'application/json'}).end(JSON.stringify({id,source:item.source,external_id:item.external_id,status:old?'unchanged':'created'}));
      return;
    }
    if (req.url === '/api/tasks/999') {
      req.socket.destroy();
      return;
    }
    if (req.method === 'DELETE') {
      res.writeHead(204).end();
      return;
    }
    res.writeHead(req.method === 'POST' ? 201 : 200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ status: 'server-result' }));
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const url = 'http://127.0.0.1:' + server.address().port;
  const run = (args, input = '', extra = {}) => new Promise((resolve, reject) => {
    const child = spawn(process.execPath, ['dist/index.js', ...args], {
      env: { ...process.env, SLOWLIGHT_URL: url + '/api', SLOWLIGHT_SESSION_TOKEN: 'session-test',
        SLOWLIGHT_TOKEN: '', SLOWLIGHT_RECORDS_PREVIEW: '', ...extra },
      stdio: ['pipe', 'pipe', 'pipe'],
    });
    let out = '', err = '';
    child.stdout.on('data', chunk => out += chunk);
    child.stderr.on('data', chunk => err += chunk);
    child.on('error', reject);
    child.on('close', code => resolve({ code, out, err }));
    child.stdin.end(input);
  });
  const catalog = await run(['api', 'list', '--json']);
  assert.equal(catalog.code, 0);
  assert.equal(JSON.parse(catalog.out).length, apiRoutes.length);
  const publicHealth = await run(['api', 'health', 'list'], '', { SLOWLIGHT_SESSION_TOKEN: '', SLOWLIGHT_TOKEN: '' });
  assert.equal(publicHealth.code, 0, publicHealth.err);
  assert.equal(received.at(-1).url, '/health');
  assert.equal(received.at(-1).auth, undefined);
  const read = await run(['api', 'tasks', 'list', '--query', 'q=a b', '--query', 'page=2']);
  assert.equal(read.code, 0, read.err);
  assert.equal(received.at(-1).url, '/api/tasks?q=a+b&page=2');
  assert.equal(received.at(-1).auth, 'Bearer session-test');
  assert.equal(JSON.parse(read.out).status, 200);

  const tokenRead = await run(['api', 'tasks', 'list'], '', { SLOWLIGHT_TOKEN: 'sl_int_test' });
  assert.equal(tokenRead.code, 0, tokenRead.err);
  assert.equal(received.at(-1).auth, 'Bearer sl_int_test');
  const tokenWrite = await run(['api', 'tasks', 'create', '--confirm', '--body-file', '-'], '{"title":"agent"}', { SLOWLIGHT_TOKEN: 'sl_int_test', SLOWLIGHT_SESSION_TOKEN: '' });
  assert.equal(tokenWrite.code, 0, tokenWrite.err);
  assert.equal(received.at(-1).auth, 'Bearer sl_int_test');
  const receipt = await run(['api', 'inbox', 'create', '--confirm', '--body-file', '-', '--request-id', '12345678-1234-1234-1234-123456789abc'], '{"title":"agent"}', {SLOWLIGHT_TOKEN:'sl_int_test'});
  assert.equal(receipt.code, 0, receipt.err);
  assert.equal(JSON.parse(receipt.out).body.request_id, '12345678-1234-1234-1234-123456789abc');
  for (const [token, status] of [['sl_int_revoked', 401], ['sl_int_denied', 403]]) {
    const beforeReject = received.length;
    const result = await run(['api', 'tasks', 'list'], '', {SLOWLIGHT_TOKEN:token});
    assert.notEqual(result.code, 0);
    assert.match(result.err, new RegExp('HTTP '+status));
    assert.equal(received.length, beforeReject + 1);
    assert.equal(received.at(-1).auth, 'Bearer '+token);
  }
  const knowledgeBody = {source:'agent',external_id:'2026-12-10:worktree',publish_day:'2026-12-10',title:'Worktree',category:'Git',summary:'summary',body:'body',minutes:2};
  const knowledgeOther = {...knowledgeBody,external_id:'2026-12-10:mcp',title:'MCP'};
  const push = item => run(['api','daily-knowledge','create','--confirm','--body-file','-'],JSON.stringify(item),{SLOWLIGHT_TOKEN:'sl_int_test'});
  for (const item of [knowledgeBody,knowledgeOther]) {
    const result = await push(item);
    assert.equal(result.code,0,result.err);
    assert.equal(JSON.parse(result.out).body.status,'created');
    assert.deepEqual(JSON.parse(received.at(-1).body),item);
  }
  const replay = await push(knowledgeBody);
  assert.equal(replay.code,0,replay.err);
  assert.equal(JSON.parse(replay.out).body.status,'unchanged');
  const collision = await push({...knowledgeBody,title:'Changed'});
  assert.notEqual(collision.code,0);
  assert.match(collision.err,/external_id/);
  assert.match(collision.err,/HTTP 409/);
  assert.doesNotMatch(collision.err,/private detail/);
  const help = await run(['api','daily-knowledge','create','--help']);
  assert.equal(help.code,0,help.err);
  assert.match(help.out,/同一天可推送多篇/);
  const beforeSessionOnly = received.length;
  const sessionOnly = await run(['api', 'auth', 'get-profile'], '', { SLOWLIGHT_TOKEN: 'sl_int_test', SLOWLIGHT_SESSION_TOKEN: '' });
  assert.notEqual(sessionOnly.code, 0);
  assert.equal(received.length, beforeSessionOnly);
  const before = received.length;
  const refused = await run(['api', 'tasks', 'delete', '1']);
  assert.notEqual(refused.code, 0);
  assert.equal(received.length, before);
  const badAuth = await run(['api', 'tasks', 'list'], '', { SLOWLIGHT_SESSION_TOKEN: 'sl_int_test' });
  assert.notEqual(badAuth.code, 0);
  assert.equal(received.length, before);

  const update = await run(['api', 'tasks', 'update', '42', '--confirm', '--body-file', '-'], '{"title":"changed"}');
  assert.equal(update.code, 0, update.err);
  assert.equal(received.at(-1).method, 'PUT');
  assert.equal(received.at(-1).url, '/api/tasks/42');
  assert.deepEqual(JSON.parse(received.at(-1).body), { title: 'changed' });
  const checkin = await run(['api', 'habits', 'post-checkin', '42', '--confirm', '--body-file', '-'], '{"count_value":1,"client_key":"1234567890123456"}');
  assert.equal(checkin.code, 0, checkin.err);
  assert.equal(JSON.parse(checkin.out).status, 201);
  assert.equal(received.at(-1).url, '/api/habits/42/checkin');
  const patch = await run(['api', 'tasks', 'patch-complete', '42', '--confirm', '--body-file', '-'], '{"is_completed":true,"expected_completed":false}');
  assert.equal(patch.code, 0, patch.err);
  assert.equal(received.at(-1).method, 'PATCH');
  const beforeGuard = received.length;
  const unsafe = await run(['api', 'tasks', 'update', '42', '--confirm', '--body-file', '-'], '{"is_completed":true}');
  assert.notEqual(unsafe.code, 0);
  assert.equal(received.length, beforeGuard);
  const deleted = await run(['api', 'tasks', 'delete', '42', '--confirm']);
  assert.equal(deleted.code, 0, deleted.err);
  assert.deepEqual(JSON.parse(deleted.out), { status: 204, body: null });

  const callback = await run(['api', 'auth', 'get-github-callback', '--confirm', '--query-file', '-'], '{"code":"test"}');
  assert.equal(callback.code, 0, callback.err);
  assert.deepEqual(JSON.parse(callback.out), { status: 302, body: null, location: '/done' });
  assert.equal(received.at(-1).auth, undefined);
  const beforeFailure = received.length;
  const failed = await run(['api', 'tasks', 'update', '999', '--confirm']);
  assert.notEqual(failed.code, 0);
  assert.match(failed.err, /写入结果未确认/);
  assert.equal(received.length, beforeFailure + 1);
});

test('MCP scopes and tool names cover precisely the explicitly authorized routes', () => {
  const source = readFileSync(new URL('../../server/internal/handler/integration_token.go', import.meta.url), 'utf8');
  const declared = [...source.matchAll(/"(mcp:[^"]+)":\s*true/g)].map(m => m[1]);
  if (source.includes('ScopeRecordIngest: true')) declared.push('mcp:records:ingest');
  declared.sort();
  const scopes = [...new Set(additionalMcpRoutes.map(r => r.mcpScope))].sort();
  assert.deepEqual(scopes, declared);
  assert.equal(mcpRoutes.length, apiRoutes.filter(r => r.auth === 'business' && !r.path.endsWith('/records/import')).length);
  assert.equal(new Set(mcpRoutes.map(mcpToolName)).size, mcpRoutes.length);
  assert.ok(mcpRoutes.every(r => !new RegExp('^/api/(auth|sync|migration|integration|caldav|webhooks|feishu)(/|$)').test(r.path)));
  for (const route of additionalMcpRoutes) {
    const def = mcpRouteDefinition(route);
    assert.equal(def.annotations.readOnlyHint, route.method === 'GET');
    assert.ok(def.description.includes(route.mcpScope));
    if (route.method !== 'GET') assert.equal(def.inputSchema.safeParse({}).success, false);
  }
});

test('every MCP response contract rejects missing or malformed receipts', () => {
  for (const route of additionalMcpRoutes) {
    const definition = mcpRouteDefinition(route);
    assert.equal(definition.outputSchema.safeParse({status: 200, body: 'not a JSON object or list'}).success, false, definition.name);
    assert.equal(definition.outputSchema.safeParse({status: 200}).success, false, definition.name);
  }
  const definition = name => mcpRouteDefinition(additionalMcpRoutes.find(r => mcpToolName(r) === name));
  assert.equal(definition('tasks_update').inputSchema.safeParse({id: 1, confirm: true, body: {is_completed: true}}).success, false);
  assert.equal(definition('habits_post_checkin').inputSchema.safeParse({id: 1, confirm: true, body: {}}).success, false);
  assert.equal(definition('habits_post_checkin').inputSchema.safeParse({id: 1, confirm: true, body: {client_key: '1234567890123456'}}).success, true);
  assert.equal(definition('system_tags_delete').inputSchema.safeParse({id: 1, confirm: true}).success, false);
  assert.equal(definition('sessions_post_end').inputSchema.safeParse({confirm: true, body: {session_id: 1}}).success, false);
  assert.equal(definition('sessions_post_start').inputSchema.safeParse({confirm: true, body: {session_type: 'work', require_inactive: false}}).success, false);
  const task = { id: 1, title: 'sample', is_completed: false, extra: 'preserved' };
  assert.deepEqual(definition('tasks_get').outputSchema.parse({status: 200, body: task}).body, task);
  assert.equal(definition('habits_list').outputSchema.safeParse({status: 200, body: null}).success, true);
});

test('record live catalog has 27 routes and eight restricted MCP tools', () => {
  assert.equal(recordRoutes.length,27);
  assert.equal(recordMcpRoutes.length,8);
  const names=apiRoutes.map(route=>{
    const {group,action}=routeCommand(route);return group+' '+action;
  });
  assert.equal(new Set(names).size,names.length);
  assert.ok(recordMcpRoutes.every(r=>r.auth==='business'&&!r.path.endsWith('/import')));
  const lookup=mcpRouteDefinition(recordMcpRoutes.find(r=>r.mcpScope==='mcp:records:ingest'&&r.method==='GET'));
  assert.equal(lookup.inputSchema.safeParse({id:1}).success,false);
  assert.equal(lookup.inputSchema.safeParse({id:1,query:{external_id:'a/b'}}).success,true);
  const write=mcpRouteDefinition(recordMcpRoutes.find(r=>r.method==='PUT'));
  const body={kind:'summary',external_id:'x',type_id:1,title:'result',period_start:'2026-01-01',period_end:'2026-01-01',content_markdown:'body'};
  assert.equal(write.inputSchema.safeParse({id:1,body}).success,false);
  assert.equal(write.inputSchema.safeParse({id:1,confirm:true,body}).success,true);
  assert.equal(write.inputSchema.safeParse({id:1,confirm:true,body:{...body,user_id:99}}).success,false);
});

test('new read-only capabilities have explicit scope and typed receipts', () => {
  for (const [name,scope] of [
    ['tags_get_usage','mcp:tag-impact:read'], ['undo_receipt_list','mcp:undo-receipts:read'],
    ['reminder_get_rest_facts','mcp:rest-facts:read'], ['record_types_list','mcp:record-config:read'],
    ['record_sources_list','mcp:record-config:read'],
  ]) {
    const route = mcpRoutes.find(r=>mcpToolName(r)===name);
    assert.equal(route?.mcpScope,scope);
    assert.equal(route.method,'GET');
    assert.equal(mcpRouteDefinition(route).annotations.readOnlyHint,true);
  }
  const def=name=>mcpRouteDefinition(mcpRoutes.find(r=>mcpToolName(r)===name));
  assert.equal(def('undo_receipt_list').inputSchema.safeParse({}).success,false);
  assert.equal(def('record_types_list').inputSchema.safeParse({}).success,false);
  assert.equal(def('record_types_list').inputSchema.safeParse({query:{kind:'output'}}).success,true);
  assert.equal(def('reminder_get_rest_facts').inputSchema.safeParse({query:{client_key:'rest-'+'a'.repeat(32)}}).success,true);
  assert.equal(def('tags_get_usage').outputSchema.safeParse({status:200,body:{tasks:0,habits:0,sessions:0,reflections:0}}).success,false);
  for(const path of ['/api/outputs','/api/summaries','/api/record-types','/api/record-sources','/api/reminder/rest-facts','/api/habits/:id/occurrences/import','/api/tags/undo']){
    assert.ok(apiRoutes.filter(r=>r.path===path&&r.method!=='GET').every(r=>r.auth==='session'));
  }
});

 test('daily knowledge MCP accepts distinct stable IDs on the same day', () => {
  const route = mcpRoutes.find(r => mcpToolName(r) === 'daily_knowledge_create');
  const def = mcpRouteDefinition(route);
  assert.match(def.description,/同一发布日期可推送多篇/);
  assert.match(def.description,/不可仅用日期/);
  for (const external_id of ['2026-12-10:worktree','2026-12-10:mcp']) {
    const body = {source:'agent',external_id,publish_day:'2026-12-10',title:external_id,category:'AI',summary:'summary',body:'body',minutes:2};
    const args = {confirm:true,body};
    assert.equal(def.inputSchema.safeParse(args).success,true);
    assert.deepEqual(mcpRequest(route,args),{path:'/api/daily-knowledge',body});
    assert.equal(def.outputSchema.safeParse({status:201,body:{id:1,source:body.source,external_id,status:'created'}}).success,true);
  }
});
