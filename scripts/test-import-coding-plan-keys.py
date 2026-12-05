import contextlib
import io
import json
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import mock_open, patch


SCRIPT = Path(__file__).with_name("import-coding-plan-keys.sh")
PYTHON = compile(SCRIPT.read_text().split("<<'PY'\n", 1)[1].rsplit("\nPY", 1)[0], str(SCRIPT), "exec")


class CodingPlanKeyImportTests(unittest.TestCase):
    def run_import(self, accounts):
        with (
            patch.object(sys, "argv", ["-", "synthetic.json"]),
            patch("builtins.open", mock_open(read_data=accounts)),
        ):
            exec(PYTHON, {})

    def test_skips_kimi_without_accessing_its_credential(self):
        class Account(dict):
            def get(self, field, default=None):
                if self["provider"] == "kimi" and field != "provider":
                    raise AssertionError("Kimi fields must be skipped")
                return super().get(field, default)

        load = json.load

        def track_access(file):
            return load(file, object_hook=lambda entry: Account(entry) if "provider" in entry else entry)

        accounts = json.dumps({"accounts": [
            {"provider": "kimi", "api_key": "synthetic-kimi"},
            {"provider": "minimax", "api_key": "synthetic-minimax", "label": "Fixture"},
            {"provider": "glm", "api_key": "synthetic-glm"},
            {"provider": "deepseek", "api_key": "synthetic-deepseek"},
            {"provider": "deepseek", "api_key": ""},
        ]})
        output = io.StringIO()
        with (
            patch("json.load", side_effect=track_access),
            patch("subprocess.run", return_value=subprocess.CompletedProcess([], 0)) as security,
            contextlib.redirect_stdout(output),
        ):
            self.run_import(accounts)

        self.assertEqual(output.getvalue(), "stored: minimax\nstored: glm\nstored: deepseek\n")
        commands = [call.args[0] for call in security.call_args_list]
        self.assertEqual(commands, [
            ["/usr/bin/security", "add-generic-password", "-U", "-s", "Liang Coding Plan",
             "-a", provider, "-l", f"Liang Coding Plan ({label})", "-w", f"synthetic-{provider}"]
            for provider, label in [("minimax", "Fixture"), ("glm", "glm"), ("deepseek", "deepseek")]
        ])

    def test_keychain_failure_suppresses_command_and_child_output(self):
        key = "synthetic-key-for-write-failure"

        def fail(command, *, stdout, stderr):
            self.assertEqual(stdout, subprocess.DEVNULL)
            self.assertEqual(stderr, subprocess.DEVNULL)
            return subprocess.CompletedProcess(command, 1, stdout=key, stderr=key)

        for provider in ("minimax", "glm", "deepseek"):
            with self.subTest(provider=provider):
                self.assert_sanitized_failure(provider, key, fail)

    def test_keychain_launch_failure_does_not_chain_the_original_error(self):
        key = "synthetic-key-for-launch-failure"
        self.assert_sanitized_failure("glm", key, OSError(key))

    def assert_sanitized_failure(self, provider, key, effect):
        accounts = json.dumps({"accounts": [{"provider": provider, "api_key": key}]})
        stdout, stderr = io.StringIO(), io.StringIO()
        with (
            patch("subprocess.run", side_effect=effect),
            contextlib.redirect_stdout(stdout),
            contextlib.redirect_stderr(stderr),
            self.assertRaises(SystemExit) as failure,
        ):
            self.run_import(accounts)
        self.assertEqual(stdout.getvalue(), "")
        self.assertEqual(stderr.getvalue(), "")
        self.assertEqual(failure.exception.code, f"Keychain write failed: {provider}")
        self.assertIsNone(failure.exception.__context__)


if __name__ == "__main__":
    unittest.main()
