"""Tests for presence-detect. Fake clock and fake signals; never calls systemctl,
D-Bus or fooyin, and never touches the real state folder.

Run: python3 ~/.dotfiles/bin/presence-detect.test.py
"""

import atexit
import importlib.machinery
import importlib.util
import os
import shutil
import tempfile
import time
import json
import unittest
from pathlib import Path

_tmp = tempfile.mkdtemp(prefix="presence-test-", dir="/var/tmp")
atexit.register(shutil.rmtree, _tmp, True)
os.environ["PRESENCE_STATE_DIR"] = f"{_tmp}/state"
os.environ["PRESENCE_CONF"] = f"{_tmp}/presence.conf"

_path = str(Path(__file__).with_name("presence-detect"))
_loader = importlib.machinery.SourceFileLoader("presence_detect", _path)
_spec = importlib.util.spec_from_loader("presence_detect", _loader)
assert _spec is not None
pd = importlib.util.module_from_spec(_spec)
_loader.exec_module(pd)


def sig(li=None, clients=None, locked=False, locked_s=0.0):
    return {
        "local_input_age_s": li,
        "rdp_clients": clients or [],
        "locked": locked,
        "locked_s": locked_s,
        "lock_source": "test",
    }


class StateModel(unittest.TestCase):
    def test_day(self):
        t = 1_000_000.0
        rec = pd.step(t, sig(li=5), {})
        self.assertEqual(rec["state"], "here")
        self.assertNotIn("not_here_since", rec)
        # Locked 9 min: still here.
        rec = pd.step(t + 540, sig(li=540, locked=True, locked_s=540), rec)
        self.assertEqual(rec["state"], "here")
        # Locked 10 min: away reading, but it must hold 5 more min.
        rec = pd.step(t + 600, sig(li=600, locked=True, locked_s=600), rec)
        self.assertEqual(rec["state"], "here")
        self.assertIn("pending", rec)
        rec = pd.step(t + 900, sig(li=900, locked=True, locked_s=900), rec)
        self.assertEqual(rec["state"], "away")
        self.assertEqual(rec["since"], t + 900)
        # RDP connects: remote after 10 s.
        rec = pd.step(
            t + 1000, sig(li=1000, clients=["c"], locked=True, locked_s=1000), rec
        )
        self.assertEqual(rec["state"], "away")
        rec = pd.step(t + 1011, sig(li=1011, clients=["c"], locked=False), rec)
        self.assertEqual(rec["state"], "remote")
        # Client gone 1 min: still remote; 8 min after drop: away (held 5 min).
        rec = pd.step(t + 1071, sig(li=1071), rec)
        self.assertEqual(rec["state"], "remote")
        rec = pd.step(t + 1251, sig(li=1251), rec)
        self.assertEqual(rec["state"], "remote")
        rec = pd.step(t + 1551, sig(li=1551), rec)
        self.assertEqual(rec["state"], "away")
        # Key press at the office: here at once.
        rec = pd.step(t + 1600, sig(li=1), rec)
        self.assertEqual(rec["state"], "here")
        self.assertNotIn("not_here_since", rec)

    def test_office_key_beats_rdp(self):
        t = 2_000_000.0
        rec = pd.step(t, sig(li=3000, clients=["c"]), {})
        self.assertEqual(rec["state"], "remote")
        self.assertEqual(rec["not_here_since"], t)
        rec = pd.step(t + 5, sig(li=90, clients=["c"]), rec)
        self.assertEqual(rec["state"], "remote")  # 90 s: older than the 60 s takeover
        rec = pd.step(t + 10, sig(li=2, clients=["c"]), rec)
        self.assertEqual(rec["state"], "here")

    def test_not_here_since_spans_remote_and_away(self):
        t = 3_000_000.0
        rec = pd.step(t, sig(li=3000, clients=["c"]), {})
        rec = pd.step(
            t + 2000, sig(li=5000, clients=["c"], locked=True, locked_s=1900), rec
        )
        rec = pd.step(
            t + 2300, sig(li=5300, clients=["c"], locked=True, locked_s=2200), rec
        )
        self.assertEqual(rec["state"], "away")
        self.assertEqual(rec["not_here_since"], t)


class MissingSignals(unittest.TestCase):
    """A machine without local-input-watch, without KRDP or without a lock reading
    must never read away only because that signal is missing."""

    def test_no_local_input_file_unlocked_is_here_for_hours(self):
        t = 4_000_000.0
        rec = pd.step(t, sig(li=None), {})
        self.assertEqual(rec["state"], "here")
        for dt in (600, 3600, 4 * 3600, 24 * 3600):
            rec = pd.step(t + dt, sig(li=None), rec)
            self.assertEqual(rec["state"], "here", dt)

    def test_no_local_input_file_after_rdp_left(self):
        t = 5_000_000.0
        rec = pd.step(t, sig(li=None, clients=["c"]), {})
        self.assertEqual(rec["state"], "remote")
        rec = pd.step(t + 60, sig(li=None), rec)  # client gone, may reconnect
        for dt in (600, 1200, 3600):
            rec = pd.step(t + dt, sig(li=None), rec)
            self.assertNotEqual(rec["state"], "away", dt)

    def test_stale_rdp_record_after_reboot_without_input_file(self):
        t = 6_000_000.0
        prev = {"state": "here", "rdp_last_seen": t - 7 * 86400, "updated": t - 86400}
        for dt in (0, 600, 1200):
            prev = pd.step(t + dt, sig(li=None), prev)
            self.assertEqual(prev["state"], "here", dt)

    def test_no_ss_and_no_lock_source(self):
        t = 7_000_000.0
        s = sig(li=None)
        s["rdp_clients"] = None  # ss missing or failed
        s["lock_source"] = "none"
        rec = pd.step(t, s, {})
        rec = pd.step(t + 3 * 3600, s, rec)
        self.assertEqual(rec["state"], "here")

    def test_missing_input_file_reads_as_none(self):
        orig = pd.LOCAL_INPUT
        pd.LOCAL_INPUT = Path(_tmp) / "no-such-dir" / "last"
        try:
            self.assertIsNone(pd.last_local_input())
        finally:
            pd.LOCAL_INPUT = orig

    def test_locked_long_is_still_away_without_input_file(self):
        t = 8_000_000.0
        rec = pd.step(t, sig(li=None, locked=True, locked_s=600), {})
        self.assertEqual(rec["state"], "away")


