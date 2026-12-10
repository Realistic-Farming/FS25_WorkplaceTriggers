#!/usr/bin/env python3
"""WT-44 game hours counted as they pass, and the Daily day rate: does the bar catch plausible wrong versions?

Each mutant is a wrong version of one src file and must turn WT-44-game_hours_test.lua RED (a
failed row or a Lua error). Every edit asserts it applied exactly the stated number of times; the
source is restored and proved by sha256. A stale .bak means an earlier run died: restore by hand.

Run:  python3 tools/test/mutate_wt44_game_hours.py   (--list, --only M1,M3)
"""
import hashlib, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
BAR = "WT-44-game_hours_test.lua"
BAR_RE = re.compile(re.escape(BAR) + r"[^\n(]*\((\d+) passed, (\d+) failed")
T = "src/WorkplaceShiftTracker.lua"
OLDHOURS = "((self:getCurrentMissionTime() - (entry.shiftStartTime or 0)) * self:getMissionTimeScale()) / 3600000"
MUTANTS = [
 ("M2", "daily divides by 24 on the host slot", T, [("self.activeHourlyWage * (hours / WorkplaceShiftTracker.NORMAL_SHIFT_HOURS) * mult", "self.activeHourlyWage * (hours / 24.0) * mult", 1)]),
 ("M3", "daily divides by 24 on the farm slot", T, [("entry.hourlyWage * (hours / WorkplaceShiftTracker.NORMAL_SHIFT_HOURS) * mult", "entry.hourlyWage * (hours / 24.0) * mult", 1)]),
 ("M4", "normal shift 7 hours", T, [("NORMAL_SHIFT_HOURS = 8", "NORMAL_SHIFT_HOURS = 7", 1)]),
 ("M5", "normal shift 9 hours", T, [("NORMAL_SHIFT_HOURS = 8", "NORMAL_SHIFT_HOURS = 9", 1)]),
 ("M6", "daily capped at one day rate", T, [("entry.hourlyWage * (hours / WorkplaceShiftTracker.NORMAL_SHIFT_HOURS) * mult", "entry.hourlyWage * math.min(1, hours / WorkplaceShiftTracker.NORMAL_SHIFT_HOURS) * mult", 1)]),
 ("M7", "fixed multiplier ignored", T, [("    if (timeMultiplier or 0) > 0 then\n        scale = timeMultiplier\n    else", "    if false then\n        scale = timeMultiplier\n    else", 1)]),
 ("M8", "engine effective time scale ignored", T, [('type(g_currentMission.getEffectiveTimeScale) == "function"', "false", 1)]),
 ("M9", "frame hours divide by 3000", T, [("return (dtSec * scale) / 3600.0", "return (dtSec * scale) / 3000.0", 1)]),
 ("M10", "per-farm shifts are not counted", T, [("        entry.gameHours = (entry.gameHours or 0) + self:gameHoursInFrame(dtSec, entry.timeMultiplier)\n", "", 1)]),
 ("M11", "host-slot shift is not counted", T, [("        self.shiftGameHours = (self.shiftGameHours or 0) + self:gameHoursInFrame(dtSec, self.activeTimeMultiplier)\n", "", 1)]),
 ("M12", "update does not count", T, [("    self:countGameHours(dtSec)\n\n    if not self:isShiftActive() then return end", "    if not self:isShiftActive() then return end", 1)]),
 ("M13", "update counts only while the host slot runs", T, [("    self:countGameHours(dtSec)\n\n    if not self:isShiftActive() then return end", "    if not self:isShiftActive() then return end\n    self:countGameHours(dtSec)", 1)]),
 ("M14", "host-slot hours re-rated at pay-out (old formula)", T, [("    return self.shiftGameHours or 0", "    return ((self:getCurrentMissionTime() - (self.shiftStartTime or 0)) * self:getMissionTimeScale()) / 3600000", 1)]),
 ("M15", "farm-slot earnings re-rated at pay-out (old formula)", T, [("    local hours = entry.gameHours or 0\n", "    local hours = " + OLDHOURS + "\n", 1)]),
 ("M16", "farm-slot history hours re-rated at pay-out", T, [("    local elapsedHours = entry.gameHours or 0\n", "    local elapsedHours = " + OLDHOURS + "\n", 2)]),
 ("M17", "negative scale counted", T, [("scale ~= scale or scale < 0 then return 0 end", "scale ~= scale then return 0 end", 1)]),
 ("M18", "nan or negative frame counted", T, [("if dtSec == nil or dtSec ~= dtSec or dtSec <= 0 then return end", "if dtSec == nil then return end", 1)]),
 ("M19", "hours of the last shift carry into the next (host slot not reset)", T, [("    self.shiftGameHours      = 0\n", "", 2), ("    self.shiftGameHours      = 0     -- counted as they pass, see update()\n", "", 1)]),
 ("M20", "nan engine scale not replaced by the mission setting", T, [("if ok and type(effective) == \"number\" and effective == effective then", "if ok and type(effective) == \"number\" then", 1)]),
 ("M21", "no fallback to the mission setting without the engine call", T, [("       and g_currentMission.missionInfo.timeScale then\n        return g_currentMission.missionInfo.timeScale", "       and false then\n        return g_currentMission.missionInfo.timeScale", 1)]),
]

def sha(p): return hashlib.sha256(open(p, "rb").read()).hexdigest()

def run():
    r = subprocess.run(["node", os.path.join(HERE, "run-tests.mjs")], cwd=ROOT, capture_output=True, text=True)
    out = re.sub(r"\x1b\[[0-9;]*m", "", r.stdout)
    m = BAR_RE.search(out)
    return r.returncode, (int(m.group(1)), int(m.group(2))) if m else None, out

def main():
    if "--list" in sys.argv:
        for i, d, *_ in MUTANTS: print(i, d)
        return 0
    only = set(sys.argv[sys.argv.index("--only") + 1].split(",")) if "--only" in sys.argv else None
    rc, bar, _ = run()
    if rc != 0: print("baseline is not green"); return 2
    print("baseline green, bar", bar)
    killed = total = 0
    for mid, desc, rel, edits in MUTANTS:
        if only and mid not in only: continue
        path = os.path.join(ROOT, rel)
        if os.path.exists(path + ".bak"): print("stale .bak, restore by hand"); return 2
        orig = sha(path); text = open(path, encoding="utf-8").read()
        t = text
        for needle, repl, n in edits:
            if t.count(needle) != n:
                print(mid, "ANCHOR FAILED (%d found, %d wanted)" % (t.count(needle), n)); return 2
            t = t.replace(needle, repl)
        shutil.copy(path, path + ".bak")
        try:
            open(path, "w", encoding="utf-8").write(t)
            rc, bar, out = run()
        finally:
            shutil.move(path + ".bak", path)
        assert sha(path) == orig, "restore failed"
        total += 1
        red = rc != 0 and ((bar is None and BAR in out) or (bar is not None and bar[1] > 0))
        killed += red
        print("%-4s %-8s %s  bar=%s" % (mid, "KILLED" if red else "SURVIVED", desc, bar))
    print("killed %d/%d; sources restored (sha256 equal)" % (killed, total))
    return 0 if killed == total else 1

sys.exit(main())
