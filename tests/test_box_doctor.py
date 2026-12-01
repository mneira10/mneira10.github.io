"""Run box_doctor.sh against empty and freshly set up homes; it must never change them."""

import os
from pathlib import Path
import subprocess
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_box_setup  # noqa: E402


class BoxDoctorTest(unittest.TestCase):
    def setUp(self):
        # Reuse the mocked installer, without collecting its tests a second time.
        self.harness = test_box_setup.BoxSetupTest("run")
        self.harness.setUp()
        self.addCleanup(self.harness.doCleanups)
        self.home = self.harness.home

    def run_doctor(self, *args):
        env = {key: value for key, value in self.harness.env.items() if value is not None}
        env.pop("CLIPROXY_API_KEY", None)
        script = (test_box_setup.ROOT / "box_doctor.sh").read_text()
        return subprocess.run(
            ["bash", "-s", "--", *args],
            input=script,
            cwd=self.harness.base,
            env=env,
            text=True,
            capture_output=True,
            start_new_session=True,
            timeout=60,
        )

    def test_empty_home_fails_cleanly_without_writing(self):
        result = self.run_doctor()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(result.stderr, "")
        self.assertIn("✗ zsh: not installed", result.stdout)
        self.assertIn("! not set up (box_setup.sh skips it when no key is given)", result.stdout)
        self.assertRegex(result.stdout, r"\n\d+ problems, \d+ warnings\.\n")
        self.assertEqual(list(self.home.iterdir()), [])

    def test_set_up_home_passes_its_checks_without_writing_or_printing_the_key(self):
        self.harness.run_setup(piped=True)
        before = self.harness.snapshot()
        result = self.run_doctor("--no-color")
        self.assertEqual(self.harness.snapshot(), before)
        self.assertNotIn("test-key", result.stdout + result.stderr)
        self.assertNotIn("\x1b[", result.stdout)
        for line in (
            "✓ rg 1.0.0",
            "✓ ~/.bashrc sources ~/.config/devtools/bashrc",
            "✓ grill-me: installed and linked for Claude Code and Codex",
            "✓ user.email is mauro@up.codes",
            "✓ ~/.config/devtools/secrets exists with mode 600",
            "✓ Claude Code: env.ANTHROPIC_AUTH_TOKEN is set",
            "✓ Codex: experimental_bearer_token matches the saved key",
            "✓ ~/.config/nvim/lua/plugins/devtools.lua exists",
        ):
            self.assertIn(line, result.stdout)

    def test_broken_proxy_and_skills_fail(self):
        self.harness.run_setup()
        (self.home / ".config/devtools/secrets").chmod(0o644)
        (self.home / ".claude/skills/grill-me").unlink()
        config = self.home / ".codex/config.toml"
        config.write_text(config.read_text().replace('"test-key"', '"other-key"'))
        result = self.run_doctor()
        self.assertEqual(result.returncode, 1)
        self.assertIn("✗ ~/.config/devtools/secrets has mode 644 instead of 600", result.stdout)
        self.assertIn("✗ grill-me: ~/.claude/skills/grill-me is missing", result.stdout)
        self.assertIn("✗ Codex: experimental_bearer_token differs from the saved key", result.stdout)
        self.assertNotIn("test-key", result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
