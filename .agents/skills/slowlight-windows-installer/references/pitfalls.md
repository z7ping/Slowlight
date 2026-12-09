# Windows 安装包：历史踩坑与环境事实

本文件供排查打包失败或复核流程时加载，SKILL.md 只保留执行路径。

## 已发生过的三次误判（务必不要再犯）

1. **把「打包」当成全量测试/CI 门禁**：跑去 `go test ./...`、`npm test`、
   `flutter test`、`flutter build web`。用户当场中断。这些不是交付物。
2. **交付成 zip 免安装目录**：`flutter build windows --release` 后
   `Compress-Archive` 成 zip，并断言「仓库没有 msix / 安装器配置」。
   实际漏查了 `client/windows/installer/slowlight.iss` 与
   `.build-tools/inno6/ISCC.exe`。用户要的一直是 `setup.exe`。
3. **漏 `--dart-define-from-file=.dart_defines.json`**：`data/app.so` 里只有
   `localhost:8080`，客户端连错后端，产物完全不可交付。此坑在 12-03 与 12-04
   各犯一次，是代价最高的一次。

## 本机工具与限制

- 便携 Inno Setup 6.7.4：`.build-tools/inno6/ISCC.exe`。
  2026-11-16 起保留在本机，不必再联网下载便携版；CI 才用 `choco install innosetup`。
- 中文语言包：`client/windows/installer/ChineseSimplified.isl`，来源固定 commit
  `1ff90acc4ed4aee82b1cda43253243deee3daed4`，git blob SHA
  `30d997321197c7c96d8e111e9ddd6c0ca8da5f09`。已落地并校验，正常打包**不需要**
  重跑 `prepare_chinese_messages.ps1`；文件缺失或 SHA 不符时才重跑。
- 本地 Flutter 3.29.0，CI/README 指定 3.29.3；版本差异不影响构建成功。
- 工具链：Go 1.23.4 / Flutter 3.29.0 (Dart 3.7.0) / Node 22 / Python 3.13。
- Bash 工具里直接调 `powershell.exe` 会被安全策略拒绝；需要 PowerShell 能力时走
  PowerShell 工具。coreutils（`ls`/`head`/`tail`/`rm`/`dirname`）可能缺失或 shim
  损坏，确定性检查一律用 Node（见 `slowlight_installer_checks.mjs`）。
- 远端 `origin` 可 fetch；备用远端 `gitea` 会被安全策略拦截，不要用
  `git fetch --all`，用 `git fetch origin`。

## 与 CI 的差异（`.github/workflows/dogfood.yml`）

| 项 | CI (windows-2022) | 本机 |
| --- | --- | --- |
| 服务端地址 | `--dart-define=SERVER_URL="$env:SERVER_URL"`（由 input/vars 给） | `--dart-define-from-file=.dart_defines.json` |
| Inno Setup | `choco install innosetup` + 从 Program Files 找 ISCC | `.build-tools/inno6/ISCC.exe` 便携版 |
| 中文语言包 | 每次跑 `prepare_chinese_messages.ps1` | 已固定，缺失才重跑 |
| 版本号 | 从 `client/pubspec.yaml` 正则取 `version:` 并去掉 `+` 后缀 | 同左 |
| 输出 | `dist/windows/Slowlight-v$version-windows-x64-setup.exe` | 同左 |

CI 会先 `Remove-Item dist\windows -Recurse -Force`；本机流程改为**归档旧包**到
`dist/windows/archive/`，避免丢历史产物。

## `.iss` 关键路径

`client/windows/installer/slowlight.iss`：

- `OutputDir=..\..\..\dist\windows` → 相对脚本目录，故 ISCC 必须在
  `client/windows/installer/` 内执行。
- `Source: "..\..\build\windows\x64\runner\Release\*"` → 打包整个 Release 目录
  （exe + 插件 dll + `data/`）。**不能只拷 `Slowlight.exe`**。
- `SLOWLIGHT_WINDOWS_VERSION` 环境变量决定 `AppVersion` 与输出文件名；未设置时为
  `0.0.0`，会生成错误文件名。
- 另打包 `LICENSE`、`THIRD_PARTY_NOTICES.md`、`app_icon.ico`；缺少这些文件会编译失败。
- 写入 HKCU `Software\Classes\slowlight` URL 协议，安装/卸载会影响注册表。

## 安装（用户说「帮我安装 / 部署到本机」时）

`.iss` 是 `PrivilegesRequired=lowest` + `CloseApplications=yes`，装到**上次安装目录**
（`UsePreviousAppDir=yes`），本机实际是 `E:\Tools\Slowlight\`，不是
`%LOCALAPPDATA%\Programs\Slowlight`。安装会**强制关闭正在运行的 `Slowlight.exe`**。

- **Bash 工具里直接跑 setup.exe 会被 SIGTERM 杀掉**（Exit 1，连 Inno 日志都不生成，
  文件零变化）：两次实测均如此。不要据此判断安装失败，也不要反复重试。
- 正确做法：用 PowerShell `Start-Process -Wait -PassThru`，把 `ExitCode` 和
  `/LOG=` 日志尾部写到 `$env:TEMP` 下的文件再 `Read`（stdout 不回传）。
- 参数：`/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /CLOSEAPPLICATIONS /LOG=<path>`。
- 成功判据：`EXIT_CODE=0` + 日志含 `Installation process succeeded`；
  再核对安装目录 `data/app.so` 的 size/mtime 与 SHA256 **等于**
  `client/build/windows/x64/runner/Release/data/app.so`。
- 只装不启动；要拉起来先问用户，避免弹窗打断。

## 交付边界（每次都要如实说明）

- 未执行：静默安装、实机启动、单实例 smoke（CI 有
  `.github/workflows/windows-smoke.yml`，本机未跑）。
- 无代码签名，Windows SmartScreen 可能拦截。
- `dist/*.exe` 被根 `.gitignore` 忽略；`.build-tools/`、`.workbuddy/`、
  `ChineseSimplified.isl` 在 `.git/info/exclude`（仅本机，不入库）——符合
  `AGENTS.md`「内部工作状态与本机环境信息不得作为公开仓库事实源」。
- 不要顺手清理 `client/build/web` 等无关目录，除非用户明确要求；若上一轮误跑留下，
  可提出但不要擅自删。
