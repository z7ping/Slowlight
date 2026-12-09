#!/usr/bin/env node
/**
 * Slowlight Windows 客户端端到端交付：
 *   拉取最新代码 → 构建 setup.exe → 静默安装 → 启动 → 验证 → 收尾复查是否落后远端
 *
 * 用法：
 *   node deliver_windows_client.mjs [--max-rounds N] [--help]
 * 或（推荐，由同目录 .sh 包装）：
 *   bash .agents/skills/slowlight-windows-installer/scripts/deliver_windows_client.sh
 *
 * 设计约定：正常情况下一条命令跑完，不需要人工逐步确认。只有在
 *   git 冲突/diverged/工作区不干净、网络失败、构建或校验失败、安装失败、
 *   启动失败、或连续 N 轮后仍落后远端时，才以非零退出码停下并打印可操作原因。
 * 收尾复查会再 fetch 一次：若构建期间远端又推了新提交，自动整轮重跑（默认最多 3 轮）。
 */
import { spawnSync, spawn } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const SELF_DIR = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(SELF_DIR, '../../../..');
const BUILD_SCRIPT = path.join(SELF_DIR, 'build_windows_installer.sh');
const DIST = path.join(REPO_ROOT, 'dist', 'windows');
const BUILD_LOG = path.join(DIST, 'delivery-build.log');
const INSTALL_LOG = path.join(DIST, 'install.log');
const RELEASE_DIR = path.join(REPO_ROOT, 'client', 'build', 'windows', 'x64', 'runner', 'Release');
const PUBSPEC = path.join(REPO_ROOT, 'client', 'pubspec.yaml');
const DEFINES = path.join(REPO_ROOT, 'client', '.dart_defines.json');

const USAGE = `用法: bash deliver_windows_client.sh [--max-rounds N] [--help]

默认一条命令完成：拉取 → 构建 Inno Setup 安装包 → 静默安装到本机 →
启动客户端 → 校验 app.so / 窗口 → 复查 git 是否落后远端（落后则自动重跑）。

  --max-rounds N   远端在构建后持续推代码时，最多整轮重跑几次（默认 3）
  --help           显示本说明

只有脚本报冲突/错误时才需要人工介入；脚本不会自动改写冲突或绕过错误。`;

let MAX_ROUNDS = 3;
const argv = process.argv.slice(2);
for (let i = 0; i < argv.length; i++) {
  if (argv[i] === '--help' || argv[i] === '-h') { console.log(USAGE); process.exit(0); }
  else if (argv[i] === '--max-rounds') {
    const n = parseInt(argv[++i] || '', 10);
    if (!Number.isFinite(n) || n < 1) fail(`--max-rounds 需要正整数，收到 "${argv[i] || ''}"`);
    MAX_ROUNDS = n;
  } else fail(`未知参数 ${argv[i]}（用 --help 查看用法）`);
}

const toPosix = (p) => p.replace(/\\/g, '/');
const sha256 = (buf) => crypto.createHash('sha256').update(buf).digest('hex');
const sleep = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);

function fail(msg, extra) {
  console.error('\n==================== 交付中止 ====================');
  console.error('ERROR: ' + msg);
  if (extra) console.error(extra);
  console.error('请处理上述问题后重跑本脚本；脚本不会自动改写冲突或绕过错误。');
  console.error('==================================================');
  process.exit(1);
}

function git(args) {
  const r = spawnSync('git', args, { cwd: REPO_ROOT, encoding: 'utf8' });
  if (r.error) fail(`git ${args.join(' ')} 无法执行：${r.error.message}`);
  if (r.status !== 0) fail(`git ${args.join(' ')} 失败（exit=${r.status}）`, (r.stderr || r.stdout || '').trim());
  return (r.stdout || '').trim();
}