class UnknownStateNoBoost(unittest.TestCase):
    def setUp(self):
        self.calls = []
        self.orig = (pd.set_cpu_weight, pd.signals)
        pd.set_cpu_weight = lambda w: self.calls.append(w) or True

    def tearDown(self):
        pd.set_cpu_weight, pd.signals = self.orig
        try:
            pd.OVERRIDE.unlink()
        except FileNotFoundError:
            pass

    def test_want_boost_only_for_away(self):
        conf = {"build_boost": "1"}
        self.assertFalse(pd.want_boost({}, conf))
        self.assertFalse(pd.want_boost({"state": None}, conf))
        self.assertFalse(pd.want_boost({"state": "here"}, conf))
        self.assertFalse(pd.want_boost({"state": "remote"}, conf))
        self.assertTrue(pd.want_boost({"state": "away"}, conf))
        self.assertFalse(pd.want_boost({"state": "away"}, {"build_boost": "0"}))

    def test_failed_check_turns_boost_off(self):
        b = pd.Boost({})
        b.apply(True, 100.0, "away")
        self.assertTrue(pd.OVERRIDE.exists())

        def broken(now):
            raise RuntimeError("signal read failed")

        pd.signals = broken
        fy = pd.Fooyin()
        rec = pd.check(110.0, {"state": "away", "boost": True}, b, fy)
        self.assertFalse(b.active)
        self.assertFalse(rec["boost"])
        self.assertFalse(pd.OVERRIDE.exists())
        self.assertEqual(self.calls, [100, 20])

    def test_first_check_with_no_state_file_and_no_signals(self):
        pd.signals = lambda now: sig(li=None)
        orig_fp = pd.fooyin_players
        pd.fooyin_players = lambda: {}
        try:
            b = pd.Boost({})
            rec = pd.check(200.0, {}, b, pd.Fooyin())
        finally:
            pd.fooyin_players = orig_fp
        self.assertEqual(rec["state"], "here")
        self.assertFalse(b.active)
        self.assertFalse(pd.OVERRIDE.exists())
        self.assertEqual(self.calls, [])


class FooyinConfig(unittest.TestCase):
    def test_flip_existing(self):
        text = "[General]\nA=1\n\n[Player]\nPlayMode=0\nSavePlaybackState=false\n\n[Z]\nB=2\n"
        out = pd.set_save_playback_state(text)
        self.assertIn("[Player]\nPlayMode=0\nSavePlaybackState=true\n", out)
        self.assertIn("[Z]\nB=2", out)

    def test_other_section_untouched(self):
        text = "[Other]\nSavePlaybackState=false\n[Player]\nPlayMode=0\n"
        out = pd.set_save_playback_state(text)
        self.assertIn("[Other]\nSavePlaybackState=false", out)
        self.assertIn("[Player]\nSavePlaybackState=true\nPlayMode=0", out)

    def test_no_player_section(self):
        out = pd.set_save_playback_state("[General]\nA=1\n")
        self.assertTrue(out.endswith("[Player]\nSavePlaybackState=true\n"))

    def test_save_state_skips_running(self):
        a = Path(_tmp) / "a.conf"
        b = Path(_tmp) / "b.conf"
        for p in (a, b):
            p.write_text("[Player]\nSavePlaybackState=false\n")
        orig = pd.running_fooyin_configs
        pd.running_fooyin_configs = lambda: {b}
        try:
            pd.fooyin_save_state([a, b])
        finally:
            pd.running_fooyin_configs = orig
        self.assertIn("SavePlaybackState=true", a.read_text())
        self.assertIn("SavePlaybackState=false", b.read_text())


class Boost(unittest.TestCase):
    def setUp(self):
        self.calls = []
        self.orig = pd.set_cpu_weight
        pd.set_cpu_weight = lambda w: self.calls.append(w) or True

    def tearDown(self):
        pd.set_cpu_weight = self.orig

    def test_on_off(self):
        b = pd.Boost({})
        b.apply(False, 100.0, "here")
        self.assertEqual(self.calls, [])  # nothing to undo
        b.apply(True, 100.0, "away")
        self.assertEqual(self.calls, [100])
        text = pd.OVERRIDE.read_text()
        self.assertIn("HEAVY_BUILD_MAX_JOBS=11", text)
        self.assertIn("HEAVY_BUILD_CPU_BUDGET=32", text)
        self.assertIn("expires=220", text)
        b.apply(True, 140.0, "away")
        self.assertEqual(self.calls, [100])  # weight set once
        self.assertIn("expires=260", pd.OVERRIDE.read_text())  # refreshed after 30 s
        b.apply(False, 150.0, "here")
        self.assertEqual(self.calls, [100, 20])
        self.assertFalse(pd.OVERRIDE.exists())

    def test_restart_undoes_left_boost(self):
        b = pd.Boost({"boost": True})
        b.apply(False, 1.0, "start, here")
        self.assertEqual(self.calls, [20])

    def test_restart_while_away_sets_weight_again(self):
        b = pd.Boost({"boost": True})
        b.apply(True, 1.0, "start, away")
        self.assertEqual(self.calls, [100])

    def test_failed_weight_change_is_retried(self):
        results = [False, False, True]
        pd.set_cpu_weight = lambda w: self.calls.append(w) or results.pop(0)
        b = pd.Boost({"boost": True})
        b.apply(False, 1.0, "here")
        b.apply(False, 6.0, "here")
        b.apply(False, 11.0, "here")
        b.apply(False, 16.0, "here")
        self.assertEqual(self.calls, [20, 20, 20])


