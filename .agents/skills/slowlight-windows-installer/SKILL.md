---
name: slowlight-windows-installer
description: One-shot delivery of the Slowlight Windows desktop client: pull latest, build the Inno Setup installer (setup.exe) under dist/windows, silently install it locally, launch it, verify app.so and the window, and re-check whether origin/main advanced during the build (auto-retry the whole round if so). Use whenever the user asks to 打包 / 构建 / 出包 Windows 客户端 or says 拉取最新代码构建客户端 / 怎么不是安装包 / 你以前咋弄的 in the Slowlight workspace. Only intervene manually when the script reports a conflict or an error. Do NOT use for Android APK, flutter build web, or server builds.
agent_created: true
---

# Slowlight Windows 安装包（setup.exe）

## 硬规则（先读，不要重新推导）

- 在 Slowlight 里「打包 Windows 客户端」**恒等于** Inno Setup 安装包
  `dist/windows/Slowlight-v<version>-windows-x64-setup.exe`。
  **不是** zip、不是免安装 Release 目录、不是 `flutter build web`、不是全量测试/CI 门禁。
  用户已就此反复纠正，不要再次从零探索仓库或断言「仓库没有安装器配置」。
- 用户说「拉取最新代码构建客户端」= **直接执行一键脚本**
  `bash .agents/skills/slowlight-windows-installer/scripts/deliver_windows_client.sh`：
  脚本自动完成 `--pull` → 构建 → 静默安装 → 启动 → 验证 → 收尾复查是否落后远端，
  落后则整轮自动重跑（默认最多 3 轮）。**只有脚本报冲突或错误时才人工介入**，
  不要逐步手动重做、不要重新探索仓库（2026-12-07 用户明确要求「固化成脚本」）。
- 交付构建**必须**带 `--dart-define-from-file=.dart_defines.json`。漏掉时
  `data/app.so` 只含 `localhost:8080`，客户端连错后端，产物不可交付。
- #596 起 `client/pubspec.yaml` 引用构建时生成的 `assets/fonts/generated/*.ttf`，
  原生 `keyhook/lock_overlay.cpp` 引用 `native_font_families.h`；这些文件被
  `.gitignore` 排除、不入库。`flutter build windows` 前**必须**先跑
  `python scripts/fonts/prepare.py`（已写进 `build_windows_installer.sh` [3/7]，
  自带 manifest 幂等检查；本机 pip 清华镜像缺 `fonttools==4.63.0` 时脚本自动回退
  `PIP_INDEX_URL=https://pypi.org/simple`）。缺这一步会报
  `unable to locate asset entry` + `C1083`，不要误判成合并冲突或代码错误。
- 仓库自带便携 Inno Setup（`.build-tools/inno6/ISCC.exe`）与已校验的中文语言包
  `ChineseSimplified.isl`。不要只查 Program Files 就下结论「本机没有 Inno Setup」，
  也不要用 zip 顶替安装包。
- 优先直接执行脚本，不列方案、不重跑无关测试、不重复读历史日志。

## 快速执行（首选，一条命令）

从仓库根运行：

```bash
bash .agents/skills/slowlight-windows-installer/scripts/deliver_windows_client.sh
```

参数：`--max-rounds N`（远端持续推代码时最多整轮重跑几次，默认 3）、`--help`。

正常情况一条命令跑完，脚本末尾打印结构化摘要：
`PACKAGE / SIZE / SHA256 / VERSION / HEAD / APP_DIR / APPSO_SHA256 / SERVER_HOST / PID / WINDOW / GIT_STATUS / ROUNDS`，
按摘要转述即可，不需要自己逐项查。构建输出实时转发，日志留在
`dist/windows/delivery-build.log` 与 `dist/windows/install.log`。

**只有以下情况脚本才非零退出并打印可操作原因，此时才需要人工介入**：
工作区不干净 / `git fetch` 失败 / 本地与远端 diverged 或合并冲突 /
构建或 app.so 校验失败 / 静默安装失败 / 客户端进程未稳定存活或窗口异常 /
连续 N 轮后仍落后远端。脚本不会自动改写冲突或绕过错误。

