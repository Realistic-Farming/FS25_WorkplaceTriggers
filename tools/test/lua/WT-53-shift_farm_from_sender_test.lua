-- WT-53: the farm of a shift action is the farm of the sender. Before, `shift_start` and
-- `shift_end` read the farm (and `shift_end` the penalty flag) from the message, so a client could
-- end another farm's running shift with the penalty flag (that farm was paid 20 percent) and start
-- a shift for any farm; a farm of 0 or none fell back to farm 1.
--!load: src/WorkplaceShiftTracker.lua, src/WorkplaceTriggerManager.lua, src/WorkplaceSystem.lua, src/integrations/WTNetworkSyncBridge.lua
-- The bar goes through the real entries: the handler that WTNetworkSyncBridge.register hands to
-- NetworkSync (both the onAction of an older build and the onRequest of a build with the request
-- context), the host's requestAction, and the send helpers, over the real tracker and manager.
-- Only the engine side is faked: the mission, the farm manager (user id to farm) and the money sink.
-- Not covered: a real second machine, the zone-leave penalty (the client still sends it), the
-- server checking where the player stands.

GameSettings = GameSettings or { SETTING = { SHOW_TRIGGER_MARKER = "SHOW_TRIGGER_MARKER" } }
MessageType = MessageType or {}
MessageType.SETTING_CHANGED = MessageType.SETTING_CHANGED or { SHOW_TRIGGER_MARKER = 1 }
g_gameSettings = g_gameSettings or { getValue = function() return false end }

local paid = {}
local spec = nil

local function trigger(id)
  return { id = id, workplaceName = "Mill " .. id, hourlyWage = 20, triggerRadius = 4,
           posX = 0, posY = 0, posZ = 0, paySchedule = "hourly", timeMultiplier = 0,
           endShiftOnLeave = true, playerInside = true }
end

