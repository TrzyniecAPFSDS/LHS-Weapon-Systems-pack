-- ============================================================================
-- Wave Motion Shield System (Yamato 2199-style Hull Protection)
-- Item: lhs_wavemotionshield (Wave Motion Shield Generator)
--
-- Protections while active:
--   1. Absorbs exterior hull damage (weapons, monsters, explosions)
--   2. Blocks hull impact damage from terrain / ice spires
--   3. Temporary crush-depth hull protection while active
--   4. Deflects kinetic bolts & disintegrates heavy enemy munitions on barrier
--   5. Shocks and pushes back monsters striking the shield / exterior hull
--
-- Power & Capacity:
--   - Heavy continuous reactor draw (1200 kW hold / 2200 kW regen / 2400 kW reboot)
--   - Shield integrity pool (2500 HP base, +1250 per extra active generator)
--   - Collapses into OVERLOAD at 0% and must recharge to 35% to re-engage
-- ============================================================================

LHS = LHS or {}
LHS.WaveMotionShield = LHS.WaveMotionShield or {}

local WMS = LHS.WaveMotionShield

local GEN_ID = "lhs_wavemotionshield"

-- Tunable balance constants
local BASE_MAX_INTEGRITY   = 2500.0
local EXTRA_GEN_INTEGRITY  = 1250.0
local HOLD_POWER_KW        = 1200.0
local REGEN_POWER_KW       = 2200.0
local REBOOT_POWER_KW      = 2400.0
local REGEN_DELAY_SEC      = 3.5
local REGEN_RATE_HP_S      = 85.0
local REBOOT_RATE_HP_S     = 75.0
local UNPOWERED_DRAIN_HP_S = 220.0
local REBOOT_THRESHOLD     = 0.35
local SHIELD_PADDING_PX    = 95.0
local MONSTER_SHOCK_CD     = 1.0
local MAX_RIPPLES          = 10

local NET_SYNC_ID          = "lhs_wms_sync"
local NET_RIPPLE_ID        = "lhs_wms_ripple"

-- Shared state indexed by Submarine
WMS.subStates = WMS.subStates or {}
local genStates = {}        -- [Item] = { enabled, lastTickBox, lastOutTime }
local cachedGenerators = {} -- Cached list of lhs_wavemotionshield items (refreshed via item.created + 3s fallback)
local lastGenScan = -100.0
local trackedProj = {}      -- [Item] = { item, proj, originSub, launchedAt, deflected }
local monsterShockCd = {}   -- [Character] = lastShockTime

local function registerGenerator(item)
    if item == nil or item.Removed or item.Prefab == nil or item.Prefab.Identifier ~= GEN_ID then return end
    for i = 1, #cachedGenerators do
        if cachedGenerators[i] == item then return end
    end
    table.insert(cachedGenerators, item)
end

local function refreshGeneratorCache(now)
    if (now - lastGenScan) < 3.0 then return end
    lastGenScan = now
    cachedGenerators = {}
    for item in Item.ItemList do
        if item ~= nil and not item.Removed and item.Prefab ~= nil and item.Prefab.Identifier == GEN_ID then
            table.insert(cachedGenerators, item)
        end
    end
end

Hook.Add("item.created", "lhs_wms_item_created", function(item)
    registerGenerator(item)
end)

-- ==================== GEOMETRY: CONFORMAL HULL CONTOUR ====================
local function cross2D(o, a, b)
    return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
end

local function computeConvexHull(pts)
    if #pts <= 3 then return pts end
    table.sort(pts, function(a, b)
        if a.x == b.x then return a.y < b.y end
        return a.x < b.x
    end)

    local lower = {}
    for i = 1, #pts do
        local p = pts[i]
        while #lower >= 2 and cross2D(lower[#lower - 1], lower[#lower], p) <= 0 do
            table.remove(lower)
        end
        table.insert(lower, p)
    end

    local upper = {}
    for i = #pts, 1, -1 do
        local p = pts[i]
        while #upper >= 2 and cross2D(upper[#upper - 1], upper[#upper], p) <= 0 do
            table.remove(upper)
        end
        table.insert(upper, p)
    end

    table.remove(lower)
    table.remove(upper)
    for i = 1, #upper do
        table.insert(lower, upper[i])
    end
    return lower
end