**仅构建、不安装不打开**（少数场景）才用旧的 7 步脚本：

```bash
bash .agents/skills/slowlight-windows-installer/scripts/build_windows_installer.sh
```

| 参数 | 作用 |
| --- | --- |
| `--pull` | 先 `git fetch origin` + `git merge --ff-only origin/main`；工作区不干净则拒绝 |
| `--version <ver>` | 覆盖版本号；默认取 `client/pubspec.yaml` 的 `version:` 去掉 `+` 后缀 |
| `--skip-build` | 复用已有 Release 产物，仍执行 app.so 校验与后续打包 |
| `--help` | 打印用法 |

## 安装与启动（一键脚本已自动完成，下列为原理与排错依据）

> 用户 2026-12-07 明确：「拉取最新代码构建客户端」包含构建完成之后安装并打开。

0. **收尾复查 behind 已内置**：脚本每轮结束都会再 `git fetch origin` 并比较
   `HEAD..origin/main`。2026-12-07 实测：脚本 `--pull` 输出 `Already up to date`，
   但构建期间远端又合并了 #557、#558，收尾发现 behind 1 后自动整轮重跑。
   最终 `git status -sb` 应为 `## main...origin/main` 无 behind。
1. **静默安装**：Node `spawnSync` 直调 setup.exe
   `['/VERYSILENT','/NORESTART','/SUPPRESSMSGBOXES','/LOG=...']`
   （Git Bash 直接调 GUI exe 会立刻返回、拿不到真实退出码；`/PARAM` 还有 MSYS 路径转换风险）。
   校验退出码 0 + 日志 `Installation process succeeded.`。
   - `/VERYSILENT` 触发 `.iss` `[Run]` 段的 `skipifsilent`，**不会自动启动**，必须第 3 步手动打开。
   - `CloseApplications=yes` 会先关掉正在运行的旧 `Slowlight.exe`，属正常。
2. **确定实际安装目录**：Inno Setup 会沿用旧安装记录里的 `App Path`，不一定等于
   `.iss` 的 `DefaultDirName={localappdata}\Programs\Slowlight`。脚本从 `/LOG` 读
   `Directory for uninstall files:` 得到真实 `{app}`（本机实测 `E:\Tools\Slowlight`），
   再复验 `data/app.so` 与构建产物 SHA256 一致，且含正确 server host、不含
   `localhost:8080`、含本轮 commit。
3. **启动并验证窗口**：Node `spawn(exe,[],{detached:true,stdio:'ignore'})` + `unref()`
   （PowerShell `Start-Process`、Git Bash 直接调 exe 都不留存进程）；
   连续 3 次 `tasklist` 存活检查要求单实例且 PID 一致，再用 `tasklist /v` 确认
   `Running` + 窗口标题「所行映我 · Slowlight」且非 `N/A`。
4. `reg.exe` 在本环境被安全策略列入黑名单，不要用它查卸载登记项；用安装日志 +
   文件系统验证即可，也不要尝试等价绕过。

## 手工流程（仅在脚本不适用时）

1. 确认前置文件：`.build-tools/inno6/ISCC.exe`、
   `client/windows/installer/ChineseSimplified.isl`（git blob SHA
   `30d997321197c7c96d8e111e9ddd6c0ca8da5f09`）、`client/.dart_defines.json`、
   `client/windows/installer/slowlight.iss`。
2. 需要最新代码时：`git status --porcelain` 为空后
   `git fetch origin && git merge --ff-only origin/main`。
3. 构建前先准备内置 UI 字体（不入库，缺失会让 `flutter build` 直接失败）：
   `python scripts/fonts/prepare.py`（仓库根执行；本机 pip 镜像缺
   `fonttools==4.63.0` 时加 `PIP_INDEX_URL=https://pypi.org/simple`）。
   然后构建（三个 define 缺一不可，后两个供关于页展示客户端代码 Hash / 提交时间）：
   ```bash
   cd client
   flutter build windows --release \
     --dart-define-from-file=.dart_defines.json \
     --dart-define=SLOWLIGHT_BUILD_COMMIT_HASH="$(git rev-parse HEAD)" \
     --dart-define=SLOWLIGHT_BUILD_COMMIT_TIME="$(git show -s --format=%cI HEAD)"
   ```
   工作区有未提交改动时在 Hash 末尾加 `-dirty`。漏掉后两个 define，
   关于页会显示「未注入」——这是诚实状态，不要伪造值。