-- opts.hostFarm: the local player's farm (nil: a dedicated server, no local player)
-- opts.userFarm: user id -> farm id (an id that is not listed is a spectator, farm 0)
-- opts.admins: user id -> true
local function world(opts)
  opts = opts or {}
  paid = {}
  g_currentMission = { time = 0, missionInfo = { timeScale = 120 } }
  function g_currentMission:getIsServer() return true end
  function g_currentMission:getIsClient() return false end
  function g_currentMission:getFarmId() return opts.hostFarm end
  g_currentMission.userManager = { getUserByUserId = function(_, uid)
    return { isMasterUser = (opts.admins or {})[uid] == true } end }
  g_localPlayer = opts.hostFarm and { farmId = opts.hostFarm, getPosition = function() return 0, 0, 0 end } or nil
  g_farmManager = { getFarmByUserId = function(_, uid)
    return { farmId = (opts.userFarm or {})[uid] or 0 } end }

  local sys = { isInitialized = true, settings = { wageMultiplier = 1.0 } }
  sys.triggerManager = WorkplaceTriggerManager.new(sys)
  sys.shiftTracker = WorkplaceShiftTracker.new(sys)
  sys.financeIntegration = { addMoney = function(_, amount, name, farm)
    paid[#paid + 1] = { amount = amount, farm = farm } end }
  setmetatable(sys, WorkplaceSystem_mt)
  g_WorkplaceSystem = sys
  sys.triggerManager:registerTrigger(trigger("t1"))
  sys.triggerManager:registerTrigger(trigger("t2"))

  -- what the bridge hands to NetworkSync
  spec = nil
  g_currentMission.networkSync = {
    registerModule = function() return true end,
    registerAction = function(_, id, s) spec = s; return true end,
    markDirty = function() end,
  }
  WTNetworkSyncBridge.register()
  return sys
end

local function onShift(sys, farm, triggerId, hours)
  sys.shiftTracker:startShiftForFarm(farm, sys.triggerManager:getTriggerById(triggerId))
  sys.shiftTracker._farmShifts[farm].gameHours = hours or 0
end
local function active(sys, farm) return sys.shiftTracker:isShiftActiveForFarm(farm) end
local function anyActive(sys)
  for f = 0, 9 do if active(sys, f) then return true end end
  return false
end

-- (a) the handler of an older NetworkSync: onAction(userId, args), the farm from the user id
do
  local sys = world({ userFarm = { [20] = 2, [30] = 3 } })
  T.ok("a0 the bridge registered an onAction", type(spec.onAction) == "function")
  spec.onAction(20, { "shift_start", 3, "t1" })
  T.ok("a1 the shift runs for the sender's farm, not the farm the message names", active(sys, 2))
  T.ok("a2 and no shift starts for the named farm", not active(sys, 3))

  sys = world({ userFarm = { [20] = 2, [30] = 3 } })
  onShift(sys, 3, "t1", 2)
  spec.onAction(20, { "shift_end", 3, true })
  T.ok("a3 farm 2's sender cannot end farm 3's shift with the penalty flag", active(sys, 3))
  T.eq("a4 and farm 3 is paid nothing", #paid, 0)

  sys = world({ userFarm = { [20] = 2, [30] = 3 } })
  onShift(sys, 2, "t1", 2)
  onShift(sys, 3, "t2", 2)
  spec.onAction(20, { "shift_end", 2, true })
  T.ok("a5 a sender can still end its own farm's shift", not active(sys, 2))
  T.ok("a6 the other farm's shift is untouched", active(sys, 3))
  T.eq("a7 one payment, to the sender's farm", #paid, 1)
  T.eq("a8 for farm 2", paid[1] and paid[1].farm, 2)
  T.eq("a9 the penalty flag the client sends still pays 20 percent of 40", paid[1] and paid[1].amount, 8)

  sys = world({ userFarm = { [20] = 2 } })
  spec.onAction(20, { "shift_start", 0, "t1" })
  T.ok("a10 a farm of 0 in the message does not matter: the sender's farm", active(sys, 2))
  T.ok("a11 and farm 1 is not the fallback", not active(sys, 1))
  sys = world({ userFarm = { [20] = 2 } })
  spec.onAction(20, { "shift_start", 9, "t1" })
  T.ok("a12 a farm out of range in the message is ignored too", active(sys, 2))
end

-- (b) a sender with no player farm: a spectator, or a user the farm manager does not know
do
  local sys = world({ userFarm = { [20] = 2 } })
  T.eq("b1 shift_start of a spectator is refused", spec.onAction(99, { "shift_start", 1, "t1" }), false)
  T.ok("b2 no shift starts for any farm", not anyActive(sys))
  onShift(sys, 3, "t1", 2)
  T.eq("b3 shift_end of a spectator is refused", spec.onAction(99, { "shift_end", 3, true }), false)
  T.ok("b4 farm 3 keeps its shift", active(sys, 3))
  T.eq("b5 and is paid nothing", #paid, 0)
end

-- (c) the host's own call: userId nil, the local player's farm
do
  local sys = world({ hostFarm = 1 })
  spec.onAction(nil, { "shift_start", 3, "t1" })
  T.ok("c1 the host's shift is for the local farm", active(sys, 1))
  T.ok("c2 not for the farm the message names", not active(sys, 3))
  T.ok("c3 the host's own slot follows", sys.shiftTracker:isShiftActive() and sys.shiftTracker.activeFarmId == 1)

  sys = world({ hostFarm = 1 })
  T.eq("c4 the host's requestAction reports success", WTNetworkSyncBridge.requestAction({ "shift_start", 3, "t1" }), true)
  T.ok("c5 for the local farm", active(sys, 1) and not active(sys, 3))

  sys = world({ hostFarm = nil })
  T.eq("c6 a dedicated server with no local player refuses a call with no user", spec.onAction(nil, { "shift_start", 1, "t1" }), false)
  T.ok("c7 nothing starts", not anyActive(sys))
  T.eq("c8 and requestAction reports the refusal", WTNetworkSyncBridge.requestAction({ "shift_start", 1, "t1" }), false)
end

-- (d) a NetworkSync build with the request context: onRequest(ctx, args), the farm from the connection
do
  local sys = world({ userFarm = { [20] = 5 } })
  T.ok("d0 the bridge registered an onRequest", type(spec.onRequest) == "function")
  T.eq("d0a with the settings the action had before", spec.adminOnly, false)
  spec.onRequest({ userId = 20, farmId = 2, connection = {}, isHost = false }, { "shift_start", 3, "t1" })
  T.ok("d1 the shift is for the farm of the connection", active(sys, 2))
  T.ok("d2 not the named farm", not active(sys, 3))
  T.ok("d3 and not the farm the farm manager lists for the user (the connection's farm wins)", not active(sys, 5))

  sys = world({})
  T.eq("d4 a context with no farm is refused", spec.onRequest({ userId = 20, farmId = nil }, { "shift_start", 1, "t1" }), false)
  T.eq("d5 a spectator farm (0) is refused", spec.onRequest({ userId = 20, farmId = 0 }, { "shift_start", 1, "t1" }), false)
  T.eq("d6 a farm out of range is refused", spec.onRequest({ userId = 20, farmId = 9 }, { "shift_start", 1, "t1" }), false)
  T.eq("d7 a farm that is not a number is refused", spec.onRequest({ userId = 20, farmId = "2" }, { "shift_start", 1, "t1" }), false)
  T.ok("d8 none of them started a shift", not anyActive(sys))

  sys = world({})
  onShift(sys, 3, "t1", 2)
  spec.onRequest({ userId = 20, farmId = 2 }, { "shift_end", 3, true })
  T.ok("d9 a connection of farm 2 cannot end farm 3's shift", active(sys, 3))
  T.eq("d10 and farm 3 is paid nothing", #paid, 0)
  spec.onRequest({ userId = 30, farmId = 3 }, { "shift_end", 3, false })
  T.ok("d11 farm 3's own connection ends it", not active(sys, 3))
  T.eq("d12 and the full pay goes to farm 3", paid[1] and paid[1].amount, 40)
end

-- (e) what did not change
do
  local sys = world({ userFarm = { [20] = 2 }, admins = { [10] = true } })
  spec.onAction(20, { "delete_trigger", "t1" })
  T.ok("e1 trigger changes are still admin only", sys.triggerManager:getTriggerById("t1") ~= nil)
  spec.onAction(10, { "delete_trigger", "t1" })
  T.ok("e2 an admin still deletes a trigger", sys.triggerManager:getTriggerById("t1") == nil)

  sys = world({})
  g_currentMission.getIsServer = function() return false end
  g_currentMission.getFarmId = function() return 2 end
  local sent
  WTNetworkSyncBridge.active, WTNetworkSyncBridge._ns = true, { requestAction = function(_, id, args) sent = args end }
  WTNetworkSyncBridge.sendShiftStart("t1")
  T.eq("e3 a client still sends its farm in the message (older servers read it)", sent and sent[2], 2)
  T.eq("e4 and the trigger", sent and sent[3], "t1")
  WTNetworkSyncBridge.sendShiftEnd(true)
  T.eq("e5 shift_end carries the farm", sent and sent[2], 2)
  T.eq("e6 and the penalty flag", sent and sent[3], true)
  WTNetworkSyncBridge.active, WTNetworkSyncBridge._ns = false, nil
end

-- (f) two farms on two workplaces, each through its own sender
do
  local sys = world({ userFarm = { [20] = 2, [30] = 3 } })
  spec.onAction(20, { "shift_start", 2, "t1" })
  spec.onAction(30, { "shift_start", 3, "t2" })
  T.ok("f1 both farms are on a shift", active(sys, 2) and active(sys, 3))
  sys.shiftTracker._farmShifts[2].gameHours = 1
  sys.shiftTracker._farmShifts[3].gameHours = 3
  spec.onAction(20, { "shift_end", 2, false })
  T.ok("f2 farm 2 ended", not active(sys, 2))
  T.ok("f3 farm 3 is still on its shift", active(sys, 3))
  T.eq("f4 farm 2 is paid its own hour", paid[1] and paid[1].amount, 20)
  T.eq("f5 and only that", #paid, 1)
  spec.onAction(20, { "shift_start", 3, "t2" })
  T.ok("f6 a second start of farm 3's workplace by farm 2 starts farm 2's own shift", active(sys, 2))
  T.eq("f7 and farm 3's running shift is the one it had", sys.shiftTracker._farmShifts[3].gameHours, 3)
end
