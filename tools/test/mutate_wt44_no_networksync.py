#!/usr/bin/env python3
"""WT-44 no NetworkSync need: does the bar catch plausible wrong fixes?

Each mutant is a wrong version of src/integrations/WTNetworkSyncBridge.lua and must turn
WT-44-no_networksync_need_test.lua RED (a failed row or a Lua error). Every edit asserts it
applied exactly the stated number of times; restore is proved by sha256. A stale .bak means an
earlier run died: restore by hand first.

Run from anywhere:  python3 tools/test/mutate_wt44_no_networksync.py   (--list, --only M1,M3)
"""
import hashlib, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
SRC = os.path.join(ROOT, "src", "integrations", "WTNetworkSyncBridge.lua")
BAR = "WT-44-no_networksync_need_test.lua"
BAR_RE = re.compile(re.escape(BAR) + r"[^\n(]*\((\d+) passed, (\d+) failed")

SRV = "    if g_currentMission ~= nil and g_currentMission:getIsServer() then\n"
CALL = "local ok, result = pcall(onAction, nil, args)"
RET = "return result ~= false"
MUTANTS = [
 ("M1", "development: server branch only when NetworkSync is active",
  [(SRV, "    if WTNetworkSyncBridge.active and g_currentMission ~= nil and g_currentMission:getIsServer() then\n", 1)]),
 ("M2", "server branch drops the handler result (always true)",
  [(RET, "return true", 1)]),
 ("M3", "server branch returns the raw result (nil counts as failure)",
  [(RET, "return result", 1)]),
 ("M4", "server branch does not run the handler",
  [(CALL, "local ok, result = true, true", 1)]),
 ("M5", "client without NetworkSync claims success",
  [("        return true\n    end\n    return false\nend\n\n-- =====", "        return true\n    end\n    return true\nend\n\n-- =====", 1)]),
 ("M6", "client never sends (NetworkSync path removed)",
  [("        WTNetworkSyncBridge._ns:requestAction(WTNetworkSyncBridge.ACTION_ID, args)\n        return true", "        return true", 1)]),
 ("M7", "server branch also sends through NetworkSync",
  [(RET, "if WTNetworkSyncBridge._ns ~= nil then WTNetworkSyncBridge._ns:requestAction(WTNetworkSyncBridge.ACTION_ID, args) end\n        return result ~= false", 1)]),
 ("M9", "create returns true whatever the send gave",
  [("    return sent\nend", "    return true\nend", 1)]),
 ("M10", "optimistic client trigger gets a different id than the one sent",
  [("                    id              = clientId,", "                    id              = clientId .. \"x\",", 1)]),
 ("M14", "no pcall around the server handler",
  [("local ok, result = pcall(onAction, nil, args)", "local ok, result = true, onAction(nil, args)", 1)]),
 ("M15", "no rollback of the optimistic trigger when the send fails",
  [("pcall(function() sys.triggerManager:deregisterTrigger(clientId) end)", "-- no rollback", 1)]),
 ("M16", "admin denial returns nil (counts as success)",
  [("denied: not admin\")\n                return false", "denied: not admin\")\n                return", 1)]),
 ("M11", "a nil mission counts as a server",
  [("if g_currentMission ~= nil and g_currentMission:getIsServer() then\n        -- pcall", "if g_currentMission == nil or g_currentMission:getIsServer() then\n        -- pcall", 1)]),
 ("M12", "handler runs with a fake user id (admin gate denies the host)",
  [(CALL, "local ok, result = pcall(onAction, 0, args)", 1)]),
 ("M13", "markDirty no longer guarded (crashes without NetworkSync)",
  [("if WTNetworkSyncBridge.stateActive and WTNetworkSyncBridge._ns ~= nil then\n        WTNetworkSyncBridge._ns:markDirty", "if true then\n        WTNetworkSyncBridge._ns:markDirty", 1)]),
]

def sha(p):
    return hashlib.sha256(open(p, "rb").read()).hexdigest()

def run():
    r = subprocess.run(["node", os.path.join(HERE, "run-tests.mjs")], cwd=ROOT, capture_output=True, text=True)
    out = re.sub(r"\x1b\[[0-9;]*m", "", r.stdout)
    m = BAR_RE.search(out)
    return r.returncode, (int(m.group(1)), int(m.group(2))) if m else None, out

def main():
    if "--list" in sys.argv:
        for i, d, _ in MUTANTS: print(i, d)
        return 0
    only = set(sys.argv[sys.argv.index("--only") + 1].split(",")) if "--only" in sys.argv else None
    if os.path.exists(SRC + ".bak"):
        print("stale .bak, restore by hand"); return 2
    orig = sha(SRC); text = open(SRC, encoding="utf-8").read()
    rc, bar, _ = run()
    if rc != 0: print("baseline is not green"); return 2
    print("baseline green, bar", bar)
    killed = total = 0
    shutil.copy(SRC, SRC + ".bak")
    try:
        for mid, desc, edits in MUTANTS:
            if only and mid not in only: continue
            t = text
            for needle, repl, n in edits:
                if t.count(needle) != n:
                    print(mid, "ANCHOR FAILED (%d found, %d wanted)" % (t.count(needle), n)); return 2
                t = t.replace(needle, repl)
            open(SRC, "w", encoding="utf-8").write(t)
            rc, bar, out = run()
            total += 1
            # red only when the WT-44 bar itself reports a failure or crashes
            red = rc != 0 and (bar is None and BAR in out or (bar is not None and bar[1] > 0))
            killed += red
            print("%-4s %-6s %s  bar=%s" % (mid, "KILLED" if red else "SURVIVED", desc, bar))
    finally:
        shutil.move(SRC + ".bak", SRC)
    assert sha(SRC) == orig, "restore failed"
    print("killed %d/%d; source restored (sha256 equal)" % (killed, total))
    return 0 if killed == total else 1

sys.exit(main())
