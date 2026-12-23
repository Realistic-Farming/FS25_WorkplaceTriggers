-- WT-T2: a client must learn that its farm is on a shift. After the move to NetworkSync the
-- snapshot carried the trigger list and the wage multiplier but no shift, and the old
-- SHIFT_CONFIRM event is gone, so a client never saw its own shift: no HUD, and the interact
-- key sent shift_start again (the server refused it as already active), so the player
-- could not end the shift with the key.
--!load: src/WorkplaceShiftTracker.lua, src/WorkplaceTriggerManager.lua, src/WorkplaceSystem.lua, src/integrations/WTNetworkSyncBridge.lua
-- The bar goes through the real entries: the server's interact key and onWriteState, the
-- client's onReadState, interact key and send helpers, over the real tracker and manager.

GameSettings = GameSettings or { SETTING = { SHOW_TRIGGER_MARKER = "SHOW_TRIGGER_MARKER" } }
MessageType = MessageType or {}
MessageType.SETTING_CHANGED = MessageType.SETTING_CHANGED or { SHOW_TRIGGER_MARKER = 1 }
g_gameSettings = g_gameSettings or { getValue = function() return false end }

local function newSystem()
  local sys = { isInitialized = true, settings = { wageMultiplier = 1.0 } }
  sys.triggerManager = WorkplaceTriggerManager.new(sys)
  sys.shiftTracker = WorkplaceShiftTracker.new(sys)
  sys.financeIntegration = { addMoney = function() end }
  setmetatable(sys, WorkplaceSystem_mt)
  g_WorkplaceSystem = sys
  return sys
end

local function setupMission(isServer, farmId)
  g_currentMission = { _isServer = isServer, time = 0, missionInfo = { timeScale = 120 } }
  function g_currentMission:getIsServer() return self._isServer end
  function g_currentMission:getIsClient() return false end
  function g_currentMission:getFarmId() return farmId end
  g_localPlayer = { farmId = farmId, getPosition = function() return 0, 0, 0 end }
end

local function trigger(id)
  return { id = id, workplaceName = "Mill", hourlyWage = 20, triggerRadius = 4,
           posX = 0, posY = 0, posZ = 0, paySchedule = "hourly", timeMultiplier = 0,
           endShiftOnLeave = true, playerInside = true }
end

-- Server: farm 2 starts a shift through the same action a client request runs, then the
-- server writes its snapshot.
local function serverSnapshot(farms, hours)
  setupMission(true, 1)
  local sys = newSystem()
  sys.triggerManager:registerTrigger(trigger("t1"))
  sys.triggerManager:registerTrigger(trigger("t2"))
  local keepPending, keepAt = WTNetworkSyncBridge._endPending, WTNetworkSyncBridge._endPendingAt
  WTNetworkSyncBridge.register()   -- resets the client flag; the helper must not
  WTNetworkSyncBridge._endPending, WTNetworkSyncBridge._endPendingAt = keepPending, keepAt
  for _, f in ipairs(farms) do
    sys.shiftTracker:startShiftForFarm(f.farm, sys.triggerManager:getTriggerById(f.trigger))
    sys.shiftTracker._farmShifts[f.farm].gameHours = hours or 0
  end
  return WTNetworkSyncBridge._onWriteState()
end

-- Switch back to an existing client after the server helper replaced the globals.
local function asClient(cl, farmId)
  setupMission(false, farmId)
  g_WorkplaceSystem = cl
  return cl
end

local function newClient(farmId)
  setupMission(false, farmId)
  WTNetworkSyncBridge._endPending = false
  return newSystem()
end