class FooyinRule(unittest.TestCase):
    def setUp(self):
        self.players = {"org.mpris.MediaPlayer2.fooyin": {"status": "Paused", "pid": 0}}
        self.quits = []
        self.orig = (pd.fooyin_players, pd.run, pd.fooyin_save_state)
        pd.fooyin_players = lambda: self.players
        pd.run = lambda *cmd, **kw: self.quits.append(cmd) or ""
        pd.fooyin_save_state = lambda *a: None

    def tearDown(self):
        pd.fooyin_players, pd.run, pd.fooyin_save_state = self.orig

    def test_quit_after_30_min(self):
        fy = pd.Fooyin()
        rec = {"state": "remote", "not_here_since": 0.0}
        fy.tick(0.0, rec, True)
        fy.tick(1799.0, rec, True)
        self.assertEqual(self.quits, [])
        fy.tick(1800.0, rec, True)
        self.assertEqual(len(self.quits), 1)
        self.assertEqual(self.quits[0][-1], "Quit")

    def test_never_while_playing_or_here_or_off(self):
        fy = pd.Fooyin()
        self.players["org.mpris.MediaPlayer2.fooyin"]["status"] = "Playing"
        fy.tick(0.0, {"state": "away", "not_here_since": 0.0}, True)
        fy.tick(9000.0, {"state": "away", "not_here_since": 0.0}, True)
        self.assertEqual(self.quits, [])
        self.players["org.mpris.MediaPlayer2.fooyin"]["status"] = "Paused"
        fy.tick(9001.0, {"state": "away", "not_here_since": 0.0}, True)
        fy.tick(9000.0 + 1799, {"state": "away", "not_here_since": 0.0}, True)
        self.assertEqual(self.quits, [])  # paused only 30 min minus 2 s
        fy.tick(20000.0, {"state": "here"}, True)
        fy.tick(20000.0, {"state": "away", "not_here_since": 0.0}, False)
        self.assertEqual(self.quits, [])


class VoiceRule(unittest.TestCase):
    def setUp(self):
        self.active = {"voxtype.service", "ytring.service"}
        self.calls = []
        pd.VOICE_FILE = Path(_tmp) / "voice-unloaded"
        pd.VOICE_FILE.unlink(missing_ok=True)

        def active(u):
            return u in self.active

        def ctl(action, u):
            self.calls.append((action, u))
            (self.active.discard if action == "stop" else self.active.add)(u)
            return True

        pd.unit_active, pd.unit_ctl = active, ctl

    def test_remote_stops_voxtype_only_and_here_restores_it(self):
        v = pd.Voice()
        v.tick({"state": "here"}, True)
        self.assertEqual(self.calls, [])
        v.tick({"state": "remote"}, True)
        self.assertEqual(self.active, {"ytring.service"})  # ytring runs over RDP
        v.tick({"state": "remote"}, True)
        self.assertEqual(len(self.calls), 1)  # nothing more to stop
        v.tick({"state": "here"}, True)
        self.assertEqual(self.active, {"voxtype.service", "ytring.service"})
        self.assertFalse(pd.VOICE_FILE.exists())

    def test_away_never_stops_ytring(self):
        v = pd.Voice()
        v.tick({"state": "away"}, True)
        self.assertEqual(self.active, {"ytring.service"})
        self.assertEqual(self.calls, [("stop", "voxtype.service")])
        v.tick({"state": "here"}, True)
        self.assertEqual(self.active, {"voxtype.service", "ytring.service"})
        self.assertFalse(pd.VOICE_FILE.exists())

    def test_a_ytring_the_old_rule_stopped_comes_back_while_away(self):
        pd.VOICE_FILE.write_text('["ytring.service"]\n')
        self.active = {"voxtype.service"}
        pd.Voice().tick({"state": "away"}, True)
        self.assertIn(("start", "ytring.service"), self.calls)
        self.assertIn("ytring.service", self.active)

    def test_here_starts_only_those_that_were_running(self):
        self.active = {"voxtype.service"}
        v = pd.Voice()
        v.tick({"state": "away"}, True)
        self.assertEqual(self.calls, [("stop", "voxtype.service")])
        self.calls.clear()
        v.tick({"state": "here"}, True)
        self.assertEqual(self.calls, [("start", "voxtype.service")])
        self.assertEqual(self.active, {"voxtype.service"})

    def test_unit_stopped_by_hand_before_leaving_comes_back(self):
        pd.VOICE_FILE.write_text('["voxtype.service"]\n')
        self.active = set()
        pd.Voice().tick({"state": "here"}, True)
        self.assertEqual(self.calls, [("start", "voxtype.service")])

    def test_switch_off_does_nothing(self):
        v = pd.Voice()
        v.tick({"state": "remote"}, False)
        v.tick({"state": "away"}, False)
        self.assertEqual(self.calls, [])
        self.assertFalse(pd.VOICE_FILE.exists())
        self.assertEqual(len(self.active), 2)

    def test_conf_default_on(self):
        self.assertTrue(pd.on(pd.read_conf(), "voice_unload"))


