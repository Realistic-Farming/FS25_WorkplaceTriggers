-- WT-44 wage rules, part 2: a Flat shift pays only after a minimum shift of 4 game hours, and
-- once per workplace per game day (decided by sasha-rf on #44, 2026-12-10).
--!load: src/WorkplaceShiftTracker.lua, src/WorkplaceTriggerManager.lua, src/WorkplaceSystem.lua, src/integrations/WTNetworkSyncBridge.lua, src/WorkplaceSaveLoad.lua
-- The bar goes through the real entries: WorkplaceSystem:onInteractPressed (the interact key,
-- which starts and ends the shift through the bridge), the penalty end (the zone-leave path), and
-- the save file. Time: 120x, so one game hour is 30000 ms of mission time.

local HOUR = 30000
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

local function setupMission(day)
  g_currentMission = {
    _isServer = true, time = 0, missionInfo = { timeScale = 120, savegameDirectory = "/save" },
    environment = { currentMonotonicDay = day or 10 },
  }
  function g_currentMission:getIsServer() return self._isServer end
  function g_currentMission:getIsClient() return false end
  function g_currentMission:getFarmId() return 1 end
  g_localPlayer = { farmId = 1, getPosition = function() return 0, 0, 0 end }
  money = {}
  WTNetworkSyncBridge.register()
end

local function flat(id, wage, inside)
  return { id = id, workplaceName = "Flat " .. id, hourlyWage = wage or 80, triggerRadius = 4, posX = 0, posY = 0,
    posZ = 0, paySchedule = "flat", timeMultiplier = 0, endShiftOnLeave = true, playerInside = inside ~= false }
end

-- work a shift at the nearest workplace through the interact key; returns what was paid (0 if nothing)
local function shift(sys, hours)
  local n0 = #money
  sys:onInteractPressed()
  local start = g_currentMission.time
  advanceTo(start + math.floor(hours * HOUR + 0.5))
  sys:onInteractPressed()
  local paid = 0
  for i = n0 + 1, #money do paid = paid + money[i].amount end
  return paid
end

-- (a) the minimum shift
do
  setupMission(10); local sys = newSystem()
  sys.triggerManager:registerTrigger(flat("m1", 80))
  T.eq("a1 a 1 hour flat shift pays nothing", shift(sys, 1), 0)
  T.ok("a1b the shift ended", not sys.shiftTracker:isShiftActiveForFarm(1))
  T.eq("a2 a 3.9 hour flat shift pays nothing", shift(sys, 3.9), 0)
  T.eq("a3 a 3 hours 59 minutes flat shift pays nothing", shift(sys, 3 + 59 / 60), 0)
  T.eq("a4 a 4 hour flat shift pays the wage", shift(sys, 4), 80)
end
do
  setupMission(10); local sys = newSystem()
  sys.triggerManager:registerTrigger(flat("m2", 80))
  T.eq("a5 an 8 hour flat shift pays the wage once, not wage x hours", shift(sys, 8), 80)
end

-- (b) once per workplace per game day
do
  setupMission(10); local sys = newSystem()
  sys.triggerManager:registerTrigger(flat("d1", 80))
  T.eq("b1 first qualifying shift of the day pays", shift(sys, 4), 80)
  T.eq("b2 a second qualifying shift on the same game day pays nothing", shift(sys, 5), 0)
  g_currentMission.environment.currentMonotonicDay = 11
  T.eq("b3 the next game day pays again", shift(sys, 4), 80)
  T.eq("b4 and only once that day", shift(sys, 4), 0)
  T.eq("b5 two payments in all", #money, 2)
end
do -- a short shift does not use up the day
  setupMission(10); local sys = newSystem()
  sys.triggerManager:registerTrigger(flat("s1", 80))
  T.eq("b6 a short shift pays nothing", shift(sys, 2), 0)
  T.eq("b7 a later 4 hour shift the same day still pays", shift(sys, 4), 80)
end
do -- another workplace, another farm
  setupMission(10); local sys = newSystem()
  sys.triggerManager:registerTrigger(flat("w1", 80))
  local tr = sys.shiftTracker
  tr:startShiftForFarm(1, sys.triggerManager:getTriggerById("w1"))
  advanceTo(4 * HOUR)
  T.eq("b8 farm 1 is paid", tr:endShiftForFarm(1), 80)
  sys.triggerManager:registerTrigger(flat("w2", 60))
  tr:startShiftForFarm(1, sys.triggerManager:getTriggerById("w2"))
  advanceTo(8 * HOUR)
  T.eq("b9 another workplace the same day pays", tr:endShiftForFarm(1), 60)
  tr:startShiftForFarm(2, sys.triggerManager:getTriggerById("w1"))
  advanceTo(12 * HOUR)
  T.eq("b10 another farm at the first workplace pays (the key is farm and workplace)", tr:endShiftForFarm(2), 80)
  tr:startShiftForFarm(1, sys.triggerManager:getTriggerById("w1"))
  advanceTo(16 * HOUR)
  T.eq("b11 farm 1 at the first workplace again the same day pays nothing", tr:endShiftForFarm(1), 0)
end
do -- a shift over midnight: the day counted is the day of clock-out
  setupMission(10); local sys = newSystem()
  sys.triggerManager:registerTrigger(flat("n1", 80))
  sys:onInteractPressed()
  advanceTo(6 * HOUR)
  g_currentMission.environment.currentMonotonicDay = 11
  sys:onInteractPressed()
  T.eq("b12 a shift from day 10 to day 11 pays once", #money, 1)
  T.eq("b13 a second qualifying shift ending on day 11 pays nothing", shift(sys, 4), 0)
end

-- (c) the other rules are the same
do
  setupMission(10); local sys = newSystem()
  sys.settings.wageMultiplier = 1.5
  sys.triggerManager:registerTrigger(flat("x1", 80))
  T.eq("c1 the wage multiplier applies to a flat pay", shift(sys, 4), 120)
end
do -- hourly is not changed by the flat rules
  setupMission(10); local sys = newSystem()
  local h = flat("h1", 30); h.paySchedule = "hourly"
  sys.triggerManager:registerTrigger(h)
  T.eq("c2 an hourly shift of 1 hour pays 30", shift(sys, 1), 30)
  T.eq("c3 a second hourly shift the same day pays", shift(sys, 1), 30)
end

-- (d) abandoning the shift (the zone-leave penalty pays 20 percent)
do
  setupMission(10); local sys = newSystem()
  sys.triggerManager:registerTrigger(flat("p1", 100))
  sys:onInteractPressed()
  advanceTo(1 * HOUR)
  WTNetworkSyncBridge.sendShiftEnd(true)
  T.eq("d1 abandoning a flat shift before 4 hours pays nothing", #money, 0)
  sys:onInteractPressed()
  advanceTo(6 * HOUR)
  WTNetworkSyncBridge.sendShiftEnd(true)
  T.eq("d2 abandoning after 4 hours pays 20 percent", money[1] and money[1].amount, 20)
  T.eq("d3 and that uses the day: a qualifying shift after it pays nothing", shift(sys, 4), 0)
end

-- (e) the live earnings (HUD, console) follow the same rule
do
  setupMission(10); local sys = newSystem()
  sys.triggerManager:registerTrigger(flat("l1", 80))
  sys:onInteractPressed()
  advanceTo(1 * HOUR)
  T.eq("e1 live flat earnings at 1 hour are 0", sys.shiftTracker:getCurrentEarnings(), 0)
  T.eq("e1b and for the farm slot", sys.shiftTracker:getCurrentEarningsForFarm(1), 0)
  advanceTo(4 * HOUR)
  T.eq("e2 live flat earnings at 4 hours are the wage", sys.shiftTracker:getCurrentEarnings(), 80)
  -- the host HUD is told what was paid, not 0 after the day was used up
  local told
  sys.hud = { onShiftEnded = function(_, name, earned) told = earned end }
  g_currentMission.getIsClient = function() return true end
  sys:onInteractPressed()
  T.eq("e3 one payment", #money, 1)
  T.eq("e4 the host HUD reports the pay", told, 80)
end

-- (f) save and load on the same game day keep the pay used
do
  setupMission(10); local sys = newSystem()
  local store = {}
  local xml = NewXmlMock(); xml.store = store
  local function get(_, k, d) if store[k] ~= nil then return store[k] end return d end
  xml.getInt, xml.getFloat, xml.getString, xml.getBool = get, get, get, get
  xml.setInt = function(_, k, v) store[k] = v end
  xml.setFloat, xml.setString, xml.setBool = xml.setInt, xml.setInt, xml.setInt
  XMLFile.load = function() return xml end
  XMLFile.create = function() for k in pairs(store) do store[k] = nil end return xml end
  sys.triggerManager:registerTrigger(flat("v1", 80))
  T.eq("f1 paid before the save", shift(sys, 4), 80)
  local sl = WorkplaceSaveLoad.new(sys); sl:initialize()
  sl:saveToXMLFile({ savegameDirectory = "/save" })
  local sys2 = newSystem()
  local sl2 = WorkplaceSaveLoad.new(sys2); sl2:initialize()
  sl2:loadFromXMLFile({ savegameDirectory = "/save" })
  T.ok("f2 the workplace is back", sys2.triggerManager:getTriggerById("v1") ~= nil)
  sys2.triggerManager:getTriggerById("v1").playerInside = true
  advanceTo(0)
  T.eq("f3 after load on the same game day a flat shift pays nothing", shift(sys2, 4), 0)
  g_currentMission.environment.currentMonotonicDay = 11
  T.eq("f4 after load on the next game day it pays", shift(sys2, 4), 80)
end

-- (g) edge cases
do
  setupMission(10); local sys = newSystem()
  g_currentMission.environment = nil -- no environment: the day reads as 0, rules still hold
  sys.triggerManager:registerTrigger(flat("z1", 80))
  T.eq("g1 no environment: a 4 hour shift pays once", shift(sys, 4), 80)
  T.eq("g2 no environment: the same day again pays nothing", shift(sys, 4), 0)
  setupMission(10); sys = newSystem()
  sys.triggerManager:registerTrigger(flat("z2", 0))
  T.eq("g3 a wage of 0 pays 0 and does not break", shift(sys, 4), 0)
  T.eq("g4 constants: minimum shift 4 game hours", WorkplaceShiftTracker.FLAT_MIN_SHIFT_HOURS, 4)
  -- a time scale change at clock-out does not change the verdict of a 3 hour shift at 120x
  setupMission(10); sys = newSystem()
  sys.triggerManager:registerTrigger(flat("z3", 80))
  sys:onInteractPressed()
  advanceTo(3 * HOUR)
  T.eq("g5 live earnings at 3 hours are 0", sys.shiftTracker:getCurrentEarnings(), 0)
end

-- (h) the host slot alone (a shift started and ended without the per-farm path)
do
  setupMission(10); local sys = newSystem()
  sys.triggerManager:registerTrigger(flat("o1", 80))
  local tr = sys.shiftTracker
  local trig = sys.triggerManager:getTriggerById("o1")
  tr:startShift(trig, true); advanceTo(4 * HOUR); tr:endShift()
  T.eq("h1 a host-slot flat shift of 4 hours pays", money[1] and money[1].amount, 80)
  tr:startShift(trig, true); advanceTo(8 * HOUR); tr:endShift()
  T.eq("h2 a second host-slot flat shift the same day pays nothing", #money, 1)
  sys.triggerManager:registerTrigger(flat("o2", 50))
  tr:startShift(sys.triggerManager:getTriggerById("o2"), true); advanceTo(12 * HOUR); tr:endShift()
  T.eq("h2b another workplace pays the same day", money[2] and money[2].amount, 50)
  g_currentMission.environment.currentMonotonicDay = 11
  tr:startShift(trig, true); advanceTo(17 * HOUR); tr:endShiftPenalty()
  T.eq("h3 a host-slot abandon after 4 hours the next day pays 20 percent", money[3] and money[3].amount, 16)
  tr:startShift(trig, true); advanceTo(22 * HOUR); tr:endShift()
  T.eq("h4 and that used the day", #money, 3)
  -- old days are dropped when a new pay is written
  T.eq("h5 only the current day is kept", table.size(tr._flatPaidDay), 1)
end

-- (i) deleting the workplace in the middle of a new shift: the host HUD does not report the
-- pay of the previous shift (found by review)
do
  setupMission(10); local sys = newSystem()
  sys.triggerManager:registerTrigger(flat("q1", 80))
  T.eq("i1 first shift pays", shift(sys, 4), 80)
  local told
  sys.hud = { onShiftEnded = function(_, name, earned) told = earned end }
  g_currentMission.getIsClient = function() return true end
  sys:onInteractPressed()                      -- a new shift (the day is already paid)
  advanceTo(g_currentMission.time + 5 * HOUR)
  T.ok("i2 delete accepted", WTNetworkSyncBridge.sendDeleteTrigger("q1"))
  T.eq("i3 the new shift paid nothing (day used)", #money, 1)
  T.eq("i4 the host HUD did not report the earlier 80", told, 0)
end
do -- the per-farm shift ended alone (host slot idle), then a host-slot shift is deleted
  setupMission(10); local sys = newSystem()
  sys.triggerManager:registerTrigger(flat("q2", 80))
  local tr = sys.shiftTracker
  local trig = sys.triggerManager:getTriggerById("q2")
  tr:startShiftForFarm(1, trig); advanceTo(4 * HOUR)
  T.eq("i5 per-farm shift pays", tr:endShiftForFarm(1), 80)
  local told
  sys.hud = { onShiftEnded = function(_, name, earned) told = earned end }
  g_currentMission.getIsClient = function() return true end
  tr:startShift(trig, true); advanceTo(9 * HOUR)
  T.ok("i6 delete accepted", WTNetworkSyncBridge.sendDeleteTrigger("q2"))
  T.eq("i7 the host HUD reports the new shift's own earnings (0, day used), not the earlier 80", told, 0)
end
