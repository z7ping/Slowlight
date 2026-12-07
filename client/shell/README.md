# Slowlight 构建脚本

## 平台构建矩阵

| 脚本 | 平台 | 运行环境 | 状态 |
|------|------|----------|------|
| `build_android.sh` | Android APK | Flutter + Android SDK | 可用 |
| `build_linux.sh` | Linux 桌面 | Flutter + GTK3 | 可用 |
| `build_windows.ps1` | Windows | PowerShell 7 + Flutter + Visual Studio | 可用 |
| `build_windows.sh` | Windows 兼容入口 | 能调用 `pwsh.exe` 的 Bash | 可选 |
| `build_macos.sh` | macOS | Flutter + Xcode | 可用 |
| `build_ios.sh` | iOS | Flutter + Xcode | 可用 |
| `release.sh` | GitHub Release 制品上传 | GitHub CLI | 可选 |

## 快速开始

本地构建使用 `client/pubspec.yaml` 中 `environment.flutter` 固定的 SDK 版本，与 GitHub Actions 共用同一版本来源。执行 `flutter --version` 核对本地 SDK 后再构建。

```bash
# 1. 构建
cd client
SERVER_URL=https://slowlight.example.com/api ./shell/build_android.sh v0.2.0

# Windows 请使用 PowerShell 7
pwsh -File .\shell\build_windows.ps1 -Version 0.2.0 -ServerUrl https://slowlight.example.com/api

# 2. 可选：向已存在的 GitHub tag 上传制品
gh auth login
./shell/release.sh build/app/outputs/flutter-apk/app-release.apk v0.2.0
```

## 服务器地址注入

Android、Linux 和 Windows 构建脚本通过 `SERVER_URL` 注入 API 地址；未设置时使用 `http://localhost:8080/api`，适合本地或自托管环境。Windows PowerShell 脚本也可以通过 `-ServerUrl` 显式传入。仓库不保存官方环境或贡献者私有环境的固定地址。

```bash
SERVER_URL=https://slowlight.example.com/api ./shell/build_android.sh v0.2.0
```

Dart 端通过 `String.fromEnvironment('SERVER_URL')` 读取。正式预览包优先由 `.github/workflows/` 中的 GitHub Actions 构建和发布，服务地址放在 Repository Variables 中，签名材料放在 Repository Secrets 中。

所有脚本都会在构建前检查必要命令和宿主平台，并在结束前确认预期产物确实存在。版本参数只用于本地制品文件名；应用内部版本仍以 `client/pubspec.yaml` 为准。

## 发布边界

`release.sh` 不创建或删除 tag，也不会删除已有 Release。它只针对已经推送到 GitHub 的 tag 创建预发布版本或补充上传制品。默认使用当前 Git 仓库；需要指定其它仓库时设置 `GH_REPO=owner/repository`。

字体准备：各平台构建脚本统一调用 `scripts/fonts/prepare.py`，需要 Python 3.10+（含 venv）。首次准备从固定上游获取字体并创建隔离工具环境，之后复用本机缓存。直接执行 Flutter 命令前，在仓库根目录运行 `python scripts/fonts/prepare.py`。

字体离线准备：在联网环境先设置 `SLOWLIGHT_FONT_CACHE` 为可跨 checkout 复用的缓存目录，运行准备脚本；再用 `python -m pip download --only-binary=:all: --no-deps fonttools==4.63.0 -d <缓存目录>/wheels` 缓存工具 wheel。将缓存目录带到离线环境，设置相同路径的 `SLOWLIGHT_FONT_CACHE` 和 `SLOWLIGHT_FONT_OFFLINE=1` 后执行现有构建脚本。源字体按固定 Git blob SHA 验证；缺失/损坏时明确失败，不联网、不替换为系统字体。若本机已安装固定版本 FontTools，则不需要 wheel。此入口只保证字体准备可离线，Flutter、Gradle 等其他依赖仍需预先缓存。

每次准备（含缓存命中）输出 Inter、Noto Sans SC 与总未压缩字体字节数；实际 APK/Windows 安装包大小与冷启动耗时需单独对比。Windows 原生休息遮罩私有加载同一安装包中的两个 400 字重文件，使用构建时提取的实际 GDI family 名，加载/选择失败走既有 Flutter 回退，不再硬编码系统字体；计时数字使用 Inter 400（原 300 无对应内置字重）。
