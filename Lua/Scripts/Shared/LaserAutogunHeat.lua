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

-- Monitor laser cores for overheat entry and cooldown recovery
local accum = 0.0
Hook.Add("think", "lhs_laserautogun_heat", function()
    accum = accum + (1.0 / 60.0)
    if accum < 0.1 then return end
    local dt = accum
    accum = 0.0

    for item in Item.ItemList do
        if isLaserCore(item) then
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