class LockPauseRule(unittest.TestCase):
    def setUp(self):
        pd.YTRING_PAUSE_FILE = Path(_tmp) / "ytring-paused"
        pd.YTRING_PAUSE_FILE.unlink(missing_ok=True)
        self.active = True
        self.paused = False
        self.refuse = False
        self.cmds = []

        def cmd(*args):
            self.cmds.append(args)
            if args == ("status", "--json"):
                return json.dumps({"state": "Paused" if self.paused else "Idle"})
            if args == ("pause",):
                if self.refuse:
                    return None
                self.paused = True
                return "paused"
            if args == ("resume",):
                self.paused = False
                return "running"
            return None

        pd.ytring_cmd = cmd
        pd.unit_active = lambda u: self.active
        self.started = 1  # when ytring.service last started, in whole seconds
        orig = pd.run
        self.addCleanup(lambda: setattr(pd, "run", orig))
        pd.run = lambda *a, **k: f"ActiveEnterTimestamp=@{self.started}\n"

    def test_a_restart_in_the_same_second_as_the_pause_is_paused_again(self):
        lp = pd.LockPause()
        lp.tick({"locked": True}, True)
        self.started = int(pd.YTRING_PAUSE_FILE.read_text())
        self.paused = False  # the new daemon is not paused
        lp.tick({"locked": True}, True)
        self.assertTrue(self.paused)
        lp.tick({"locked": False}, True)
        self.assertFalse(self.paused)  # still ours to resume

    def test_a_pause_just_after_a_start_is_kept_and_checked_only_for_a_while(self):
        self.started = int(time.time()) - 60
        self.paused = True
        pd.YTRING_PAUSE_FILE.write_text(f"{self.started}\n")
        lp = pd.LockPause()
        lp.tick({"locked": True}, True)
        self.assertEqual(self.cmds, [("status", "--json")])
        lp.tick({"locked": True}, True)
        self.assertEqual(len(self.cmds), 1)  # the marker was written again
        lp.tick({"locked": False}, True)
        self.assertFalse(self.paused)

    def test_a_restart_long_after_the_pause_is_paused_again(self):
        self.started = int(time.time()) - 60
        pd.YTRING_PAUSE_FILE.write_text(f"{self.started - 600}\n")
        pd.LockPause().tick({"locked": True}, True)
        self.assertTrue(self.paused)

    def test_lock_pauses_and_unlock_resumes(self):
        lp = pd.LockPause()
        lp.tick({"locked": False}, True)
        self.assertEqual(self.cmds, [])
        lp.tick({"locked": True}, True)
        self.assertTrue(self.paused)
        self.assertTrue(pd.YTRING_PAUSE_FILE.exists())
        n = len(self.cmds)
        lp.tick({"locked": True}, True)
        self.assertEqual(len(self.cmds), n)  # paused once, not again
        lp.tick({"locked": False}, True)
        self.assertFalse(self.paused)
        self.assertFalse(pd.YTRING_PAUSE_FILE.exists())

    def test_a_pause_made_by_hand_is_not_resumed(self):
        self.paused = True
        lp = pd.LockPause()
        lp.tick({"locked": True}, True)
        self.assertNotIn(("pause",), self.cmds)
        lp.tick({"locked": False}, True)
        self.assertNotIn(("resume",), self.cmds)
        self.assertTrue(self.paused)

    def test_a_refused_pause_is_tried_again(self):
        self.refuse = True
        lp = pd.LockPause()
        lp.tick({"locked": True}, True)
        self.assertFalse(pd.YTRING_PAUSE_FILE.exists())
        self.refuse = False
        lp.tick({"locked": True}, True)
        self.assertTrue(self.paused)

    def test_our_pause_survives_a_detector_restart(self):
        pd.LockPause().tick({"locked": True}, True)
        pd.LockPause().tick({"locked": False}, True)
        self.assertFalse(self.paused)

    def test_switch_off_never_pauses_but_still_resumes_ours(self):
        pd.YTRING_PAUSE_FILE.write_text("1\n")
        self.paused = True
        lp = pd.LockPause()
        lp.tick({"locked": True}, False)
        lp.tick({"locked": False}, False)
        self.assertFalse(self.paused)
        lp.tick({"locked": True}, False)
        self.assertNotIn(("pause",), self.cmds)

    def test_a_stopped_daemon_clears_the_mark(self):
        pd.YTRING_PAUSE_FILE.write_text("1\n")
        self.active = False
        pd.LockPause().tick({"locked": False}, True)
        self.assertFalse(pd.YTRING_PAUSE_FILE.exists())
        self.assertNotIn(("resume",), self.cmds)

    def test_unknown_lock_state_does_nothing(self):
        pd.LockPause().tick({}, True)
        self.assertEqual(self.cmds, [])

    def test_conf_default_on(self):
        self.assertTrue(pd.on(pd.read_conf(), "ytring_lock_pause"))


SHADER = "online.knowmad.shaderwallpaper"


