import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().with_name('check-plugin-intake.sh')


class PluginIntakeTest(unittest.TestCase):
    def test_new_manifests_relative_to_main(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            env = {**os.environ, 'GIT_AUTHOR_NAME': 'Test', 'GIT_AUTHOR_EMAIL': 'test@example.com',
                   'GIT_COMMITTER_NAME': 'Test', 'GIT_COMMITTER_EMAIL': 'test@example.com'}

            def git(*args):
                return subprocess.check_output(['git', *args], cwd=root, env=env, text=True).strip()

            def commit(files):
                for name, content in files.items():
                    path = root / name
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_text(content)
                git('add', '.')
                git('commit', '-qm', 'fixture')
                return git('rev-parse', 'HEAD')

            def added(base, head):
                return subprocess.check_output(['bash', SCRIPT, base, head], cwd=root, text=True).splitlines()

            git('init', '-q')
            fork = commit({'existing/plugin.toml': 'v1'})
            maintenance = commit({'existing/plugin.toml': 'v2', 'existing/sub/plugin.toml': 'nested',
                                  '.github/plugin.toml': 'infra'})
            proposal = commit({'new/plugin.toml': 'new'})
            git('checkout', '-q', '--detach', fork)
            main = commit({'new/plugin.toml': 'already listed'})

            self.assertEqual(added(fork, maintenance), [])
            self.assertEqual(added(fork, proposal), ['new/plugin.toml'])
            self.assertEqual(added(main, proposal), [])
