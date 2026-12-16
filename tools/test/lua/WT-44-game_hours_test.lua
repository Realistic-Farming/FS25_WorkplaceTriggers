-- WT-44 wage rules, part 3: game hours are counted as they pass, at the time scale of that
-- moment (not the scale at pay-out), and Daily pays the full day rate for a normal shift of 8 game
-- hours (decided by sasha-rf on #44, 2026-12-10). Game hours only, never a wall clock.
--!load: src/WorkplaceShiftTracker.lua, src/WorkplaceTriggerManager.lua, src/WorkplaceSystem.lua, src/integrations/WTNetworkSyncBridge.lua
-- The bar goes through the real entries: WorkplaceSystem:update (the per-frame call), the interact
-- key (WorkplaceSystem:onInteractPressed) and the penalty end. Frames are given in real ms;
-- the engine's effective time scale is a field the test changes between frames.

local money = {}
local scale = 120   -- what g_currentMission:getEffectiveTimeScale() answers now
local function newSystem()
  local sys = { isInitialized = true, settings = { wageMultiplier = 1.0, saveToXMLFile = function() end } }
  sys.triggerManager = WorkplaceTriggerManager.new(sys)
  sys.shiftTracker = WorkplaceShiftTracker.new(sys)
  sys.shiftTracker:initialize()
  sys.financeIntegration = { addMoney = function(_, amount, name, farm)
    money[#money + 1] = { amount = amount, name = name, farm = farm } end }
  sys.hud = { update = function() end }
  sys.gui = { update = function() end, isOpen = function() return false end }
  setmetatable(sys, WorkplaceSystem_mt)
  g_WorkplaceSystem = sys
  return sys
end

local function setupMission(withEffective)
  scale = 120
  g_currentMission = {
    _isServer = true, time = 0, missionInfo = { timeScale = 120 },
    environment = { currentMonotonicDay = 10 },
  }
  function g_currentMission:getIsServer() return self._isServer end
  function g_currentMission:getIsClient() return false end
  function g_currentMission:getFarmId() return 1 end
  if withEffective ~= false then
    function g_currentMission:getEffectiveTimeScale() return scale end
  end
  g_localPlayer = { farmId = 1, getPosition = function() return 0, 0, 0 end }
  money = {}
  WTNetworkSyncBridge.register()
end

-- run frames of `ms` real ms each, `n` of them, through the real per-frame entry
local function frames(sys, ms, n)
  for _ = 1, n or 1 do
    g_currentMission.time = g_currentMission.time + ms
    sys:update(ms)
  end
end
-- real ms that are `h` game hours at the scale now
local function msFor(h) return h * 3600000 / scale end

local function wp(id, wage, sched, mult)
  return { id = id, workplaceName = "W " .. id, hourlyWage = wage, triggerRadius = 4, posX = 0, posY = 0, posZ = 0,
    paySchedule = sched, timeMultiplier = mult or 0, endShiftOnLeave = true, playerInside = true }
end
local function paidSince(n0) local p = 0 for i = n0 + 1, #money do p = p + money[i].amount end return p end

-- (a) the hours are counted as they pass
do
  setupMission(); local sys = newSystem()
  sys.triggerManager:registerTrigger(wp("h1", 30, "hourly"))
  sys:onInteractPressed()
  frames(sys, msFor(1), 1)                      -- 1 game hour at 120x
  scale = 5000                                  -- the player raises the speed just before clock-out
  sys:onInteractPressed()
  T.eq("a1 raising the time scale before clock-out does not re-rate the shift (1 hour pays 30)", money[1] and money[1].amount, 30)
end
do
  setupMission(); local sys = newSystem()
  sys.triggerManager:registerTrigger(wp("h2", 40, "hourly"))
  sys:onInteractPressed()
  frames(sys, msFor(1), 1)
  scale = 240
  frames(sys, msFor(0.5), 1)                    -- half an hour at 240x
  scale = 1
  sys:onInteractPressed()                       -- lowering it at clock-out changes nothing either
  T.eq("a2 1 hour at 120x plus half an hour at 240x pays 1.5 hours (60)", money[1] and money[1].amount, 60)
end
do
  setupMission(); local sys = newSystem()
  sys.triggerManager:registerTrigger(wp("h3", 10, "hourly"))
  sys:onInteractPressed()
  scale = 5000                                  -- sleep speed
  frames(sys, 5000, 1)                          -- 5 real seconds asleep = 6.94 game hours
  sys:onInteractPressed()
  T.eq("a3 sleep at the sleep time scale counts its game hours (69)", money[1] and money[1].amount, 69)
end
do -- many small frames equal one big frame
  setupMission(); local sys = newSystem()
  sys.triggerManager:registerTrigger(wp("h4", 100, "hourly"))
  sys:onInteractPressed()
  frames(sys, 300, 100)                         -- 30 s real = 1 game hour at 120x
  T.near("a4 100 frames of 300 ms count 1 game hour", sys.shiftTracker:getElapsedHours(), 1, 1e-9)
  T.near("a4b the farm slot counts the same", sys.shiftTracker._farmShifts[1].gameHours, 1, 1e-9)
end
do -- the mission clock alone (no update frames) counts nothing: a pause or a clock jump is not game time
  setupMission(); local sys = newSystem()
  sys.triggerManager:registerTrigger(wp("h5", 100, "hourly"))
  sys:onInteractPressed()
  g_currentMission.time = g_currentMission.time + 3600000
  sys:onInteractPressed()
  T.eq("a5 mission time with no frames pays nothing", #money == 0 or money[1].amount, true)
end
do -- the engine's time scale of the moment, not missionInfo.timeScale
  setupMission(); local sys = newSystem()
  g_currentMission.missionInfo.timeScale = 120
  scale = 60
  sys.triggerManager:registerTrigger(wp("h6", 100, "hourly"))
  sys:onInteractPressed()
  frames(sys, 3600000 / 60, 1)                  -- 1 game hour at an effective 60x
  T.near("a6 the effective scale is used (1 hour at 60x)", sys.shiftTracker:getElapsedHours(), 1, 1e-9)
end
do -- no getEffectiveTimeScale: fall back to missionInfo.timeScale, then to 120
  setupMission(false); local sys = newSystem()
  g_currentMission.missionInfo.timeScale = 30
  sys.triggerManager:registerTrigger(wp("h7", 100, "hourly"))
  sys:onInteractPressed()
  frames(sys, 3600000 / 30, 1)
  T.near("a7 without the engine call the mission setting is used", sys.shiftTracker:getElapsedHours(), 1, 1e-9)
  g_currentMission.missionInfo.timeScale = nil
  sys.shiftTracker.shiftGameHours = 0
  frames(sys, 3600000 / 120, 1)
  T.near("a8 with neither, the default 120 is used", sys.shiftTracker:getElapsedHours(), 1, 1e-9)
end
do -- fixed multiplier of the workplace
  setupMission(); local sys = newSystem()
  sys.triggerManager:registerTrigger(wp("h9", 100, "hourly", 3))
  sys:onInteractPressed()
  scale = 5000
  frames(sys, 3600000 / 3, 1)
  T.near("a9 a x3 workplace counts at 3 whatever the engine scale", sys.shiftTracker:getElapsedHours(), 1, 1e-9)
end
do -- paused, odd scales and odd frames
  setupMission(); local sys = newSystem()
  sys.triggerManager:registerTrigger(wp("h10", 100, "hourly"))
  sys:onInteractPressed()
  scale = 0; frames(sys, 10000, 1)
  T.eq("a10 a paused game (scale 0) counts nothing", sys.shiftTracker:getElapsedHours(), 0)
  scale = -5; frames(sys, 10000, 1)
  T.eq("a11 a negative scale counts nothing", sys.shiftTracker:getElapsedHours(), 0)
  scale = 0 / 0; frames(sys, 10000, 1)
  T.near("a12 a scale that is not a number falls back to the mission setting (10 s at 120x)", sys.shiftTracker:getElapsedHours(), 10 * 120 / 3600, 1e-9)
  scale = 120
  local before = sys.shiftTracker:getElapsedHours()
  sys.shiftTracker:update(0 / 0); sys.shiftTracker:update(-3); sys.shiftTracker:update(nil); sys.shiftTracker:update(0)
  T.near("a13 a frame of nan, a negative frame, nil and 0 count nothing", sys.shiftTracker:getElapsedHours(), before, 1e-12)
end
do -- no shift: nothing to count, nothing breaks
  setupMission(); local sys = newSystem()
  frames(sys, 1000, 5)
  T.eq("a14 frames with no shift run", sys.shiftTracker:getElapsedHours(), 0)
end
do -- history keeps the counted hours
  setupMission(); local sys = newSystem()
  sys.triggerManager:registerTrigger(wp("h11", 10, "hourly"))
  sys:onInteractPressed(); frames(sys, msFor(2), 1); scale = 5000; sys:onInteractPressed()
  T.near("a15 the history row has the 2 counted hours", (sys.shiftTracker:getHistory()[1] or {}).elapsedHours, 2, 1e-9)
end
do -- a new shift starts from 0
  setupMission(); local sys = newSystem()
  sys.triggerManager:registerTrigger(wp("h12", 10, "hourly"))
  sys:onInteractPressed(); frames(sys, msFor(2), 1); sys:onInteractPressed()
  sys:onInteractPressed()
  T.eq("a16 the next shift starts at 0 hours", sys.shiftTracker:getElapsedHours(), 0)
end

-- (b) the minimum Flat shift uses the counted hours: raising the speed at clock-out cannot meet it
do
  setupMission(); local sys = newSystem()
  sys.triggerManager:registerTrigger(wp("f1", 80, "flat"))
  sys:onInteractPressed()
  frames(sys, msFor(1), 1)
  scale = 5000
  sys:onInteractPressed()
  T.eq("b1 1 game hour at 120x then a raise to 5000x pays no flat wage", #money, 0)
  sys:onInteractPressed()
  frames(sys, msFor(4), 1)
  sys:onInteractPressed()
  T.eq("b2 4 counted game hours pay the flat wage", money[1] and money[1].amount, 80)
end

-- (c) Daily: the full day rate for a normal shift of 8 game hours
local function dailyShift(hours, wage, mult)
  setupMission(); local sys = newSystem()
  if mult then sys.settings.wageMultiplier = mult end
  sys.triggerManager:registerTrigger(wp("dd", wage or 100, "daily"))
  sys:onInteractPressed()
  frames(sys, msFor(hours), 1)
  sys:onInteractPressed()
  return money[1] and money[1].amount or 0, sys
end
do
  T.eq("c1 an 8 game hour daily shift pays the full day rate", (dailyShift(8)), 100)
  T.eq("c2 a 4 game hour daily shift pays half", (dailyShift(4)), 50)
  T.eq("c3 a 2 game hour daily shift pays a quarter", (dailyShift(2)), 25)
  T.eq("c4 a 16 game hour daily shift pays two day rates (in proportion)", (dailyShift(16)), 200)
  T.eq("c5 the wage multiplier applies to the day rate", (dailyShift(8, 100, 1.5)), 150)
  T.eq("c6 a day rate of 800 is the daily limit (100 an hour times 8 game hours)", (dailyShift(8, 800)), 800)
  T.eq("c6b a day rate of 900 is held to the daily limit of 800", (dailyShift(8, 900)), 800)
  T.eq("c7 a 0 hour daily shift pays 0", (dailyShift(0)), 0)
  T.eq("c8 the normal shift is a named constant of 8 game hours", WorkplaceShiftTracker.NORMAL_SHIFT_HOURS, 8)
end
do -- the old rate was a third of the day rate for 8 hours (hours / 24); a raised speed at pay-out is not counted
  setupMission(); local sys = newSystem()
  sys.triggerManager:registerTrigger(wp("de", 80, "daily"))
  sys:onInteractPressed(); frames(sys, msFor(8), 1); scale = 120000; sys:onInteractPressed()
  T.eq("c9 a daily shift of 8 hours then a huge speed at clock-out pays 80", money[1] and money[1].amount, 80)
end
do -- abandoning a daily shift pays 20 percent of what was counted
  setupMission(); local sys = newSystem()
  sys.triggerManager:registerTrigger(wp("df", 100, "daily"))
  sys:onInteractPressed(); frames(sys, msFor(8), 1)
  WTNetworkSyncBridge.sendShiftEnd(true)
  T.eq("c10 an abandoned 8 hour daily shift pays 20 percent of the day rate", money[1] and money[1].amount, 20)
end
do -- the live earnings follow the counted hours
  setupMission(); local sys = newSystem()
  sys.triggerManager:registerTrigger(wp("dg", 100, "daily"))
  sys:onInteractPressed(); frames(sys, msFor(2), 1)
  T.eq("c11 live daily earnings after 2 hours are a quarter of the day rate", sys.shiftTracker:getCurrentEarnings(), 25)
  T.eq("c12 and for the farm slot", sys.shiftTracker:getCurrentEarningsForFarm(1), 25)
end

-- (d) the host slot alone counts too
do
  setupMission(); local sys = newSystem()
  sys.triggerManager:registerTrigger(wp("s1", 25, "hourly"))
  sys.shiftTracker:startShift(sys.triggerManager:getTriggerById("s1"), true)
  frames(sys, msFor(2), 1)
  scale = 9999
  sys.shiftTracker:endShift()
  T.eq("d1 a host-slot shift of 2 counted hours pays 50", money[1] and money[1].amount, 50)
end

-- (e) a remote farm's shift (the host slot is idle) still counts and pays
do
  setupMission(); local sys = newSystem()
  sys.triggerManager:registerTrigger(wp("r1", 25, "hourly"))
  sys.shiftTracker:startShiftForFarm(2, sys.triggerManager:getTriggerById("r1"))
  T.ok("e1 the host slot is idle", not sys.shiftTracker:isShiftActive())
  frames(sys, msFor(2), 1)
  scale = 9999
  T.eq("e2 a remote farm shift of 2 counted hours pays 50", sys.shiftTracker:endShiftForFarm(2), 50)
end
