#!/usr/bin/env node
/**
 * Slowlight Android 客户端端到端交付：
 *   拉取最新代码 → 构建 APK → 校验 libapp.so → 归档/命名产物 →
 *   自适应安装（有 adb 在线设备才装）→ 启动 → 验证前台/存活 → 收尾复查是否落后远端
 *
 * 用法：
 *   node deliver_android_client.mjs [--max-rounds N] [--help]
 * 或（推荐，由同目录 .sh 包装；bash 不可用时直接用 node 调本文件）：
 *   bash .agents/skills/slowlight-android-installer/scripts/deliver_android_client.sh
 *
 * 设计约定（与 Windows 交付脚本一致）：正常一条命令跑完，不需要人工逐步确认。
 * 只有在 git 冲突/diverged/工作区不干净、构建或 libapp.so 校验失败、
 * 安装失败、启动/前台验证失败、或连续 N 轮后仍落后远端时，才非零退出并打印可操作原因。
 * 无在线 adb 设备时不阻断交付：跳过安装与启动，摘要中如实标注 DEVICE=none。
 * 收尾复查会再 fetch：若构建期间远端又推了新提交，自动整轮重跑（默认最多 3 轮）。
 */
import { spawnSync, spawn } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const SELF_DIR = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(SELF_DIR, '../../../..');
const CLIENT = path.join(REPO_ROOT, 'client');
const DIST = path.join(REPO_ROOT, 'dist', 'android');
const ARCHIVE = path.join(DIST, 'archive');
const BUILD_LOG = path.join(DIST, 'delivery-build.log');
const PUBSPEC = path.join(CLIENT, 'pubspec.yaml');
const DEFINES = path.join(CLIENT, '.dart_defines.json');
const RAW_APK = path.join(CLIENT, 'build', 'app', 'outputs', 'flutter-apk', 'app-release.apk');

const PACKAGE_ID = 'site.z7ping.slowlight';
const MAIN_ACTIVITY = 'site.z7ping.slowlight/.MainActivity';

const USAGE = `用法: bash deliver_android_client.sh [--max-rounds N] [--help]

默认一条命令完成：拉取 → 构建 release APK → 校验 libapp.so（服务端地址 /
commit 注入）→ 归档并命名产物 → 有 adb 在线设备则安装并启动验证前台 →
复查 git 是否落后远端（落后则自动重跑）。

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

const sha256 = (buf) => crypto.createHash('sha256').update(buf).digest('hex');
// 读 APK 必须用 Windows 自带 bsdtar（支持 zip）；PATH 里的 GNU tar（如 Git 自带）
// 会报 "This does not look like a tar archive"，盘符冒号还会被 bsdtar 解析成远程主机，
// 因此统一用 System32 绝对路径 + cwd 相对文件名。
const TAR = process.env.SystemRoot
  ? path.join(process.env.SystemRoot, 'System32', 'tar.exe')
  : 'tar';
const sleep = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
const stamp = (d = new Date()) => {
  const p = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}`;
};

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

/** 实时转发子进程输出，同时留一份日志，返回 { status, error, log }
 *  Windows 上 flutter 是 flutter.bat，Node spawn 必须经 shell 才能启动；
 *  本脚本参数不含空格/引号，拼接执行是安全的。 */
function runStream(cmd, args, cwd = REPO_ROOT) {
  return new Promise((resolve) => {
    const c = spawn(cmd, args, {
      cwd,
      stdio: ['ignore', 'pipe', 'pipe'],
      shell: process.platform === 'win32',
    });
    let log = '';
    c.stdout.on('data', (d) => { const s = d.toString('utf8'); log += s; process.stdout.write(s); });
    c.stderr.on('data', (d) => { const s = d.toString('utf8'); log += s; process.stderr.write(s); });
    c.on('error', (e) => resolve({ status: -1, error: e, log }));
    c.on('close', (code) => resolve({ status: code, error: null, log }));
  });
}