-- Build a smooth, padded conformal polygon around a submarine's hulls (sub-local coords)
local function buildSubContour(sub)
    local pts = {}
    local minX, maxX = 1e9, -1e9
    local minY, maxY = 1e9, -1e9

    local okHulls = pcall(function()
        for hull in Hull.HullList do
            if hull ~= nil and not hull.Removed and hull.Submarine == sub then
                local r = hull.Rect
                local x0 = r.X
                local x1 = r.X + r.Width
                local yTop = r.Y
                local yBot = r.Y - r.Height
                table.insert(pts, { x = x0, y = yTop })
                table.insert(pts, { x = x1, y = yTop })
                table.insert(pts, { x = x0, y = yBot })
                table.insert(pts, { x = x1, y = yBot })
                if x0 < minX then minX = x0 end
                if x1 > maxX then maxX = x1 end
                if yBot < minY then minY = yBot end
                if yTop > maxY then maxY = yTop end
            end
        end
    end)

    if not okHulls or #pts < 4 then
        local okB, b = pcall(function() return sub.Borders end)
        if okB and b ~= nil then
            minX = b.X; maxX = b.X + b.Width
            minY = b.Y - b.Height; maxY = b.Y
        else
            minX, maxX, minY, maxY = -600, 600, -250, 250
        end
        pts = {
            { x = minX, y = maxY },
            { x = maxX, y = maxY },
            { x = maxX, y = minY },
            { x = minX, y = minY },
        }
    end

    local cx = (minX + maxX) * 0.5
    local cy = (minY + maxY) * 0.5
    local hull = computeConvexHull(pts)
    if #hull < 3 then
        hull = {
            { x = minX, y = minY },
            { x = maxX, y = minY },
            { x = maxX, y = maxY },
            { x = minX, y = maxY },
        }
    end

    -- Expand outward along averaged edge normals & round corners slightly for a Yamato envelope
    local n = #hull
    local expanded = {}
    for i = 1, n do
        local prev = hull[((i - 2) % n) + 1]
        local curr = hull[i]
        local next = hull[(i % n) + 1]

        -- Outward normals for CCW polygon: edge (dx, dy) -> outward normal (dy, -dx)
        local e1x, e1y = curr.x - prev.x, curr.y - prev.y
        local l1 = math.sqrt(e1x * e1x + e1y * e1y)
        local n1x, n1y = (l1 > 1e-3) and (e1y / l1) or 0, (l1 > 1e-3) and (-e1x / l1) or 0

        local e2x, e2y = next.x - curr.x, next.y - curr.y
        local l2 = math.sqrt(e2x * e2x + e2y * e2y)
        local n2x, n2y = (l2 > 1e-3) and (e2y / l2) or 0, (l2 > 1e-3) and (-e2x / l2) or 0

        -- Insert 3 arc points around each convex corner
        local midNx, midNy = n1x + n2x, n1y + n2y
        local ml = math.sqrt(midNx * midNx + midNy * midNy)
        if ml > 1e-3 then
            midNx, midNy = midNx / ml, midNy / ml
        else
            midNx, midNy = n1x, n1y
        end

        local dot = n1x * n2x + n1y * n2y
        if dot < 0.55 then
            table.insert(expanded, { x = curr.x + n1x * SHIELD_PADDING_PX, y = curr.y + n1y * SHIELD_PADDING_PX })
            table.insert(expanded, { x = curr.x + midNx * SHIELD_PADDING_PX, y = curr.y + midNy * SHIELD_PADDING_PX })
            table.insert(expanded, { x = curr.x + n2x * SHIELD_PADDING_PX, y = curr.y + n2y * SHIELD_PADDING_PX })
        else
            table.insert(expanded, { x = curr.x + midNx * SHIELD_PADDING_PX, y = curr.y + midNy * SHIELD_PADDING_PX })
        end
    end

    -- Recompute padded bounds
    local bMinX, bMaxX, bMinY, bMaxY = 1e9, -1e9, 1e9, -1e9
    for i = 1, #expanded do
        local p = expanded[i]
        if p.x < bMinX then bMinX = p.x end
        if p.x > bMaxX then bMaxX = p.x end
        if p.y < bMinY then bMinY = p.y end
        if p.y > bMaxY then bMaxY = p.y end
    end

    return {
        points = expanded,
        cx = cx,
        cy = cy,
        minX = bMinX,
        maxX = bMaxX,
        minY = bMinY,
        maxY = bMaxY,
    }
end

-- Check if sub-local point (lx, ly) is inside the CCW convex contour
local function isInsideContour(lx, ly, contour)
    if lx < contour.minX or lx > contour.maxX or ly < contour.minY or ly > contour.maxY then
        return false
    end
    local pts = contour.points
    local n = #pts
    for i = 1, n do
        local a = pts[i]
        local b = pts[(i % n) + 1]
        if (b.x - a.x) * (ly - a.y) - (b.y - a.y) * (lx - a.x) < 0 then
            return false
        end
    end
    return true
end

