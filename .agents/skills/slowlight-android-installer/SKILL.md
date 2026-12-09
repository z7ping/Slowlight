---
name: slowlight-android-installer
description: One-shot delivery of the Slowlight Android client: pull latest, build the release APK with .dart_defines.json, verify libapp.so inside the APK, stage it as dist/android/Slowlight-v<version>-android-release.apk, then adaptively install and foreground-verify it on the first online adb device (skipped and honestly reported when no device is online), and re-check whether origin/main advanced during the build (auto-retry the whole round if so). Use whenever the user asks to 打包 / 构建 / 出包 Android 客户端 / APK / 安卓安装包 or says 拉取最新代码构建安卓客户端 in the Slowlight workspace. Do NOT use for the Windows installer (slowlight-windows-installer), flutter build web, iOS, or server builds.
agent_created: true
---

# Slowlight Android 安装包（APK）

## 硬规则（先读，不要重新推导）

- 在 Slowlight 里「打包安卓客户端」**恒等于** release APK
  `dist/android/Slowlight-v<version>-android-release.apk`。
  **不是** AAB、不是 `flutter build web`、不是 Windows `setup.exe`、不是全量 CI。
- 一键执行（首选）：

  ```bash
  bash .agents/skills/slowlight-android-installer/scripts/deliver_android_client.sh
  ```

  脚本自动完成 `--pull` 式预检 → 构建 → libapp.so 校验 → 归档命名 →
  自适应安装 → 启动验证前台 → 收尾复查落后远端并自动重跑（默认最多 3 轮）。
  **bash 不可用时**（本机 `bash` 可能解析到 WSL 且缺 node）直接等价执行：

  ```bash
  node .agents/skills/slowlight-android-installer/scripts/deliver_android_client.mjs
  ```

  **只有脚本报冲突或错误时才人工介入**，不要逐步手动重做、不要重新探索仓库。
- **交付构建必须带 `--dart-define-from-file=.dart_defines.json`**（脚本已内置）。
  漏掉时 `libapp.so` 只含 `localhost:8080`，客户端连错后端，产物不可交付。
- **不要用 `client/shell/build_android.sh` 出交付包**：它的 `SERVER_URL` 默认
  `http://localhost:8080/api`，只适合连本地后端的开发自测。
- 产物校验对象是 APK 内的 **`lib/<abi>/libapp.so`**（Android AOT 产物，
  等价 Windows 的 `data/app.so`）：必须含 `.dart_defines.json` 的 `SERVER_URL`
  host、不含 `localhost:8080`、含本轮 commit。任一不满足即停止，不得继续交付。
- **自适应安装**：`adb devices` 有 `state=device` 的设备就安装并启动验证；
  没有则跳过安装/启动，摘要 `DEVICE=none` 如实标注——**不伪造已安装状态**。
- **签名冲突不自动绕过**：本机未配 `SLOWLIGHT_ANDROID_KEYSTORE_PATH` 等
  release 签名环境变量时，release 构建回退 **debug 签名**；设备上已装
  不同签名的官方版本会报 `INSTALL_FAILED_UPDATE_INCOMPATIBLE`，脚本就此停止。
  **是否卸载旧版本（会丢失应用数据）必须人工决定，脚本不会自动 `adb uninstall`。**
- 收尾复查 behind 已内置：每轮结束再 `git fetch` 比较 `HEAD..origin/main`，
  落后则整轮重跑；最终 `git status -sb` 应为 `## main...origin/main` 无 behind。
- 优先直接执行脚本，不列方案、不重跑无关测试、不重复读历史日志。

## 快速执行（首选，一条命令）

从仓库根运行：

```bash
bash .agents/skills/slowlight-android-installer/scripts/deliver_android_client.sh
```

参数：`--max-rounds N`（远端持续推代码时最多整轮重跑几次，默认 3）、`--help`。

正常情况一条命令跑完，脚本末尾打印结构化摘要：
`PACKAGE / SIZE / SHA256 / VERSION / HEAD / LIBAPP_SHA256 / SERVER_HOST /
DEVICE / INSTALL / PID / FOCUS / GIT_STATUS / ROUNDS`，按摘要转述即可。
构建输出实时转发，日志留在 `dist/android/delivery-build.log`。

**只有以下情况脚本才非零退出并打印可操作原因，此时才需要人工介入**：
工作区不干净 / `git fetch` 失败 / 本地与远端 diverged 或合并冲突 /
flutter 构建或 libapp.so 校验失败 / adb 不可用 / 安装失败（含签名冲突）/
进程未稳定单实例或应用未在前台 / 连续 N 轮后仍落后远端。
脚本不会自动改写冲突或绕过错误。

