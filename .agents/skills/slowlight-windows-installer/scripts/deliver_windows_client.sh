#!/usr/bin/env bash
# Slowlight Windows 客户端端到端交付（拉取 → 构建 → 安装 → 打开 → 验证）
# 一条命令跑完；只有脚本报冲突/错误时才需要人工介入。
# 参数原样透传，如 --max-rounds N / --help
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec node "$SELF_DIR/deliver_windows_client.mjs" "$@"