function readVersion() {
  const pub = fs.readFileSync(PUBSPEC, 'utf8');
  const m = pub.match(/^version:\s*(\S+)/m);
  if (!m) fail(`无法从 ${PUBSPEC} 读取 version:`);
  return m[1].split('+')[0];
}

function readServerHost() {
  try {
    return new URL(JSON.parse(fs.readFileSync(DEFINES, 'utf8')).SERVER_URL).hostname;
  } catch (e) {
    fail(`无法读取 .dart_defines.json 的 SERVER_URL：${e.message}`);
  }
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
  console.log('\n=== flutter build apk --release（dart-define-from-file + 构建来源）===');
  const commit = git(['rev-parse', 'HEAD']);
  const commitTime = git(['show', '-s', '--format=%cI', 'HEAD']);
  const r = await runStream('flutter', [
    'build', 'apk', '--release',
    '--dart-define-from-file=.dart_defines.json',
    `--dart-define=SLOWLIGHT_BUILD_COMMIT_HASH=${commit}`,
    `--dart-define=SLOWLIGHT_BUILD_COMMIT_TIME=${commitTime}`,
  ], CLIENT);
  fs.writeFileSync(BUILD_LOG, r.log);
  if (r.error) fail('无法启动 flutter（不在 PATH？）', r.error.message);
  if (r.status !== 0) {
    fail('flutter build apk 失败；常见原因：本地与远端 diverged / 编译错误 / Android SDK 或签名配置问题',
      r.log.split(/\r?\n/).slice(-25).join('\n'));
  }
  if (!fs.existsSync(RAW_APK)) fail(`构建结束但未找到 APK：${RAW_APK}`);
  const st = fs.statSync(RAW_APK);
  if (st.mtimeMs < started - 5000) fail(`APK 不是本轮生成的（mtime 早于本轮开始）：${RAW_APK}`);
  if (st.size < 5 * 1024 * 1024) fail(`APK 尺寸异常（${st.size} bytes）：${RAW_APK}`);
  return { rawApk: RAW_APK, version: readVersion(), size: st.size, commit, commitTime };
}

