#!/usr/bin/env python3
"""运行 Fx 契约和核心页面回归，输出可追溯的设计一致性检查结果。"""
from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TARGETS = (
    "test/ui",
    "test/widgets/fx_form_size_contract_test.dart",
    # Real consumers of the shared navigation, segmented controls and menus.
    "test/screens/home_screen_test.dart",
    "test/screens/today_workspace_test.dart",
    "test/screens/dashboard_partial_loading_test.dart",
    "test/screens/task_compact_layout_test.dart",
    "test/screens/habit_tool_screen_test.dart",
    "test/screens/calendar_screen_test.dart",
    "test/screens/stats_screen_test.dart",
    "test/screens/settings_appearance_rest_test.dart",
    "test/screens/ai_settings_screen_test.dart",
    "test/screens/migration_history_dialog_test.dart",
    "test/screens/feishu_screen_mode_switch_test.dart",
    "test/screens/daily_todo_mapping_preview_test.dart",
    "test/widgets/habit_editor_sheet_test.dart",
    "test/widgets/habit_editor_v3_recovery_test.dart",
    "test/widgets/task_detail_sheet_test.dart",
    # Remaining formal page entries and settings subflows (existing tests).
    "test/screens/login_screen_test.dart",
    "test/screens/quadrant_screen_test.dart",
    "test/screens/pomodoro_screen_test.dart",
    "test/screens/search_screen_test.dart",
    "test/screens/weekly_review_screen_test.dart",
    "test/screens/task_month_tab_test.dart",
    "test/screens/time_distribution_screen_test.dart",
    "test/screens/list_manage_screen_test.dart",
    "test/screens/system_tag_screen_test.dart",
    "test/screens/settings_account_ux_test.dart",
    "test/screens/settings_logout_s05_test.dart",
    "test/screens/settings_p17_verification_test.dart",
    "test/screens/settings_screen_navigation_test.dart",
    "test/screens/migration_preview_dialog_test.dart",
    "test/screens/conflict_screen_test.dart",
    "test/screens/p1_compat_integration_safety_test.dart",
    "test/screens/caldav_screen_test.dart",
    "test/screens/webhook_screen_test.dart",
    "test/screens/p1_review_save_guard_test.dart",
    "test/widgets/rest_overlay_test.dart",
    "test/widgets/review_period_workspace_test.dart",
    "test/screens/reminder_screen_test.dart",
    "test/screens/about_screen_test.dart",
    "test/screens/account_profile_editor_test.dart",
    "test/screens/access_token_manager_test.dart",
    "test/widgets/sync_status_badge_test.dart",
    "test/screens/diagnostics_screen_test.dart",
    "test/screens/feishu_flow_direct_entry_test.dart",
    "test/screens/feishu_screen_test.dart",
    "test/screens/p1_feishu_sync_feedback_test.dart",
    "test/screens/p1_first_use_entry_test.dart",
    "test/screens/p0_data_load_states_test.dart",
    "test/screens/p0_partial_create_test.dart",
    "test/screens/ui_recovery_flow_test.dart",
    "test/screens/task_create_sheet_test.dart",
)