-- Find nearest point on contour boundary + outward unit normal (in sub-local coords)
local function nearestOnContour(lx, ly, contour)
    local pts = contour.points
    local n = #pts
    local bestDistSq = 1e18
    local bestX, bestY = lx, ly
    local bestNx, bestNy = 0.0, 1.0

    for i = 1, n do
        local a = pts[i]
        local b = pts[(i % n) + 1]
        local ex, ey = b.x - a.x, b.y - a.y
        local lenSq = ex * ex + ey * ey
        local u = 0.0
        if lenSq > 1e-4 then
            u = ((lx - a.x) * ex + (ly - a.y) * ey) / lenSq
            if u < 0.0 then u = 0.0 elseif u > 1.0 then u = 1.0 end
        end
        local px = a.x + ex * u
        local py = a.y + ey * u
        local dx, dy = lx - px, ly - py
        local dSq = dx * dx + dy * dy
        if dSq < bestDistSq then
            bestDistSq = dSq
            bestX, bestY = px, py
            local el = math.sqrt(lenSq)
            if el > 1e-4 then
                bestNx, bestNy = ey / el, -ex / el
            end
        end
    end

    return bestX, bestY, math.sqrt(bestDistSq), bestNx, bestNy
end

-- ==================== STATE HELPERS ====================
function WMS.GetSubState(sub)
    if sub == nil or sub.Removed then return nil end
    local st = WMS.subStates[sub]
    if st == nil then
        st = {
            sub = sub,
            enabled = false,
            active = false,
            overloaded = false,
            powered = false,
            crushActive = false,
            integrity = BASE_MAX_INTEGRITY,
            maxIntegrity = BASE_MAX_INTEGRITY,
            ratio = 1.0,
            lastHitTime = -100.0,
            lastCrushRipple = -100.0,
            lastNetSync = -100.0,
            lastRippleNet = -100.0,
            activateTime = -100.0,
            collapseTime = -100.0,
            contour = buildSubContour(sub),
            ripples = {},
            generators = {},
        }
        WMS.subStates[sub] = st
    end
    return st
end

function WMS.AddRipple(st, localX, localY, strength, isCollapse)
    if st == nil then return end
    local now = Timer.GetTime()
    table.insert(st.ripples, {
        lx = localX,
        ly = localY,
        startTime = now,
        duration = isCollapse and 1.15 or 0.85,
        strength = math.max(0.35, math.min(2.2, strength or 1.0)),
        isCollapse = isCollapse == true,
    })
    while #st.ripples > MAX_RIPPLES do
        table.remove(st.ripples, 1)
    end

    if SERVER and not Game.IsSingleplayer then
        if isCollapse or (now - st.lastRippleNet) >= 0.08 then
            st.lastRippleNet = now
            pcall(function()
                local msg = Networking.Start(NET_RIPPLE_ID)
                msg.WriteUInt16(st.sub.ID)
                msg.WriteSingle(localX)
                msg.WriteSingle(localY)
                msg.WriteSingle(strength or 1.0)
                msg.WriteBoolean(isCollapse == true)
                Networking.Send(msg)
            end)
        end
    end
end

-- Apply damage to a submarine's active Wave Motion Shield; returns (absorbedDamage, leftoverDamage)
local function absorbShieldDamage(st, amount, worldX, worldY, strength, suppressRipple)
    if st == nil or not st.active or st.integrity <= 0 or amount <= 0 then
        return 0.0, amount
    end

    local now = Timer.GetTime()
    st.lastHitTime = now

    local subPos = st.sub.Position
    local lx = worldX - subPos.X
    local ly = worldY - subPos.Y
    local bx, by = nearestOnContour(lx, ly, st.contour)

    -- Wear down active generators slightly under heavy load
    if #st.generators > 0 then
        local wear = math.min(1.5, amount * 0.0035) / #st.generators
        for _, g in ipairs(st.generators) do
            if g ~= nil and not g.Removed and g.Condition > 5 then
                g.Condition = math.max(5.0, g.Condition - wear)
            end
        end
    end

    if st.integrity > amount then
        st.integrity = st.integrity - amount
        st.ratio = st.integrity / math.max(1.0, st.maxIntegrity)
        if not suppressRipple then
            WMS.AddRipple(st, bx, by, strength or math.min(1.8, 0.55 + amount / 120.0), false)
        end
        return amount, 0.0
    else
        local absorbed = st.integrity
        local leftover = math.max(0.0, amount - absorbed)
        st.integrity = 0.0
        st.ratio = 0.0
        st.active = false
        st.overloaded = true
        st.collapseTime = now

        -- Overload shock wear on generators
        for _, g in ipairs(st.generators) do
            if g ~= nil and not g.Removed then
                g.Condition = math.max(5.0, g.Condition - 6.0)
            end
        end

        WMS.AddRipple(st, bx, by, 2.0, true)
        return absorbed, leftover
    end
end

