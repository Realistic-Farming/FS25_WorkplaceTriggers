#!/usr/bin/env python3
"""WT-44 wage limit and default: does the bar catch plausible wrong versions?

Each mutant is a wrong version of one src file and must turn WT-44-wage_limit_test.lua RED (a
failed row or a Lua error). Every edit asserts it applied exactly the stated number of times; the
source is restored and proved by sha256. A stale .bak means an earlier run died: restore by hand.

Run:  python3 tools/test/mutate_wt44_wage_limit.py   (--list, --only M1,M3)
"""
import hashlib, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
BAR = "WT-44-wage_limit_test.lua"
BAR_RE = re.compile(re.escape(BAR) + r"[^\n(]*\((\d+) passed, (\d+) failed")
T = "src/WorkplaceShiftTracker.lua"
M = "src/WorkplaceTriggerManager.lua"
B = "src/integrations/WTNetworkSyncBridge.lua"
S = "src/WorkplaceSaveLoad.lua"
E = "src/WTEditDialog.lua"
MUTANTS = [
 ("M1", "default wage back to 500", T, [("WorkplaceShiftTracker.DEFAULT_WAGE = 20", "WorkplaceShiftTracker.DEFAULT_WAGE = 500", 1)]),
 ("M2", "limit 101", T, [("WAGE_MAX     = 100", "WAGE_MAX     = 101", 1)]),
 ("M3", "limit 99", T, [("WAGE_MAX     = 100", "WAGE_MAX     = 99", 1)]),
 ("M4", "no upper limit in clampWage", T, [("    if n > limit then return limit end\n", "", 1)]),
 ("M5", "negative wage kept", T, [("    if n < 0 then return 0 end\n", "", 1)]),
 ("M6", "NaN passes through", T, [("if n == nil or n ~= n then", "if n == nil then", 1)]),
 ("M7", "fraction not cut", T, [("    return math.floor(n)\nend", "    return n\nend", 1)]),
 ("M10", "shift start does not limit (hourly slot)", T, [("self.activeHourlyWage    = WorkplaceShiftTracker.clampWage(trigger.hourlyWage, trigger.paySchedule)", "self.activeHourlyWage    = trigger.hourlyWage or 20", 1)]),
 ("M11", "per-farm shift start does not limit", T, [("hourlyWage     = WorkplaceShiftTracker.clampWage(trigger.hourlyWage, trigger.paySchedule),", "hourlyWage     = trigger.hourlyWage or 20,", 1)]),
 ("M12", "registerTrigger does not limit", M, [("        triggerData.hourlyWage = clamped\n", "", 1)]),
 ("M13", "update does not limit", B, [("WorkplaceShiftTracker.clampWage(args[4] or trigger.hourlyWage, trigger.paySchedule)", "(args[4] or trigger.hourlyWage)", 1)]),
 ("M15", "create default wage 500 on the server", B, [("hourlyWage      = args[4] or WorkplaceShiftTracker.DEFAULT_WAGE,", "hourlyWage      = args[4] or 500,", 1)]),
 ("M16", "save default not the new one (file with no wage loads 500)", S, [('xmlFile:getInt(   key .. "#hourlyWage",    WorkplaceShiftTracker.DEFAULT_WAGE)', 'xmlFile:getInt(   key .. "#hourlyWage",    500)', 1)]),
 ("M17", "pending restore not limited", S, [("WorkplaceShiftTracker.clampWage(pending.hourlyWage, pending.paySchedule)", "pending.hourlyWage", 1)]),
 ("M18", "editor plus button ignores the limit", E, [("math.min(WorkplaceShiftTracker.wageLimitForSchedule(self.paySchedule), self.wage + self.wageStep)", "self.wage + self.wageStep", 1)]),
 ("M20", "editor shows a saved wage unlimited", E, [("WorkplaceShiftTracker.clampWage(trigger.hourlyWage, trigger.paySchedule)", "(trigger.hourlyWage or 20)", 1)]),
 ("M21", "editor new workplace starts at 500", E, [("        self.wage           = WorkplaceShiftTracker.DEFAULT_WAGE\n", "        self.wage           = 500\n", 1)]),
 ("M22", "register does not hold the time multiplier", M, [("    triggerData.timeMultiplier = WorkplaceShiftTracker.clampTimeMultiplier(triggerData.timeMultiplier)\n", "", 1)]),
 ("M23", "update does not hold the time multiplier", B, [("WorkplaceShiftTracker.clampTimeMultiplier(args[7] or trigger.timeMultiplier)", "(args[7] or trigger.timeMultiplier)", 1)]),
 ("M24", "register does not hold the pay schedule", M, [("    triggerData.paySchedule    = WorkplaceShiftTracker.clampPaySchedule(triggerData.paySchedule)\n", "", 1)]),
 ("M25", "update does not hold the pay schedule", B, [("WorkplaceShiftTracker.clampPaySchedule(args[6] or trigger.paySchedule)", "(args[6] or trigger.paySchedule)", 1)]),
 ("M26", "multiplier 7 allowed", T, [("multiplier == 1 or multiplier == 3 or multiplier == 5 or multiplier == 10 then", "multiplier == 1 or multiplier == 3 or multiplier == 5 or multiplier == 7 or multiplier == 10 then", 1)]),
 ("M27", "flat cap hours back to 1", T, [("FLAT_CAP_HOURS  = 4", "FLAT_CAP_HOURS  = 1", 1)]),
 ("M28", "daily cap hours back to 1", T, [("DAILY_CAP_HOURS = 8", "DAILY_CAP_HOURS = 1", 1)]),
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
