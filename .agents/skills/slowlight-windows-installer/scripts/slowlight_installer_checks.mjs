// Slowlight Windows 安装包的确定性检查与归档（Node 22+，无 coreutils 依赖）
// 子命令: help | version | prereq | appso | archive | result
// 版本号可经环境变量 SLOWLIGHT_VERSION_OVERRIDE 覆盖。
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { execFileSync } from 'node:child_process';

const repo = process.cwd();
const P = (...parts) => path.join(repo, ...parts);

const ISL_BLOB_SHA = '30d997321197c7c96d8e111e9ddd6c0ca8da5f09';
const ISCC = P('.build-tools/inno6/ISCC.exe');
const ISL = P('client/windows/installer/ChineseSimplified.isl');
const ISS = P('client/windows/installer/slowlight.iss');
const DEFINES = P('client/.dart_defines.json');
const PUBSPEC = P('client/pubspec.yaml');
const RELEASE = P('client/build/windows/x64/runner/Release');
const APPSO = P('client/build/windows/x64/runner/Release/data/app.so');
const DIST = P('dist/windows');
const ARCHIVE = P('dist/windows/archive');

const fail = (msg) => { console.error('FAIL: ' + msg); process.exit(1); };
const ok = (msg) => console.log('OK  : ' + msg);

function readVersion() {
  const override = (process.env.SLOWLIGHT_VERSION_OVERRIDE || '').trim();
  if (override) return override;
  const lines = fs.readFileSync(PUBSPEC, 'utf8').split(String.fromCharCode(10));
  const line = lines.map((l) => l.trim()).find((l) => l.startsWith('version:'));
  if (!line) fail('client/pubspec.yaml 缺少 version: 行');
  const v = line.slice('version:'.length).trim().split('+')[0];
  if (!v) fail('无法从 pubspec.yaml 解析版本号');
  return v;
}

function readServerHost() {
  let json;
  try {
    json = JSON.parse(fs.readFileSync(DEFINES, 'utf8'));
  } catch (e) {
    fail('client/.dart_defines.json 无法解析: ' + e.message);
  }
  if (!json.SERVER_URL) fail('client/.dart_defines.json 缺少 SERVER_URL');
  let host;
  try {
    host = new URL(json.SERVER_URL).host;
  } catch (e) {
    fail('SERVER_URL 不是合法 URL: ' + json.SERVER_URL);
  }
  if (/^(localhost|127\.0\.0\.1)(:|$)/i.test(host)) {
    fail('.dart_defines.json 指向本地地址（' + host + '），交付包会连错后端');
  }
  return host;
}

const outputName = (v) => `Slowlight-v${v}-windows-x64-setup.exe`;
const pad = (n) => String(n).padStart(2, '0');
function stamp() {
  const d = new Date();
  return `${d.getFullYear()}${pad(d.getMonth() + 1)}${pad(d.getDate())}-${pad(d.getHours())}${pad(d.getMinutes())}`;
}

const cmd = process.argv[2];

if (cmd === 'help') {
  console.log(`用法: bash .agents/skills/slowlight-windows-installer/scripts/build_windows_installer.sh [选项]

  --pull          先 git fetch origin + git merge --ff-only origin/main（要求工作区干净）
  --version <ver> 覆盖版本号（默认读 client/pubspec.yaml 的 version: 去掉 + 后缀）
  --skip-build    复用已有 Release 产物，仍校验 app.so 并执行打包
  --help          显示本说明

产物: dist/windows/Slowlight-v<version>-windows-x64-setup.exe
注意: 交付构建必须带 --dart-define-from-file=.dart_defines.json，否则 app.so
      只含 localhost:8080，客户端连错后端，产物不可交付。`);
  process.exit(0);
}

if (cmd === 'version') {
  console.log(readVersion());
  process.exit(0);
}