class LockWallpaperRule(unittest.TestCase):
    def setUp(self):
        self.orig = {
            k: getattr(pd, k)
            for k in (
                "kconf_read",
                "kconf_write",
                "dpms_set",
                "dpms_any_on",
                "LOCK_WALLPAPER_FILE",
            )
        }
        pd.LOCK_WALLPAPER_FILE = Path(_tmp) / "lock-wallpaper"
        pd.LOCK_WALLPAPER_FILE.unlink(missing_ok=True)
        self.rc = {pd.LOCK_PLUGIN_KEY: SHADER}  # no Image key, as on home today
        self.writes, self.dpms = [], []
        self.screen_on = True
        pd.kconf_read = lambda key: self.rc.get(key)

        def write(key, value):
            self.writes.append((key[1], value))
            if value is None:
                self.rc.pop(key, None)
            else:
                self.rc[key] = value
            return True

        def dpms(mode):
            self.dpms.append(mode)
            self.screen_on = mode == "on"
            return True

        pd.kconf_write, pd.dpms_set = write, dpms
        pd.dpms_any_on = lambda: self.screen_on
        self.live = {"wallpaper_away": "1", "wallpaper_away_mode": "live"}

    def tearDown(self):
        for k, v in self.orig.items():
            setattr(pd, k, v)

    def tick(self, w, now, state, conf=None, clients=None):
        w.tick(now, {"state": state}, sig(clients=clients), conf or self.live)

    def test_conf_defaults_on_and_dry_run(self):
        conf = pd.read_conf()
        self.assertTrue(pd.on(conf, "wallpaper_away"))
        self.assertEqual(conf["wallpaper_away_mode"], "dry-run")

    def test_here_does_nothing(self):
        self.tick(pd.LockWallpaper(), 0.0, "here")
        self.assertEqual((self.writes, self.dpms), ([], []))

    def test_away_swaps_turns_off_and_here_restores_exactly(self):
        before = dict(self.rc)
        w = pd.LockWallpaper()
        self.tick(w, 0.0, "away")
        self.assertEqual(self.rc[pd.LOCK_PLUGIN_KEY], pd.LOCK_IMAGE_PLUGIN)
        self.assertEqual(self.rc[pd.LOCK_IMAGE_KEY], pd.LOCK_IMAGE_DEFAULT)
        self.assertEqual(self.writes[0][0], "Image")  # image before plugin
        self.assertEqual(self.dpms, ["off"])
        self.tick(w, 60.0, "away")
        self.assertEqual(self.dpms, ["off"])  # once, not every check
        self.tick(w, 120.0, "here")
        self.assertEqual(self.rc, before)  # Image key deleted again, plugin back
        self.assertEqual(self.dpms, ["off", "on"])
        self.assertFalse(pd.LOCK_WALLPAPER_FILE.exists())

    def test_existing_image_value_comes_back(self):
        self.rc[pd.LOCK_IMAGE_KEY] = "file:///old.png"
        w = pd.LockWallpaper()
        self.tick(w, 0.0, "remote")
        self.tick(w, 1.0, "here")
        self.assertEqual(self.rc[pd.LOCK_IMAGE_KEY], "file:///old.png")
        self.assertEqual(self.rc[pd.LOCK_PLUGIN_KEY], SHADER)

    def test_remote_swaps_but_keeps_monitors_on(self):
        w = pd.LockWallpaper()
        self.tick(w, 0.0, "remote", clients=["c"])
        self.assertEqual(self.rc[pd.LOCK_PLUGIN_KEY], pd.LOCK_IMAGE_PLUGIN)
        self.assertEqual(self.dpms, [])

    def test_rdp_client_turns_monitors_on_at_once(self):
        w = pd.LockWallpaper()
        self.tick(w, 0.0, "away")
        self.tick(w, 5.0, "away", clients=["c"])  # before remote (10 s)
        self.assertEqual(self.dpms, ["off", "on"])
        self.tick(w, 10.0, "away", clients=["c"])
        self.assertEqual(self.dpms, ["off", "on"])

    def test_off_again_only_after_ten_minutes_and_only_if_on(self):
        w = pd.LockWallpaper()
        self.tick(w, 0.0, "away")
        self.screen_on = True  # a mouse bump woke it
        self.tick(w, 300.0, "away")
        self.assertEqual(self.dpms, ["off"])
        self.tick(w, 600.0, "away")
        self.assertEqual(self.dpms, ["off", "off"])
        self.tick(w, 1300.0, "away")  # still off: nothing
        self.assertEqual(self.dpms, ["off", "off"])

    def test_dry_run_changes_nothing_and_logs_once(self):
        w = pd.LockWallpaper()
        dry = {"wallpaper_away": "1", "wallpaper_away_mode": "dry-run"}
        mark = pd.LOG.stat().st_size if pd.LOG.exists() else 0
        for t in (0.0, 5.0, 10.0):
            self.tick(w, t, "away", dry)
        self.tick(w, 20.0, "here", dry)
        self.assertEqual((self.writes, self.dpms), ([], []))
        self.assertEqual(self.rc, {pd.LOCK_PLUGIN_KEY: SHADER})
        lines = pd.LOG.read_text()[mark:].splitlines()
        would = [x for x in lines if "wallpaper-would" in x]
        self.assertEqual(len(would), 3, would)  # swap, dpms-off, restore

    def test_switch_off_does_nothing(self):
        w = pd.LockWallpaper()
        self.tick(
            w, 0.0, "away", {"wallpaper_away": "0", "wallpaper_away_mode": "live"}
        )
        self.assertEqual((self.writes, self.dpms), ([], []))

    def test_switch_off_still_puts_back(self):
        w = pd.LockWallpaper()
        self.tick(w, 0.0, "away")
        off = {"wallpaper_away": "0", "wallpaper_away_mode": "dry-run"}
        self.tick(pd.LockWallpaper(), 9.0, "here", off)  # restarted detector
        self.assertEqual(self.rc, {pd.LOCK_PLUGIN_KEY: SHADER})
        self.assertEqual(self.dpms, ["off", "on"])

    def test_hand_change_is_kept(self):
        w = pd.LockWallpaper()
        self.tick(w, 0.0, "away")
        self.rc[pd.LOCK_PLUGIN_KEY] = "org.kde.potd"
        self.tick(w, 9.0, "here")
        self.assertEqual(self.rc[pd.LOCK_PLUGIN_KEY], "org.kde.potd")
        self.assertNotIn(pd.LOCK_IMAGE_KEY, self.rc)  # ours, so put back
        self.assertFalse(pd.LOCK_WALLPAPER_FILE.exists())

    def test_already_still_image_is_left_alone(self):
        self.rc[pd.LOCK_PLUGIN_KEY] = pd.LOCK_IMAGE_PLUGIN
        w = pd.LockWallpaper()
        self.tick(w, 0.0, "remote")
        self.tick(w, 1.0, "here")
        self.assertEqual(self.writes, [])


APP = "/user.slice/user-1000.slice/user@1000.service/app.slice/"
UID = os.getuid()
# pid: (argv, cgroup, uid). The first five are the apps to park.
PROCS = {
    101: (["/usr/lib/slack/slack", "-s"], APP + "app-slack-101.scope", UID),
    102: (
        [
            "/opt/google/chrome/chrome",
            "--profile-directory=Default",
            "--class=chrome-work",
        ],
        APP + "app-com.google.Chrome-102.scope",
        UID,
    ),
    103: (
        ["/usr/bin/tasklens"],
        APP + "app-io.github.oysteinkrog.Tasklens@ab.service",
        UID,
    ),
    104: (
        ["/usr/lib/claude-desktop/claude-desktop", "--ozone-platform=wayland"],
        APP + "app-com.anthropic.Claude-104.scope",
        UID,
    ),
    105: (
        [str(Path.home() / ".local/bin/herdr-app")],
        APP + "app-herdr\\x2dapp@cd.service",
        UID,
    ),
    # Never chosen.
    201: (
        ["/usr/bin/kwin_wayland", "--wayland-fd"],
        "/user.slice/session.slice/x",
        UID,
    ),
    202: (["/usr/bin/plasmashell"], APP + "plasma-plasmashell.service", UID),
    203: (["/usr/bin/Xwayland", ":0"], APP + "app-Xwayland.scope", UID),
    204: (
        [str(Path.home() / ".local/bin/herdr-core"), "hold"],
        APP + "hc-hold-1.service",
        UID,
    ),
    205: (
        ["/home/o/apps/comfyui/.venv/bin/python", "main.py"],
        APP + "comfyui.service",
        UID,
    ),
    206: (["/usr/bin/python3", "meetrec"], APP + "meetrec.service", UID),
    207: (["/usr/bin/ytring"], APP + "ytring.service", UID),
    208: (["/usr/bin/voxtype"], APP + "voxtype.service", UID),
    209: (["/usr/bin/fooyin"], APP + "app-fooyin@1.service", UID),
    210: (
        [str(Path.home() / ".local/share/claude/versions/2.1.332"), "--resume", "x"],
        "/user.slice/user-1000.slice/user@1000.service/claude.slice/claude-1.scope",
        UID,
    ),
    211: (["/usr/lib/slack/slack"], APP + "../builds.slice/job-1.scope", UID),
    212: (
        ["/usr/lib/slack/slack", "--type=renderer"],
        APP + "app-slack@1.service",
        UID,
    ),
    213: (
        ["/opt/google/chrome/chrome", "--type=gpu-process"],
        APP + "app-herdr\\x2dapp@cd.service",
        UID,
    ),
    214: (
        ["/usr/bin/tasklens"],
        APP + "app-io.github.oysteinkrog.Tasklens@1.service",
        UID + 1,
    ),
    215: (
        ["/opt/google/chrome/chrome", "--headless"],
        "/user.slice/user-1000.slice/user@1000.service/claude.slice/claude-9.scope",
        UID,
    ),
}


