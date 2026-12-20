-- Thermal overheat lockout & active cooling for LHS Laser Autogun cores.
-- Pure XML handles passive cooling automatically when Lua is absent; when Lua
-- is enabled, draining a core to <= 3% triggers an overheat lockout until it
-- cools back to 35%, preventing sputter-firing and giving steam vent feedback.

local OVERHEAT_THRESHOLD = 3.0
local RECOVERY_THRESHOLD = 35.0
local OVERHEAT_COOL_RATE = 14.0 -- condition % per second during overheat vent

local overheatedCores = {}

local function isLaserCore(item)
    return item ~= nil and not item.Removed and item.HasTag("lhs_laserautoguncore")
end

-- Block firing from overheated cores by preventing Turret.TryLaunch while locked out
Hook.Patch(
    "lhs_laserautogun_overheat",
    "Barotrauma.Items.Components.Turret",
    "TryLaunch",
    function(instance, ptable)
        local turretItem = instance and instance.Item
        if turretItem == nil or turretItem.Prefab.Identifier ~= "lhs_laserautogun" then return end
        if turretItem.linkedTo == nil then return end

        for linked in turretItem.linkedTo do
            local inv = linked and linked.OwnInventory
            if inv ~= nil then
                local core = inv.GetItemAt(0)
                if core ~= nil and overheatedCores[core] then
                    ptable.PreventExecution = true
                    return false
                end
            end
        end
    end,
    Hook.HookMethodType.Before
)

-- Monitor cached laser cores for overheat entry and cooldown recovery (NO 10 Hz ItemList scan!)
local cachedLaserCores = {}
local lastCoreScan = -100.0

local function registerLaserCore(item)
    if not isLaserCore(item) then return end
    for i = 1, #cachedLaserCores do
        if cachedLaserCores[i] == item then return end
    end
    table.insert(cachedLaserCores, item)
end

local function refreshCoreCache(now)
    if (now - lastCoreScan) < 3.0 then return end
    lastCoreScan = now
    cachedLaserCores = {}
    for item in Item.ItemList do
        if isLaserCore(item) then
            table.insert(cachedLaserCores, item)
        end
    end
end

Hook.Add("item.created", "lhs_laserautogun_item_created", function(item)
    registerLaserCore(item)
end)

local accum = 0.0
Hook.Add("think", "lhs_laserautogun_heat", function()
    accum = accum + (1.0 / 60.0)
    if accum < 0.1 then return end
    local dt = accum
    accum = 0.0

    refreshCoreCache(Timer.GetTime())
    for i = #cachedLaserCores, 1, -1 do
        local item = cachedLaserCores[i]
        if item == nil or item.Removed then
            table.remove(cachedLaserCores, i)
        else
            local pct = item.ConditionPercentage
            if not overheatedCores[item] then
                if pct <= OVERHEAT_THRESHOLD then
                    overheatedCores[item] = true
                    if CLIENT then
                        local loader = item.ParentInventory and item.ParentInventory.Owner
                        local pos = (loader and loader.WorldPosition) or item.WorldPosition
                        Game.ParticleManager.CreateParticle("steam", pos, Vector2(0, 40), 0, item.CurrentHull)
                    end
                end
            else
                if SERVER or Game.IsSingleplayer then
                    item.Condition = math.min(item.MaxCondition, item.Condition + (OVERHEAT_COOL_RATE * dt))
                end
                if item.ConditionPercentage >= RECOVERY_THRESHOLD then
                    overheatedCores[item] = nil
                end
            end
        end
    end

    for core, _ in pairs(overheatedCores) do
        if core == nil or core.Removed then
            overheatedCores[core] = nil
        end
    end
end)

Hook.Add("roundEnd", "lhs_laserautogun_cleanup", function()
    overheatedCores = {}
    cachedLaserCores = {}
    lastCoreScan = -100.0
end)