/** 子进程环境：PATH 只保留盘符完整条目并前置 Git usr\bin。
 *  继承的 PATH 若含断裂/无盘符条目（如 "s\Mr.wang\..."、孤立相对路径），
 *  MSYS 会把整个 PATH 误判为 POSIX 形式、不再追加 /usr/bin，
 *  构建脚本里 dirname 等 coreutils 会 command not found。 */
function cleanEnv() {
  const keep = (process.env.PATH || '')
    .split(';')
    .filter((p) => /^[A-Za-z]:\\/.test(p));
  return { ...process.env, PATH: ['C:\\Program Files\\Git\\usr\\bin', ...keep].join(';') };
}

/** 实时转发子进程输出，同时留一份日志，返回 { status, error, log } */
function runStream(cmd, args) {
  return new Promise((resolve) => {
    const c = spawn(cmd, args, { cwd: REPO_ROOT, stdio: ['ignore', 'pipe', 'pipe'], env: cleanEnv() });
    let log = '';
    c.stdout.on('data', (d) => { const s = d.toString('utf8'); log += s; process.stdout.write(s); });
    c.stderr.on('data', (d) => { const s = d.toString('utf8'); log += s; process.stderr.write(s); });
    c.on('error', (e) => resolve({ status: -1, error: e, log }));
    c.on('close', (code) => resolve({ status: code, error: null, log }));
  });
}

function runningPids() {
  const r = spawnSync('tasklist', ['/FI', 'IMAGENAME eq Slowlight.exe'], { encoding: 'utf8' });
  if (r.error || r.status !== 0) return [];
  return (r.stdout || '')
    .split(/\r?\n/)
    .filter((x) => /Slowlight\.exe/i.test(x))
    .map((x) => { const m = x.match(/Slowlight\.exe\s+(\d+)/i); return m ? Number(m[1]) : null; })
    .filter((x) => x !== null);
}

function readVersion() {
  const pub = fs.readFileSync(PUBSPEC, 'utf8');
  const m = pub.match(/^version:\s*(\S+)/m);
  if (!m) fail(`无法从 ${PUBSPEC} 读取 version:`);
  return m[1].split('+')[0];
}

function preflight() {
  const dirty = git(['status', '--porcelain']);
  if (dirty) {
    fail('工作区不干净，拒绝拉取（避免覆盖本地改动）',
      '改动文件：\n' + dirty.split('\n').slice(0, 15).join('\n'));
  }
  const f = spawnSync('git', ['fetch', 'origin'], { cwd: REPO_ROOT, encoding: 'utf8' });
  if (f.error || f.status !== 0) fail('git fetch origin 失败（网络 / 凭据 / 远端不可达）', (f.stderr || '').trim());
  if (f.stderr) process.stderr.write(f.stderr);
  const ahead = parseInt(git(['rev-list', '--count', 'origin/main..HEAD']), 10);
  if (ahead > 0) console.log(`WARN: 本地有 ${ahead} 个未推送提交，产物将基于本地 HEAD（非纯远端代码）`);
}

async function build() {
  const started = Date.now();
  console.log('\n=== 构建 Inno Setup 安装包（--pull，约 1-2 分钟）===');
  const r = await runStream('C:/Program Files/Git/usr/bin/bash.exe', [toPosix(BUILD_SCRIPT), '--pull']);
  fs.writeFileSync(BUILD_LOG, r.log);
  if (r.error) fail('无法启动构建脚本（bash 不在 PATH？）', r.error.message);
  if (r.status !== 0) {
    fail('构建脚本失败；常见原因：本地与远端 diverged / 合并冲突 / Flutter 编译错误 / app.so 校验不通过',
      r.log.split(/\r?\n/).slice(-25).join('\n'));
  }
  const version = readVersion();
  const pkg = path.join(DIST, `Slowlight-v${version}-windows-x64-setup.exe`);
  if (!fs.existsSync(pkg)) fail(`未找到产物 ${pkg}`);
  const st = fs.statSync(pkg);
  if (st.mtimeMs < started - 5000) fail(`产物不是本轮生成的（mtime 早于本轮开始）：${pkg}`);
  if (st.size < 1024 * 1024) fail(`产物尺寸异常（${st.size} bytes）：${pkg}`);
  return {
    pkg, version, size: st.size, sha: sha256(fs.readFileSync(pkg)),
    commit: git(['rev-parse', 'HEAD']),
  };
}