def fake_find_apps(procs=PROCS):
    out = []
    for pid, (argv, cg, uid) in procs.items():
        a = pd.classify_proc(pid, argv, cg, uid)
        if a:
            out.append(a)
    return out


class AppParkRule(unittest.TestCase):
    def setUp(self):
        self.orig = {
            k: getattr(pd, k)
            for k in (
                "find_apps",
                "busy_pids",
                "send_term",
                "pid_alive",
                "launch",
                "foreign_procs",
                "chrome_restores",
                "desktop_exists",
                "APP_PARK_FILE",
            )
        }
        pd.APP_PARK_FILE = Path(_tmp) / "apps-parked"
        pd.APP_PARK_FILE.unlink(missing_ok=True)
        self.running = dict(PROCS)
        self.terms, self.launches = [], []
        pd.find_apps = lambda: fake_find_apps(self.running)
        pd.busy_pids = lambda: set()
        pd.send_term = lambda pid: self.terms.append(pid) or True
        pd.pid_alive = lambda pid, start: pid in self.running
        pd.launch = lambda how: self.launches.append(how) or True
        pd.foreign_procs = lambda app: []
        pd.chrome_restores = lambda app: 1
        pd.desktop_exists = lambda did: True
        self.live = {"app_park": "1", "app_park_min": "20", "app_park_mode": "live"}

    def tearDown(self):
        for k, v in self.orig.items():
            setattr(pd, k, v)

    def away(self, mins):
        return {"state": "away", "since": 0.0}, mins * 60.0

    def test_conf_defaults_on_and_dry_run(self):
        conf = pd.read_conf()
        self.assertTrue(pd.on(conf, "app_park"))
        self.assertEqual(conf["app_park_mode"], "dry-run")
        self.assertEqual(conf["app_park_min"], "20")

    def test_away_under_minimum_does_nothing(self):
        ap = pd.AppPark()
        rec, now = self.away(19.9)
        ap.tick(now, rec, self.live)
        self.assertEqual(self.terms, [])
        self.assertFalse(pd.APP_PARK_FILE.exists())

    def test_away_past_minimum_parks_listed_apps_only(self):
        ap = pd.AppPark()
        rec, now = self.away(20)
        ap.tick(now, rec, self.live)
        self.assertEqual(sorted(self.terms), [101, 102, 103, 104, 105])
        self.assertEqual(self.terms[0], 102)  # Chrome first
        self.assertEqual(self.terms[-1], 105)  # herdr-app last
        saved = {e["name"]: e for e in ap.parked()}
        self.assertEqual(
            set(saved),
            {"slack", "chrome:chrome-work", "tasklens", "claude-desktop", "herdr-app"},
        )
        self.assertEqual(saved["slack"]["how"], {"desktop": "slack"})
        self.assertEqual(saved["herdr-app"]["how"], {"desktop": "herdr-app"})
        self.assertIn(
            "--profile-directory=Default", saved["chrome:chrome-work"]["how"]["argv"]
        )
        # The apps exit; a later check marks them parked and closes nothing more.
        for pid in (101, 102, 103, 104, 105):
            del self.running[pid]
        ap.tick(now + 61, rec, self.live)
        self.assertEqual(len(self.terms), 5)
        self.assertEqual({e["status"] for e in ap.parked()}, {"parked"})

    def test_dry_run_closes_nothing(self):
        ap = pd.AppPark()
        rec, now = self.away(60)
        ap.tick(now, rec, dict(self.live, app_park_mode="dry-run"))
        ap.tick(now, rec, {})  # no keys: default mode is dry-run
        self.assertEqual(self.terms, [])
        self.assertFalse(pd.APP_PARK_FILE.exists())

    def test_switch_off_closes_nothing(self):
        rec, now = self.away(60)
        pd.AppPark().tick(now, rec, dict(self.live, app_park="0"))
        self.assertEqual(self.terms, [])

    def test_busy_app_and_waiting_unit_are_skipped(self):
        pd.busy_pids = lambda: {101}  # slack in a huddle
        pd.foreign_procs = lambda app: [213] if app["pid"] == 105 else []
        rec, now = self.away(30)
        pd.AppPark().tick(now, rec, self.live)
        self.assertEqual(sorted(self.terms), [102, 103, 104])

    def test_chrome_without_tab_restore_is_skipped(self):
        pd.chrome_restores = lambda app: 5
        rec, now = self.away(30)
        pd.AppPark().tick(now, rec, self.live)
        self.assertNotIn(102, self.terms)

    def test_pactl_failure_parks_nothing(self):
        pd.busy_pids = lambda: None
        rec, now = self.away(30)
        pd.AppPark().tick(now, rec, self.live)
        self.assertEqual(self.terms, [])

    def test_remote_neither_parks_nor_restarts(self):
        ap = pd.AppPark()
        rec, now = self.away(30)
        ap.tick(now, rec, self.live)
        for pid in (101, 102, 103, 104, 105):
            del self.running[pid]
        self.terms.clear()
        ap.tick(now + 5000, {"state": "remote", "since": 0.0}, self.live)
        self.assertEqual(self.terms, [])
        self.assertEqual(self.launches, [])
        self.assertEqual(len(ap.parked()), 5)

    def test_here_restarts_exactly_the_parked_set_and_clears_the_file(self):
        ap = pd.AppPark()
        ap.save(
            [
                {
                    "key": "slack",
                    "name": "slack",
                    "pid": 901,
                    "how": {"desktop": "slack"},
                    "status": "parked",
                    "t": 0.0,
                },
                {
                    "key": "c",
                    "name": "chrome:chrome-work",
                    "pid": 902,
                    "how": {
                        "argv": [
                            "/usr/bin/google-chrome-stable",
                            "--profile-directory=Default",
                        ]
                    },
                    "status": "parked",
                    "t": 0.0,
                },
                # SIGTERM sent but it never exited: still running, not started again.
                {
                    "key": "tasklens",
                    "name": "tasklens",
                    "pid": 103,
                    "how": {"desktop": "io.github.oysteinkrog.Tasklens"},
                    "status": "closing",
                    "t": 0.0,
                },
            ]
        )
        self.running = {103: PROCS[103]}  # tasklens never exited
        ap.tick(10.0, {"state": "here", "since": 10.0}, {})
        self.assertEqual(
            self.launches,
            [
                {"desktop": "slack"},
                {
                    "argv": [
                        "/usr/bin/google-chrome-stable",
                        "--profile-directory=Default",
                    ]
                },
            ],
        )
        self.assertFalse(pd.APP_PARK_FILE.exists())
        ap.tick(20.0, {"state": "here", "since": 10.0}, {})
        self.assertEqual(len(self.launches), 2)  # once only

    def test_here_skips_an_app_already_running(self):
        ap = pd.AppPark()
        ap.save(
            [
                {
                    "key": "slack",
                    "name": "slack",
                    "pid": 901,
                    "how": {"desktop": "slack"},
                    "status": "parked",
                    "t": 0.0,
                }
            ]
        )
        ap.tick(10.0, {"state": "here", "since": 10.0}, {})  # 101 slack runs again
        self.assertEqual(self.launches, [])
        self.assertFalse(pd.APP_PARK_FILE.exists())

    def test_app_that_does_not_exit_is_left_alone(self):
        ap = pd.AppPark()
        rec, now = self.away(30)
        ap.tick(now, rec, self.live)
        ap.tick(now + 61, rec, self.live)  # all still running after 60 s
        self.assertEqual(ap.parked(), [])
        self.assertEqual(len(self.terms), 5)  # one SIGTERM each, never more