/** 解压 APK 内 libapp.so，校验服务端地址与 commit 注入（Android 的 AOT 产物等价于 Windows 的 app.so） */
function verify(built, host) {
  console.log('\n=== 校验 APK 内 libapp.so（服务端地址 / commit 注入）===');
  const tmp = path.join(DIST, '.verify');
  fs.rmSync(tmp, { recursive: true, force: true });
  fs.mkdirSync(tmp, { recursive: true });

  // bsdtar 会把 "F:\..." 的盘符冒号解析成远程主机语法，必须 cwd 到 APK 目录用相对名。
  const apkDir = path.dirname(built.rawApk);
  const apkName = path.basename(built.rawApk);
  const ls = spawnSync(TAR, ['-tf', apkName], { cwd: apkDir, encoding: 'utf8' });
  if (ls.error || ls.status !== 0) fail('无法列出 APK 内容（tar 不可用？）', (ls.stderr || ls.error?.message || '').trim());
  const entries = (ls.stdout || '').split(/\r?\n/).filter(Boolean);
  const soEntries = entries.filter((e) => /(^|\/)libapp\.so$/.test(e));
  if (!soEntries.length) fail('APK 内未找到 libapp.so（构建产物不完整？）', entries.slice(0, 20).join('\n'));
  const entry = soEntries.find((e) => e.includes('arm64-v8a')) || soEntries[0];

  const ex = spawnSync(TAR, ['-xf', apkName, '-C', tmp, entry], { cwd: apkDir, encoding: 'utf8' });
  if (ex.error || ex.status !== 0) fail(`解压 ${entry} 失败`, (ex.stderr || '').trim());
  const soPath = path.join(tmp, entry.replace(/\//g, path.sep));
  if (!fs.existsSync(soPath)) fail(`解压后未找到 ${soPath}`);
  const buf = fs.readFileSync(soPath);
  fs.rmSync(tmp, { recursive: true, force: true });

  const problems = [];
  if (!buf.includes(host)) problems.push(`libapp.so 缺少服务端 host ${host}`);
  if (buf.includes('localhost:8080')) problems.push('libapp.so 含 localhost:8080（连错后端）');
  if (!buf.includes(built.commit)) problems.push(`libapp.so 缺少本轮 commit ${built.commit}`);
  if (problems.length) fail('libapp.so 校验不通过（产物不可交付）', problems.map((x) => ' - ' + x).join('\n'));
  console.log(`OK  : ${entry} ${buf.length} bytes | ${host}: true | localhost:8080: false | commit ${built.commit.slice(0, 7)}: true`);
  return { libappSha: sha256(buf), libappEntry: entry };
}

/** 归档旧的正式产物，并把本轮 APK 落到带版本号的交付名 */
function stage(built) {
  const pkg = path.join(DIST, `Slowlight-v${built.version}-android-release.apk`);
  if (fs.existsSync(pkg)) {
    fs.mkdirSync(ARCHIVE, { recursive: true });
    const archived = path.join(ARCHIVE, `Slowlight-v${built.version}-android-release.${stamp()}.apk`);
    fs.renameSync(pkg, archived);
    console.log(`\n=== 归档旧 APK -> ${archived} (${fs.statSync(archived).size} bytes) ===`);
  }
  fs.copyFileSync(built.rawApk, pkg);
  const st = fs.statSync(pkg);
  return { pkg, size: st.size, sha: sha256(fs.readFileSync(pkg)) };
}

/** adb 在线设备：返回第一台 state=device 的 serial，没有则 null */
function firstDevice() {
  const r = spawnSync('adb', ['devices'], { encoding: 'utf8' });
  if (r.error) fail('adb 不可用（Android SDK platform-tools 不在 PATH？）', r.error.message);
  if (r.status !== 0) fail('adb devices 失败', (r.stderr || '').trim());
  const rows = (r.stdout || '').split(/\r?\n/).slice(1).map((l) => l.trim()).filter(Boolean);
  const online = rows.filter((l) => /\tdevice$/.test(l)).map((l) => l.split(/\s+/)[0]);
  const blocked = rows.filter((l) => /\t(unauthorized|offline|recovery)$/.test(l));
  if (blocked.length) console.log(`WARN: 有设备未就绪（需在设备上允许 USB 调试）：${blocked.join('；')}`);
  return online[0] || null;
}

function adb(serial, args) {
  return spawnSync('adb', ['-s', serial, ...args], { encoding: 'utf8' });
}

function shellPid(serial) {
  const r = adb(serial, ['shell', 'pidof', PACKAGE_ID]);
  if (r.status !== 0) return [];
  return (r.stdout || '').trim().split(/\s+/).filter((x) => /^\d+$/.test(x)).map(Number);
}

/** 自适应安装：有在线设备则安装并启动验证；无设备返回 installed:false 由摘要如实标注 */
function install(built) {
  const serial = firstDevice();
  if (!serial) {
    console.log('\n=== 无在线 adb 设备：跳过安装与启动（产物仍已校验交付）===');
    return { device: 'none', installed: false, reason: 'no-online-device' };
  }
  console.log(`\n=== 安装到设备 ${serial}（-r 覆盖安装；签名不一致会失败，脚本不自动卸载）===`);
  const r = adb(serial, ['install', '-r', built.pkg]);
  const out = `${r.stdout || ''}${r.stderr || ''}`;
  if (r.error) fail('adb 无法执行', r.error.message);
  if (r.status !== 0 || !/Success/.test(out)) {
    fail('APK 安装失败',
      out.trim() + '\n常见原因：设备上已装不同签名的版本（INSTALL_FAILED_UPDATE_INCOMPATIBLE）。' +
      '\n是否卸载旧版本（会丢失应用数据）需人工决定，脚本不会自动卸载。');
  }
  return { device: serial, installed: true };
}

function launch(inst) {
  console.log(`\n=== 启动 ${MAIN_ACTIVITY} 并验证前台/存活 ===`);
  const before = shellPid(inst.device);
  if (before.length) console.log(`WARN: 启动前应用已在运行（PID ${before.join(',')}），覆盖安装后可能已被系统回收`);
  const st = adb(inst.device, ['shell', 'am', 'start', '-n', MAIN_ACTIVITY]);
  const out = `${st.stdout || ''}${st.stderr || ''}`;
  if (st.status !== 0 || /Error|Exception/i.test(out)) fail('am start 启动失败', out.trim());

  let pids = [];
  for (let i = 1; i <= 3; i++) {
    sleep(2000);
    pids = shellPid(inst.device);
    console.log(`  存活检查 ${i}/3: COUNT=${pids.length} PIDs=${pids.join(',') || '-'}`);
  }
  if (pids.length !== 1) fail('应用进程未稳定为单实例（启动即崩溃或残留多实例）',
    `当前 PID：${pids.join(',') || '(无)'}`);

  const w = adb(inst.device, ['shell', 'dumpsys', 'window']);
  // 多屏设备每个 display 各有一组焦点行；副屏可能为 null，任一屏命中即在前台。
  const focusLines = (w.stdout || '').split(/\r?\n/).filter((l) => /mCurrentFocus|mFocusedApp/.test(l));
  const hit = focusLines.find((l) => l.includes(PACKAGE_ID));
  if (!hit) {
    fail('应用未处于前台（mCurrentFocus 不含本包名）',
      focusLines.map((l) => l.trim()).filter(Boolean).join(' | ') || '(dumpsys window 未找到焦点行)');
  }
  return { pid: pids[0], focus: hit.trim().replace(/\s+/g, ' ').slice(0, 160) };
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
    ['LIBAPP_SHA256', `${d.libappSha} (${d.libappEntry}，校验通过)`],
    ['SERVER_HOST', `${d.host} ✓ / localhost:8080 ✗`],
    ['DEVICE', d.installed ? d.device : `${d.device} (${d.reason}，未安装未启动)`],
    ['INSTALL', d.installed ? 'Success' : 'skipped'],
    ['PID', d.installed ? String(d.pid) : '-'],
    ['FOCUS', d.installed ? d.focus : '-'],
    ['GIT_STATUS', d.status],
    ['ROUNDS', `${d.round}/${MAX_ROUNDS}`],
  ];
  console.log('\n==================== 交付完成 ====================');
  for (const [k, v] of rows) console.log(`${k.padEnd(14)}= ${v}`);
  console.log('==================================================');
  console.log('未验证：代码签名（本地多为 debug 签名）、人工点击目视、登录/联网业务链路、卸载后重装、多设备并行。');
}

async function main() {
  fs.mkdirSync(DIST, { recursive: true });
  for (let round = 1; round <= MAX_ROUNDS; round++) {
    console.log(`\n########## 第 ${round}/${MAX_ROUNDS} 轮 ##########`);
    preflight();
    const host = readServerHost();
    const built = await build();
    const verified = verify(built, host);
    const staged = stage(built);
    const inst = install({ ...built, ...staged });
    const launched = inst.installed ? launch(inst) : { pid: null, focus: '-' };
    const rc = recheck();
    if (rc.behind > 0) {
      if (round === MAX_ROUNDS) {
        fail(`连续 ${MAX_ROUNDS} 轮后仍落后远端 ${rc.behind} 个提交（远端持续更新），请人工确认后再跑`);
      }
      console.log(`\n收尾复查：远端在本轮构建后又推了 ${rc.behind} 个提交 → 自动重跑第 ${round + 1} 轮（上一轮产物作废）`);
      continue;
    }
    printSummary({ ...built, ...staged, ...verified, ...inst, ...launched, host, status: rc.status, round });
    if (rc.ahead > 0) console.log(`注意：本地仍有 ${rc.ahead} 个未推送提交（未阻断交付）`);
    return;
  }
}

main().catch((e) => fail('脚本自身异常', e && e.stack ? e.stack : String(e)));
