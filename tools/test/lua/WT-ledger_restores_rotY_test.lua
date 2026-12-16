-- WT-ledger_restores_rotY_test.lua: a workplace keeps its rotation (rotY) through a save and
-- a load when StateLedger carries the state.
--
-- THE BUG. WorkplaceStateLedgerBridge.buildState writes rotY, and the own-file loader
-- (WorkplaceSaveLoad:loadFromXMLFile) restores it, but WorkplaceStateLedgerBridge.applyState
-- registered the trigger without it. With StateLedger present the rotation was in the saved
-- block and was dropped at every load, so every workplace came back facing 0.
--
-- The bar goes through the real bridge: register() with a ledger that keeps the module's
-- serialize and deserialize callbacks, a save through serialize(), a fresh system, a delivery
-- through deserialize() and applyState (what WorkplaceSystem does when hasLedgerState()).
--!load: src/WorkplaceShiftTracker.lua, src/WorkplaceTriggerManager.lua, src/WorkplaceStateLedgerBridge.lua

local B = WorkplaceStateLedgerBridge
local savedMission = g_currentMission
local savedLedger = g_stateLedger
local savedMissionLedger = g_currentMission and g_currentMission.stateLedger

local function newSystem()
  local sys = { isInitialized = true, settings = { wageMultiplier = 1.0 } }
  sys.triggerManager = WorkplaceTriggerManager.new(sys)
  return sys
end

local module
local function installLedger()
  module = nil
  g_stateLedger = { registerModule = function(_, _id, m) module = m end }
  g_currentMission = g_currentMission or {}
  g_currentMission.stateLedger = nil
end

local function addSite(sys, id, rotY)
  sys.triggerManager:registerTrigger({
    id = id, workplaceName = "Site " .. id, hourlyWage = 20, triggerRadius = 5,
    posX = 10, posY = 2, posZ = -4, rotY = rotY, paySchedule = "hourly",
    timeMultiplier = 0, endShiftOnLeave = true, purpose = "", playerInside = false,
  })
end

local function reload(block)
  local sys = newSystem()
  B.register(sys)
  module.deserialize(block)
  if B.hasLedgerState() then B.applyState(sys) end
  return sys
end

installLedger()
local a = newSystem()
B.register(a)
addSite(a, "s1", 1.5708)
addSite(a, "s2", -3.14159)
addSite(a, "s3", 0)
local block = module.serialize()
T.eq("R0 the saved block carries the rotation", block.triggers[1].rotY, 1.5708)

local b = reload(block)
local t1, t2, t3 = b.triggerManager:getTriggerById("s1"), b.triggerManager:getTriggerById("s2"), b.triggerManager:getTriggerById("s3")
T.ok("R1 the sites come back", t1 ~= nil and t2 ~= nil and t3 ~= nil)
T.eq("R2 a positive rotation is restored", t1 and t1.rotY, 1.5708)
T.eq("R3 a negative rotation is restored", t2 and t2.rotY, -3.14159)
T.eq("R4 a zero rotation stays zero", t3 and t3.rotY, 0)

-- a second save and load keeps it (the value survives the round trip, not only one hop)
local block2 = module.serialize()
local c = reload(block2)
T.eq("R5 the rotation survives a second save and load", c.triggerManager:getTriggerById("s1").rotY, 1.5708)

-- an old block with no rotY (saved before the field existed) loads as 0, no error
local old = { schema = block.schema, triggers = { { id = "o1", name = "Old", hourlyWage = 20, posX = 1, posY = 0, posZ = 1 } } }
local d = reload(old)
T.eq("R6 a block without rotY loads with 0", d.triggerManager:getTriggerById("o1") and d.triggerManager:getTriggerById("o1").rotY, 0)

-- the other fields still come back (the fix does not shift them)
T.eq("R7 position x", t1 and t1.posX, 10)
T.eq("R8 position z", t1 and t1.posZ, -4)
T.eq("R9 radius", t1 and t1.triggerRadius, 5)

g_stateLedger = savedLedger
g_currentMission = savedMission
if g_currentMission then g_currentMission.stateLedger = savedMissionLedger end