-- ==================== MONSTER SHOCK & REPULSION ====================
local function shockAndRepelMonster(sub, st, char, hitX, hitY)
    if char == nil or char.Removed or char.IsDead or char.IsHuman then return end
    if char.CurrentHull ~= nil then return end -- Never zap creatures already inside sub

    local now = Timer.GetTime()
    local last = monsterShockCd[char]
    if last ~= nil and (now - last) < MONSTER_SHOCK_CD then return end
    monsterShockCd[char] = now

    local cPos = char.WorldPosition
    local subPos = sub.Position
    local lx = cPos.X - subPos.X
    local ly = cPos.Y - subPos.Y
    local bx, by, _, nx, ny = nearestOnContour(lx, ly, st.contour)

    -- Fallback normal pointing away from submarine center if needed
    if math.abs(nx) < 1e-3 and math.abs(ny) < 1e-3 then
        local dcx = lx - st.contour.cx
        local dcy = ly - st.contour.cy
        local dl = math.sqrt(dcx * dcx + dcy * dcy)
        if dl > 1e-3 then nx, ny = dcx / dl, dcy / dl else nx, ny = 0.0, 1.0 end
    end

    -- Calculate monster scale/mass for balanced impulse and shield drain
    local mass = 40.0
    pcall(function()
        if char.Mass ~= nil and char.Mass > 0 then
            mass = char.Mass
        end
    end)

    -- Repulsive impulse outward from shield barrier
    pcall(function()
        local impulseMag = math.min(4500.0, math.max(220.0, mass * 16.0))
        local imp = Vector2(nx * impulseMag, ny * impulseMag)
        local body = (char.AnimController and char.AnimController.Collider)
            or (char.AnimController and char.AnimController.MainLimb and char.AnimController.MainLimb.body)
        if body ~= nil then
            body.ApplyLinearImpulse(imp)
        end
        if char.AnimController and char.AnimController.MainLimb and char.AnimController.MainLimb.body then
            char.AnimController.MainLimb.body.ApplyLinearImpulse(Vector2(nx * impulseMag * 0.5, ny * impulseMag * 0.5))
        end
    end)

    -- Electric shock stun & burn
    pcall(function()
        local stunDur = (mass > 250) and 0.65 or 1.25
        char.SetStun(stunDur, true, true)
    end)
    pcall(function()
        local burnPrefab = AfflictionPrefab.Prefabs["burn"]
        if burnPrefab ~= nil and char.CharacterHealth ~= nil and char.AnimController and char.AnimController.MainLimb then
            char.CharacterHealth.ApplyAffliction(char.AnimController.MainLimb, burnPrefab.Instantiate(18.0))
        end
    end)

    -- Shield energy drain from repelling creature
    local drain = math.min(130.0, math.max(25.0, mass * 0.35))
    local wx = hitX or (subPos.X + bx)
    local wy = hitY or (subPos.Y + by)
    absorbShieldDamage(st, drain, wx, wy, math.min(1.8, 0.75 + mass / 200.0), false)
end

-- ==================== GENERATOR UI / SIGNAL HELPERS ====================
local function readTickBoxState(item, fallback)
    local ok, val = pcall(function()
        local ci = item.GetComponentString("CustomInterface")
        if ci ~= nil and ci.customInterfaceElementList ~= nil and #ci.customInterfaceElementList >= 1 then
            return ci.customInterfaceElementList[1].State
        end
        return fallback
    end)
    if ok and val ~= nil then return val end
    return fallback
end

local function writeTickBoxState(item, newState)
    pcall(function()
        local ci = item.GetComponentString("CustomInterface")
        if ci ~= nil and ci.customInterfaceElementList ~= nil and #ci.customInterfaceElementList >= 1 then
            ci.customInterfaceElementList[1].State = newState
        end
    end)
end

local function getGenState(item)
    local gs = genStates[item]
    if gs == nil then
        local initial = readTickBoxState(item, false)
        gs = {
            enabled = initial,
            lastTickBox = initial,
            lastOutTime = -10.0,
            lastStateOut = nil,
            lastOverloadOut = nil,
        }
        genStates[item] = gs
    end
    return gs
end

local function isTruthySignal(val)
    if val == nil then return false end
    local s = tostring(val)
    if s == "" or s == "0" or s == "false" or s == "False" then return false end
    local n = tonumber(s)
    if n ~= nil then return n ~= 0 end
    return true
end

-- ==================== SIGNAL HANDLER (set_state / toggle_state) ====================
Hook.Add("signalReceived.lhs_wavemotionshield", "lhs_wms_signal", function(signal, connection)
    local item = connection and connection.Item
    if item == nil or item.Removed then return end

    local gs = getGenState(item)
    local pin = connection.Name

    if pin == "set_state" then
        local desired = isTruthySignal(signal.value)
        if desired ~= gs.enabled then
            gs.enabled = desired
            gs.lastTickBox = desired
            writeTickBoxState(item, desired)
        end
    elseif pin == "toggle_state" then
        if isTruthySignal(signal.value) then
            gs.enabled = not gs.enabled
            gs.lastTickBox = gs.enabled
            writeTickBoxState(item, gs.enabled)
        end
    end
end)

