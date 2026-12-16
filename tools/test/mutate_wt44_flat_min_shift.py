#!/usr/bin/env python3
"""WT-44 flat minimum shift and once a day: does the bar catch plausible wrong versions?

Each mutant is a wrong version of one src file and must turn WT-44-flat_min_shift_test.lua RED (a
failed row or a Lua error). Every edit asserts it applied exactly the stated number of times; the
source is restored and proved by sha256. A stale .bak means an earlier run died: restore by hand.

Run:  python3 tools/test/mutate_wt44_flat_min_shift.py   (--list, --only M1,M3)
"""
import hashlib, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
BAR = "WT-44-flat_min_shift_test.lua"
BAR_RE = re.compile(re.escape(BAR) + r"[^\n(]*\((\d+) passed, (\d+) failed")
T = "src/WorkplaceShiftTracker.lua"
S = "src/WorkplaceSaveLoad.lua"
FLATPAY_PER = "            self:markFlatPaid(fid, entry.triggerId)\n"
MUTANTS = [
 ("M1", "minimum shift 3 hours", T, [("FLAT_MIN_SHIFT_HOURS = 4", "FLAT_MIN_SHIFT_HOURS = 3", 1)]),
 ("M2", "minimum shift 5 hours", T, [("FLAT_MIN_SHIFT_HOURS = 4", "FLAT_MIN_SHIFT_HOURS = 5", 1)]),
 ("M3", "minimum shift compared with > (exactly 4 hours pays nothing)", T, [("if (hours or 0) < WorkplaceShiftTracker.FLAT_MIN_SHIFT_HOURS then", "if (hours or 0) <= WorkplaceShiftTracker.FLAT_MIN_SHIFT_HOURS then", 1)]),
 ("M4", "no minimum shift", T, [("    if (hours or 0) < WorkplaceShiftTracker.FLAT_MIN_SHIFT_HOURS then return 0 end\n", "", 1)]),
 ("M5", "no once-a-day check", T, [("    if self:isFlatPaidToday(farmId, triggerId) then return 0 end\n", "", 1)]),
 ("M6", "the day is never marked on a per-farm pay", T, [(FLATPAY_PER, "", 2)]),
 ("M7", "the day is never marked on a host-slot pay", T, [("                self:markFlatPaid(self.activeFarmId, self.activeTriggerId)\n", "", 2)]),
 ("M8", "paid-day key ignores the workplace (one pay a day per farm)", T, [('return tostring(farmId or 1) .. ":" .. tostring(triggerId)', 'return tostring(farmId or 1)', 1)]),
 ("M9", "paid-day key ignores the farm (one pay a day per workplace)", T, [('return tostring(farmId or 1) .. ":" .. tostring(triggerId)', 'return tostring(triggerId)', 1)]),
 ("M10", "paid day compared with <= (a later day still blocks)", T, [("return self._flatPaidDay[flatKey(farmId, triggerId)] == self:getGameDay()", "return (self._flatPaidDay[flatKey(farmId, triggerId)] or -1) >= 0", 1)]),
 ("M11", "game day is the real clock (never changes)", T, [("return env.currentMonotonicDay or env.currentDay or 0", "return 0", 1)]),
 ("M12", "flat pay ignores the wage multiplier", T, [("    return math.floor(wage * mult)\nend", "    return math.floor(wage)\nend", 1)]),
 ("M13", "live earnings ignore the rule (host slot)", T, [("return self:getFlatEarnings(self.activeFarmId, self.activeTriggerId, self.activeHourlyWage,\n            self:getElapsedHours(), mult)", "return math.floor(self.activeHourlyWage * mult)", 1)]),
 ("M14", "live earnings ignore the rule (farm slot)", T, [("return self:getFlatEarnings(fid, entry.triggerId, entry.hourlyWage, hours, mult)", "return math.floor(entry.hourlyWage * mult)", 1)]),
 ("M15", "host HUD told a fresh 0 after the day was used", T, [("if skipPayout and lp ~= nil and lp.farm == self.activeFarmId then earnings = lp.amount end", "", 1)]),
 ("M16", "the paid days are not saved", S, [('            xmlFile:setInt(   fkey .. "#day", day)\n', '', 1)]),
 ("M17", "the paid days are not loaded", S, [('            tracker._flatPaidDay[k] = xmlFile:getInt(fkey .. "#day", 0)\n', '', 1)]),
 ("M18", "old paid days are never dropped (the table grows)", T, [("        if day ~= today then self._flatPaidDay[k] = nil end\n", "", 1)]),
 ("M19", "flat pay is the wage times the hours", T, [("    return math.floor(wage * mult)\nend", "    return math.floor(wage * mult * hours)\nend", 1)]),
 ("M20", "stale paid report not cleared when a host-slot shift starts", T, [("    self._lastFarmPaid       = nil   -- what an earlier per-farm shift paid is not this shift's\n", "", 1)]),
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
