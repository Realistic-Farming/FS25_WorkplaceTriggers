-- WT-E1-flat_paid_day_ledger_test.lua: the Flat "paid today" day survives a save and a load when
-- StateLedger carries the state (#44, once per workplace per game day).
--
-- THE BUG. WorkplaceSystem skips loadFromXMLFile when the ledger has a block and calls
-- WorkplaceStateLedgerBridge.applyState instead. The paid days (tracker._flatPaidDay) were read
-- only in loadFromXMLFile and buildState carried none, so with StateLedger present a save and
-- load on the same game day opened a second Flat pay.
--
-- The bar goes through the real bridge (register, serialize, deserialize, applyState) and then
-- the real interact key (WorkplaceSystem:onInteractPressed) for the money.
--!load: src/WorkplaceShiftTracker.lua, src/WorkplaceTriggerManager.lua, src/WorkplaceSystem.lua, src/integrations/WTNetworkSyncBridge.lua, src/WorkplaceSaveLoad.lua, src/WorkplaceStateLedgerBridge.lua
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


local B = WorkplaceStateLedgerBridge
local module
local function installLedger()
  module = nil
  g_stateLedger = { registerModule = function(_, _id, m) module = m end }
  g_currentMission.stateLedger = nil
end

-- a fresh system, as after a load: register with the ledger, deliver the block, apply it
local function reload(block)
  local sys = newSystem()
  B.register(sys)
  module.deserialize(block)
  if B.hasLedgerState() then B.applyState(sys) end
  return sys
end

local savedLedger = g_stateLedger

-- (a) the bug: pay, save, load on the same day, a second shift
do
  setupMission(10); installLedger()
  local a = newSystem(); B.register(a)
  a.triggerManager:registerTrigger(flat("f1", 80))
  T.eq("a1 the first qualifying shift pays", shift(a, 4), 80)
  T.ok("a2 the day is marked paid", a.shiftTracker:isFlatPaidToday(1, "f1"))
  local block = module.serialize()
  local b = reload(block)
  T.ok("a3 the site comes back", b.triggerManager:getTriggerById("f1") ~= nil)
  T.ok("a4 the paid day comes back (isFlatPaidToday)", b.shiftTracker:isFlatPaidToday(1, "f1"))
  b.triggerManager:getTriggerById("f1").playerInside = true
  T.eq("a5 a second Flat shift the same day pays 0", shift(b, 5), 0)
  T.eq("a5b no money was paid after the load", #money, 1)
  g_currentMission.environment.currentMonotonicDay = 11
  T.eq("a6 the next game day pays again", shift(b, 4), 80)
end

-- (b) two farms, two workplaces: only the paid pairs come back
do
  setupMission(10); installLedger()
  local a = newSystem(); B.register(a)
  a.triggerManager:registerTrigger(flat("w1", 80)); a.triggerManager:registerTrigger(flat("w2", 60))
  a.shiftTracker:markFlatPaid(1, "w1")
  a.shiftTracker:markFlatPaid(2, "w2")
  local b = reload(module.serialize())
  T.ok("b1 farm 1 at w1 is paid", b.shiftTracker:isFlatPaidToday(1, "w1"))
  T.ok("b2 farm 2 at w2 is paid", b.shiftTracker:isFlatPaidToday(2, "w2"))
  T.ok("b3 farm 1 at w2 is not paid", not b.shiftTracker:isFlatPaidToday(1, "w2"))
  T.ok("b4 farm 2 at w1 is not paid", not b.shiftTracker:isFlatPaidToday(2, "w1"))
end

-- (c) the block is plain data and a second save and load keeps the day
do
  setupMission(10); installLedger()
  local a = newSystem(); B.register(a)
  a.triggerManager:registerTrigger(flat("f1", 80))
  a.shiftTracker:markFlatPaid(1, "f1")
  local block = module.serialize()
  T.eq("c1 the block carries one paid entry", type(block.flatPay) == "table" and #block.flatPay or -1, 1)
  T.eq("c2 the entry holds the day", block.flatPay and block.flatPay[1] and block.flatPay[1].day, 10)
  local b = reload(block)
  local block2 = module.serialize()
  local c = reload(block2)
  T.ok("c3 the day survives a second save and load", c.shiftTracker:isFlatPaidToday(1, "f1"))
end

-- (d) a paid day from an earlier game day does not block today
do
  setupMission(10); installLedger()
  local a = newSystem(); B.register(a)
  a.triggerManager:registerTrigger(flat("f1", 80))
  a.shiftTracker:markFlatPaid(1, "f1")
  local block = module.serialize()
  g_currentMission.environment.currentMonotonicDay = 12
  local b = reload(block)
  T.ok("d1 yesterday's pay is not today's", not b.shiftTracker:isFlatPaidToday(1, "f1"))
  b.triggerManager:getTriggerById("f1").playerInside = true
  T.eq("d2 a shift on the new day pays", shift(b, 4), 80)
end

-- (e) old and odd blocks load cleanly
do
  setupMission(10); installLedger()
  local old = { schema = 2, triggers = { { id = "o1", name = "Old", hourlyWage = 20, posX = 1, posY = 0, posZ = 1 } } }
  local ok, b = pcall(reload, old)
  T.ok("e1 a block without flatPay loads", ok and b.triggerManager:getTriggerById("o1") ~= nil)
  T.ok("e2 and nothing is marked paid", ok and not b.shiftTracker:isFlatPaidToday(1, "o1"))
  local ok2, c = pcall(reload, { schema = 2, triggers = {}, flatPay = "bad" })
  T.ok("e3 a flatPay that is not a table loads", ok2)
  local ok3, d = pcall(reload, { schema = 2, triggers = {}, flatPay = { "x", { key = "", day = 10 }, { day = 10 }, { key = "1:z" }, { key = "1:y", day = "soon" } } })
  T.ok("e4 malformed entries load", ok3)
  T.ok("e5 a malformed entry marks nothing paid", ok3 and not d.shiftTracker:isFlatPaidToday(1, "z"))
  T.ok("e5b an entry with a day that is not a number marks nothing paid", ok3 and d.shiftTracker._flatPaidDay["1:y"] == nil and d.shiftTracker._flatPaidDay["1:z"] == nil)
  -- a system with no shift tracker (the rotY bar's shape) still builds and applies
  local sys = { isInitialized = true, settings = {} }
  sys.triggerManager = WorkplaceTriggerManager.new(sys)
  B.register(sys)
  local ok4, blk = pcall(module.serialize)
  T.ok("e6 serialize without a tracker works", ok4 and blk.flatPay == nil)
  module.deserialize({ schema = 2, triggers = {}, flatPay = { { key = "1:a", day = 10 } } })
  T.ok("e7 applyState without a tracker does not error", pcall(B.applyState, sys))
end

g_stateLedger = savedLedger