class FooyinPark(unittest.TestCase):
    """A fooyin quit by fooyin_quit is started again on here through app park."""

    NAME = "org.mpris.MediaPlayer2.fooyin"
    INFO = {
        "key": "fooyin:/home/o/.config/fooyin/fooyin.conf",
        "name": "fooyin",
        "kind": "fooyin",
        "pid": 4242,
        "start": 7,
        "exe": "/usr/bin/fooyin",
        "config": "/home/o/.config/fooyin/fooyin.conf",
        "argv": ["/usr/bin/fooyin"],
        "unit": "app-fooyin\\x2dold@1.service",
        "how": {"desktop": "fooyin-old"},
    }

    def setUp(self):
        names = (
            "fooyin_players",
            "run",
            "fooyin_save_state",
            "fooyin_park_info",
            "running_fooyin_configs",
            "launch",
            "find_apps",
            "pid_alive",
            "APP_PARK_FILE",
        )
        self.orig = {k: getattr(pd, k) for k in names}
        pd.APP_PARK_FILE = Path(_tmp) / "apps-parked"
        pd.APP_PARK_FILE.unlink(missing_ok=True)
        self.alive = {4242}
        self.players = {self.NAME: {"status": "Paused", "pid": 4242}}
        self.launches, self.calls = [], []
        pd.fooyin_players = lambda: self.players
        pd.run = lambda *cmd, **kw: self.calls.append(cmd) or ""
        pd.fooyin_save_state = lambda *a: None
        pd.fooyin_park_info = lambda pid: dict(self.INFO) if pid == 4242 else None
        pd.running_fooyin_configs = lambda: set()
        pd.launch = lambda how: self.launches.append(how) or True
        pd.find_apps = lambda: []
        pd.pid_alive = lambda pid, start: pid in self.alive
        self.live = {"app_park": "1", "app_park_mode": "live"}

    def tearDown(self):
        for k, v in self.orig.items():
            setattr(pd, k, v)

    def quit_and_exit(self, fy, ap, conf):
        """30 min remote, fooyin paused: it is recorded, quit, then exits."""
        rec = {"state": "remote", "since": 0.0, "not_here_since": 0.0}
        fy.tick(0.0, rec, True)
        fy.tick(1800.0, rec, True)
        ap.tick(1800.0, rec, conf)
        self.assertEqual(self.calls[-1][-1], "Quit")
        saved = ap.parked()
        self.assertEqual(len(saved), 1)
        self.assertEqual(saved[0]["status"], "closing")
        self.players = {}
        self.alive.clear()
        fy.tick(1805.0, rec, True)
        ap.tick(1805.0, rec, conf)
        return rec

    def test_quit_is_recorded(self):
        fy, ap = pd.Fooyin(), pd.AppPark()
        self.quit_and_exit(fy, ap, self.live)
        saved = ap.parked()
        self.assertEqual(len(saved), 1)
        e = saved[0]
        self.assertEqual(e["status"], "parked")
        self.assertEqual(e["kind"], "fooyin")
        self.assertEqual(e["config"], self.INFO["config"])
        self.assertEqual(e["how"], {"desktop": "fooyin-old"})
        self.assertEqual(e["argv"], ["/usr/bin/fooyin"])
        self.assertEqual(self.launches, [])

    def test_here_starts_it_once_and_clears(self):
        fy, ap = pd.Fooyin(), pd.AppPark()
        self.quit_and_exit(fy, ap, self.live)
        here = {"state": "here", "since": 2000.0}
        fy.tick(2000.0, here, True)
        ap.tick(2000.0, here, self.live)
        self.assertEqual(self.launches, [{"desktop": "fooyin-old"}])
        self.assertFalse(pd.APP_PARK_FILE.exists())
        fy.tick(2005.0, here, True)
        ap.tick(2005.0, here, self.live)
        self.assertEqual(len(self.launches), 1)

    def test_remote_does_not_start_it(self):
        fy, ap = pd.Fooyin(), pd.AppPark()
        rec = self.quit_and_exit(fy, ap, self.live)
        fy.tick(5000.0, rec, True)
        ap.tick(5000.0, rec, self.live)
        self.assertEqual(self.launches, [])
        self.assertEqual(len(ap.parked()), 1)

    def test_dry_run_does_not_start_it(self):
        fy, ap = pd.Fooyin(), pd.AppPark()
        dry = {"app_park": "1", "app_park_mode": "dry-run"}
        self.quit_and_exit(fy, ap, dry)
        ap.tick(2000.0, {"state": "here", "since": 2000.0}, dry)
        self.assertEqual(self.launches, [])
        self.assertFalse(pd.APP_PARK_FILE.exists())

    def test_switch_off_does_not_start_it(self):
        fy, ap = pd.Fooyin(), pd.AppPark()
        self.quit_and_exit(fy, ap, self.live)
        off = dict(self.live, app_park="0")
        ap.tick(2000.0, {"state": "here", "since": 2000.0}, off)
        self.assertEqual(self.launches, [])
        self.assertFalse(pd.APP_PARK_FILE.exists())

    def test_already_running_is_not_started(self):
        fy, ap = pd.Fooyin(), pd.AppPark()
        self.quit_and_exit(fy, ap, self.live)
        pd.running_fooyin_configs = lambda: {Path(self.INFO["config"])}
        ap.tick(2000.0, {"state": "here", "since": 2000.0}, self.live)
        self.assertEqual(self.launches, [])

    def test_no_exit_drops_the_record(self):
        fy, ap = pd.Fooyin(), pd.AppPark()
        rec = {"state": "away", "since": 0.0, "not_here_since": 0.0}
        fy.tick(0.0, rec, True)
        fy.tick(1800.0, rec, True)
        self.assertEqual(len(ap.parked()), 1)
        fy.tick(1800.0 + pd.FOOYIN_EXIT_WAIT_S + 1, rec, False)  # still alive
        self.assertEqual(ap.parked(), [])