-- ==================== STRUCTURE DAMAGE INTERCEPT (HULL / TERRAIN / CRUSH) ====================
Hook.Patch(
    "lhs_wms_structure_damage",
    "Barotrauma.Structure",
    "SetDamage",
    function(instance, ptable)
        if not (SERVER or Game.IsSingleplayer) then return end
        if instance == nil or instance.Removed then return end

        local sub = instance.Submarine
        if sub == nil or sub.Removed then return end

        -- Ignore client-side network sync replays
        local isNet = ptable["isNetworkEvent"]
        if isNet == true then return end

        local sectionIndex = ptable["sectionIndex"]
        local newDamage = ptable["damage"]
        if sectionIndex == nil or newDamage == nil then return end

        local okOld, oldDamage = pcall(function()
            return instance.SectionDamage(sectionIndex)
        end)
        if not okOld or oldDamage == nil then return end

        local delta = newDamage - oldDamage
        if delta <= 0.01 then return end -- Welding / repair or no-op: never block!

        local st = WMS.subStates[sub]
        if st == nil or not st.active or st.integrity <= 0 then return end

        -- Allow interior attacks (crew cutting interior walls or monsters already inside hull)
        local attacker = ptable["attacker"]
        if attacker ~= nil and not attacker.Removed then
            if attacker.CurrentHull ~= nil and attacker.Submarine == sub then
                return
            end
        end

        -- Determine hit world position
        local hitX, hitY = instance.WorldPosition.X, instance.WorldPosition.Y
        pcall(function()
            local sp = instance.SectionPosition(sectionIndex, true)
            if sp ~= nil then
                hitX, hitY = sp.X, sp.Y
            end
        end)

        -- Determine damage source type & shield cost scaling
        local now = Timer.GetTime()
        local isCrush = false
        pcall(function()
            if attacker == nil and sub.RealWorldDepth > sub.RealWorldCrushDepth then
                isCrush = true
            end
        end)

        local costMult = 1.0
        local suppressRipple = false
        if isCrush then
            st.crushActive = true
            costMult = 0.50
            if (now - st.lastCrushRipple) < 0.28 then
                suppressRipple = true
            else
                st.lastCrushRipple = now
            end
        elseif attacker == nil then
            -- Terrain / ice spire scrape or explosion shockwave
            costMult = (delta < 45.0) and 0.55 or 0.90
        end

        local cost = delta * costMult
        local absorbedCost, leftoverCost = absorbShieldDamage(
            st,
            cost,
            hitX,
            hitY,
            isCrush and 0.65 or math.min(1.9, 0.6 + delta / 90.0),
            suppressRipple
        )

        -- If a monster struck the exterior hull, shock and repel it!
        if attacker ~= nil and not attacker.Removed and not attacker.IsHuman then
            shockAndRepelMonster(sub, st, attacker, hitX, hitY)
        end

        if leftoverCost <= 0.001 then
            ptable.PreventExecution = true
            return
        elseif absorbedCost > 0 then
            local leftoverDelta = leftoverCost / math.max(0.1, costMult)
            ptable["damage"] = oldDamage + leftoverDelta
        end
    end,
    Hook.HookMethodType.Before
)

-- ==================== PROJECTILE TRACKING & BARRIER DEFLECTION ====================
Hook.Patch(
    "lhs_wms_track_proj",
    "Barotrauma.Items.Components.Projectile",
    "Launch",
    function(instance, ptable)
        if not (SERVER or Game.IsSingleplayer) then return end
        local item = instance and instance.Item
        if item == nil or item.Removed then return end

        local originSub = nil
        pcall(function()
            if instance.Launcher ~= nil and instance.Launcher.Submarine ~= nil then
                originSub = instance.Launcher.Submarine
            elseif instance.User ~= nil and instance.User.Submarine ~= nil then
                originSub = instance.User.Submarine
            else
                -- Check if launched inside/near a sub turret
                for sub in Submarine.Loaded do
                    if sub ~= nil and not sub.Removed then
                        local st = WMS.subStates[sub]
                        if st ~= nil then
                            local sp = sub.Position
                            if isInsideContour(item.WorldPosition.X - sp.X, item.WorldPosition.Y - sp.Y, st.contour) then
                                originSub = sub
                                break
                            end
                        end
                    end
                end
            end
        end)

        trackedProj[item] = {
            item = item,
            proj = instance,
            originSub = originSub,
            launchedAt = Timer.GetTime(),
            deflected = false,
        }
    end,
    Hook.HookMethodType.After
)

local function isHeavyOrExplosiveProjectile(item)
    if item == nil or item.Prefab == nil then return false end
    local id = string.lower(tostring(item.Prefab.Identifier))
    if string.find(id, "railgun") or string.find(id, "depthcharge") or string.find(id, "grenade")
        or string.find(id, "torpedo") or string.find(id, "missile") or string.find(id, "flak")
        or string.find(id, "shell") or string.find(id, "spine") or string.find(id, "spike")
        or string.find(id, "acid") or string.find(id, "plasma") or string.find(id, "explosive")
        or string.find(id, "nuke") or string.find(id, "nuclear") then
        return true
    end
    local ok, heavy = pcall(function()
        return item.HasTag("railgunammo") or item.HasTag("depthchargeammo") or item.HasTag("explosive")
    end)
    return ok and heavy == true
