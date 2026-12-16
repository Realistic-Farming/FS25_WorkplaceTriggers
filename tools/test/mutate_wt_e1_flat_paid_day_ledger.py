#!/usr/bin/env python3
"""WT-E1 flat paid day in the ledger: does the bar catch plausible wrong versions of the bridge?

Each mutant is a wrong version of src/WorkplaceStateLedgerBridge.lua and must turn
WT-E1-flat_paid_day_ledger_test.lua RED (a failed row or a Lua error). Every edit asserts it applied
exactly once; the source is restored and proved by sha256.

Run:  python3 tools/test/mutate_wt_e1_flat_paid_day_ledger.py
"""
import hashlib, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
BAR = "WT-E1-flat_paid_day_ledger_test.lua"
F = "src/WorkplaceStateLedgerBridge.lua"
B1 = "        for k, day in pairs(tracker._flatPaidDay) do\n            entries[#entries + 1] = { key = k, day = day }\n"
B2 = "        out.flatPay = entries\n"
A0 = "                tracker._flatPaidDay[e.key] = tonumber(e.day)\n"
def r(x, y): return [(x, y, 1)]
MUTANTS = [
 ("M1", "build writes no flatPay (the bug)", r(B2, "")),
 ("M2", "build writes an empty list", r(B2, "        out.flatPay = {}\n")),
 ("M3", "apply never restores (the bug)", r(A0, "")),
 ("M4", "apply restores a fixed day 0", r(A0, "                tracker._flatPaidDay[e.key] = 0\n")),
 ("M5", "apply restores day + 1", r(A0, "                tracker._flatPaidDay[e.key] = tonumber(e.day) + 1\n")),
 ("M6", "apply restores day - 1", r(A0, "                tracker._flatPaidDay[e.key] = tonumber(e.day) - 1\n")),
 ("M7", "build writes day 0", r("            entries[#entries + 1] = { key = k, day = day }\n", "            entries[#entries + 1] = { key = k, day = 0 }\n")),
 ("M8", "build writes only the first entry", r(B1, "        for k, day in pairs(tracker._flatPaidDay) do\n            if #entries == 0 then entries[#entries + 1] = { key = k, day = day } end\n")),
 ("M9", "apply restores only the first entry", r("        for _, e in ipairs(data.flatPay) do\n", "        for _, e in ipairs({ data.flatPay[1] }) do\n")),
 ("M10", "apply marks every entry as today", r(A0, "                tracker._flatPaidDay[e.key] = tracker:getGameDay()\n")),
 ("M11", "apply drops the farm part of the key", r(A0, "                tracker._flatPaidDay[(tostring(e.key):gsub('^%d+:', '1:'))] = tonumber(e.day) or 0\n")),
 ("M12", "apply accepts an entry with no key", r(" and e.key ~= nil and e.key ~= \"\" and tonumber(e.day) ~= nil then", " then")),
 ("M13", "apply without a table guard on flatPay", r("    if type(data.flatPay) == \"table\" and tracker ~= nil", "    if tracker ~= nil")),
 ("M14", "apply without a tracker guard", r("and tracker ~= nil and type(tracker._flatPaidDay) == \"table\" then", "then")),
 ("M15", "build without a tracker guard", r("    if tracker ~= nil and type(tracker._flatPaidDay) == \"table\" then\n        local entries", "    if true then\n        local entries")),
 ("M17", "apply defaults a missing day to 0", r(A0, "                tracker._flatPaidDay[e.key] = tonumber(e.day) or 0\n") + r(" and tonumber(e.day) ~= nil then", " then")),
 ("M16", "build writes the key with the day swapped in", r("{ key = k, day = day }", "{ key = day, day = k }")),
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