# A successful but incomplete Flutter stream cannot certify UI-32.
REQUIRED_CASES = (
    "UI-32 TargetPlatform.android 按需帮助默认关闭、可访问、可开启并返回",
    "UI-32 TargetPlatform.windows 按需帮助默认关闭、可访问、可开启并返回",
    "UI-32 Android 紧凑帮助折叠项保留 44dp 点击区",
    "UI-32 无说明时不保留空白文字节点",
    "UI-32 空白说明不产生弹窗副标题",
    "UI-32 空白副标题不占据行空间",
    "UI-32 空白反馈说明不渲染额外文本",
    "UI-32 搜索初始状态不重复搜索范围",
    "P14 已确认空清单在刷新和失败时不能冒充当前空态",
    "P15 已确认空标签在刷新失败后保留历史空态并可重试",
    "Android 空轨迹无重复说明且保留记录观察入口",
    "UI-32 今天部分来源失败保留已确认记录与重试",
    "UI-32 近30天无重复口径且习惯不能冒充任务活动",
    "UI-32 每周回顾部分失败保留真实状态且无重复说明",
    "UI-32 习惯编辑规则按需展示且明确拒绝后保留草稿",
    "UI-32 每日TODO映射去除操作说明且技术ID默认隐藏",
    "UI-32 本地账号模式状态明确且长说明按需查看",
    "UI-32 Windows 时间选择说明默认隐藏且可打开关闭",
    "UI-32 回顾复盘说明按需查看且未知指标及工具保留",
    "UI-32 休息提醒 TargetPlatform.windows 规则默认隐藏且可打开关闭",
    "UI-32 休息提醒 TargetPlatform.android 规则默认隐藏且可打开关闭",
    "Android 360dp 四格等高撑满正文，唯一新建入口且没有顶部摘要",
    "UI-32 Webhook TargetPlatform.android 实际帮助入口默认隐藏且可打开关闭",
    "UI-32 Webhook TargetPlatform.windows 实际帮助入口默认隐藏且可打开关闭",
    "UI-32 TargetPlatform.windows 空白字段说明无额外占位且真实错误可见",
    "UI-32 TargetPlatform.android 空白字段说明无额外占位且真实错误可见",
)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path, help="可选 JSON 结果路径；建议置于 client/build 下")
    parser.add_argument("--preflight", type=Path, help="首次 UI 写入前的临时 JSON 施工契约")
    parser.add_argument("--skills-root", type=Path, default=ROOT.parent / "agent-swe-skills")
    parser.add_argument("--knowledge-root", type=Path, default=ROOT.parent / "product-internal" / "slowlight")
    args = parser.parse_args()
    if args.preflight is not None:
        script = args.skills_root.resolve() / "skills" / "ui-design" / "scripts" / "preflight.py"
        if not script.is_file():
            print(f"[设计预检] 缺少共享 Skill：{script}", file=sys.stderr)
            return 2
        return subprocess.run([sys.executable, str(script), "--project", str(ROOT),
                               "--knowledge", str(args.knowledge_root.resolve()),
                               "--contract", str(args.preflight.resolve())], check=False).returncode
    errors = [f"缺少检查目标：client/{target}" for target in TARGETS
              if not (ROOT / "client" / target).exists()]
    flutter = shutil.which("flutter")
    if not flutter:
        errors.append("未找到 Flutter，请将项目所用 SDK 加入 PATH")
    command = [flutter or "flutter", "test", "--no-pub", "--machine", *TARGETS]
    failures = []
    passed_cases = set()
    counts = {"通过": 0, "失败": 0, "跳过": 0}
    print("[设计检查] 运行 Fx 契约及核心页面入口回归。", flush=True)
    if errors:
        for error in errors:
            print(f"[设计检查] {error}", file=sys.stderr)
        result = 2
    else:
        # 参数列表调用，兼容 Windows flutter.bat；不拼接用户提供的 shell 文本。
        tests = {}
        finished = False
        runner_success = False
        events = None
        if args.report:
            args.report.parent.mkdir(parents=True, exist_ok=True)
            events = args.report.with_suffix(".events.jsonl").open("w", encoding="utf-8")
        try:
            process = subprocess.Popen(command, cwd=ROOT / "client", stdout=subprocess.PIPE,
                                       stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace")
            for line in process.stdout:
                if events:
                    events.write(line)
                try:
                    event = json.loads(line)
                except json.JSONDecodeError:
                    if line.strip():
                        print(line.rstrip(), flush=True)
                    continue
                if not isinstance(event, dict):
                    continue
                kind = event.get("type")
                if kind == "done":
                    finished = True
                    runner_success = event.get("success") is True
                elif kind == "testStart":
                    item = event["test"]
                    tests[item["id"]] = {"名称": item["name"], "错误": []}
                elif kind == "error":
                    test = tests.setdefault(event.get("testID"), {"名称": "测试加载", "错误": []})
                    test["错误"].append(event.get("error", ""))
                elif kind == "testDone":
                    test = tests.get(event["testID"], {"名称": "未知测试", "错误": []})
                    if event.get("skipped"):
                        if not event.get("hidden", False):
                            counts["跳过"] += 1
                    elif event.get("result") != "success":
                        counts["失败"] += 1
                        failures.append(test)
                        print(f"[设计检查] 失败：{test['名称']}", flush=True)
                    elif not event.get("hidden", False):
                        counts["通过"] += 1
                        if event["testID"] in tests:
                            passed_cases.add(test["名称"])
            result = process.wait()
            if result == 0 and (not finished or not runner_success):
                errors.append("Flutter 未返回完整的成功结束事件，不能认定检查通过")
                result = 1
            if result == 0 and (counts["通过"] == 0 or counts["失败"] or counts["跳过"]):
                errors.append("必需契约测试存在未执行、失败或无有效通过结果")
                result = 1
            missing_cases = sorted(set(REQUIRED_CASES) - passed_cases)
            if missing_cases:
                errors.append("缺少必需 UI-32 测试通过记录：" + "；".join(missing_cases))
                if result == 0:
                    result = 1
        except OSError as error:
            errors.append(str(error))
            print(f"[设计检查] 无法启动 Flutter：{error}", file=sys.stderr)
            result = 2
        finally:
            if 'process' in locals() and process.poll() is None:
                process.terminate()
                process.wait()
            if events:
                events.close()
    if args.report:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        head = subprocess.run(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True,
                              capture_output=True, check=False).stdout.strip()
        dirty = subprocess.run(["git", "status", "--porcelain"], cwd=ROOT, text=True,
                               capture_output=True, check=False).stdout.strip()
        args.report.write_text(json.dumps({
            "时间UTC": datetime.now(timezone.utc).isoformat(),
            "提交": head, "工作区有未提交改动": bool(dirty),
            "检查目标": list(TARGETS), "退出码": result,
            "统计": counts, "失败测试": failures, "启动错误": errors,
            "UI-32 必需测试": list(REQUIRED_CASES),
            "UI-32 未确认通过": sorted(set(REQUIRED_CASES) - passed_cases),
            "契约检查": "通过" if result == 0 else "失败或未能执行",
            "整页视觉验收": "未执行", "真实设备验收": "未执行",
            "说明": "测试覆盖共享组件契约与列出的页面入口，整页视觉和真实设备另验。",
        }, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"[设计检查] 通过{counts['通过']} / 失败{counts['失败']} / 跳过{counts['跳过']}。")
    print(f"[设计检查] {'通过' if result == 0 else '失败'}；整页视觉与真实设备验收仍须单独执行。")
    return result


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    sys.stderr.reconfigure(encoding="utf-8")
    raise SystemExit(main())
