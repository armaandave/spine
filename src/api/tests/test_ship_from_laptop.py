"""Shipping from the laptop goes through HomeMac's ship line, and only there.

Two real checkouts of one real remote, with the real scripts. Only ssh is fake (it runs
the command in HomeMac's home folder, or fails while HomeMac is "down"). The checks, the
test backend and agent-cleanup are stand-ins, so nothing leaves the temporary folder.
"""

import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from django.test import SimpleTestCase

SCRIPTS = Path(__file__).resolve().parents[3] / "scripts"

# Like sshd, it runs the command in a session of its own, which outlives the connection.
SSH = f"""#!{sys.executable}
import os, subprocess, sys
args = sys.argv[1:]
while args[0] == "-o":
    args = args[2:]
fake = os.environ["FAKE"]
if os.path.exists(fake + "/down"):
    sys.exit(255)
home = fake + "/homemac"
command = ["bash", "-c", " ".join(args[1:])]
env = {{**os.environ, "HOME": home}}
sys.exit(subprocess.call(command, cwd=home, env=env, start_new_session=True))
"""
# Like the real one, it keeps the command's output in its own log and prints only JSON.
AGENT_CLEANUP = """#!/usr/bin/env bash
while [ "$1" != -- ]; do shift; done
shift
echo '{"event": "started"}'
exec "$@" > "$HOME/agent-cleanup.log" 2>&1
"""
# The checks take as long as the test wants, and fail for a branch that adds "broken".
CHECK = """#!/usr/bin/env bash
touch "$FAKE/checking"
while [ -e "$FAKE/hold" ]; do sleep 0.1; done
echo "checks ran"
[ ! -e broken ]
"""
# CI has no lockf; flock does the same there.
LOCKF = """#!/usr/bin/env bash
wait=()
while :; do
  case "$1" in
    -s) shift ;;
    -t) if [ "$2" = 0 ]; then wait=(-n); else wait=(-w "$2"); fi; shift 2 ;;
    *) break ;;
  esac
done
exec flock -o -E 75 "${wait[@]}" "$@"
"""