function install(built) {
  console.log('\n=== 静默安装（CloseApplications=yes 会关闭正在运行的客户端）===');
  const r = spawnSync(toPosix(built.pkg), [
    '/VERYSILENT', '/NORESTART', '/SUPPRESSMSGBOXES', `/LOG=${toPosix(INSTALL_LOG)}`,
  ], { cwd: REPO_ROOT, stdio: 'ignore' });
  if (r.error) fail('无法启动 setup.exe', r.error.message);
  if (r.status !== 0) fail(`静默安装失败（exit=${r.status}）`, '日志：' + toPosix(INSTALL_LOG));
  if (!fs.existsSync(INSTALL_LOG)) fail(`安装日志未生成：${INSTALL_LOG}`);
  const log = fs.readFileSync(INSTALL_LOG, 'utf8');
  if (!/Installation process succeeded\./.test(log)) {
    fail('安装日志没有 "Installation process succeeded."', log.split(/\r?\n/).slice(-20).join('\n'));
  }
  const m = log.match(/Directory for uninstall files:\s*(.+)/);
  if (!m) fail('无法从安装日志解析实际安装目录（Inno Setup 可能沿用了旧 App Path）');
  const appDir = m[1].trim();

  const problems = [];
  const buildSoPath = path.join(RELEASE_DIR, 'data', 'app.so');
  const instSoPath = path.join(appDir, 'data', 'app.so');
  if (!fs.existsSync(buildSoPath)) problems.push(`构建产物缺少 ${buildSoPath}`);
  if (!fs.existsSync(instSoPath)) problems.push(`安装目录缺少 ${instSoPath}`);
  let host = '';
  try { host = new URL(JSON.parse(fs.readFileSync(DEFINES, 'utf8')).SERVER_URL).hostname; }
  catch (e) { problems.push(`无法读取 .dart_defines.json 的 SERVER_URL：${e.message}`); }
  let appSoSha = '';
  if (fs.existsSync(buildSoPath) && fs.existsSync(instSoPath)) {
    const a = fs.readFileSync(buildSoPath);
    const b = fs.readFileSync(instSoPath);
    appSoSha = sha256(b);
    if (sha256(a) !== appSoSha) problems.push('app.so SHA256 与构建产物不一致');
    if (host && !b.includes(host)) problems.push(`app.so 缺少服务端 host ${host}`);
    if (b.includes('localhost:8080')) problems.push('app.so 含 localhost:8080（连错后端）');
    if (!b.includes(built.commit)) problems.push(`app.so 缺少本轮 commit ${built.commit}`);
  }
  if (problems.length) fail('安装产物复验不通过', problems.map((x) => ' - ' + x).join('\n'));
  return { appDir, appSoSha, host };
}