end

local function estimateProjectileShieldDamage(item, proj, isHeavy)
    local dmg = isHeavy and 120.0 or 28.0
    pcall(function()
        if proj.Attack ~= nil then
            local sd = proj.Attack.StructureDamage or 0
            local td = proj.Attack.GetTotalDamage(false) or 0
            local best = math.max(sd, td)
            if best > 1.0 then
                dmg = math.max(18.0, math.min(340.0, best * 0.9))
            end
        end
    end)
    return dmg
end

local function updateProjectiles(now)
    local toRemove = {}
    for item, rec in pairs(trackedProj) do
        if item == nil or item.Removed or item.ParentInventory ~= nil or (now - rec.launchedAt) > 18.0 then
            table.insert(toRemove, item)
        elseif not rec.deflected then
            local pPos = item.WorldPosition
            local vx, vy = 0.0, 0.0
            local body = item.body
            if body ~= nil then
                vx = body.LinearVelocity.X
                vy = body.LinearVelocity.Y
            end

            for sub, st in pairs(WMS.subStates) do
                if sub ~= nil and not sub.Removed and st.active and st.integrity > 0 then
                    local sp = sub.Position
                    local lx = pPos.X - sp.X
                    local ly = pPos.Y - sp.Y

                    if isInsideContour(lx, ly, st.contour) then
                        local bx, by, _, nx, ny = nearestOnContour(lx, ly, st.contour)

                        -- Friendly outgoing shot immunity: allow shots from our own sub moving outward
                        local inwardDot = vx * nx + vy * ny
                        local isFriendlyOutgoing = (rec.originSub == sub) and (inwardDot >= -1.0 or (now - rec.launchedAt) < 1.2)
                        if not isFriendlyOutgoing then
                            -- Hostile or inward projectile struck the Wave Motion Shield!
                            local heavy = isHeavyOrExplosiveProjectile(item)
                            local shieldCost = estimateProjectileShieldDamage(item, rec.proj, heavy)
                            local wx = sp.X + bx
                            local wy = sp.Y + by

                            absorbShieldDamage(st, shieldCost, wx, wy, heavy and 1.65 or 0.9, false)
                            rec.deflected = true

                            if heavy or body == nil then
                                -- Disintegrate heavy shells, grenades, torpedoes, and monster spines on barrier
                                pcall(function()
                                    if Entity.Spawner ~= nil then
                                        Entity.Spawner.AddItemToRemoveQueue(item)
                                    else
                                        item.Remove()
                                    end
                                end)
                                table.insert(toRemove, item)
                            else
                                -- Ricochet kinetic bolts outward off the Yamato hex barrier!
                                pcall(function()
                                    if math.abs(nx) < 1e-3 and math.abs(ny) < 1e-3 then
                                        nx, ny = 0.0, 1.0
                                    end
                                    local dot = vx * nx + vy * ny
                                    local rvx = (vx - 2.0 * dot * nx) * 0.72
                                    local rvy = (vy - 2.0 * dot * ny) * 0.72
                                    -- Ensure bolt moves cleanly outward
                                    if (rvx * nx + rvy * ny) < 8.0 then
                                        rvx = rvx + nx * 12.0
                                        rvy = rvy + ny * 12.0
                                    end
                                    body.LinearVelocity = Vector2(rvx, rvy)
                                    rec.proj.IsStuckToTarget = false
                                end)
                            end
                            break
                        end
                    end
                end
            end
        end
    end

    for i = 1, #toRemove do
        trackedProj[toRemove[i]] = nil
    end
end

-- ==================== MAIN SIMULATION LOOP (60 HZ) ====================
local monsterTick = 0
local lastTickTime = nil

