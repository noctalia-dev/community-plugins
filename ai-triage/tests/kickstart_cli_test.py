#!/usr/bin/env python3
"""Exercise the bundled Antigravity launcher without consuming quota."""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

HELPER = Path(__file__).resolve().parents[1] / "bin" / "ai-kickstart"
CATALOG = (
    "gemini-pro-orchestrator\tOrchestrator (Carbon)\n"
    "gemini-4-neon-high\tGemini 4 Neon (High)\n"
    "gemini-4-hydrogen-low\tGemini 4 Hydrogen (Low)\n"
    "claude-opus-5-5-low\tClaude Opus 5.5 (Low)\n"
    "claude-sonnet-5-5-low\tClaude Sonnet 5.5 (Low)\n"
)


class KickstartCliTest(unittest.TestCase):
    def run_kickstart(self, target, catalog=CATALOG, **env_overrides):
        with tempfile.TemporaryDirectory() as workdir:
            path = Path(workdir)
            events = path / "events"
            events.touch()
            scripts = {
                "agy": """\
if [[ "$1" == models ]]; then
  if [[ "${CATALOG_FAIL:-}" == 1 ]]; then
    echo 'Error: Antigravity model catalog unavailable' >&2
    exit 1
  fi
  printf '%s' "$CATALOG"
  exit 0
fi
[[ "$2" == --model ]] || exit 2
echo "model $3" >> "$EVENTS"
if [[ "$3" == "${FAILING_MODEL:-}" ]] || [[ "$CATALOG" != *"$3"$'\t'* ]]; then
  echo "Error: could not use $3" >&2
  exit 1
fi
""",
                "noctalia": 'echo "$*" >> "$EVENTS"\n',
                "notify-send": "exit 0\n",
            }
            for name, script in scripts.items():
                stub = path / name
                stub.write_text("#!/usr/bin/env bash\n" + script)
                stub.chmod(0o755)
            env = {
                **os.environ,
                "HOME": workdir,
                "PATH": f"{workdir}:{os.environ['PATH']}",
                "CATALOG": catalog,
                "EVENTS": str(events),
                **env_overrides,
            }
            result = subprocess.run([str(HELPER), target], capture_output=True, text=True, env=env, timeout=5)
            return result, events.read_text().splitlines()

    def test_selects_current_models_and_notifies_the_matching_group(self):
        for target, model in (("gemini", "gemini-4-hydrogen-low"), ("claude-oss", "claude-sonnet-5-5-low")):
            with self.subTest(target=target):
                result, events = self.run_kickstart(target)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(events, [f"model {model}", f"msg plugin miguelfm/ai-triage:poller all kickstart {target}"])

    def test_falls_back_from_gpt_oss_to_claude_within_the_same_group(self):
        catalog = CATALOG + "gpt-oss-120b-medium\tGPT OSS (Medium)\n"
        result, events = self.run_kickstart("agy-claude", catalog, FAILING_MODEL="gpt-oss-120b-medium")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(events, [
            "model gpt-oss-120b-medium",
            "model claude-sonnet-5-5-low",
            "msg plugin miguelfm/ai-triage:poller all kickstart claude-oss",
        ])

    def test_missing_model_group_does_not_send_a_prompt(self):
        catalog = "gemini-pro-orchestrator\tOrchestrator\nclaude-sonnet-5-5-low\tClaude Sonnet\n"
        result, events = self.run_kickstart("gemini", catalog)
        self.assertEqual(result.returncode, 1)
        self.assertIn("no Antigravity model available for gemini", result.stderr)
        self.assertEqual(events, [])

    def test_catalog_failure_does_not_send_a_prompt(self):
        result, events = self.run_kickstart("claude-oss", CATALOG_FAIL="1")
        self.assertEqual(result.returncode, 1)
        self.assertIn("model catalog unavailable", result.stderr)
        self.assertEqual(events, [])


if __name__ == "__main__":
    unittest.main()