## 安装与启动原理（一键脚本已自动完成，下列为排错依据）

1. **设备发现**：`adb devices` 取第一个 `state=device` 的 serial；
   `unauthorized/offline` 设备打印 WARN（需在手机上允许 USB 调试）但不阻断。
2. **安装**：`adb -s <serial> install -r <pkg>`，校验退出码 0 且输出含 `Success`。
3. **启动**：`adb shell am start -n site.z7ping.slowlight/.MainActivity`；
   检查输出无 `Error/Exception`。
4. **存活验证**：连续 3 次（间隔 2s）`adb shell pidof site.z7ping.slowlight`，
   要求**恰好 1 个 PID**（单实例且稳定；启动即崩溃或多实例都会失败）。
5. **前台验证**：`adb shell dumpsys window` 的 `mCurrentFocus/mFocusedApp`
   行必须包含 `site.z7ping.slowlight`。

## 手工流程（仅在脚本不适用时）

1. 确认前置：`client/.dart_defines.json`（含 `SERVER_URL`）、
   `adb` 在 PATH、Flutter + Android SDK 可用。
2. 需要最新代码时：`git status --porcelain` 为空后
   `git fetch origin && git merge --ff-only origin/main`。
3. 构建（`from-file` + 两个构建来源 define 缺一不可，后两个供关于页展示）：

   ```bash
   cd client
   flutter build apk --release \
     --dart-define-from-file=.dart_defines.json \
     --dart-define=SLOWLIGHT_BUILD_COMMIT_HASH="$(git rev-parse HEAD)" \
     --dart-define=SLOWLIGHT_BUILD_COMMIT_TIME="$(git show -s --format=%cI HEAD)"
   ```

4. 校验 `build/app/outputs/flutter-apk/app-release.apk` 内
   `lib/arm64-v8a/libapp.so`（`tar -tf` / `tar -xf` 可直接读 zip）：
   必须含 `SERVER_URL` 的 host、不含 `localhost:8080`、含本轮 commit hash。
5. 归档旧的 `dist/android/Slowlight-v-*-android-release.apk` 到
   `dist/android/archive/`（文件名带 `YYYYMMDD-HHmm`），再把新 APK 复制为
   `dist/android/Slowlight-v<version>-android-release.apk`。
6. 有设备时按「安装与启动原理」完成安装与前台验证，不要停在产物落盘。

## 关键事实

| 项 | 值 |
| --- | --- |
| 版本号来源 | `client/pubspec.yaml` `version:` 去掉 `+` 后缀，当前 `0.2.0-alpha.2` |
| 包名 / 入口 | `site.z7ping.slowlight` / `site.z7ping.slowlight/.MainActivity` |
| 服务端注入 | `client/.dart_defines.json` → `SERVER_URL`（部署地址不入库，由本机文件提供） |
| 原始构建产物 | `client/build/app/outputs/flutter-apk/app-release.apk`（fat APK，多 ABI） |
| 交付产物 | `dist/android/Slowlight-v<version>-android-release.apk` |
| 归档 | `dist/android/archive/` |
| 校验对象 | APK 内 `lib/arm64-v8a/libapp.so`（无 arm64 时取第一个 `libapp.so`） |
| release 签名 | 环境变量 `SLOWLIGHT_ANDROID_KEYSTORE_PATH` / `_KEY_ALIAS` / `_STORE_PASSWORD` / `_KEY_PASSWORD` 全部非空才启用，否则回退 debug 签名 |
| 设备要求 | `adb devices` 至少一台 `state=device`；无设备时仅构建+校验交付 |
| 忽略规则 | `dist/` 在 `.git/info/exclude`（仅本机、不入库） |

## 交付回报（固定格式）

按一键脚本末尾的结构化摘要转述：产物绝对路径、字节数与 MB、SHA256、
HEAD commit、libapp.so 校验结果、服务端 host、设备 serial（或 none 及原因）、
安装状态、PID、前台焦点行、`git status`、轮次数。
用文件展示工具把 APK 作为交付文件呈现。

**未验证项必须如实写出**：本机是否 release 签名、人工点击目视、登录/联网等
真实业务链路、卸载后重装、多设备并行。已执行的安装与启动必须按实测结果写；
不得把「进程存活」写成「业务功能已验证通过」。

## 资源

- `scripts/deliver_android_client.sh` — **首选**：一键交付薄包装
- `scripts/deliver_android_client.mjs` — 端到端主体（Node）：预检 / 构建 /
  libapp.so 校验 / 归档 / 自适应安装 / 启动前台验证 / behind 自动重跑 / 摘要
- Windows 安装包见 `../slowlight-windows-installer/SKILL.md`（两套 skill 互斥，
  按目标平台选择）
