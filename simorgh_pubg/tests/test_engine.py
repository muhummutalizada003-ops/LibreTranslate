"""Runs engine.sh against fake Android commands. TEST_SHELL picks the shell (default: sh)."""
import json, os, shutil, subprocess, tempfile, time, unittest
from pathlib import Path

SRC = Path(__file__).resolve().parent.parent / "module"
SHELL = os.environ.get("TEST_SHELL", "sh").split()
FAKES = {
    "settings": r'''f="$FAKE/$2.$3"
case $1 in get) cat "$f" 2>/dev/null || echo null;; put) [ -f "$FAKE/readonly" ] || echo "$4" > "$f";; delete) rm -f "$f";; esac''',
    "pm": 'cat "$FAKE/packages"',
    "am": 'echo "am $*" >> "$FAKE/calls"',
    "getprop": "echo test",
    "cmd": r'''echo "cmd $*" >> "$FAKE/calls"
case "$1 $2" in
"game set") [ -f "$FAKE/noscale" ] || echo "$4" > "$FAKE/scale";;
"game reset") rm -f "$FAKE/scale";;
"game mode") echo "$3" > "$FAKE/mode";;
"game list-modes") echo "$3 current mode: $(cat "$FAKE/mode"), available game modes: [standard,custom]";;
"game list-configs") echo "$3 interventions: [Name:$3 Modes: {4=[Game Mode:4,Scaling:$(cat "$FAKE/scale" 2>/dev/null),Use Angle:false,Fps:]}]";;
"notification set_dnd") [ "$3" = off ] && echo 0 > "$FAKE/global.zen_mode" || echo 1 > "$FAKE/global.zen_mode";;
esac''',
    "dumpsys": r'''case "$1 $*" in
"battery "*) echo "  temperature: 385";;
"thermalservice "*) echo "Thermal Status: 1";;
"activity "*) [ -f "$FAKE/front" ] && echo "  topResumedActivity=ActivityRecord{1 u0 com.tencent.ig/com.epicgames.ue4.GameActivity t9}" || echo "  topResumedActivity=ActivityRecord{1 u0 com.sec.android.app.launcher/.Main t1}";;
*-dump*) printf 'totalFrames = 99999\nlayerName = StatusBar#1\ntotalFrames = 90000\naverageFPS = 30.000\nlayerName = SurfaceView[com.tencent.ig/x]#5\npackageName = com.tencent.ig\ntotalFrames = 72000\naverageFPS = 118.432\nlayerName = com.tencent.ig/x#4\ntotalFrames = 3\naverageFPS = 2.000\n';;
esac''',
}


