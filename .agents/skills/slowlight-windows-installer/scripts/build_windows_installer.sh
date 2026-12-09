#!/usr/bin/env bash
# Slowlight Windows 安装包一键构建（Windows / Git Bash）
# 用法: bash .agents/skills/slowlight-windows-installer/scripts/build_windows_installer.sh [--pull] [--version X] [--skip-build]
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$SELF_DIR/slowlight_installer_checks.mjs"

# 定位仓库根：优先按项目级 skill 的相对层级，其次退回当前目录的 git 仓库
REPO_ROOT=""
CAND="$SELF_DIR/../../../.."
if [ -f "$CAND/client/pubspec.yaml" ]; then
  REPO_ROOT="$(cd "$CAND" && pwd)"
else
  REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || true)"
fi
if [ -z "$REPO_ROOT" ] || [ ! -f "$REPO_ROOT/client/pubspec.yaml" ]; then
  echo "ERROR: 未找到 Slowlight 仓库根（client/pubspec.yaml）" >&2
  exit 1
fi
cd "$REPO_ROOT"

PULL=0
SKIP_BUILD=0
VERSION=""
while [ $# -gt 0 ]; do
  case "$1" in
    --pull)        PULL=1 ;;
    --skip-build)  SKIP_BUILD=1 ;;
    --version)
      if [ $# -lt 2 ] || [ -z "${2:-}" ]; then
        echo "ERROR: --version 缺少版本号" >&2
        exit 1
      fi
      VERSION="$2"; shift ;;
    -h|--help)     node "$CHECK" help; exit 0 ;;
    *) echo "ERROR: 未知参数 $1（用 --help 查看用法）" >&2; exit 1 ;;
  esac
  shift
done

export SLOWLIGHT_VERSION_OVERRIDE="$VERSION"

echo "=== [1/7] 前置校验 ==="
node "$CHECK" prereq

echo "=== [2/7] 代码状态 ==="
if [ "$PULL" -eq 1 ]; then
  if [ -n "$(git status --porcelain)" ]; then
    echo "ERROR: 工作区不干净，拒绝 --pull。请先提交或暂存改动。" >&2
    exit 1
  fi
  git fetch origin
  git merge --ff-only origin/main
else
  echo "跳过拉取（未指定 --pull）"
fi
git log -1 --oneline

VERSION="$(SLOWLIGHT_VERSION_OVERRIDE="$VERSION" node "$CHECK" version)"
echo "VERSION=$VERSION"

if [ "$SKIP_BUILD" -eq 0 ]; then
  # 构建来源注入：关于页的「客户端代码 Hash / 客户端提交时间」来自这里。
  # 漏掉这两个 define，客户端会诚实地显示「未注入」，不会伪造 checkout 或本地时间。
  BUILD_COMMIT="$(git -C "$REPO_ROOT" rev-parse HEAD)"
  BUILD_COMMIT_TIME="$(git -C "$REPO_ROOT" show -s --format=%cI HEAD)"
  if [ -n "$(git -C "$REPO_ROOT" status --porcelain -- client)" ]; then
    BUILD_COMMIT="${BUILD_COMMIT}-dirty"
  fi
  echo "=== [3/7] flutter build windows --release（dart-define + 构建来源） ==="
  # #596 起内置 UI 字体由 scripts/fonts/prepare.py 在构建时生成，输出目录
  # client/assets/fonts/generated/ 被 .gitignore 排除、不入库；不先准备会导致
  # flutter build 报 assets/fonts/generated/* 缺失，原生 keyhook 也找不到
  # native_font_families.h。prepare.py 自带 manifest 幂等检查，重复调用几乎零成本。
  echo "准备内置 UI 字体：scripts/fonts/prepare.py"
  if ! python scripts/fonts/prepare.py; then
    echo "WARN: 默认 pip 源安装 fonttools==4.63.0 失败，回退 pypi.org 官方源重试" >&2
    PIP_INDEX_URL="https://pypi.org/simple" python scripts/fonts/prepare.py
  fi
  echo "BUILD_COMMIT=$BUILD_COMMIT"
  echo "BUILD_COMMIT_TIME=$BUILD_COMMIT_TIME"
  (cd client && /e/DevTools/Flutter/flutter/bin/flutter.bat build windows --release \
    --dart-define-from-file=.dart_defines.json \
    --dart-define=SLOWLIGHT_BUILD_COMMIT_HASH="$BUILD_COMMIT" \
    --dart-define=SLOWLIGHT_BUILD_COMMIT_TIME="$BUILD_COMMIT_TIME")
else
  echo "=== [3/7] 跳过构建（--skip-build），复用现有 Release ==="
fi

echo "=== [4/7] 校验 app.so 服务端地址 ==="
node "$CHECK" appso

echo "=== [5/7] 归档旧安装包 ==="
node "$CHECK" archive

echo "=== [6/7] Inno Setup 编译 ==="
(
  cd client/windows/installer
  SLOWLIGHT_WINDOWS_VERSION="$VERSION" ../../../.build-tools/inno6/ISCC.exe slowlight.iss
)

echo "=== [7/7] 产物校验 ==="
node "$CHECK" result

echo "=== DONE ==="
git status --short || true
