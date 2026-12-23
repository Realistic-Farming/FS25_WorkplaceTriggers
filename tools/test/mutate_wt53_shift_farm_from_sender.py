#!/usr/bin/env python3
"""WT-53: does the bar catch plausible wrong versions of the shift farm taken from the sender?

Each mutant is a wrong version of src/integrations/WTNetworkSyncBridge.lua and must turn
WT-53-shift_farm_from_sender_test.lua RED with a named FAIL row (a Lua error alone does not count).
Every edit asserts it applied exactly once; the source is restored and proved by sha256.
Anchors are written with "\\n"; in a CRLF file they are matched as "\\r\\n".

Run (from the repo root):  python3 tools/test/mutate_wt53_shift_farm_from_sender.py [id ...]
"""
import hashlib, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
F = "src/integrations/WTNetworkSyncBridge.lua"

REFUSE_START = 'wtLog("SHIFT_START refused: the sender has no player farm")\n        return false\n'
REFUSE_END = 'wtLog("SHIFT_END refused: the sender has no player farm")\n        return false\n'

MUTANTS = [
 ("M1", "shift_start takes the farm from the message again (the bug)",
  [("    local farmId   = senderFarmId(userId, ctx)\n    local triggerId", "    local farmId   = args[2] or 1\n    local triggerId", 1)]),
 ("M2", "shift_end takes the farm from the message again (the bug)",
  [("    local farmId    = senderFarmId(userId, ctx)\n    local isPenalty", "    local farmId    = args[2] or 1\n    local isPenalty", 1)]),
 ("M3", "the request context is ignored (the farm manager answers for a connection)",
  [("    if ctx ~= nil then\n        farmId = ctx.farmId\n    elseif userId == nil then", "    if false then\n        farmId = ctx.farmId\n    elseif userId == nil then", 1)]),
 ("M4", "a call with no user and no local farm falls back to farm 1",
  [("        if m ~= nil and type(m.getFarmId) == \"function\" then farmId = m:getFarmId() end\n",
    "        farmId = (m ~= nil and m:getFarmId()) or 1\n", 1)]),
 ("M5", "a spectator farm (0) is accepted",
  [("if type(farmId) ~= \"number\" or farmId < 1 then return nil end", "if type(farmId) ~= \"number\" or farmId < 0 then return nil end", 1)]),
 ("M6", "a farm out of range is accepted",
  [("    if farmId > maxFarm then return nil end\n", "", 1)]),
 ("M7", "the shift_start refusal returns nothing instead of false",
  [(REFUSE_START, 'wtLog("SHIFT_START refused: the sender has no player farm")\n        return\n', 1)]),
 ("M8", "the shift_end refusal returns nothing instead of false",
  [(REFUSE_END, 'wtLog("SHIFT_END refused: the sender has no player farm")\n        return\n', 1)]),
 ("M9", "the onRequest handler is not registered",
  [("            onRequest = function(ctx, args) return onAction(ctx.userId, args, ctx) end,\n", "", 1)]),
 ("M10", "the onRequest handler drops the context",
  [("return onAction(ctx.userId, args, ctx) end,", "return onAction(ctx.userId, args) end,", 1)]),
 ("M11", "the farm manager is never asked (every user id sender is refused)",
  [("        local farm = g_farmManager:getFarmByUserId(userId)\n        farmId = farm ~= nil and farm.farmId or nil\n",
    "        local farm = nil\n        farmId = nil\n", 1)]),
 ("M12", "the penalty flag of the client is ignored",
  [("    local isPenalty = args[3] == true\n\n    if farmId == nil then\n        wtLog(\"SHIFT_END refused", "    local isPenalty = false\n\n    if farmId == nil then\n        wtLog(\"SHIFT_END refused", 1)]),
 ("M13", "the client sends no farm in shift_start (older servers read it)",
  [("{ \"shift_start\", farmId, tostring(triggerId) }", "{ \"shift_start\", nil, tostring(triggerId) }", 1)]),
 ("M14", "the client sends no penalty flag in shift_end",
  [("{ \"shift_end\", farmId, isPenalty == true }", "{ \"shift_end\", farmId, false }", 1)]),
]

def sha(b): return hashlib.sha256(b).hexdigest()
def run():
    r = subprocess.run(["node", "tools/test/run-tests.mjs"], cwd=ROOT, capture_output=True, text=True,
                       encoding="utf-8", errors="replace")
    out = (r.stdout + r.stderr).splitlines()
    named = [l.strip() for l in out if l.strip().startswith("FAIL ") and not l.strip().startswith("FAIL -")]
    return r.returncode, named

only = sys.argv[1:]
path = os.path.join(ROOT, F)
orig = open(path, "rb").read()
crlf = b"\r\n" in orig
enc = lambda s: (s.replace("\n", "\r\n") if crlf else s).encode("utf-8")
rc, _ = run()
assert rc == 0, "baseline is not green"
killed = survived = bad = 0
for mid, why, edits in MUTANTS:
    if only and mid not in only:
        continue
    data = orig
    for x, y, n in edits:
        xb, yb = enc(x), enc(y)
        assert data.count(xb) == n, (mid, "anchor count", data.count(xb))
        data = data.replace(xb, yb)
    assert data != orig, (mid, "no change")
    open(path, "wb").write(data)
    try:
        rc, named = run()
    finally:
        open(path, "wb").write(orig)
    assert sha(open(path, "rb").read()) == sha(orig), "restore hash"
    if rc != 0 and named:
        killed += 1; print("KILLED   %-4s %s | %s" % (mid, why, named[0][:110]))
    elif rc != 0:
        bad += 1; print("CRASHED  %-4s %s (no named row failed)" % (mid, why))
    else:
        survived += 1; print("SURVIVED %-4s %s" % (mid, why))
ran = len(only) if only else len(MUTANTS)
print("%d killed, %d survived, %d without a named row, of %d run" % (killed, survived, bad, ran))
sys.exit(0 if killed == ran else 1)
