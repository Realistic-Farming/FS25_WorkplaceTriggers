#!/usr/bin/env python3
"""WT-T2: does the bar catch plausible wrong versions of the shift list in the NetworkSync bridge?

Each mutant is a wrong version of src/integrations/WTNetworkSyncBridge.lua and must turn
WT-T2-shift_state_to_clients_test.lua RED (a failed row or a Lua error). Every edit asserts it applied
exactly once; the source is restored and proved by sha256.

Run:  python3 tools/test/mutate_wt_t2_shift_sync.py
"""
import hashlib, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
BAR = "WT-T2-shift_state_to_clients_test.lua"
F = "src/integrations/WTNetworkSyncBridge.lua"
MUTANTS = [
 ("M1", "writer drops the shift list (the bug)", [("    arr[#arr + 1] = #farmIds\n", "    arr[#arr + 1] = 0\n    farmIds = {}\n", 1)]),
 ("M2", "writer sends count only, no entries", [("        arr[#arr + 1] = farmId\n        arr[#arr + 1] = tostring(entry.triggerId or \"\")\n        arr[#arr + 1] = entry.gameHours or 0\n", "", 1)]),
 ("M3", "writer sends hours as 0", [("        arr[#arr + 1] = entry.gameHours or 0\n", "        arr[#arr + 1] = 0\n", 1)]),
 ("M4", "writer swaps farm and trigger fields", [("        arr[#arr + 1] = farmId\n        arr[#arr + 1] = tostring(entry.triggerId or \"\")\n", "        arr[#arr + 1] = tostring(entry.triggerId or \"\")\n        arr[#arr + 1] = farmId\n", 1)]),
 ("M5", "reader ignores the list in the full branch", [("    applyShiftList(sys, readShiftList(arr, i + 1))\n\n    wtLog", "    wtLog", 1)]),
 ("M6", "reader ignores the list when the trigger list is empty", [("        applyShiftList(sys, readShiftList(arr, i + 1))\n        return\n", "        return\n", 1)]),
 ("M7", "mirror runs on the server too", [("    if g_currentMission == nil or g_currentMission:getIsServer() then return end\n    local tracker", "    if g_currentMission == nil then return end\n    local tracker", 1)]),
 ("M8", "mirror takes any farm's shift", [("if sh.farmId == localFarmId then mine = sh end", "mine = sh", 1)]),
 ("M9", "mirror never clears when the server has no shift", [("            tracker:endShift(true)\n        elseif tracker.activeWorkplaceName", "        elseif tracker.activeWorkplaceName", 1)]),
 ("M10", "clear pays (skipPayout dropped)", [("            tracker:endShift(true)\n        elseif tracker.activeWorkplaceName", "            tracker:endShift()\n        elseif tracker.activeWorkplaceName", 1)]),
 ("M11", "end-pending guard removed", [("    if endIsPending() then return end\n", "", 1)]),
 ("M12", "end-pending never set", [("        WTNetworkSyncBridge._endPending = true\n", "", 1)]),
 ("M13", "end-pending never cleared", [("        WTNetworkSyncBridge._endPending = false\n        if tracker:isShiftActive() then", "        if tracker:isShiftActive() then", 1)]),
 ("M14", "hours not taken from the server", [("    tracker.shiftGameHours = mine.gameHours or 0\n", "", 1)]),
 ("M15", "payee farm not set", [("        tracker.activeFarmId = mine.farmId\n", "", 1)]),
 ("M16", "other workplace does not replace the copy", [("    if tracker:isShiftActive() and tostring(tracker.activeTriggerId) ~= tostring(mine.triggerId) then\n        tracker:endShift(true)\n    end\n", "", 1)]),
 ("M17", "mirror marks the shift as a remote one", [("    tracker.shiftOwnerIsLocal = true\n    tracker.shiftGameHours", "    tracker.shiftOwnerIsLocal = false\n    tracker.shiftGameHours", 1)]),
 ("M19", "end-pending never expires", [("    if now - (WTNetworkSyncBridge._endPendingAt or 0) > WTNetworkSyncBridge.END_PENDING_MS then", "    if false then", 1)]),
 ("M20", "end-pending window too short (0)", [("WTNetworkSyncBridge.END_PENDING_MS = 10000", "WTNetworkSyncBridge.END_PENDING_MS = 0", 1)]),
 ("M21", "cut-off list read as no shift", [("        if arr[i] == nil or arr[i + 1] == nil or arr[i + 2] == nil then return nil end\n", "        if arr[i] == nil then break end\n", 1)]),
 ("M22", "leftover fields of the zone-leave path not reset", [("        elseif tracker.activeWorkplaceName ~= nil then", "        elseif false then", 1)]),
 ("M23", "end-pending time not recorded", [("        WTNetworkSyncBridge._endPendingAt = g_currentMission.time or 0\n", "", 1)]),
 ("M24", "farm id without the fallback to 1 differs from send helpers", [("    local localFarmId = (g_currentMission:getFarmId()) or 1\n", "    local localFarmId = (g_currentMission:getFarmId()) or -1\n", 1)]),
 ("M18", "list entries not sorted by farm (count off by one)", [("    arr[#arr + 1] = #farmIds\n", "    arr[#arr + 1] = #farmIds + 1\n", 1)]),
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