class EngineTest(unittest.TestCase):
    def setUp(self):
        self.game = None
        self.tmp = Path(tempfile.mkdtemp())
        self.fake = self.tmp / "fake"
        self.fake.mkdir()
        bin_ = self.tmp / "bin"
        bin_.mkdir()
        for name, body in FAKES.items():
            (bin_ / name).write_text("#!/bin/sh\n" + body + "\n")
            (bin_ / name).chmod(0o755)
        # A real "sh" for the daemon that is the shell under test.
        (bin_ / "sh").write_text(f'#!/bin/sh\nexec {shutil.which(SHELL[0])} {" ".join(SHELL[1:])} "$@"\n')
        (bin_ / "sh").chmod(0o755)
        self.mod = self.tmp / "ax/plugins/simorgh_pubg"
        shutil.copytree(SRC, self.mod, ignore=shutil.ignore_patterns("run"))
        self.data = self.tmp / "ax/simorgh_pubg_data"
        self.env = {**os.environ, "PATH": f"{bin_}:{os.environ['PATH']}", "FAKE": str(self.fake), "SIMORGH_POLL": "0.2"}
        self.put("packages", "package:com.tencent.igx\npackage:com.tencent.ig")
        self.put("mode", "standard")
        self.put("system.peak_refresh_rate", "96.0")
        self.put("global.low_power", "1")
        self.put("global.zen_mode", "0")

    def tearDown(self):
        self.run_("stop")
        if self.game:
            self.game.kill()
            self.game.wait()
        shutil.rmtree(self.tmp)

    def put(self, name, text=""):
        (self.fake / name).write_text(text + "\n")

    def read(self, name):
        f = self.fake / name
        return f.read_text().strip() if f.exists() else None

    def run_(self, *args, script="engine.sh"):
        return subprocess.run(["sh", str(self.mod / script), *args], env=self.env, capture_output=True, text=True, timeout=40)

    def json(self):
        return json.loads(self.run_("json").stdout)

    def wait(self, what):
        for _ in range(60):
            if what():
                return
            time.sleep(0.1)
        self.fail("timed out; log:\n" + self.run_("log").stdout)

    def open_game(self):
        # A real process with the game's name: BusyBox always uses its own pidof.
        self.game = subprocess.Popen(["com.tencent.ig", "300"], executable=shutil.which("sleep"))
        self.put("front")
        self.wait(lambda: self.read("global.low_power") == "0")

    def assert_original(self):
        self.assertEqual(self.read("system.peak_refresh_rate"), "96.0")
        self.assertIsNone(self.read("system.min_refresh_rate"))
        self.assertEqual(self.read("global.low_power"), "1")
        self.assertEqual(self.read("global.zen_mode"), "0")

    def test_session_applies_measures_and_restores(self):
        self.run_("set", "dnd", "1")
        self.assertEqual(self.run_("start").stdout.strip(), "started")
        self.open_game()
        self.wait(lambda: self.read("global.zen_mode") == "1")
        self.assertEqual(self.read("system.min_refresh_rate"), "120.0")
        self.assertTrue(self.json()["session"])
        (self.fake / "front").unlink()
        self.wait(lambda: self.json()["history"])
        self.assert_original()
        d = self.json()
        self.assertEqual((d["history"][0]["fps"], d["history"][0]["temp"]), (118.4, 385))
        self.assertTrue(d["running"])
        self.assertFalse(d["session"])

    def test_short_app_switch_keeps_session(self):
        self.run_("start"); self.open_game()
        (self.fake / "front").unlink(); time.sleep(0.3); self.put("front"); time.sleep(1.5)
        self.assertEqual(self.read("global.low_power"), "0")
        self.assertEqual(self.json()["history"], [])

    def test_stop_during_game_restores(self):
        self.run_("start"); self.open_game()
        self.run_("stop")
        self.assert_original()
        self.assertFalse(self.json()["running"])

    def test_killed_daemon_recovers_on_next_start(self):
        self.run_("start"); self.open_game()
        self.wait(lambda: "low_power" in (self.data / "session.bak").read_text())
        os.kill(int((self.data / "pid").read_text()), 9)
        (self.fake / "front").unlink()
        self.run_("start")
        self.wait(lambda: self.read("global.low_power") == "1")
        self.assert_original()

    def test_scale_and_revert(self):
        self.assertEqual(self.run_("set", "scale", "0.8").returncode, 0)
        self.assertEqual((self.read("scale"), self.read("mode")), ("0.8", "custom"))
        self.run_("set", "scale", "0.7")
        self.run_("revert")
        self.assertEqual((self.read("scale"), self.read("mode")), (None, "standard"))
        self.assertEqual(self.json()["config"]["scale"], "off")

    def test_rejected_scale_is_reported_and_not_saved(self):
        self.put("noscale")
        self.assertNotEqual(self.run_("set", "scale", "0.8").returncode, 0)
        self.assertEqual(self.json()["config"]["scale"], "off")

    def test_rejects_bad_settings(self):
        for k, v in (("refresh", "2"), ("scale", "0.1"), ("pkg", "com.evil"), ("x", "1"), ("pkg", "a b")):
            self.assertNotEqual(self.run_("set", k, v).returncode, 0, (k, v))

    def test_start_twice_runs_one_daemon(self):
        self.run_("start"); pid = (self.data / "pid").read_text()
        self.assertEqual(self.run_("start").stdout.strip(), "already running")
        self.assertEqual((self.data / "pid").read_text(), pid)

    def test_uninstall_removes_everything(self):
        self.run_("set", "scale", "0.8"); self.run_("start"); self.open_game()
        self.run_(script="uninstall.sh")
        self.assert_original()
        self.assertIsNone(self.read("scale"))
        self.assertFalse(self.data.exists())

    def test_no_game_installed(self):
        self.put("packages")
        self.assertEqual(self.json()["games"], [])
        self.assertNotEqual(self.run_("set", "scale", "0.8").returncode, 0)


if __name__ == "__main__":
    unittest.main()
