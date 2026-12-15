-- WT-T5: shift pay goes through g_currentMission:addMoney with a money type.
--!load: src/WorkplaceFinanceIntegration.lua
-- Stubs the mission addMoney (spy) and a farm with changeBalance (spy). Drives the
-- real WorkplaceFinanceIntegration:addMoney entry that the shift tracker calls.
-- Does not prove the finance screen, the popup or multiplayer sync in game.

local OTHER = { id = 1, statistic = "other", title = "finance_other" }
local AI = { id = 10, statistic = "wagePayment", title = "finance_wagePayment" }

local function setup(opts)
  opts = opts or {}
  local calls = { add = {}, change = {} }
  if opts.noOther then MoneyType = {} elseif opts.noMoneyType then MoneyType = nil else MoneyType = { OTHER = OTHER, AI = AI } end
  local farm; farm = { money = 0, changeBalance = function(_, amount, mt) farm.money = farm.money + amount; calls.change[#calls.change + 1] = { amount = amount, mt = mt } end }
  local farms = { [1] = farm, [2] = farm }
  g_farmManager = { getFarmById = function(_, id) return farms[id] end }
  g_server = {}
  g_currentMission = { player = nil }
  if not opts.noAddMoney then
    function g_currentMission:addMoney(amount, farmId, moneyType, addChange, forceShow)
      if opts.addMoneyFails then error("boom") end
      if opts.paysThenFails then farms[farmId].money = farms[farmId].money + amount; error("popup boom") end
      calls.add[#calls.add + 1] = { amount = amount, farmId = farmId, mt = moneyType, addChange = addChange, force = forceShow }
    end
  end
  local fi = WorkplaceFinanceIntegration.new({})
  fi:initialize()
  return fi, calls
end

-- 1. normal pay uses addMoney with a money type, not a bare changeBalance
do
  local fi, c = setup()
  fi:addMoney(1500.9, "Mill", 2)
  T.eq("addMoney called once", #c.add, 1)
  T.eq("addMoney gets farmId", c.add[1] and c.add[1].farmId, 2)
  T.eq("addMoney gets the whole-dollar amount", c.add[1] and c.add[1].amount, 1500)
  T.eq("addMoney gets MoneyType.OTHER", c.add[1] and c.add[1].mt, OTHER)
  T.ok("money type is not the helper wage expense line", c.add[1] and c.add[1].mt ~= AI)
  T.eq("popup flags set", c.add[1] and c.add[1].addChange == true and c.add[1].force == true, true)
  T.eq("no bare changeBalance when addMoney worked", #c.change, 0)
end

-- 2. fallbacks
do
  local fi, c = setup({ noAddMoney = true })
  fi:addMoney(200, "Mill", 1)
  T.eq("fallback: changeBalance used when addMoney absent", #c.change, 1)
  T.eq("fallback amount", c.change[1] and c.change[1].amount, 200)
end
do
  local fi, c = setup({ noMoneyType = true })
  fi:addMoney(200, "Mill", 1)
  T.eq("fallback: no MoneyType table, no addMoney call", #c.add, 0)
  T.eq("fallback: no MoneyType, changeBalance pays", #c.change, 1)
end
do
  local fi, c = setup({ addMoneyFails = true })
  fi:addMoney(200, "Mill", 1)
  T.eq("addMoney error falls back to changeBalance once", #c.change, 1)
end

do
  local fi, c = setup({ noOther = true })
  fi:addMoney(200, "Mill", 1)
  T.eq("MoneyType without OTHER: no typeless addMoney call", #c.add, 0)
  T.eq("MoneyType without OTHER: changeBalance pays", #c.change, 1)
end

do
  local fi, c = setup({ paysThenFails = true })
  fi:addMoney(200, "Mill", 1)
  T.eq("addMoney that pays then errors is not paid twice", #c.change, 0)
end

-- 3. server only and bad amounts
do
  local fi, c = setup()
  g_server = nil
  fi:addMoney(100, "Mill", 1)
  T.eq("client pays nothing (add)", #c.add, 0)
  T.eq("client pays nothing (change)", #c.change, 0)
end
for _, amt in ipairs({ 0, -50 }) do
  local fi, c = setup()
  fi:addMoney(amt, "Mill", 1)
  T.eq("amount " .. amt .. " pays nothing (add)", #c.add, 0)
  T.eq("amount " .. amt .. " pays nothing (change)", #c.change, 0)
end
do
  local fi, c = setup()
  fi:addMoney(nil, "Mill", 1)
  T.eq("nil amount pays nothing", #c.add + #c.change, 0)
  fi:addMoney(0.9, "Mill", 1)
  T.eq("amount under 1 floors to 0 and pays nothing", #c.add + #c.change, 0)
end

-- 4. farm id handling
do
  local fi, c = setup()
  fi:addMoney(100, "Mill", nil)
  T.eq("nil farmId falls back to farm 1", c.add[1] and c.add[1].farmId, 1)
  fi:addMoney(100, "Mill", 0)
  T.eq("farmId 0 (spectator) falls back, never reaches addMoney as 0", c.add[2] and c.add[2].farmId, 1)
end
do
  local fi, c = setup()
  fi:addMoney(100, "Mill", 7)
  T.eq("unknown farm: addMoney not called", #c.add, 0)
end
