-- WT-44: Workplace Triggers must work in single player and on a listen host without
-- FS25_NetworkSync. Every shift and workplace action goes through
-- WTNetworkSyncBridge.requestAction; on development it returned false (and ran nothing)
-- unless a NetworkSync handle was registered.
--!load: src/WorkplaceShiftTracker.lua, src/WorkplaceTriggerManager.lua, src/WorkplaceSystem.lua, src/integrations/WTNetworkSyncBridge.lua
-- The bar goes through the real entry points: WorkplaceSystem:onInteractPressed (the
-- interact key) and WTNetworkSyncBridge.send* (what the editor, the list dialog and the
-- zone-leave penalty call), over the real shift tracker and trigger manager.

local money = {}
local function newSystem()
  local sys = { isInitialized = true, settings = { wageMultiplier = 1.0 } }
  sys.triggerManager = WorkplaceTriggerManager.new(sys)
  sys.shiftTracker = WorkplaceShiftTracker.new(sys)
  sys.financeIntegration = { addMoney = function(_, amount, name, farm)
    money[#money + 1] = { amount = amount, name = name, farm = farm } end }
  setmetatable(sys, WorkplaceSystem_mt)
  g_WorkplaceSystem = sys
  return sys
end

-- Move the mission clock to `t` ms in one frame: the tracker counts the game hours of that frame
-- at the time scale in force (#44: game hours are counted as they pass).
local function advanceTo(t)
  local dtMs = t - g_currentMission.time
  g_currentMission.time = t
  if g_WorkplaceSystem and g_WorkplaceSystem.shiftTracker and dtMs > 0 then
    g_WorkplaceSystem.shiftTracker:countGameHours(dtMs / 1000)
  end
end

local function setupMission(isServer, ns)
  g_currentMission = {
    _isServer = isServer, time = 0, missionInfo = { timeScale = 120 },
    networkSync = ns,
  }
  function g_currentMission:getIsServer() return self._isServer end
  function g_currentMission:getIsClient() return false end
  function g_currentMission:getFarmId() return 1 end
  g_localPlayer = { farmId = 1, getPosition = function() return 0, 0, 0 end }
  money = {}
  WTNetworkSyncBridge.register()
end

local function newNS()
  local ns = { requested = {}, dirty = 0 }
  function ns:registerModule() end
  function ns:registerAction(id, spec) self.onAction = spec.onAction end
  function ns:markDirty() self.dirty = self.dirty + 1 end
  function ns:requestAction(id, args) self.requested[#self.requested + 1] = args end
  return ns
end

local function trigger(id)
  return { id = id, workplaceName = "Mill", hourlyWage = 100, triggerRadius = 4,
           posX = 0, posY = 0, posZ = 0, paySchedule = "hourly", timeMultiplier = 0,
           endShiftOnLeave = true, playerInside = true }
end

-- (a) single player, no NetworkSync: the interact key starts and ends a shift, one payment
do
  setupMission(true, nil)
  local sys = newSystem()
  sys.triggerManager:registerTrigger(trigger("t1"))
  T.eq("a0 no NetworkSync handle", WTNetworkSyncBridge.active, false)
  sys:onInteractPressed()
  T.ok("a1 key starts a shift for farm 1 with no NetworkSync", sys.shiftTracker:isShiftActiveForFarm(1))
  T.ok("a2 host slot shows the shift", sys.shiftTracker:isShiftActive())
  advanceTo(30000) -- 30 s real at 120x = 1 game hour
  sys:onInteractPressed()
  T.ok("a3 second key ends the shift", not sys.shiftTracker:isShiftActiveForFarm(1))
  T.eq("a4 one payment", #money, 1)
  T.eq("a5 one game hour pays 100", money[1] and money[1].amount, 100)
  T.eq("a6 paid to farm 1", money[1] and money[1].farm, 1)
end

-- (b) editor create with no NetworkSync: true and the trigger is registered
do
  setupMission(true, nil)
  local sys = newSystem()
  local ok = WTNetworkSyncBridge.sendCreateTrigger({ workplaceName = "Barn", hourlyWage = 20,
    triggerRadius = 4, paySchedule = "hourly", posX = 5, posY = 0, posZ = 6 })
  T.eq("b1 create returns true", ok, true)
  T.eq("b2 trigger registered", #sys.triggerManager:getAllTriggers(), 1)
  local made = sys.triggerManager:getAllTriggers()[1] or {}
  T.eq("b3 name kept", made.workplaceName, "Barn")
  local id = made.id or "none"
  T.eq("b4 update returns true", WTNetworkSyncBridge.sendUpdateTrigger(id,
    { workplaceName = "Barn2", hourlyWage = 30, triggerRadius = 5, paySchedule = "hourly" }), true)
  T.eq("b5 update applied", (sys.triggerManager:getTriggerById(id) or {}).workplaceName, "Barn2")
  T.eq("b6 purpose designation works", WTNetworkSyncBridge.sendSetTriggerPurpose(id, "home"), true)
  T.eq("b7 purpose stored", (sys.triggerManager:getTriggerById(id) or {}).purpose, "home")
  T.eq("b8 delete returns true", WTNetworkSyncBridge.sendDeleteTrigger(id), true)
  T.eq("b9 trigger deleted", #sys.triggerManager:getAllTriggers(), 0)
end

-- zone-leave penalty path with no NetworkSync (sendShiftEnd(true))
do
  setupMission(true, nil)
  local sys = newSystem()
  sys.triggerManager:registerTrigger(trigger("t1"))
  sys:onInteractPressed()
  advanceTo(30000)
  T.eq("p1 penalty end returns true", WTNetworkSyncBridge.sendShiftEnd(true), true)
  T.ok("p2 shift cleared", not sys.shiftTracker:isShiftActiveForFarm(1))
  T.eq("p3 penalty pays 20 percent once", #money == 1 and money[1].amount, 20)
end

-- (c) with a NetworkSync handle: the server still runs directly, marks dirty, no send
do
  local ns = newNS()
  setupMission(true, ns)
  local sys = newSystem()
  T.eq("c0 NetworkSync handle used", WTNetworkSyncBridge.active, true)
  sys.triggerManager:registerTrigger(trigger("t1"))
  sys:onInteractPressed()
  T.ok("c1 shift started on the server", sys.shiftTracker:isShiftActiveForFarm(1))
  T.eq("c2 nothing sent to a server", #ns.requested, 0)
  T.ok("c3 state marked dirty", ns.dirty >= 1)
  T.eq("c4 create returns true", WTNetworkSyncBridge.sendCreateTrigger({ workplaceName = "A" }), true)
  -- the handler result is returned: a refused create returns false (editor keeps its form)
  sys.triggerManager.registerTrigger = function() error("boom") end
  T.eq("c5 refused create returns false", WTNetworkSyncBridge.sendCreateTrigger({ workplaceName = "B" }), false)
end

-- (d) pure client: with NetworkSync it sends; without it, false and no phantom trigger
do
  local ns = newNS()
  setupMission(false, ns)
  local sys = newSystem()
  T.eq("d1 client send returns true", WTNetworkSyncBridge.sendShiftStart("t1"), true)
  T.eq("d2 client sent one request", #ns.requested, 1)
  T.eq("d3 request is shift_start", ns.requested[1] and ns.requested[1][1], "shift_start")
  T.eq("d4 client create sends", WTNetworkSyncBridge.sendCreateTrigger({ workplaceName = "C" }), true)
  T.eq("d5 client registers its optimistic trigger", #sys.triggerManager:getAllTriggers(), 1)
  local sentId = ns.requested[2] and ns.requested[2][2]
  local mine = sys.triggerManager:getAllTriggers()[1] or {}
  T.ok("d5b optimistic trigger carries the id that was sent", sentId ~= nil and mine.id == sentId)

  setupMission(false, nil)
  sys = newSystem()
  T.eq("d6 client without NetworkSync: shift start false", WTNetworkSyncBridge.sendShiftStart("t1"), false)
  T.eq("d7 client without NetworkSync: create false", WTNetworkSyncBridge.sendCreateTrigger({ workplaceName = "D" }), false)
  T.eq("d8 no phantom trigger after a false send", #sys.triggerManager:getAllTriggers(), 0)
end

-- edge: no mission, no system, malformed args, a handler that errors
do
  g_currentMission = nil
  local s0 = newSystem()
  T.eq("e1 no mission: false, no error", WTNetworkSyncBridge.requestAction({ "create_trigger", "x", "N" }), false)
  T.eq("e1b no mission: nothing created", #s0.triggerManager:getAllTriggers(), 0)
  g_WorkplaceSystem = nil
  setupMission(true, nil)
  g_WorkplaceSystem = nil
  T.eq("e2 server with no system: false (nothing ran)", WTNetworkSyncBridge.requestAction({ "shift_end", 1, false }), false)
  newSystem()
  T.eq("e3 malformed args: false", WTNetworkSyncBridge.requestAction(nil), false)
  T.eq("e4 unknown action: false", WTNetworkSyncBridge.requestAction({ "nope" }), false)
  local sys = g_WorkplaceSystem
  sys.shiftTracker.startShiftForFarm = function() error("boom") end
  sys.triggerManager:registerTrigger(trigger("t1"))
  local ok, res = pcall(WTNetworkSyncBridge.sendShiftStart, "t1")
  T.ok("e5 a handler error does not escape", ok)
  T.eq("e6 a handler error returns false", res, false)
end

-- the action callback NetworkSync calls for a remote sender: the admin gate still holds
do
  local ns = newNS()
  setupMission(true, ns)
  local sys = newSystem()
  g_currentMission.userManager = { getUserByUserId = function() return { isAdmin = false, isMasterUser = false } end }
  T.eq("g1 non-admin remote create is refused (false)", ns.onAction(7, { "create_trigger", "r1", "Rem" }), false)
  T.eq("g2 and nothing is created", #sys.triggerManager:getAllTriggers(), 0)
  g_currentMission.userManager = { getUserByUserId = function() return { isAdmin = true } end }
  T.ok("g3 admin remote create runs", ns.onAction(7, { "create_trigger", "r1", "Rem" }) ~= false)
  T.eq("g4 and creates it", #sys.triggerManager:getAllTriggers(), 1)
end