class FooyinStartWith(unittest.TestCase):
    """desktop_starts: which .desktop id really starts a given fooyin binary."""

    def setUp(self):
        self.d = Path(tempfile.mkdtemp(dir=_tmp))
        self.env = {k: os.environ.get(k) for k in ("XDG_DATA_HOME", "XDG_DATA_DIRS")}
        user, system = self.d / "user", self.d / "system"
        for base in (user, system):
            (base / "applications").mkdir(parents=True)
        os.environ["XDG_DATA_HOME"] = str(user)
        os.environ["XDG_DATA_DIRS"] = str(system)
        root = self.d / "fooyin-experimental"
        (root / "bin").mkdir(parents=True)
        self.portable = root / "bin/fooyin"
        self.portable.write_text("")
        (root / "bin/PORTABLE").write_text("")
        self.normal = self.d / "usr/bin/fooyin"
        self.normal.parent.mkdir(parents=True)
        self.normal.write_text("")
        wrapper = self.d / "wrapper"
        wrapper.write_text(
            f'#!/bin/sh\n[ {self.normal} -nt x ]\nexec "{root}/bin/fooyin" "$@"\n'
        )
        # The user .desktop shadows the system one with the same id.
        (user / "applications/org.fooyin.fooyin.desktop").write_text(
            f"[Desktop Entry]\nExec={wrapper} %F\n"
        )
        (system / "applications/org.fooyin.fooyin.desktop").write_text(
            f"[Desktop Entry]\nExec={self.normal} %F\n"
        )
        (user / "applications/fooyin-old.desktop").write_text(
            f"[Desktop Entry]\nExec={self.normal} %F\n"
        )

    def tearDown(self):
        for k, v in self.env.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v

    def test_desktop_ids(self):
        f = pd.desktop_starts
        self.assertTrue(f("org.fooyin.fooyin", self.portable))
        self.assertFalse(f("org.fooyin.fooyin", self.normal))  # shadowed by wrapper
        self.assertTrue(f("fooyin-old", self.normal))
        self.assertFalse(f("fooyin-old", self.portable))
        self.assertFalse(f("missing", self.normal))


class AppClassify(unittest.TestCase):
    def setUp(self):
        self.orig = pd.desktop_exists
        pd.desktop_exists = lambda did: True

    def tearDown(self):
        pd.desktop_exists = self.orig

    def test_excluded_processes_are_never_chosen(self):
        for pid, (argv, cg, uid) in PROCS.items():
            got = pd.classify_proc(pid, argv, cg, uid)
            if pid >= 200:
                self.assertIsNone(got, argv)
            else:
                self.assertIsNotNone(got, argv)

    def test_desktop_id_from_unit(self):
        f = pd.desktop_id_of_cgroup
        self.assertEqual(f(APP + "app-slack-13976.scope"), "slack")
        self.assertEqual(f(APP + "app-herdr\\x2dapp@84892139.service"), "herdr-app")
        self.assertEqual(
            f(APP + "app-io.github.oysteinkrog.Tasklens@395dd125.service"),
            "io.github.oysteinkrog.Tasklens",
        )
        self.assertEqual(
            f(APP + "app-com.anthropic.Claude-13969.scope"), "com.anthropic.Claude"
        )
        self.assertIsNone(f(APP + "hc-hold-052b690e.service"))


if __name__ == "__main__":
    unittest.main()