class ShipFromLaptopTests(SimpleTestCase):
    """What happens to a branch shipped on a Mac that isn't HomeMac."""

    def setUp(self):
        """Make the remote, HomeMac's main checkout and the laptop's."""
        self.fake = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.fake, ignore_errors=True)
        self.homemac = self.fake / "homemac/projects/spine"
        self.laptop = self.fake / "laptop/projects/spine"
        self.env = {
            "PATH": f"{self.fake}/bin:{os.environ['PATH']}",
            "HOME": str(self.fake / "laptop"),
            "FAKE": str(self.fake),
            "SPINE_SHIP_POLL_SECONDS": "0.2",
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "t",
            "GIT_AUTHOR_EMAIL": "t@example.com",
            "GIT_COMMITTER_NAME": "t",
            "GIT_COMMITTER_EMAIL": "t@example.com",
        }
        self.script(self.fake / "bin/ssh", SSH)
        if not shutil.which("lockf"):
            self.script(self.fake / "bin/lockf", LOCKF)
        self.script(
            self.fake / "homemac/.local/bin/agent-cleanup",
            AGENT_CLEANUP,
        )
        (self.fake / "homemac/projects/spine-deploy").mkdir(parents=True)

        origin = self.fake / "origin.git"
        self.git(self.fake, "init", "-q", "--bare", "-b", "myapp-main", str(origin))
        self.git(self.fake, "clone", "-q", str(origin), str(self.homemac))
        self.git(self.homemac, "checkout", "-q", "-B", "myapp-main")
        for name in ("ship-merge.sh", "ship-via-homemac.sh"):
            self.script(
                self.homemac / "scripts" / name,
                (SCRIPTS / name).read_text(),
            )
        self.script(self.homemac / "scripts/check.sh", CHECK)
        self.script(
            self.homemac / "scripts/ios/test-backend.sh",
            '#!/usr/bin/env bash\necho "test backend: $1"\n',
        )
        self.git(self.homemac, "add", "-A")
        self.git(self.homemac, "commit", "-q", "-m", "start")
        self.git(self.homemac, "push", "-q", "-u", "origin", "myapp-main")
        self.git(self.fake, "clone", "-q", str(origin), str(self.laptop))

    def script(self, path, text):
        """Write an executable file."""
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        path.chmod(0o755)

    def git(self, where, *args):
        """Run git there and return what it printed."""
        return subprocess.run(  # noqa: S603
            ["git", "-C", str(where), *args],  # noqa: S607
            env=self.env,
            check=True,
            capture_output=True,
            text=True,
        ).stdout.strip()

    def branch(self, where, name, file):
        """Commit a new file on a new branch of myapp-main."""
        self.git(where, "checkout", "-q", "-b", name, "origin/myapp-main")
        (where / file).write_text(name)
        self.git(where, "add", file)
        self.git(where, "commit", "-q", "-m", name)
        self.git(where, "checkout", "-q", "myapp-main")

    def ship(self, where, branch, message="Merge it"):
        """Start scripts/ship-merge.sh there, as a chat on that Mac would."""
        process = subprocess.Popen(  # noqa: S603
            [str(where / "scripts/ship-merge.sh"), branch, message],
            cwd=where,
            env={**self.env, "HOME": str(where.parents[1])},
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            start_new_session=True,
        )
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.kill)
        return process

    def wait_until(self, what, ready):
        """Wait for something another process does."""
        deadline = time.monotonic() + 30
        while not ready():
            self.assertLess(time.monotonic(), deadline, f"never happened: {what}")
            time.sleep(0.05)

    def hold_checks(self):
        """Keep whoever has the line in its checks until the test lets go."""
        hold = self.fake / "hold"
        hold.touch()
        self.addCleanup(hold.unlink, missing_ok=True)
        return hold

    def waiting(self):
        """Return the branches in HomeMac's line that nobody is shipping yet."""
        queue = self.homemac / ".git/spine-ship-queue"
        return [
            ticket.parent.name
            for ticket in queue.glob("*/pid")
            if not (ticket.parent / "claim").is_symlink()
        ]

    def shipped(self):
        """Return the merge messages on the remote's myapp-main, newest first."""
        self.git(self.laptop, "fetch", "-q", "origin")
        return self.git(
            self.laptop,
            "log",
            "--first-parent",
            "--format=%s",
            "origin/myapp-main",
        ).splitlines()[:-1]

    def assert_nothing_left(self):
        """HomeMac keeps no copy of the branch and no record of the ship."""
        self.assertEqual(
            self.git(self.homemac, "for-each-ref", "refs/heads/laptop"),
            "",
        )
        self.assertEqual(
            list((self.homemac / ".git/spine-ship-laptop").iterdir()),
            [],
        )

    def test_homemac_merges_checks_and_pushes_it(self):
        """The message arrives as written, and the laptop gets HomeMac's result."""
        self.branch(self.laptop, "claude/feature", "feature")
        message = 'Merge it: Armaan\'s "café" $HOME `x`\n\nCo-Authored-By: t'
        process = self.ship(self.laptop, "claude/feature", message)
        output = process.communicate(timeout=60)[0]

        self.assertEqual(process.returncode, 0, output)
        self.assertIn("checks ran", output)
        self.assertIn("SHIPPED:", output)
        self.assertEqual(len(self.shipped()), 1)
        self.assertEqual(
            self.git(self.laptop, "log", "-1", "--format=%B", "origin/myapp-main"),
            message,
        )
        self.assertEqual(self.git(self.laptop, "branch", "--list", "laptop/*"), "")
        self.assert_nothing_left()

    def test_a_failed_check_stops_it_and_a_fixed_branch_ships(self):
        """A stopped ship exits with an error, and leaves nothing in the way."""
        self.branch(self.laptop, "feature", "broken")
        process = self.ship(self.laptop, "feature")
        output = process.communicate(timeout=60)[0]
        self.assertEqual(process.returncode, 1, output)
        self.assertIn("STOPPED:", output)
        self.assertEqual(self.shipped(), [])
        self.assert_nothing_left()

        self.git(self.laptop, "checkout", "-q", "feature")
        self.git(self.laptop, "mv", "broken", "fixed")
        self.git(self.laptop, "commit", "-q", "-m", "fix")
        process = self.ship(self.laptop, "feature")
        output = process.communicate(timeout=60)[0]
        self.assertEqual(process.returncode, 0, output)
        self.assertEqual(self.shipped(), ["Merge it"])

    def test_the_ship_outlives_the_laptop(self):
        """A laptop that goes away mid-ship doesn't end it, and can ask again."""
        hold = self.hold_checks()
        self.branch(self.laptop, "feature", "feature")
        process = self.ship(self.laptop, "feature")
        self.wait_until("the checks", (self.fake / "checking").exists)
        os.killpg(process.pid, signal.SIGKILL)
        process.wait()
        hold.unlink()
        self.wait_until("the push", lambda: self.shipped() == ["Merge it"])

        process = self.ship(self.laptop, "feature")
        output = process.communicate(timeout=60)[0]
        self.assertEqual(process.returncode, 0, output)
        self.assertIn("Found:", output)
        self.assertIn("SHIPPED:", output)
        self.assertEqual(self.shipped(), ["Merge it"])
        self.assert_nothing_left()

    def test_losing_contact_is_not_a_failure(self):
        """The same command carries on once HomeMac answers again."""
        hold = self.hold_checks()
        self.branch(self.laptop, "feature", "feature")
        process = self.ship(self.laptop, "feature")
        self.wait_until("the checks", (self.fake / "checking").exists)
        (self.fake / "down").touch()
        hold.unlink()
        self.wait_until("the push", lambda: self.shipped() == ["Merge it"])
        time.sleep(0.5)
        self.assertIsNone(process.poll())
        (self.fake / "down").unlink()

        output = process.communicate(timeout=60)[0]
        self.assertEqual(process.returncode, 0, output)
        self.assertIn("lost contact", output)
        self.assertIn("SHIPPED:", output)

    def test_stopping_it_while_it_waits_takes_it_out_of_the_line(self):
        """A stopped chat never ships behind Armaan's back, and can ship again."""
        hold = self.hold_checks()
        self.branch(self.homemac, "other", "other")
        self.branch(self.laptop, "feature", "feature")
        other = self.ship(self.homemac, "other", "Merge other")
        self.wait_until("the checks", (self.fake / "checking").exists)
        process = self.ship(self.laptop, "feature")
        # At once, so it may not be in the line yet.
        self.assertIn("Sent:", process.stdout.readline())
        process.send_signal(signal.SIGTERM)
        output = process.communicate(timeout=30)[0]
        self.assertIn("won't ship", output)
        self.assertNotEqual(process.returncode, 0)
        self.assert_nothing_left()

        again = self.ship(self.laptop, "feature", "Merge it again")
        self.wait_until("the laptop's ship in the line", self.waiting)
        hold.unlink()
        self.assertEqual(other.wait(timeout=60), 0)
        output = again.communicate(timeout=60)[0]
        self.assertEqual(again.returncode, 0, output)
        self.assertEqual(self.shipped(), ["Merge it again", "Merge other"])

    def test_stopping_it_too_late_lets_it_finish(self):
        """Killing a ship that has the line would leave a half-done merge there."""
        hold = self.hold_checks()
        self.branch(self.laptop, "feature", "feature")
        process = self.ship(self.laptop, "feature")
        self.wait_until("the checks", (self.fake / "checking").exists)
        process.send_signal(signal.SIGTERM)
        output = process.communicate(timeout=30)[0]
        self.assertIn("will finish there", output)

        hold.unlink()
        self.wait_until("the push", lambda: self.shipped() == ["Merge it"])
        self.assertEqual(self.git(self.homemac, "status", "--porcelain"), "")

    def test_a_ship_that_ends_without_a_result_says_so(self):
        """Whatever ended it on HomeMac is printed on the laptop."""
        self.script(
            self.fake / "homemac/.local/bin/agent-cleanup",
            "#!/usr/bin/env bash\necho 'no disk space' >&2\nexit 125\n",
        )
        self.branch(self.laptop, "feature", "feature")
        process = self.ship(self.laptop, "feature")
        output = process.communicate(timeout=30)[0]
        self.assertEqual(process.returncode, 125, output)
        self.assertIn("no disk space", output)
        self.assertIn("STOPPED: the ship ended on HomeMac with exit 125", output)
        self.assert_nothing_left()

    def test_nothing_ships_while_homemac_is_unreachable(self):
        """It never falls back to merging and pushing from the laptop."""
        self.branch(self.laptop, "feature", "feature")
        (self.fake / "down").touch()
        process = self.ship(self.laptop, "feature")
        output = process.communicate(timeout=30)[0]
        self.assertEqual(process.returncode, 1)
        self.assertIn("STOPPED: HomeMac isn't reachable", output)
        self.assertEqual(self.shipped(), [])