if (cmd === 'prereq') {
  const required = [
    [ISCC, '便携 Inno Setup 编译器'],
    [ISL, '中文语言包 ChineseSimplified.isl'],
    [ISS, 'Inno Setup 脚本 slowlight.iss'],
    [DEFINES, 'dart-define 配置'],
    [PUBSPEC, 'client/pubspec.yaml'],
  ];
  for (const [p, label] of required) {
    if (!fs.existsSync(p)) fail(`${label} 不存在: ${p}`);
  }
  ok('便携 Inno Setup: ' + ISCC);
  let sha;
  try {
    sha = execFileSync('git', ['hash-object', '--', ISL], { encoding: 'utf8' }).trim();
  } catch (e) {
    fail('无法计算 ChineseSimplified.isl 的 git blob SHA: ' + e.message);
  }
  if (sha !== ISL_BLOB_SHA) {
    fail(`中文语言包 blob SHA 不匹配，期望 ${ISL_BLOB_SHA}，实际 ${sha}；请运行 prepare_chinese_messages.ps1 重新固定`);
  }
  ok('ChineseSimplified.isl blob SHA: ' + sha);
  ok('SERVER_URL host: ' + readServerHost());
  const v = readVersion();
  ok('版本号: ' + v);
  console.log('OUTPUT: ' + path.join(DIST, outputName(v)));
  process.exit(0);
}

function expectedCommit() {
  const hash = execFileSync('git', ['rev-parse', 'HEAD'], { cwd: repo }).toString().trim();
  const dirty = execFileSync('git', ['status', '--porcelain', '--', 'client'], { cwd: repo }).toString().trim();
  return dirty ? hash + '-dirty' : hash;
}

if (cmd === 'appso') {
  if (!fs.existsSync(APPSO)) fail('app.so 不存在，需先构建: ' + APPSO);
  const b = fs.readFileSync(APPSO);
  const host = readServerHost();
  const hasHost = b.includes(Buffer.from(host));
  const hasLocal = b.includes(Buffer.from('localhost:8080'));
  const commit = expectedCommit();
  const hasCommit = b.includes(Buffer.from(commit));
  console.log(`app.so ${b.length} bytes | ${host}: ${hasHost} | localhost:8080: ${hasLocal} | commit ${commit}: ${hasCommit}`);
  if (!hasHost) {
    fail(`app.so 未包含 ${host} —— 极可能漏了 --dart-define-from-file=.dart_defines.json，产物不可交付`);
  }
  if (hasLocal) {
    fail('app.so 仍含 localhost:8080 默认值 —— 构建未注入 dart-define，产物不可交付');
  }
  if (!hasCommit) {
    fail(`app.so 未包含构建提交 ${commit} —— 漏了 --dart-define=SLOWLIGHT_BUILD_COMMIT_HASH，关于页会显示「未注入」`);
  }
  ok('服务端地址与构建提交注入校验通过');
  process.exit(0);
}

if (cmd === 'archive') {
  const v = readVersion();
  const current = path.join(DIST, outputName(v));
  if (!fs.existsSync(current)) {
    console.log('SKIP: 无旧安装包可归档');
    process.exit(0);
  }
  fs.mkdirSync(ARCHIVE, { recursive: true });
  const target = path.join(ARCHIVE, `Slowlight-v${v}-windows-x64-setup.${stamp()}.exe`);
  fs.copyFileSync(current, target);
  ok('旧包已归档 -> ' + target + ' (' + fs.statSync(target).size + ' bytes)');
  process.exit(0);
}

if (cmd === 'result') {
  const v = readVersion();
  const pkg = path.join(DIST, outputName(v));
  if (!fs.existsSync(pkg)) fail('安装包未生成: ' + pkg);
  const b = fs.readFileSync(pkg);
  const st = fs.statSync(pkg);
  const entries = fs.readdirSync(RELEASE);
  if (entries.length === 0) fail('Release 目录为空: ' + RELEASE);
  console.log('PACKAGE : ' + pkg);
  console.log('SIZE    : ' + b.length + ' bytes (' + (b.length / 1024 / 1024).toFixed(2) + ' MB)');
  console.log('SHA256  : ' + crypto.createHash('sha256').update(b).digest('hex'));
  console.log('MTIME   : ' + st.mtime.toISOString());
  ok('Release 目录条目数: ' + entries.length);
  ok('安装包校验通过');
  console.log('DELIVERABLE=' + pkg);
  process.exit(0);
}

fail('未知子命令: ' + (cmd || '(空)') + '；可用: help | version | prereq | appso | archive | result');