4. 校验 `client/build/windows/x64/runner/Release/data/app.so`：必须含
   `.dart_defines.json` 里 `SERVER_URL` 的 host，
   且**不含** `localhost:8080`；还应能搜到上面注入的 commit hash。任一不满足即停止，不得继续打包。
5. 归档旧包到
   `dist/windows/archive/Slowlight-v<version>-windows-x64-setup.<YYYYMMDD-HHmm>.exe`。
6. 编译（**必须**在 `client/windows/installer` 目录内执行，因为 `.iss` 里
   `OutputDir` / `Source` 是相对脚本目录的路径）：
   `cd client/windows/installer && SLOWLIGHT_WINDOWS_VERSION=<version> ../../../.build-tools/inno6/ISCC.exe slowlight.iss`
7. 确认 `dist/windows/Slowlight-v<version>-windows-x64-setup.exe` 生成，
   记录大小、SHA256、生成时间。
8. 按「安装与启动」完成安装与打开，不要停在第 7 步。

## 关键事实

| 项 | 值 |
| --- | --- |
| 版本号来源 | `client/pubspec.yaml` `version:` 去掉 `+` 后缀，当前 `0.2.0-alpha.2` |
| 服务端注入 | `client/.dart_defines.json` → `SERVER_URL`（部署地址不入库，由本机 `.dart_defines.json` 提供） |
| 构建前置（#596 起） | `python scripts/fonts/prepare.py` → `client/assets/fonts/generated/`（15 个静态 ttf + `native_font_families.h` + `manifest.json`，不入库）；首次需联网拉固定 SHA 源字体 + 建 venv 装 `fonttools==4.63.0` |
| 编译器 | `.build-tools/inno6/ISCC.exe`（Inno Setup 6.7.4 便携版，本机保留，无需联网下载） |
| 语言包 | `client/windows/installer/ChineseSimplified.isl`，缺失时才运行 `prepare_chinese_messages.ps1` |
| 产物 | `dist/windows/Slowlight-v<version>-windows-x64-setup.exe` |
| 归档 | `dist/windows/archive/` |
| 本机安装目录 | `E:\Tools\Slowlight`（沿用旧 App Path；`.iss` 默认值为 `{localappdata}\Programs\Slowlight`，以 `/LOG` 为准） |
| 忽略规则 | `.build-tools/`、`.workbuddy/`、`ChineseSimplified.isl`、`dist/` 在 `.git/info/exclude`（仅本机、不入库） |

## 交付回报（固定格式）

按一键脚本末尾的结构化摘要转述：产物绝对路径、字节数与 MB、SHA256、
HEAD commit、`git status`、实际安装目录、app.so 复验、PID / 会话 / 窗口标题、
轮次数。用文件展示工具把 setup.exe 作为交付文件呈现。

**未验证项必须如实写出**：单实例交互 smoke、卸载后重装、多版本共存、安装包代码签名
（当前无签名，Windows SmartScreen 可能拦截）、登录/联网等真实业务链路未在本机验证。
已执行的静默安装与实机启动必须按实测结果写；不得把「进程 Running」写成「业务功能已验证通过」。

## 资源

- `scripts/deliver_windows_client.sh` — **首选**：端到端一键交付（薄包装）
- `scripts/deliver_windows_client.mjs` — 端到端主体（Node）：预检 / 构建 / 安装 / 启动 / 验证 / behind 自动重跑 / 摘要
- `scripts/build_windows_installer.sh` — 仅构建的 7 步编排脚本（[3/7] 内含字体准备）
- `scripts/slowlight_installer_checks.mjs` — 前置/校验/归档/产物的确定性检查（Node，无 coreutils 依赖）
- `references/pitfalls.md` — 历史踩坑、CI 流程差异、环境限制
