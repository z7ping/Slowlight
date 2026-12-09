#!/usr/bin/env bash
# Slowlight Android 客户端端到端交付（拉取 → 构建 APK → 校验 → 自适应安装 → 启动验证 → 收尾复查）
# 一条命令跑完；只有脚本报冲突/错误时才需要人工介入。
# 参数原样透传，如 --max-rounds N / --help
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec node "$SELF_DIR/deliver_android_client.mjs" "$@"
