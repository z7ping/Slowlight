"""验证检查入口不会吞掉失败、缺SDK或不完整结果。"""
import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import check


class RunnerTests(unittest.TestCase):
    def run_case(self, events, code, sdk="flutter", required_cases=()):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "client/test/ui").mkdir(parents=True)
            for target in check.TARGETS:
                if target == "test/ui":
                    continue
                test_file = root / "client" / target
                test_file.parent.mkdir(parents=True, exist_ok=True)
                test_file.touch()
            report = root / "report.json"
            process = SimpleNamespace(stdout=iter(json.dumps(e) + "\n" for e in events),
                                      wait=lambda: code, poll=lambda: code)
            with patch.object(check, "ROOT", root), patch.object(check, "REQUIRED_CASES", required_cases), \
                 patch.object(check.shutil, "which", return_value=sdk), \
                 patch.object(check.subprocess, "Popen", return_value=process), \
                 patch.object(check.subprocess, "run", return_value=SimpleNamespace(stdout="test-head")), \
                 patch("sys.argv", ["check.py", "--report", str(report)]), \
                 contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                result = check.main()
            return result, json.loads(report.read_text(encoding="utf-8"))

    def test_success_requires_complete_stream_and_keeps_device_unverified(self):
        result, report = self.run_case([[], {"type": "testDone", "testID": 1, "result": "success"},
                                       {"type": "done", "success": True}], 0)
        self.assertEqual(result, 0)
        self.assertEqual(report["统计"]["通过"], 1)
        self.assertEqual(report["真实设备验收"], "未执行")
        self.assertIn("test/screens/home_screen_test.dart", report["检查目标"])
        self.assertIn("test/screens/task_compact_layout_test.dart", report["检查目标"])
        self.assertIn("test/screens/habit_tool_screen_test.dart", report["检查目标"])

    def test_failure_is_preserved_with_test_name(self):
        result, report = self.run_case([
            {"type": "testStart", "test": {"id": 1, "name": "违规样例"}},
            {"type": "error", "testID": 1, "error": "禁止绕过Fx"},
            {"type": "testDone", "testID": 1, "result": "failure"},
            {"type": "done", "success": False}], 1)
        self.assertEqual(result, 1)
        self.assertEqual(report["失败测试"][0]["名称"], "违规样例")

    def test_truncated_stream_cannot_pass_even_with_zero_exit_code(self):
        result, _ = self.run_case([], 0)
        self.assertNotEqual(result, 0)

    def test_zero_visible_tests_cannot_pass(self):
        result, _ = self.run_case([{"type": "done", "success": True}], 0)
        self.assertNotEqual(result, 0)

    def test_skipped_required_test_cannot_pass(self):
        result, report = self.run_case([
            {"type": "testDone", "testID": 1, "result": "success"},
            {"type": "testDone", "testID": 2, "result": "success", "skipped": True},
            {"type": "done", "success": True}], 0)
        self.assertNotEqual(result, 0)
        self.assertEqual(report["统计"]["跳过"], 1)

    def test_reported_failure_cannot_pass_with_zero_exit(self):
        result, report = self.run_case([
            {"type": "testDone", "testID": 1, "result": "success"},
            {"type": "testDone", "testID": 2, "result": "failure"},
            {"type": "done", "success": True}], 0)
        self.assertNotEqual(result, 0)
        self.assertEqual(report["统计"]["失败"], 1)

    def test_missing_required_ui32_case_fails_even_with_other_passes(self):
        result, report = self.run_case([
            {"type": "testStart", "test": {"id": 1, "name": "other"}},
            {"type": "testDone", "testID": 1, "result": "success"},
            {"type": "done", "success": True}], 0, required_cases=("required",))
        self.assertNotEqual(result, 0)
        self.assertEqual(report["UI-32 未确认通过"], ["required"])

    def test_required_ui32_case_must_have_named_visible_success(self):
        result, report = self.run_case([
            {"type": "testStart", "test": {"id": 1, "name": "required"}},
            {"type": "testDone", "testID": 1, "result": "success"},
            {"type": "done", "success": True}], 0, required_cases=("required",))
        self.assertEqual(result, 0)
        self.assertEqual(report["UI-32 未确认通过"], [])

    def test_hidden_case_does_not_satisfy_required_ui32(self):
        result, report = self.run_case([
            {"type": "testStart", "test": {"id": 1, "name": "required"}},
            {"type": "testDone", "testID": 1, "result": "success", "hidden": True},
            {"type": "testDone", "testID": 2, "result": "success"},
            {"type": "done", "success": True}], 0, required_cases=("required",))
        self.assertNotEqual(result, 0)
        self.assertEqual(report["UI-32 未确认通过"], ["required"])

    def test_missing_sdk_fails_and_produces_report(self):
        result, report = self.run_case([], 0, sdk=None)
        self.assertEqual(result, 2)
        self.assertTrue(report["启动错误"])


if __name__ == "__main__":
    unittest.main()
