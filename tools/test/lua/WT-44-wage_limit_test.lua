-- WT-44 wage rules, part 1: the default wage is 20 an hour, and the editor and the server limit
-- the wage to 100 an hour (decided on issue #44, R-124; cap reading R-134).
--!load: src/WorkplaceShiftTracker.lua, src/WorkplaceTriggerManager.lua, src/WorkplaceSystem.lua, src/integrations/WTNetworkSyncBridge.lua, src/WorkplaceSaveLoad.lua, src/WTEditDialog.lua
-- The bar goes through the real entries: the bridge (what the editor sends and what a client
-- sends to the server), the save file load and save, the interact key that pays a shift, and the
-- editor's own buttons.

local money = {}
local function newSystem()
  local sys = { isInitialized = true, settings = { wageMultiplier = 1.0, saveToXMLFile = function() end } }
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

local function setupMission()
  g_currentMission = {
    _isServer = true, time = 0, missionInfo = { timeScale = 120, savegameDirectory = "/save" },
  }
  function g_currentMission:getIsServer() return self._isServer end
  function g_currentMission:getIsClient() return false end
  function g_currentMission:getFarmId() return 1 end
  g_localPlayer = { farmId = 1, getPosition = function() return 0, 0, 0 end }
  money = {}
  WTNetworkSyncBridge.register()
end

-- create through the bridge, return the wage the server stored
local function created(wage, sched)
  local sys = g_WorkplaceSystem
  local before = #sys.triggerManager:getAllTriggers()
  local ok = WTNetworkSyncBridge.sendCreateTrigger({ workplaceName = "W", hourlyWage = wage,
    paySchedule = sched, triggerRadius = 4 })
  local all = sys.triggerManager:getAllTriggers()
  return ok, all[#all] and all[#all].hourlyWage, #all - before
end

-- (a) the server limit on a create (what the editor sends in single player, and a client sends)
do
  setupMission(); local sys = newSystem()
  local _, w, n = created(100, "hourly")
  T.eq("a1 100 an hour is allowed", w, 100)
  T.eq("a1b the create made one workplace", n, 1)
  T.eq("a2 101 an hour is limited to 100", select(2, created(101, "hourly")), 100)
  T.eq("a3 500 an hour (the old default) is limited to 100", select(2, created(500, "hourly")), 100)
  T.eq("a4 99999 an hour (the old editor maximum) is limited to 100", select(2, created(99999, "hourly")), 100)
  T.eq("a5 no wage sent gives the default 20", select(2, created(nil, "hourly")), 20)
  T.eq("a6 a negative wage gives 0", select(2, created(-5, "hourly")), 0)
  T.eq("a7 0 stays 0", select(2, created(0, "hourly")), 0)
  T.eq("a8 text gives the default 20", select(2, created("abc", "hourly")), 20)
  T.eq("a9 not-a-number gives the default 20", select(2, created(0 / 0, "hourly")), 20)
  T.eq("a9b the limit helper maps not-a-number to the default 20", (WorkplaceShiftTracker.clampWage and WorkplaceShiftTracker.clampWage(0 / 0, "hourly")), 20)
  do -- a create request that carries no wage (a client that sent only the name)
    WTNetworkSyncBridge.requestAction({ "create_trigger", "raw1", "Raw" })
    T.eq("a9c a request with no wage stores the default 20", (sys.triggerManager:getTriggerById("raw1") or {}).hourlyWage, 20)
  end
  T.eq("a10 infinity is limited to 100", select(2, created(math.huge, "hourly")), 100)
  T.eq("a11 a fraction is cut to a whole number", select(2, created(55.7, "hourly")), 55)
  T.eq("a12 a flat rate of 100 is allowed", select(2, created(100, "flat")), 100)
  T.eq("a13 a flat rate of 101 is allowed (per-hour equivalent cap)", select(2, created(101, "flat")), 101)
  T.eq("a14 a daily rate of 10000 is limited to its per-hour equivalent 800", select(2, created(10000, "daily")), 800)
  T.eq("a15 a flat rate of 500 is limited to its per-hour equivalent 400", select(2, created(500, "flat")), 400)
  T.eq("a17 a flat rate of 400 is allowed", select(2, created(400, "flat")), 400)
  T.eq("a18 a daily rate of 800 is allowed", select(2, created(800, "daily")), 800)
  T.eq("a16 the create still returns true", (created(300, "hourly")), true)
end

-- (b) the server limit on an update, including a change of pay schedule
do
  setupMission(); local sys = newSystem()
  WTNetworkSyncBridge.sendCreateTrigger({ workplaceName = "W", hourlyWage = 50, paySchedule = "hourly" })
  local t = sys.triggerManager:getAllTriggers()[1]
  local id = t.id
  WTNetworkSyncBridge.sendUpdateTrigger(id, { workplaceName = "W", hourlyWage = 5000, paySchedule = "hourly" })
  T.eq("b1 update to 5000 an hour is limited to 100", t.hourlyWage, 100)
  WTNetworkSyncBridge.sendUpdateTrigger(id, { workplaceName = "W", hourlyWage = 500, paySchedule = "flat" })
  T.eq("b2 update to a flat rate of 500 is limited to its per-hour equivalent 400", t.hourlyWage, 400)
  WTNetworkSyncBridge.sendUpdateTrigger(id, { workplaceName = "W", hourlyWage = nil, paySchedule = "hourly" })
  T.eq("b3 changing the schedule back to hourly keeps the limited 100", t.hourlyWage, 100)
  WTNetworkSyncBridge.sendUpdateTrigger(id, { workplaceName = "W", hourlyWage = 30, paySchedule = "hourly" })
  T.eq("b4 a normal update is kept", t.hourlyWage, 30)
  WTNetworkSyncBridge.sendUpdateTrigger(id, { workplaceName = "W2", paySchedule = "hourly" })
  T.eq("b5 an update with no wage keeps the wage", t.hourlyWage, 30)
end

-- (c) pay: an unlimited wage cannot reach the pay-out, by any path
do
  setupMission(); local sys = newSystem()
  local t = { id = "t1", workplaceName = "Mill", hourlyWage = 500, triggerRadius = 4, posX = 0, posY = 0,
    posZ = 0, paySchedule = "hourly", timeMultiplier = 0, endShiftOnLeave = true, playerInside = true }
  sys.triggerManager:registerTrigger(t)
  T.eq("c1 a workplace registered with 500 an hour holds 100", t.hourlyWage, 100)
  t.hourlyWage = 99999 -- a path that edits the record directly after registering
  sys:onInteractPressed()
  advanceTo(30000) -- 30 s at 120x = 1 game hour
  sys:onInteractPressed()
  T.eq("c2 one game hour pays at most 100", money[1] and money[1].amount, 100)
  T.eq("c3 one payment", #money, 1)
  -- the host slot (single-slot mirror) holds the limited wage as well
  local tr2 = { id = "t2", workplaceName = "Mill2", hourlyWage = 500, paySchedule = "hourly" }
  sys.shiftTracker:startShift(tr2, true)
  T.eq("c4 the host slot wage is limited to 100", sys.shiftTracker.activeHourlyWage, 100)
  sys.shiftTracker.activeTriggerId = nil
  sys.shiftTracker:startShift({ id = "t3", workplaceName = "F", hourlyWage = 5000, paySchedule = "flat" }, true)
  T.eq("c5 the host slot flat rate is limited to its per-hour equivalent 400", sys.shiftTracker.activeHourlyWage, 400)
end

-- (d) the default wage: a workplace made with no wage pays 20 an hour
do
  setupMission(); local sys = newSystem()
  WTNetworkSyncBridge.sendCreateTrigger({ workplaceName = "Barn", triggerRadius = 4, posX = 0, posY = 0, posZ = 0 })
  sys.triggerManager:getAllTriggers()[1].playerInside = true
  sys:onInteractPressed()
  advanceTo(30000)
  sys:onInteractPressed()
  T.eq("d1 a default workplace pays 20 for one game hour", money[1] and money[1].amount, 20)
  T.eq("d2 the default is a named constant of 20", WorkplaceShiftTracker.DEFAULT_WAGE, 20)
  T.eq("d3 the limit is 100", WorkplaceShiftTracker.WAGE_MAX, 100)
end

-- (e) existing saves: load, clamp, save, load again
do
  setupMission(); local sys = newSystem()
  local store = {}
  local xml = NewXmlMock(); xml.store = store
  local function get(_, k, d) if store[k] ~= nil then return store[k] end return d end
  xml.getInt, xml.getFloat, xml.getString, xml.getBool = get, get, get, get
  xml.setInt = function(_, k, v) store[k] = v end
  xml.setFloat, xml.setString, xml.setBool = xml.setInt, xml.setInt, xml.setInt
  XMLFile.load = function() return xml end
  XMLFile.create = function() for k in pairs(store) do store[k] = nil end return xml end
  local function row(i, id, wage, sched)
    local k = string.format("workplaceTriggers.triggers.trigger(%d)", i)
    store[k .. "#id"] = id; store[k .. "#name"] = id; store[k .. "#hourlyWage"] = wage
    store[k .. "#paySchedule"] = sched
  end
  row(0, "old500", 500, "hourly")     -- the old default
  row(1, "old100", 100, "hourly")     -- at the limit
  row(2, "old20", 20, "hourly")       -- already the new default
  row(3, "oldflat1000", 1000, "flat") -- over the per-shift limit
  row(4, "oldflat500", 500, "flat")   -- inside the per-shift limit
  row(5, "nowage", nil, "hourly")     -- no wage in the file
  row(6, "oldhuge", 99999, "daily")
  local sl = WorkplaceSaveLoad.new(sys); sl:initialize()
  sl:loadFromXMLFile({ savegameDirectory = "/save" })
  local tm = sys.triggerManager
  T.eq("e1 saved 500 an hour loads as 100", tm:getTriggerById("old500").hourlyWage, 100)
  T.eq("e2 saved 100 stays 100", tm:getTriggerById("old100").hourlyWage, 100)
  T.eq("e3 saved 20 stays 20", tm:getTriggerById("old20").hourlyWage, 20)
  T.eq("e4 saved flat 1000 loads as 400", tm:getTriggerById("oldflat1000").hourlyWage, 400)
  T.eq("e5 saved flat 500 loads as 400", tm:getTriggerById("oldflat500").hourlyWage, 400)
  T.eq("e6 a file with no wage loads the default 20", tm:getTriggerById("nowage").hourlyWage, 20)
  T.eq("e7 saved daily 99999 loads as 800", tm:getTriggerById("oldhuge").hourlyWage, 800)
  T.eq("e8 all seven loaded", #tm:getAllTriggers(), 7)
  sl:saveToXMLFile({ savegameDirectory = "/save" })
  T.eq("e9 the next save writes 100 for the old 500", store["workplaceTriggers.triggers.trigger(0).hourlyWage"] or store["workplaceTriggers.triggers.trigger(0)#hourlyWage"], 100)
  local sys2 = newSystem()
  local sl2 = WorkplaceSaveLoad.new(sys2); sl2:initialize()
  sl2:loadFromXMLFile({ savegameDirectory = "/save" })
  T.eq("e10 save and load again keeps 100", sys2.triggerManager:getTriggerById("old500").hourlyWage, 100)
  T.eq("e11 save and load again keeps flat at 400", sys2.triggerManager:getTriggerById("oldflat500").hourlyWage, 400)
  -- a placeable restore that arrives after the load
  sl2:storePendingRestore("late", "Late", 700, 4, 0, 0, 0, "hourly")
  local late = { id = "late", hourlyWage = 20, triggerRadius = 4 }
  sl2:applyPendingRestore(late)
  T.eq("e12 a pending restore of 700 an hour is limited to 100", late.hourlyWage, 100)
end

-- (f) the editor: new workplace starts at 20; the buttons stop at the limit for the schedule
do
  setupMission(); local sys = newSystem()
  MessageDialog = MessageDialog or { new = function(_, mt) return setmetatable({}, mt) end }
  local d = WTEditDialog.new(nil, nil)
  T.eq("f1 a new editor starts at 20", d.wage, 20)
  d:setData(sys, nil, true)
  T.eq("f2 a new workplace starts at 20", d.wage, 20)
  d.wageStep = 100
  for _ = 1, 10 do d:onClickWageInc() end
  T.eq("f3 the plus button stops at 100", d.wage, 100)
  d:onClickSchedFlat()
  for _ = 1, 20 do d:onClickWageInc() end
  T.eq("f4 a flat rate stops at its per-hour equivalent 400", d.wage, 400)
  d:onClickSchedDaily()
  for _ = 1, 20 do d:onClickWageInc() end
  T.eq("f6 a daily rate stops at its per-hour equivalent 800", d.wage, 800)
  d:onClickSchedHourly()
  T.eq("f6b switching back to hourly clamps the wage to 100", d.wage, 100)
  d.wage = 0; d:onClickWageDec()
  T.eq("f7 the minus button stops at 0", d.wage, 0)
  -- editing a workplace saved with 500 an hour shows 100
  d:setData(sys, { id = "x", hourlyWage = 500, paySchedule = "hourly", triggerRadius = 4 }, false)
  T.eq("f8 editing a saved 500 an hour shows 100", d.wage, 100)
  d:setData(sys, { id = "x", paySchedule = "hourly", triggerRadius = 4 }, false)
  T.eq("f9 editing a workplace with no wage shows 20", d.wage, 20)
end

-- (g) the other inputs of the pay are held to what the editor offers
do
  setupMission(); local sys = newSystem()
  WTNetworkSyncBridge.requestAction({ "create_trigger", "g1", "G", 100, 4, 0, 0, 0, "hourly", 100000, true, "" })
  T.eq("g1 a fixed multiplier of 100000 is held to Auto (0)", sys.triggerManager:getTriggerById("g1").timeMultiplier, 0)
  WTNetworkSyncBridge.requestAction({ "create_trigger", "g2", "G", 100, 4, 0, 0, 0, "hourly", 10, true, "" })
  T.eq("g2 a fixed multiplier of 10 is kept", sys.triggerManager:getTriggerById("g2").timeMultiplier, 10)
  WTNetworkSyncBridge.requestAction({ "create_trigger", "g3", "G", 100, 4, 0, 0, 0, "hourly", 7, true, "" })
  T.eq("g3 a multiplier the editor does not offer (7) is held to Auto", sys.triggerManager:getTriggerById("g3").timeMultiplier, 0)
  WTNetworkSyncBridge.requestAction({ "create_trigger", "g4", "G", 100, 4, 0, 0, 0, "hourly", -3, true, "" })
  T.eq("g4 a negative multiplier is held to Auto", sys.triggerManager:getTriggerById("g4").timeMultiplier, 0)
  WTNetworkSyncBridge.requestAction({ "update_trigger", "g2", "G", 100, 4, "hourly", 99999, true })
  T.eq("g5 an update to 99999 is held to Auto", sys.triggerManager:getTriggerById("g2").timeMultiplier, 0)
  WTNetworkSyncBridge.requestAction({ "create_trigger", "g6", "G", 500, 4, 0, 0, 0, "weekly", 0, true, "" })
  T.eq("g6 an unknown pay schedule is held to hourly", sys.triggerManager:getTriggerById("g6").paySchedule, "hourly")
  T.eq("g7 and it takes the hourly limit", sys.triggerManager:getTriggerById("g6").hourlyWage, 100)
  WTNetworkSyncBridge.requestAction({ "update_trigger", "g6", "G", 100, 4, "monthly", 0, true })
  T.eq("g8 an update to an unknown pay schedule is held to hourly", sys.triggerManager:getTriggerById("g6").paySchedule, "hourly")
  WTNetworkSyncBridge.requestAction({ "create_trigger", "g9", "G", 500, 4, 0, 0, 0, "flat", 0, true, "" })
  T.eq("g9 flat is kept", sys.triggerManager:getTriggerById("g9").paySchedule, "flat")
end
