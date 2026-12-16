-- =========================================================
-- WorkplaceFinanceIntegration.lua
-- Pays shift earnings into the farm account.
-- =========================================================
-- Pattern: FinanceIntegration.lua from FS25_SeasonalCropStress
-- Uses g_currentMission.economyManager (preferred) with
-- g_currentMission.updateFunds as fallback.
-- =========================================================

WorkplaceFinanceIntegration = WorkplaceFinanceIntegration or {}
WorkplaceFinanceIntegration_mt = Class(WorkplaceFinanceIntegration)

local function wtLog(msg)
    print("[WorkplaceTriggers] Finance: " .. tostring(msg))
end

function WorkplaceFinanceIntegration.new(system)
    local self = setmetatable({}, WorkplaceFinanceIntegration_mt)
    self.system = system
    self.isInitialized = false
    return self
end

function WorkplaceFinanceIntegration:initialize()
    self.isInitialized = true
    wtLog("Initialized")
end

-- =========================================================
-- Add Money
-- Pays the amount into the player's farm account.
-- workplaceName is used for the log message only.
-- =========================================================
function WorkplaceFinanceIntegration:addMoney(amount, workplaceName, farmId)
    if not self.isInitialized then return end
    if amount == nil or amount <= 0 then return end
    if not g_server then return end  -- payments are server-authoritative only

    local amountInt = math.floor(amount)
    if amountInt <= 0 then return end  -- a fraction under 1 floors to 0: no zero-value finance line
    local label = workplaceName or "Workplace"

    -- Use caller-supplied farmId (set from the shift-start event which carries the
    -- client's own farmId). Fall back to local player detection for SP/listen-server.
    if not farmId or farmId <= 0 then
        farmId = self:getPlayerFarmId()
    end

    -- Method 1: g_currentMission:addMoney with MoneyType.OTHER (server only, checked
    -- above). This is what the base game's own cash credits use (FSBaseMission:addMoney
    -- passes the type to farm:changeBalance and queues the money-change popup), so the
    -- pay shows on the finance screen under "Other" and other mods that wrap addMoney
    -- see it. MoneyType.AI is the helper-wage EXPENSE line and must not take income.
    local farmObj = g_farmManager and g_farmManager:getFarmById(farmId) or nil
    if g_farmManager and farmObj == nil then
        wtLog(string.format("WARNING: Could not pay $%d - unknown farmId=%s", amountInt, tostring(farmId)))
        return
    end
    if g_currentMission and g_currentMission.addMoney and MoneyType ~= nil and MoneyType.OTHER ~= nil
        and farmObj ~= nil then
        local before = farmObj.money
        local ok, err = pcall(function()
            g_currentMission:addMoney(amountInt, farmId, MoneyType.OTHER, true, true)
        end)
        -- An error after the balance already moved (popup or another mod's wrapper) must
        -- not pay a second time through the fallback.
        if not ok and before ~= nil and farmObj.money ~= before then
            wtLog("addMoney raised after the balance changed, not paying again: " .. tostring(err))
            return
        end
        if ok then
            wtLog(string.format("Paid $%d to farmId=%d from '%s' via addMoney", amountInt, farmId, label))
            return
        else
            wtLog("addMoney failed: " .. tostring(err))
        end
    end

    -- Method 2: direct farm balance (fallback when addMoney or MoneyType is absent;
    -- no finance line, no popup)
    if g_farmManager then
        local ok, err = pcall(function()
            local farm = g_farmManager:getFarmById(farmId)
            if farm then
                farm:changeBalance(amountInt)
            end
        end)
        if ok then
            wtLog(string.format("Paid $%d to farmId=%d from '%s' via farm:changeBalance", amountInt, farmId, label))
            return
        else
            wtLog("farm:changeBalance failed: " .. tostring(err))
        end
    end

    -- Method 3: updateFunds direct (SeasonalCropStress pattern)
    if g_currentMission and g_currentMission.updateFunds then
        local ok, err = pcall(function()
            local reasonType = (FundsReasonType ~= nil and FundsReasonType.OTHER) or 0
            g_currentMission:updateFunds(farmId, amountInt, reasonType, true)
        end)
        if ok then
            wtLog(string.format("Paid $%d to farmId=%d from '%s' via updateFunds", amountInt, farmId, label))
            return
        else
            wtLog("updateFunds failed: " .. tostring(err))
        end
    end

    wtLog(string.format("WARNING: Could not pay $%d - no valid payment method found", amountInt))
end

-- =========================================================
-- Utility
-- =========================================================
function WorkplaceFinanceIntegration:getPlayerFarmId()
    -- Try local player's owned farm first
    if g_currentMission and g_currentMission.player then
        local player = g_currentMission.player
        if player.getOwnerFarmId then
            local ok, farmId = pcall(function() return player:getOwnerFarmId() end)
            if ok and farmId and farmId > 0 then
                return farmId
            end
        end
        if player.farmId and player.farmId > 0 then
            return player.farmId
        end
    end

    -- Fallback: farm 1 (first farm, typically the player's in singleplayer)
    return 1
end

-- =========================================================
-- Cleanup
-- =========================================================
function WorkplaceFinanceIntegration:delete()
    self.isInitialized = false
    wtLog("Deleted")
end
