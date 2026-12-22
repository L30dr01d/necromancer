"""Integration tests for disposable GitHub-hosted macOS runners only."""
import contextlib
import os
import plistlib
import pwd
import select
import time
import stat
import subprocess
import sys
import tempfile
import unittest
import uuid
from pathlib import Path

if not (
    sys.platform == "darwin"
    and os.getenv("GITHUB_ACTIONS") == "true"
    and os.getenv("RUNNER_ENVIRONMENT") == "github-hosted"
    and os.getenv("RUNNER_OS") == "macOS"
):
    raise RuntimeError("These tests run only in hosted macOS GitHub Actions jobs")

DAEMONS = Path("/Library/LaunchDaemons")
SCRIPT = Path(__file__).resolve().parents[1] / "necromancer.zsh"


def command(*args):
    return ["/bin/zsh", "-fc", 'source "$1" || exit 99; shift; necro "$@"',
            "test", SCRIPT, *args]


def necro(*args):
    return subprocess.run(command(*args), capture_output=True, text=True, timeout=30)


def sudo(*args, check=True):
    return subprocess.run(["/usr/bin/sudo", "-n", *args], check=check,
                          capture_output=True, text=True, timeout=20)


class Necromancer(unittest.TestCase):
    def setUp(self):
        self.name = "ci_" + uuid.uuid4().hex
        self.label = "local.necro." + self.name
        self.target = "system/" + self.label
        self.plist = DAEMONS / (self.label + ".plist")
        workdir = self.enterContext(tempfile.TemporaryDirectory(prefix="necro app "))
        self.enterContext(contextlib.chdir(Path(workdir).resolve()))
        self.log = Path.cwd() / "logs" / (self.label + ".log")
        self.addCleanup(sudo, "/bin/rm", "-f", self.plist)
        self.addCleanup(sudo, "/bin/launchctl", "bootout", self.target, check=False)

    def ok(self, *args):
        result = necro(*args)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def fails(self, *args):
        result = necro(*args)
        self.assertNotIn(result.returncode, (0, 99), result)
        self.assertTrue(result.stderr)

    def test_shell(self):
        subprocess.run(["/bin/zsh", "-fc", """
            setopt shwordsplit
            before=$(setopt)
            source "$1" || exit 1
            necro add && exit 2
            [[ "$(setopt)" == "$before" ]]
        """, "test", SCRIPT], check=True, timeout=10)
        self.assertIn("add", self.ok("help"))
        for args in [("list", "extra"), ("bogus",), ("add", self.name),
                     ("add", "../bad", "sleep"), ("add", "", "sleep"),
                     ("add", self.name, ""), ("add", self.name, "PORT=8090")]:
            self.fails(*args)
        self.assertFalse(self.plist.exists())

    def test_install(self):
        self.ok("add", self.name, "sleep", "", "<&>", "a b")
        plist = plistlib.loads(self.plist.read_bytes())
        self.assertEqual(plist["ProgramArguments"], [
            "/usr/bin/env", "PATH=" + os.environ["PATH"], "sleep", "", "<&>", "a b"
        ])
        self.assertEqual(plist["Label"], self.label)
        self.assertEqual(plist["UserName"], pwd.getpwuid(os.getuid()).pw_name)
        self.assertEqual(Path(plist["WorkingDirectory"]).resolve(), Path.cwd())
        for key in ("StandardOutPath", "StandardErrorPath"):
            self.assertEqual(plist[key], str(self.log))
        self.assertTrue(os.access(self.log.parent, os.W_OK | os.X_OK))
        for key in ("RunAtLoad", "KeepAlive"):
            self.assertIs(plist[key], True)
        info = self.plist.stat()
        self.assertEqual((info.st_uid, info.st_gid, stat.S_IMODE(info.st_mode)),
                         (0, 0, 0o644))
        self.assertFalse(self.log.exists())
        self.assertNotEqual(sudo("/bin/launchctl", "print", self.target,
                                 check=False).returncode, 0)
        self.fails("add", self.name, "/usr/bin/true")
        self.fails("add", self.name.upper(), "/usr/bin/true")
        self.assertEqual(plistlib.loads(self.plist.read_bytes()), plist)

    def test_relative_executable_through_symlink(self):
        with tempfile.TemporaryDirectory(dir=".") as tmp:
            root = Path(os.path.relpath(tmp))
            child = root / "real" / "child"
            child.mkdir(parents=True)
            (root / "link").symlink_to("real/child")
            worker = root / "real" / "worker"
            worker.symlink_to("/bin/sleep")
            self.ok("add", self.name, root / "link" / ".." / "worker", "60")
            args = plistlib.loads(self.plist.read_bytes())["ProgramArguments"]
            self.assertTrue(worker.samefile(args[-2]))

    def test_command_with_environment(self):
        self.ok("add", self.name, "PORT=8090", "node", "server.mjs")
        args = plistlib.loads(self.plist.read_bytes())["ProgramArguments"]
        self.assertEqual(args[2:], ["PORT=8090", "node", "server.mjs"])

    def test_malformed_label(self):
        self.ok("add", self.name, "/bin/sleep", "60")
        sudo("/usr/bin/plutil", "-replace", "Label", "-string", self.label + "\n",
             self.plist)
        self.fails("remove", self.name)
        self.assertTrue(self.plist.exists())

    def test_symlink(self):
        sudo("/bin/ln", "-s", self.log, self.plist)
        self.fails("add", self.name, "sleep")
        self.assertTrue(self.plist.is_symlink())
        self.assertFalse(self.log.exists())

    def test_log_symlink(self):
        self.log.parent.mkdir(parents=True, exist_ok=True)
        self.log.symlink_to(self.plist)
        self.fails("add", self.name, "/bin/sleep", "60")
        self.assertFalse(self.plist.exists())

    def test_list(self):
        self.ok("add", self.name, "/bin/sleep", "60")
        other = DAEMONS / ("local." + self.name + ".plist")
        self.addCleanup(sudo, "/bin/rm", "-f", other)
        sudo("/usr/bin/touch", other)
        expected = sorted(str(p) for p in DAEMONS.glob("local.*.plist"))
        self.assertEqual(self.ok("list").splitlines(), expected)

    def test_remove_before_start(self):
        self.ok("add", self.name, "/bin/sleep", "60")
        self.fails("remove", self.name.upper())
        self.assertTrue(self.plist.exists())
        self.ok("remove", self.name)
        self.assertFalse(self.plist.exists())
        self.assertFalse(self.log.exists())

    def wait_for_pid(self, previous=None):
        deadline = time.monotonic() + 40
        while time.monotonic() < deadline:
            try:
                output = self.log.read_text()
            except FileNotFoundError:
                time.sleep(0.25)
                continue
            for line in reversed(output.splitlines()):
                if line.startswith("started "):
                    _, pid, uid = line.split()
                    self.assertEqual(uid, str(os.getuid()))
                    if pid != previous:
                        return pid
                    break
            time.sleep(0.25)
        status = necro("status", self.name)
        details = [line.strip() for line in status.stdout.splitlines()
                   if line.strip().startswith(("state =", "pid =", "runs =", "last exit"))]
        contents = self.log.read_text() if self.log.exists() else "<file missing>"
        self.fail(f"No new launch record in {self.log}: {contents!r}. "
                  f"launchctl: {details} {status.stderr}")

    def test_lifecycle(self):
        script = ('[ "$PORT" = 8090 ] && [ "$TITLE" = "a b" ] || exit 1; '
                  'echo "started $$ $(/usr/bin/id -u)"; exec /bin/sleep 300')
        self.ok("add", self.name, "PORT=8090", "TITLE=a b", "sh", "-c", script)
        self.ok("start", self.name)
        pid = self.wait_for_pid()
        self.assertIn(self.label, self.ok("status", self.name))
        tail = subprocess.Popen(command("logs", self.name), cwd="/", stdout=subprocess.PIPE,
                                start_new_session=True)
        try:
            self.assertTrue(select.select([tail.stdout], [], [], 10)[0])
            self.assertIn(pid.encode(), os.read(tail.stdout.fileno(), 4096))
        finally:
            tail.stdout.close()
            os.killpg(tail.pid, 15)
            try:
                tail.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(tail.pid, 9)
                tail.wait(timeout=10)
        self.ok("restart", self.name)
        self.wait_for_pid(previous=pid)
        self.ok("stop", self.name)
        self.assertTrue(self.plist.exists())
        self.fails("status", self.name)
        self.ok("start", self.name)
        self.ok("remove", self.name)
        self.assertFalse(self.plist.exists())
        self.assertTrue(self.log.exists())
        self.assertNotEqual(sudo("/bin/launchctl", "print", self.target,
                                 check=False).returncode, 0)

    def test_remove_after_stop(self):
        self.ok("add", self.name, "/bin/sleep", "60")
        self.ok("start", self.name)
        self.ok("stop", self.name)
        self.ok("remove", self.name)
        self.assertFalse(self.plist.exists())