-- (a) a client of farm 2 reads a snapshot with a shift of farm 2
do
  local arr = serverSnapshot({ { farm = 2, trigger = "t1" } }, 1.5)
  local cl = newClient(2)
  WTNetworkSyncBridge._onReadState(arr)
  T.eq("a1 trigger list still applied", #cl.triggerManager:getAllTriggers(), 2)
  T.ok("a2 client shows its own shift", cl.shiftTracker:isShiftActive())
  T.eq("a3 shift is at the right workplace", cl.shiftTracker.activeTriggerId, "t1")
  T.eq("a4 game hours come from the server", cl.shiftTracker:getElapsedHours(), 1.5)
  T.eq("a5 local farm is the payee", cl.shiftTracker.activeFarmId, 2)
  T.ok("a6 the shift is the player's own", cl.shiftTracker.shiftOwnerIsLocal ~= false)
  -- the interact key now ends the shift (a shift_end request), not a second start
  local sent = {}
  local ns = { requestAction = function(_, id, args) sent[#sent + 1] = args end }
  WTNetworkSyncBridge.active, WTNetworkSyncBridge._ns = true, ns
  cl:onInteractPressed()
  T.eq("a7 key sends one request", #sent, 1)
  T.eq("a8 the request is shift_end", sent[1] and sent[1][1], "shift_end")
end

-- (b) a shift of another farm is not mirrored
do
  local arr = serverSnapshot({ { farm = 3, trigger = "t1" } }, 2)
  local cl = newClient(2)
  WTNetworkSyncBridge._onReadState(arr)
  T.ok("b1 other farm's shift not shown", not cl.shiftTracker:isShiftActive())
end

-- (c) the shift ends on the server: the next snapshot clears the client copy, nothing paid
do
  local money = {}
  local arr = serverSnapshot({ { farm = 2, trigger = "t1" } }, 1)
  local cl = newClient(2)
  cl.financeIntegration.addMoney = function(_, a) money[#money + 1] = a end
  WTNetworkSyncBridge._onReadState(arr)
  T.ok("c1 started", cl.shiftTracker:isShiftActive())
  local arr2 = serverSnapshot({}, 0)
  asClient(cl, 2)
  WTNetworkSyncBridge._onReadState(arr2)
  T.ok("c2 cleared when the server has none", not cl.shiftTracker:isShiftActive())
  T.eq("c3 client paid nothing", #money, 0)
end

-- (d) the client asked to end and a snapshot made before the answer arrives
do
  local arr = serverSnapshot({ { farm = 2, trigger = "t1" } }, 1)
  local cl = newClient(2)
  WTNetworkSyncBridge._onReadState(arr)
  local ns = { requestAction = function() end }
  WTNetworkSyncBridge.active, WTNetworkSyncBridge._ns = true, ns
  cl.shiftTracker.activeTriggerId = nil          -- the zone-leave path clears it before sending
  WTNetworkSyncBridge.sendShiftEnd(true)
  WTNetworkSyncBridge._onReadState(arr)          -- stale snapshot, shift still listed
  T.ok("d1 stale snapshot does not restart the shift", not cl.shiftTracker:isShiftActive())
  local empty = serverSnapshot({}, 0)
  asClient(cl, 2); WTNetworkSyncBridge._onReadState(empty)   -- the answer: no shift, flag clears
  local arr3 = serverSnapshot({ { farm = 2, trigger = "t2" } }, 0.5)
  asClient(cl, 2); WTNetworkSyncBridge._onReadState(arr3)
  T.ok("d2 a later new shift is mirrored again", cl.shiftTracker:isShiftActive())
end

-- (d2) a refused end request does not freeze the mirror for ever
do
  local arr = serverSnapshot({ { farm = 2, trigger = "t1" } }, 1)
  local cl = newClient(2)
  WTNetworkSyncBridge._onReadState(arr)
  WTNetworkSyncBridge.active, WTNetworkSyncBridge._ns = true, { requestAction = function() end }
  cl.shiftTracker:endShift(true)                 -- local copy gone, as after the zone-leave path
  g_currentMission.time = 50000
  WTNetworkSyncBridge.sendShiftEnd()
  g_currentMission.time = 53000
  WTNetworkSyncBridge._onReadState(arr)
  T.ok("d3 within the window the shift stays off", not cl.shiftTracker:isShiftActive())
  g_currentMission.time = 50000 + (WTNetworkSyncBridge.END_PENDING_MS or 10000) + 1000
  WTNetworkSyncBridge._onReadState(arr)
  T.ok("d4 after the window the server's shift is mirrored again", cl.shiftTracker:isShiftActive())
end

-- (d3) zone-leave path: only the id was cleared before the end was sent; the answer resets the rest
do
  local cl = newClient(2)
  local s1 = serverSnapshot({ { farm = 2, trigger = "t1" } }, 1)
  asClient(cl, 2); WTNetworkSyncBridge._onReadState(s1)
  cl.shiftTracker.activeTriggerId = nil
  local empty = serverSnapshot({}, 0)
  asClient(cl, 2); WTNetworkSyncBridge._onReadState(empty)
  T.eq("d5 leftover workplace name cleared", cl.shiftTracker.activeWorkplaceName, nil)
  T.eq("d6 leftover hours cleared", cl.shiftTracker.shiftGameHours, 0)
end

-- (d4) a cut-off list does not wipe a running shift
do
  local arr = serverSnapshot({ { farm = 2, trigger = "t1" } }, 1)
  local cl = newClient(2)
  WTNetworkSyncBridge._onReadState(arr)
  for _, drop in ipairs({ 1, 2, 3 }) do
    local cut = {}
    for k = 1, #arr - drop do cut[k] = arr[k] end
    asClient(cl, 2); WTNetworkSyncBridge._onReadState(cut)
    T.ok("d7 list cut by " .. drop .. " leaves the shift alone", cl.shiftTracker:isShiftActive())
  end
end

-- (e) hours are refreshed from the server on every snapshot; a different workplace replaces the copy
do
  local cl = newClient(2)
  local a1 = serverSnapshot({ { farm = 2, trigger = "t1" } }, 1)
  asClient(cl, 2); WTNetworkSyncBridge._onReadState(a1)
  local a2 = serverSnapshot({ { farm = 2, trigger = "t1" } }, 2.25)
  asClient(cl, 2); WTNetworkSyncBridge._onReadState(a2)
  T.eq("e1 hours follow the server", cl.shiftTracker:getElapsedHours(), 2.25)
  local a3 = serverSnapshot({ { farm = 2, trigger = "t2" } }, 0.25)
  asClient(cl, 2); WTNetworkSyncBridge._onReadState(a3)
  T.eq("e2 other workplace replaces the copy", cl.shiftTracker.activeTriggerId, "t2")
end

-- (f) an older sender writes no list: nothing changes; a snapshot with no triggers still reads the list
do
  local arr = serverSnapshot({ { farm = 2, trigger = "t1" } }, 1)
  local cl = newClient(2)
  local old = {}
  for k = 1, #arr - (1 + 3) do old[k] = arr[k] end   -- drop shiftCount and one entry
  WTNetworkSyncBridge._onReadState(old)
  T.ok("f1 no list means no shift", not cl.shiftTracker:isShiftActive())
  T.eq("f2 triggers still applied", #cl.triggerManager:getAllTriggers(), 2)
  -- empty trigger list, shift over on the server: the early-return branch clears the copy
  setupMission(false, 2)
  local cl2 = newSystem()
  cl2.triggerManager:initialize()
  cl2.shiftTracker.activeTriggerId, cl2.shiftTracker.activeFarmId = "t1", 2
  cl2.shiftTracker.activeWorkplaceName, cl2.shiftTracker.shiftStartTime = "Mill", 0
  WTNetworkSyncBridge._endPending = false
  WTNetworkSyncBridge._onReadState({ 0, 1.0, 0 })
  T.ok("f3 empty trigger list and no shift clears the copy", not cl2.shiftTracker:isShiftActive())
end

-- (g) the server and the host's own slot are untouched by the client apply
do
  local arr = serverSnapshot({ { farm = 2, trigger = "t1" } }, 1)
  setupMission(true, 2)
  local host = newSystem()
  WTNetworkSyncBridge._onReadState(arr)
  T.ok("g1 a server does not mirror", not host.shiftTracker:isShiftActive())
end

-- (h) the snapshot lists every farm's shift
do
  local arr = serverSnapshot({ { farm = 2, trigger = "t1" }, { farm = 3, trigger = "t2" } }, 1)
  local n = #arr
  T.eq("h1 shift count", arr[n - 6], 2)
end

-- (i) a client whose farm id is nil uses farm 1, as the send helpers do, so the shift it started is its own
do
  local arr = serverSnapshot({ { farm = 1, trigger = "t1" } }, 1)
  local cl = newClient(nil)
  WTNetworkSyncBridge._onReadState(arr)
  T.ok("i1 nil farm id matches farm 1", cl.shiftTracker:isShiftActive())
end