Hook.Add("think", "lhs_wms_think", function()
    local now = Timer.GetTime()
    local dt = (lastTickTime ~= nil) and math.min(0.1, math.max(0.0, now - lastTickTime)) or (1.0 / 60.0)
    lastTickTime = now

    -- Prune expired visual ripples on both client & server
    for sub, st in pairs(WMS.subStates) do
        if sub == nil or sub.Removed then
            WMS.subStates[sub] = nil
        else
            for i = #st.ripples, 1, -1 do
                if (now - st.ripples[i].startTime) >= st.ripples[i].duration then
                    table.remove(st.ripples, i)
                end
            end
        end
    end

    if not (SERVER or Game.IsSingleplayer) then return end

    -- Group cached Wave Motion Shield Generators by submarine (NO 60 Hz Item.ItemList scan!)
    refreshGeneratorCache(now)
    local gensBySub = {}
    for i = #cachedGenerators, 1, -1 do
        local item = cachedGenerators[i]
        if item == nil or item.Removed then
            table.remove(cachedGenerators, i)
        else
            local sub = item.Submarine
            if sub ~= nil and not sub.Removed and item.ParentInventory == nil then
                local list = gensBySub[sub]
                if list == nil then
                    list = {}
                    gensBySub[sub] = list
                end
                table.insert(list, item)
            end
        end
    end

    -- Update each submarine's shield state
    for sub, gens in pairs(gensBySub) do
        local st = WMS.GetSubState(sub)
        local enabledGens = {}

        for _, g in ipairs(gens) do
            local gs = getGenState(g)
            local tb = readTickBoxState(g, gs.enabled)
            if tb ~= gs.lastTickBox then
                gs.lastTickBox = tb
                gs.enabled = tb
            end
            if gs.enabled and g.ConditionPercentage > 5.0 then
                table.insert(enabledGens, g)
            end
        end

        st.generators = enabledGens
        st.enabled = (#enabledGens > 0)

        local newMax = BASE_MAX_INTEGRITY + math.max(0, #enabledGens - 1) * EXTRA_GEN_INTEGRITY
        if math.abs(newMax - st.maxIntegrity) > 1.0 then
            st.maxIntegrity = newMax
            if st.integrity > st.maxIntegrity then
                st.integrity = st.maxIntegrity
            end
        end

        -- Check crush depth status
        local belowCrush = false
        pcall(function()
            belowCrush = (sub.RealWorldDepth > sub.RealWorldCrushDepth)
        end)
        if not belowCrush then
            st.crushActive = false
        end

        -- Determine electrical power draw & voltage across generators
        local anyPowered = false
        local desiredDraw = HOLD_POWER_KW
        if st.overloaded then
            desiredDraw = REBOOT_POWER_KW
        elseif st.integrity < (st.maxIntegrity * 0.995) then
            desiredDraw = REGEN_POWER_KW
        end

        for _, g in ipairs(gens) do
            local gs = getGenState(g)
            local light = g.GetComponentString("LightComponent")
            if light ~= nil then
                if gs.enabled and g.ConditionPercentage > 5.0 then
                    pcall(function()
                        light.IsOn = true
                        light.PowerConsumption = desiredDraw
                    end)
                    local okV, v = pcall(function() return light.Voltage end)
                    if okV and v ~= nil and v >= 0.5 then
                        anyPowered = true
                    end

                    -- Dynamic generator core glow color
                    pcall(function()
                        if st.overloaded then
                            local pulse = 0.55 + 0.45 * math.sin(now * 9.0)
                            light.LightColor = Color(255, math.floor(65 * pulse), 25, 195)
                        elseif not anyPowered then
                            light.LightColor = Color(240, 160, 40, 140)
                        elseif st.ratio < 0.30 then
                            light.LightColor = Color(120, 210, 255, 185)
                        else
                            light.LightColor = Color(25, 220, 255, 200)
                        end
                    end)
                else
                    pcall(function()
                        light.IsOn = false
                        light.PowerConsumption = 0.0
                    end)
                end
            end
        end

        st.powered = anyPowered
        local wasActive = st.active

        if st.enabled then
            if st.overloaded then
                st.active = false
                if st.powered then
                    st.integrity = math.min(st.maxIntegrity, st.integrity + REBOOT_RATE_HP_S * dt)
                    if st.integrity >= (st.maxIntegrity * REBOOT_THRESHOLD) then
                        st.overloaded = false
                        st.active = true
                        st.activateTime = now
                    end
                end
            else
                if st.powered then
                    st.active = (st.integrity > 0.0)
                    if st.active and not st.crushActive and (now - st.lastHitTime) >= REGEN_DELAY_SEC then
                        st.integrity = math.min(st.maxIntegrity, st.integrity + REGEN_RATE_HP_S * dt)
                    end
                    -- Gentle passive crush-depth strain even between structure ticks
                    if st.active and belowCrush then
                        st.crushActive = true
                    end
                else
                    -- Brownout / reactor blackout: rapid residual field decay
                    if st.integrity > 0.0 then
                        st.active = true
                        st.integrity = math.max(0.0, st.integrity - UNPOWERED_DRAIN_HP_S * dt)
                        if st.integrity <= 0.0 then
                            st.active = false
                            st.overloaded = true
                            st.collapseTime = now
                            WMS.AddRipple(st, st.contour.cx, st.contour.cy, 1.8, true)
                        end
                    else
                        st.active = false
                        st.overloaded = true
                    end
                end
            end
        else
            st.active = false
            st.crushActive = false
        end

        if st.active and not wasActive then
            st.activateTime = now
        end

        st.ratio = st.integrity / math.max(1.0, st.maxIntegrity)

        -- Emit circuit outputs on all generators on this submarine
        local pctStr = tostring(math.floor(st.ratio * 100.0 + 0.5))
        local stateStr = st.active and "1" or "0"
        local overloadStr = st.overloaded and "1" or "0"

        for _, g in ipairs(gens) do
            local gs = getGenState(g)
            if (now - gs.lastOutTime) >= 0.15 or gs.lastStateOut ~= stateStr or gs.lastOverloadOut ~= overloadStr then
                gs.lastOutTime = now
                gs.lastStateOut = stateStr
                gs.lastOverloadOut = overloadStr
                g.SendSignal(stateStr, "state_out")
                g.SendSignal(pctStr, "integrity_out")
                g.SendSignal(overloadStr, "overload_out")
            end
        end

        -- Sync shield state to MP clients at ~4 Hz (or immediately on state change)
        if SERVER and not Game.IsSingleplayer then
            if (now - st.lastNetSync) >= 0.25 or st.active ~= wasActive then
                st.lastNetSync = now
                pcall(function()
                    local msg = Networking.Start(NET_SYNC_ID)
                    msg.WriteUInt16(sub.ID)
                    msg.WriteBoolean(st.enabled)
                    msg.WriteBoolean(st.active)
                    msg.WriteBoolean(st.overloaded)
                    msg.WriteBoolean(st.powered)
                    msg.WriteBoolean(st.crushActive)
                    msg.WriteSingle(st.integrity)
                    msg.WriteSingle(st.maxIntegrity)
                    Networking.Send(msg)
                end)
            end
        end
    end

    -- Clear states for submarines whose generators were all removed
    for sub, st in pairs(WMS.subStates) do
        if gensBySub[sub] == nil then
            st.enabled = false
            st.active = false
            st.crushActive = false
            st.generators = {}
        end
    end

    -- Deflect / disintegrate incoming enemy projectiles at 60 Hz
    updateProjectiles(now)

    -- Repel & shock exterior monsters touching the shield perimeter at ~15 Hz
    monsterTick = monsterTick + 1
    if monsterTick >= 4 then
        monsterTick = 0
        for char in Character.CharacterList do
            if char ~= nil and not char.Removed and not char.IsDead and not char.IsHuman and char.CurrentHull == nil then
                local cPos = char.WorldPosition
                for sub, st in pairs(WMS.subStates) do
                    if sub ~= nil and not sub.Removed and st.active and st.integrity > 0 and char.TeamID ~= sub.TeamID then
                        local sp = sub.Position
                        local lx = cPos.X - sp.X
                        local ly = cPos.Y - sp.Y
                        if isInsideContour(lx, ly, st.contour) then
                            shockAndRepelMonster(sub, st, char, cPos.X, cPos.Y)
                            break
                        end
                    end
                end
            end
        end
    end
end)

-- ==================== MULTIPLAYER CLIENT RECEIVERS ====================
if CLIENT and not Game.IsSingleplayer then
    Networking.Receive(NET_SYNC_ID, function(message)
        local subId = message.ReadUInt16()
        local enabled = message.ReadBoolean()
        local active = message.ReadBoolean()
        local overloaded = message.ReadBoolean()
        local powered = message.ReadBoolean()
        local crushActive = message.ReadBoolean()
        local integrity = message.ReadSingle()
        local maxIntegrity = message.ReadSingle()

        for sub in Submarine.Loaded do
            if sub ~= nil and not sub.Removed and sub.ID == subId then
                local st = WMS.GetSubState(sub)
                local wasActive = st.active
                st.enabled = enabled
                st.active = active
                st.overloaded = overloaded
                st.powered = powered
                st.crushActive = crushActive
                st.integrity = integrity
                st.maxIntegrity = math.max(1.0, maxIntegrity)
                st.ratio = st.integrity / st.maxIntegrity
                if active and not wasActive then
                    st.activateTime = Timer.GetTime()
                end
                break
            end
        end
    end)

    Networking.Receive(NET_RIPPLE_ID, function(message)
        local subId = message.ReadUInt16()
        local lx = message.ReadSingle()
        local ly = message.ReadSingle()
        local strength = message.ReadSingle()
        local isCollapse = message.ReadBoolean()

        for sub in Submarine.Loaded do
            if sub ~= nil and not sub.Removed and sub.ID == subId then
                local st = WMS.GetSubState(sub)
                WMS.AddRipple(st, lx, ly, strength, isCollapse)
                if isCollapse then
                    st.collapseTime = Timer.GetTime()
                end
                break
            end
        end
    end)
end

-- ==================== ROUND CLEANUP ====================
Hook.Add("roundEnd", "lhs_wms_cleanup", function()
    WMS.subStates = {}
    genStates = {}
    cachedGenerators = {}
    lastGenScan = -100.0
    trackedProj = {}
    monsterShockCd = {}
    lastTickTime = nil
end)