function launch(appDir) {
  console.log('\n=== 启动客户端并验证窗口 ===');
  const exe = path.join(appDir, 'Slowlight.exe');
  if (!fs.existsSync(exe)) fail(`安装目录缺少 Slowlight.exe：${exe}`);
  const before = runningPids();
  if (before.length) console.log(`WARN: 启动前仍有 ${before.length} 个实例（PID ${before.join(',')}），CloseApplications 应已关闭`);
  const child = spawn(toPosix(exe), [], { cwd: appDir, detached: true, stdio: 'ignore' });
  child.unref();
  const pid = child.pid;
  let stable = false;
  for (let i = 1; i <= 3; i++) {
    sleep(1200);
    const pids = runningPids();
    console.log(`  存活检查 ${i}/3: COUNT=${pids.length} PIDs=${pids.join(',') || '-'}`);
    if (pids.length === 1 && pids[0] === pid) stable = true;
  }
  if (!stable) fail('客户端进程未稳定存活（应为单实例，且 PID 与本次启动一致）',
    '可能原因：启动即崩溃、残留旧实例、或多实例冲突。');

  const t = spawnSync('tasklist', ['/v', '/FI', 'IMAGENAME eq Slowlight.exe'], { encoding: 'buffer' });
  let txt;
  try { txt = new TextDecoder('gbk').decode(t.stdout); }
  catch { txt = (t.stdout || Buffer.alloc(0)).toString('latin1'); }
  const line = (txt.split(/\r?\n/).find((x) => /Slowlight\.exe/i.test(x)) || '').trim();
  if (!/Running/.test(line)) fail('客户端进程状态不是 Running', line);
  if (/\bN\/A\s*$/.test(line)) fail('客户端没有可见窗口（窗口标题为 N/A）', line);
  return { pid, windowLine: line };
}

function recheck() {
  const f = spawnSync('git', ['fetch', 'origin'], { cwd: REPO_ROOT, encoding: 'utf8' });
  if (f.error || f.status !== 0) fail('收尾复查时 git fetch origin 失败', (f.stderr || '').trim());
  if (f.stderr) process.stderr.write(f.stderr);
  return {
    behind: parseInt(git(['rev-list', '--count', 'HEAD..origin/main']), 10),
    ahead: parseInt(git(['rev-list', '--count', 'origin/main..HEAD']), 10),
    status: git(['status', '--short', '--branch']).split('\n')[0],
  };
}

function printSummary(d) {
  const rows = [
    ['PACKAGE', d.pkg],
    ['SIZE', `${d.size} bytes (${(d.size / 1048576).toFixed(2)} MB)`],
    ['SHA256', d.sha],
    ['VERSION', d.version],
    ['HEAD', d.commit],
    ['APP_DIR', d.appDir],
    ['APPSO_SHA256', `${d.appSoSha} (与构建产物一致)`],
    ['SERVER_HOST', `${d.host} ✓ / localhost:8080 ✗`],
    ['PID', String(d.pid)],
    ['WINDOW', d.windowLine],
    ['GIT_STATUS', d.status],
    ['ROUNDS', `${d.round}/${MAX_ROUNDS}`],
  ];
  console.log('\n==================== 交付完成 ====================');
  for (const [k, v] of rows) console.log(`${k.padEnd(14)}= ${v}`);
  console.log('==================================================');
  console.log('未验证：代码签名/SmartScreen、人工点击目视、登录/联网业务链路、卸载后重装。');
}

async function main() {
  fs.mkdirSync(DIST, { recursive: true });
  for (let round = 1; round <= MAX_ROUNDS; round++) {
    console.log(`\n########## 第 ${round}/${MAX_ROUNDS} 轮 ##########`);
    preflight();
    const built = await build();
    const installed = install(built);
    const launched = launch(installed.appDir);
    const rc = recheck();
    if (rc.behind > 0) {
      if (round === MAX_ROUNDS) {
        fail(`连续 ${MAX_ROUNDS} 轮后仍落后远端 ${rc.behind} 个提交（远端持续更新），请人工确认后再跑`);
      }
      console.log(`\n收尾复查：远端在本轮构建后又推了 ${rc.behind} 个提交 → 自动重跑第 ${round + 1} 轮（上一轮产物作废）`);
      continue;
    }
    printSummary({ ...built, ...installed, ...launched, status: rc.status, round });
    if (rc.ahead > 0) console.log(`注意：本地仍有 ${rc.ahead} 个未推送提交（未阻断交付）`);
    return;
  }
}

main().catch((e) => fail('脚本自身异常', e && e.stack ? e.stack : String(e)));
