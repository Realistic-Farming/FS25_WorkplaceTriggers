#!/usr/bin/env python3
"""WT ledger rotY: does the bar catch plausible wrong versions of the ledger bridge?

Each mutant is a wrong version of src/WorkplaceStateLedgerBridge.lua and must turn
WT-ledger_restores_rotY_test.lua RED (a failed row or a Lua error). Every edit asserts it applied
exactly once; the source is restored and proved by sha256.

Run:  python3 tools/test/mutate_wt_ledger_rotY.py
"""
import hashlib, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
BAR = "WT-ledger_restores_rotY_test.lua"
F = "src/WorkplaceStateLedgerBridge.lua"
APPLY = '                workplaceName   = t.name or "Workplace",\n                hourlyWage      = t.hourlyWage or WorkplaceShiftTracker.DEFAULT_WAGE,\n                triggerRadius   = t.triggerRadius or 4,\n                posX            = t.posX or 0,\n                posY            = t.posY or 0,\n                posZ            = t.posZ or 0,\n                rotY            = t.rotY or 0,\n'
BUILD = '                name            = t.workplaceName or "Workplace",\n                hourlyWage      = t.hourlyWage or WorkplaceShiftTracker.DEFAULT_WAGE,\n                triggerRadius   = t.triggerRadius or 4,\n                posX            = t.posX or 0,\n                posY            = t.posY or 0,\n                posZ            = t.posZ or 0,\n                rotY            = t.rotY or 0,\n'
R = "                rotY            = t.rotY or 0,\n"
def a(rep): return [(APPLY, APPLY.replace(R, rep), 1)]
def b(rep): return [(BUILD, BUILD.replace(R, rep), 1)]
MUTANTS = [
 ("M1", "apply drops rotY (the bug)", a("")),
 ("M2", "apply hard-codes 0", a("                rotY            = 0,\n")),
 ("M3", "apply defaults to 1", a("                rotY            = t.rotY or 1,\n")),
 ("M4", "apply reads posY", a("                rotY            = t.posY or 0,\n")),
 ("M5", "apply negates", a("                rotY            = -(t.rotY or 0),\n")),
 ("M6", "apply takes the absolute value", a("                rotY            = math.abs(t.rotY or 0),\n")),
 ("M7", "apply wraps at pi", a("                rotY            = (t.rotY or 0) % 3.14159,\n")),
 ("M8", "apply rounds to an integer", a("                rotY            = math.floor(t.rotY or 0),\n")),
 ("M9", "apply reads a wrong key", a("                rotY            = t.rotation or 0,\n")),
 ("M10", "build drops rotY", b("")),
 ("M11", "build writes 0", b("                rotY            = 0,\n")),
 ("M12", "apply sets it only after registering (lost)", a("") + [("                playerInside    = false,\n            })\n            count = count + 1", "                playerInside    = false,\n                rotY = nil,\n            })\n            count = count + 1", 1)]),
 ("M13", "apply swaps rotY and posZ", a("                rotY            = t.posZ or 0,\n")),
]

def sha(b): return hashlib.sha256(b).hexdigest()
def run():
    r = subprocess.run(["node", "tools/test/run-tests.mjs"], cwd=ROOT, capture_output=True, text=True)
    out = r.stdout + r.stderr
    return r.returncode, [l.strip() for l in out.splitlines() if "FAIL" in l and "assertions" not in l][:2]

path = os.path.join(ROOT, F)
orig = open(path, "rb").read()
rc, _ = run()
assert rc == 0, "baseline is not green"
killed = 0
for mid, why, edits in MUTANTS:
    text = orig.decode("utf-8")
    for x, y, n in edits:
        assert text.count(x) == n, (mid, "anchor count", text.count(x))
        text = text.replace(x, y)
    assert text != orig.decode("utf-8"), (mid, "no change")
    open(path, "wb").write(text.encode("utf-8"))
    try:
        rc, rows = run()
    finally:
        open(path, "wb").write(orig)
    assert sha(open(path, "rb").read()) == sha(orig), "restore hash"
    killed += rc != 0
    print("KILLED  " if rc != 0 else "SURVIVED", mid, "-", why, "|", "; ".join(rows)[:110])
print("%d/%d killed" % (killed, len(MUTANTS)))
sys.exit(0 if killed == len(MUTANTS) else 1)
