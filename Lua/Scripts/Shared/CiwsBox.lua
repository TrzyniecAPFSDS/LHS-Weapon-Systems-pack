-- LHS CIWS Point-Defense / Active Munition Interception Computer (lhs_ciwsbox)
-- Wire position_out / trigger_out to a turret (and optionally position_in / trigger_in
-- from a Periscope or Fire Control Computer for manual pass-through when idle or OFF).
-- Toggle ON/OFF via the box's UI switch, set_state (1/0), or toggle_state (button).
--
-- Target priority when ON:
--   1. Incoming heavy/significant munitions (railgun shells, torpedoes, depth charges,
--      grenades, flak/mortar shells, large creature projectiles) — ignores small bolts.
--   2. Close-range hostile monsters within the turret's firing arc when clear of munitions.
--
-- Uses continuous segment-to-segment closest approach so high-speed CIWS bolts
-- reliably intercept and force-detonate incoming ordnance early mid-air without tunneling.

local NET_INTERCEPT_FX_ID = "lhs_ciws_intercept_fx"

local MUNITION_DETECT_RANGE_PX = 4000.0  -- 40m radar detection for incoming ordnance
local MONSTER_DETECT_RANGE_PX  = 2400.0  -- 24m close-in defense for monsters
local APPROACH_CPA_LIMIT_PX    = 1400.0  -- Closest-point-of-approach threshold toward turret/sub
local INTERCEPT_RADIUS_PX      = 125.0   -- Proximity intercept radius for segment-to-segment check
local MUNITION_FIRE_TOL_DEG    = 14.0
local MONSTER_FIRE_TOL_DEG     = 10.0
local ARC_TOLERANCE_DEG        = 3.0

-- Small-caliber / rapid-fire bolt patterns to ignore as interception targets
local IGNORED_BOLT_PATTERNS = {
    "coilgunbolt", "chaingunbolt", "pulselaserbolt", "laserbolt",
    "flechette", "shrapnel", "pellet", "revolverround", "smground",
    "riflebullet", "shotgunpellet", "harpoon", "machinegunbolt",
    "autogunbolt", "plasmabolt", "stunbolt", "divingknife"
}

-- Heavy / significant ordnance & large creature projectile patterns
local HEAVY_MUNITION_PATTERNS = {
    "railgun", "shell", "torpedo", "depthcharge", "grenade", "mortar",
    "flak", "missile", "rocket", "bomb", "nuke", "nuclear",
    "c4", "ic4", "uex", "decoy", "spine", "spike", "ice", "acid", "spit", "spear"
}

local boxStates = {}      -- [boxItem] = { enabled, engaging, targetPos, lastState, lastThreat, ciwsTurret }
local trackedPrevPos = {} -- [item] = { x, y }
local detonatedSet = {}   -- [item] = true (prevent double-detonation in same frame)
local cachedCiwsBoxes = {}   -- Cached list of lhs_ciwsbox items
local lastCiwsBoxScan = -100.0
local trackedOrdnance = {}   -- [item] = launchedAt (event-tracked projectiles & dropped ordnance)
local lastOrdnanceScan = -100.0

local function registerCiwsBox(item)
    if item == nil or item.Removed or item.Prefab == nil or item.Prefab.Identifier ~= "lhs_ciwsbox" then return end
    for i = 1, #cachedCiwsBoxes do
        if cachedCiwsBoxes[i] == item then return end
    end
    table.insert(cachedCiwsBoxes, item)
end

local function refreshCiwsBoxCache(now)
    if (now - lastCiwsBoxScan) < 3.0 then return end
    lastCiwsBoxScan = now
    cachedCiwsBoxes = {}
    for item in Item.ItemList do
        if item ~= nil and not item.Removed and item.Prefab ~= nil and item.Prefab.Identifier == "lhs_ciwsbox" then
            table.insert(cachedCiwsBoxes, item)
        end
    end
end

Hook.Add("item.created", "lhs_ciws_item_created", function(item)
    if item == nil or item.Removed or item.Prefab == nil then return end
    if item.Prefab.Identifier == "lhs_ciwsbox" then
        registerCiwsBox(item)
    elseif item.Submarine == nil and item.ParentInventory == nil then
        trackedOrdnance[item] = Timer.GetTime()
    end
end)

Hook.Patch(
    "lhs_ciws_track_launch",
    "Barotrauma.Items.Components.Projectile",
    "Launch",
    function(instance, ptable)
        if CLIENT and not Game.IsSingleplayer then return end
        local item = instance and instance.Item
        if item ~= nil and not item.Removed then
            trackedOrdnance[item] = Timer.GetTime()
        end
    end,
    Hook.HookMethodType.After
)

local SignalClass = nil
pcall(function()
    SignalClass = LuaUserData.CreateStatic("Barotrauma.Items.Components.Signal", true)
end)

local function sendPinSignal(boxItem, valueStr, pinName, sender)
    if boxItem == nil or boxItem.Removed then return end
    if SignalClass ~= nil and sender ~= nil then
        local ok = pcall(function()
            local sig = SignalClass(valueStr, 1, sender, boxItem)
            boxItem.SendSignal(sig, pinName)
        end)
        if ok then return end
    end
    boxItem.SendSignal(valueStr, pinName)
end

local function syncTickBoxState(boxItem, desiredBool)
    pcall(function()
        local ci = boxItem.GetComponentString("CustomInterface")
        if ci ~= nil and ci.customInterfaceElementList ~= nil and #ci.customInterfaceElementList >= 1 then
            local elem = ci.customInterfaceElementList[1]
            if elem ~= nil and elem.State ~= desiredBool then
                elem.State = desiredBool
            end
        end
    end)
end

local function readTickBoxState(boxItem, fallback)
    local ok, val = pcall(function()
        local ci = boxItem.GetComponentString("CustomInterface")
        if ci ~= nil and ci.customInterfaceElementList ~= nil and #ci.customInterfaceElementList >= 1 then
            return ci.customInterfaceElementList[1].State
        end
        return fallback
    end)
    if ok and val ~= nil then return val end
    return fallback
end

local function getBoxState(boxItem)
    local st = boxStates[boxItem]
    if st == nil then
        st = {
            enabled = readTickBoxState(boxItem, true),
            engaging = false,
            lastState = nil,
            lastThreat = nil,
            lastTickBox = nil,
            ciwsTurret = nil,
        }
        st.lastTickBox = st.enabled
        boxStates[boxItem] = st
    end
    return st
end

local function findConnection(item, connName)
    if item == nil or item.Removed then return nil end
    local panel = item.GetComponentString("ConnectionPanel")
    if panel == nil or panel.Connections == nil then return nil end
    for conn in panel.Connections do
        if conn.Name == connName then return conn end
    end
    return nil
end

local function getWiredTurret(boxItem)
    local posOut = findConnection(boxItem, "position_out")
    if posOut == nil or posOut.Recipients == nil then return nil, nil end
    for recipient in posOut.Recipients do
        local tItem = recipient and recipient.Item
        if tItem ~= nil and not tItem.Removed then
            local tComp = tItem.GetComponentString("Turret")
            if tComp ~= nil then
                return tItem, tComp
            end
        end
    end
    return nil, nil
end

-- Engine-level Controller.GetFocusTarget patch so Periscope wired inline through lhs_ciwsbox
-- gets full native Barotrauma turret camera view, crosshair, and aiming when idle or turned OFF.
Hook.Patch(
    "lhs_ciws_getfocustarget",
    "Barotrauma.Items.Components.Controller",
    "GetFocusTarget",
    function(instance, ptable)
        local periItem = instance and instance.Item
        if periItem == nil or periItem.Removed then return end

        local posOut = findConnection(periItem, "position_out")
        if posOut == nil or posOut.Recipients == nil then return end

        local ciwsBox = nil
        for recipient in posOut.Recipients do
            local rItem = recipient and recipient.Item
            if rItem ~= nil and not rItem.Removed then
                if rItem.GetComponentString("Turret") ~= nil then
                    return -- Already wired directly to a turret
                elseif rItem.Prefab.Identifier == "lhs_ciwsbox" then
                    ciwsBox = rItem
                end
            end
        end

        if ciwsBox ~= nil then
            local tItem = getWiredTurret(ciwsBox)
            if tItem ~= nil and not tItem.Removed then
                ptable.PreventExecution = true
                return tItem
            end
        end
    end,
    Hook.HookMethodType.Before
)

local function isAngleInTurretArc(turretComp, angleDeg)
    local ok, lim = pcall(function()
        return turretComp.RotationLimits
    end)
    if not ok or lim == nil then return true end
    local minDeg = lim.X
    local maxDeg = lim.Y
    if maxDeg < minDeg then maxDeg = maxDeg + 360.0 end
    local span = maxDeg - minDeg
    if span >= 358.0 or span <= 0.1 then return true end

    local norm = angleDeg
    while norm < minDeg do norm = norm + 360.0 end
    while norm >= (minDeg + 360.0) do norm = norm - 360.0 end

    if norm <= (maxDeg + ARC_TOLERANCE_DEG) then return true end
    if (norm - 360.0) >= (minDeg - ARC_TOLERANCE_DEG) then return true end
    return false
end

local function angleDiffDeg(a, b)
    local d = ((a - b + 180.0) % 360.0) - 180.0
    return math.abs(d)
end

local function vectorToTurretDeg(dx, dy)
    local deg = math.deg(math.atan2(-dy, dx))
    if deg < 0 then deg = deg + 360.0 end
    return deg
end

-- Solve first-order intercept lead point (lx, ly) for target at (rx, ry) moving at (vx, vy) px/s
local function computeLeadPoint(tx, ty, targetX, targetY, vx, vy, projSpeedPx)
    local rx = targetX - tx
    local ry = targetY - ty
    local a = (vx * vx + vy * vy) - (projSpeedPx * projSpeedPx)
    local b = 2.0 * (rx * vx + ry * vy)
    local c = rx * rx + ry * ry

    local t = 0.0
    if math.abs(a) < 1e-4 then
        if math.abs(b) > 1e-4 then
            t = -c / b
        end
    else
        local disc = b * b - 4.0 * a * c
        if disc >= 0.0 then
            local sq = math.sqrt(disc)
            local t1 = (-b - sq) / (2.0 * a)
            local t2 = (-b + sq) / (2.0 * a)
            if t1 > 0.0 and t2 > 0.0 then
                t = math.min(t1, t2)
            elseif t1 > 0.0 then
                t = t1
            elseif t2 > 0.0 then
                t = t2
            end
        end
    end
    t = math.max(0.0, math.min(1.5, t))
    return targetX + vx * t, targetY + vy * t
end

-- Exact minimum distance between 2D line segments (a0->a1) and (b0->b1)
local function pointToSegmentDistSq(px, py, sx0, sy0, sx1, sy1)
    local vx = sx1 - sx0
    local vy = sy1 - sy0
    local lenSq = vx * vx + vy * vy
    if lenSq < 1e-6 then
        local dx = px - sx0; local dy = py - sy0
        return dx * dx + dy * dy
    end
    local u = ((px - sx0) * vx + (py - sy0) * vy) / lenSq
    if u < 0.0 then u = 0.0 elseif u > 1.0 then u = 1.0 end
    local cx = sx0 + u * vx
    local cy = sy0 + u * vy
    local dx = px - cx; local dy = py - cy
    return dx * dx + dy * dy
end

local function segmentToSegmentDist(ax0, ay0, ax1, ay1, bx0, by0, bx1, by1)
    -- Check for segment intersection first
    local dax = ax1 - ax0; local day = ay1 - ay0
    local dbx = bx1 - bx0; local dby = by1 - by0
    local denom = dax * dby - day * dbx
    if math.abs(denom) > 1e-6 then
        local s = ((bx0 - ax0) * dby - (by0 - ay0) * dbx) / denom
        local t = ((bx0 - ax0) * day - (by0 - ay0) * dax) / denom
        if s >= 0.0 and s <= 1.0 and t >= 0.0 and t <= 1.0 then
            return 0.0
        end
    end
    local d1 = pointToSegmentDistSq(ax0, ay0, bx0, by0, bx1, by1)
    local d2 = pointToSegmentDistSq(ax1, ay1, bx0, by0, bx1, by1)
    local d3 = pointToSegmentDistSq(bx0, by0, ax0, ay0, ax1, ay1)
    local d4 = pointToSegmentDistSq(bx1, by1, ax0, ay0, ax1, ay1)
    return math.sqrt(math.min(d1, d2, d3, d4))
end

local function containsAny(str, list)
    for i = 1, #list do
        if string.find(str, list[i], 1, true) ~= nil then
            return true
        end
    end
    return false
end

local function hasExplosivePayload(item)
    if item.GetComponentString("Explosive") ~= nil then return true end
    local inv = item.OwnInventory
    if inv ~= nil then
        for contained in inv.AllItems do
            if contained ~= nil and not contained.Removed and contained.GetComponentString("Explosive") ~= nil then
                return true
            end
        end
    end
    return false
end

-- Classify whether an item is a heavy/significant incoming munition (excluding tiny bolts)
local function isInterceptableMunition(item, mySub)
    if item == nil or item.Removed or detonatedSet[item] then return false end
    if item.Submarine ~= nil then return false end
    if item.ParentInventory ~= nil then return false end
    if item.body == nil or not item.body.Enabled then return false end

    local proj = item.GetComponentString("Projectile")
    local isActiveProj = (proj ~= nil and proj.IsActive)
    local vel = item.body.LinearVelocity
    local speed = math.sqrt(vel.X * vel.X + vel.Y * vel.Y)
    if not isActiveProj and speed < 1.5 then return false end

    -- Skip friendly shots fired by our own submarine or crew team
    if proj ~= nil then
        if proj.Launcher ~= nil and mySub ~= nil and proj.Launcher.Submarine == mySub then
            return false
        end
        if proj.User ~= nil and mySub ~= nil and proj.User.TeamID == mySub.TeamID then
            return false
        end
    end

    local idLower = string.lower(tostring(item.Prefab.Identifier))
    -- Explicitly ignore small rapid-fire bullets / coilgun / laser bolts
    if containsAny(idLower, IGNORED_BOLT_PATTERNS) then
        return false
    end

    -- Accept heavy munitions by name, explosive payload, or large sonar signature
    if containsAny(idLower, HEAVY_MUNITION_PATTERNS) then
        return true
    end
    if hasExplosivePayload(item) then
        return true
    end
    if isActiveProj and item.SonarSize ~= nil and item.SonarSize >= 2.0 then
        return true
    end

    return false
end

-- Check clear line-of-sight against cave walls so CIWS doesn't shoot into rock
local function hasClearLOS(startPos, endPos)
    local ok, blocked = pcall(function()
        local s0 = ConvertUnits.ToSimUnits(startPos)
        local s1 = ConvertUnits.ToSimUnits(endPos)
        local hitBody = Submarine.PickBody(s0, s1, nil, Physics.CollisionLevel)
        return hitBody ~= nil
    end)
    if ok then return not blocked end
    return true
end

-- Force-detonate an intercepted munition early mid-air (triggers its real payload!)
local function forceDetonateMunition(munItem, boltItem)
    if munItem == nil or munItem.Removed or detonatedSet[munItem] then return end
    detonatedSet[munItem] = true

    local pos = munItem.WorldPosition

    -- 1. Trigger contained explosives (e.g. UEX / C4 / Nuclear payload inside a Railgun shell)
    pcall(function()
        local inv = munItem.OwnInventory
        if inv ~= nil then
            for contained in inv.AllItems do
                if contained ~= nil and not contained.Removed then
                    local cExp = contained.GetComponentString("Explosive")
                    if cExp ~= nil then
                        cExp.Explode(pos, nil)
                    else
                        contained.Condition = 0
                    end
                end
            end
        end
    end)

    -- 2. Trigger Explosive component directly on the munition itself
    pcall(function()
        local exp = munItem.GetComponentString("Explosive")
        if exp ~= nil then
            exp.Explode(pos, nil)
        end
    end)

    -- 3. Zero condition to fire XML OnBroken detonation StatusEffects (torpedoes, grenades, flak, etc.)
    pcall(function()
        munItem.Condition = 0
    end)

    -- 4. Queue removal if still alive (e.g. kinetic railgun shell or creature spine)
    if not munItem.Removed then
        pcall(function()
            if Entity.Spawner ~= nil then
                Entity.Spawner.AddItemToRemoveQueue(munItem)
            end
        end)
    end

    -- 5. Consume the intercepting CIWS bolt
    if boltItem ~= nil and not boltItem.Removed then
        pcall(function()
            if Entity.Spawner ~= nil then
                Entity.Spawner.AddItemToRemoveQueue(boltItem)
            end
        end)
    end

    -- 6. Broadcast dramatic mid-air intercept sparks/flash FX
    if SERVER then
        local msg = Networking.Start(NET_INTERCEPT_FX_ID)
        msg.WriteSingle(pos.X)
        msg.WriteSingle(pos.Y)
        Networking.Send(msg)
    elseif CLIENT then
        pcall(function()
            for _ = 1, 14 do
                local ang = math.random() * math.pi * 2.0
                local spd = 150.0 + math.random() * 550.0
                Game.ParticleManager.CreateParticle("weldspark", pos, Vector2(math.cos(ang) * spd, math.sin(ang) * spd), 0, nil)
            end
            Game.ParticleManager.CreateParticle("muzzleflash", pos, Vector2(0, 0), 0, nil)
        end)
    end
end

if CLIENT and not SERVER then
    Networking.Receive(NET_INTERCEPT_FX_ID, function(message)
        local x = message.ReadSingle()
        local y = message.ReadSingle()
        local pos = Vector2(x, y)
        pcall(function()
            for _ = 1, 14 do
                local ang = math.random() * math.pi * 2.0
                local spd = 150.0 + math.random() * 550.0
                Game.ParticleManager.CreateParticle("weldspark", pos, Vector2(math.cos(ang) * spd, math.sin(ang) * spd), 0, nil)
            end
            Game.ParticleManager.CreateParticle("muzzleflash", pos, Vector2(0, 0), 0, nil)
        end)
    end)
end

-- ==================== SIGNAL HANDLER (ON/OFF + MANUAL PASS-THROUGH) ====================
Hook.Add("signalReceived.lhs_ciwsbox", "lhs_ciwsbox_signal", function(signal, connection)
    local boxItem = connection and connection.Item
    if boxItem == nil or boxItem.Removed then return end

    local pin = connection.Name
    local state = getBoxState(boxItem)

    if pin == "set_state" then
        local v = tostring(signal.value or "")
        if v == "1" or string.lower(v) == "true" then
            state.enabled = true
            state.lastTickBox = true
            syncTickBoxState(boxItem, true)
        elseif v == "0" or string.lower(v) == "false" then
            state.enabled = false
            state.engaging = false
            state.lastTickBox = false
            syncTickBoxState(boxItem, false)
        end
        return
    end

    if pin == "toggle_state" then
        local v = tostring(signal.value or "")
        if v ~= "" and v ~= "0" then
            state.enabled = not state.enabled
            if not state.enabled then state.engaging = false end
            state.lastTickBox = state.enabled
            syncTickBoxState(boxItem, state.enabled)
        end
        return
    end

    -- Manual pass-through when CIWS is OFF or not currently engaging a threat
    if pin == "position_in" then
        if (not state.enabled) or (not state.engaging) then
            sendPinSignal(boxItem, signal.value, "position_out", signal.sender)
        end
        return
    end

    if pin == "trigger_in" then
        if (not state.enabled) or (not state.engaging) then
            sendPinSignal(boxItem, signal.value, "trigger_out", signal.sender)
        end
        return
    end
end)

-- ==================== MAIN CIWS RADAR & INTERCEPTION LOOP ====================
local radarAccum = 0.0
Hook.Add("think", "lhs_ciwsbox_think", function()
    if CLIENT and not Game.IsSingleplayer then return end

    local now = Timer.GetTime()
    refreshCiwsBoxCache(now)

    -- Collect active enabled CIWS boxes & their wired turrets from cache (NO 60 Hz ItemList scan!)
    local activeBoxes = {}
    local ciwsTurretSet = {}
    for i = #cachedCiwsBoxes, 1, -1 do
        local item = cachedCiwsBoxes[i]
        if item == nil or item.Removed then
            table.remove(cachedCiwsBoxes, i)
        else
            local st = getBoxState(item)
            -- Detect manual clicks on the CustomInterface TickBox
            local tb = readTickBoxState(item, st.enabled)
            if tb ~= st.lastTickBox then
                st.enabled = tb
                st.lastTickBox = tb
                if not st.enabled then st.engaging = false end
            end

            local stateStr = st.enabled and "1" or "0"
            if st.lastState ~= stateStr then
                st.lastState = stateStr
                sendPinSignal(item, stateStr, "state_out", nil)
            end

            if st.enabled then
                local tItem, tComp = getWiredTurret(item)
                if tItem ~= nil and tComp ~= nil then
                    st.ciwsTurret = tItem
                    ciwsTurretSet[tItem] = true
                    table.insert(activeBoxes, { box = item, state = st, tItem = tItem, tComp = tComp })
                else
                    st.engaging = false
                end
            end
        end
    end

    if #activeBoxes == 0 then
        trackedPrevPos = {}
        return
    end

    -- Periodic low-rate sweep (every 1.5s) to catch non-Projectile dropped ordnance (e.g. depth charges)
    local mySub = activeBoxes[1].box.Submarine
    if (now - lastOrdnanceScan) >= 1.5 then
        lastOrdnanceScan = now
        for item in Item.ItemList do
            if item ~= nil and not item.Removed and item.Submarine == nil and item.ParentInventory == nil and item.body ~= nil and item.body.Enabled then
                if isInterceptableMunition(item, mySub) then
                    trackedOrdnance[item] = now
                end
            end
        end
    end

    -- Every physics tick (60 Hz): check ONLY tracked active projectiles & ordnance (tiny table!)
    local incomingMunitions = {}
    local ciwsBolts = {}
    local staleOrdnance = {}

    for item, tStamp in pairs(trackedOrdnance) do
        if item == nil or item.Removed or item.ParentInventory ~= nil or (now - tStamp) > 20.0 then
            table.insert(staleOrdnance, item)
        elseif item.Submarine == nil and item.body ~= nil and item.body.Enabled then
            local proj = item.GetComponentString("Projectile")
            if proj ~= nil and proj.IsActive and proj.Launcher ~= nil and ciwsTurretSet[proj.Launcher] then
                table.insert(ciwsBolts, item)
            elseif isInterceptableMunition(item, mySub) then
                table.insert(incomingMunitions, item)
            end
        end
    end
    for i = 1, #staleOrdnance do
        trackedOrdnance[staleOrdnance[i]] = nil
    end

    -- 1. Continuous segment-to-segment mid-air munition interception check (60 Hz!)
    if #incomingMunitions > 0 and #ciwsBolts > 0 then
        for b = 1, #ciwsBolts do
            local bolt = ciwsBolts[b]
            if not bolt.Removed then
                local bCur = bolt.WorldPosition
                local bPrev = trackedPrevPos[bolt] or { x = bCur.X, y = bCur.Y }
                for m = 1, #incomingMunitions do
                    local mun = incomingMunitions[m]
                    if not mun.Removed and not detonatedSet[mun] then
                        local mCur = mun.WorldPosition
                        local mPrev = trackedPrevPos[mun] or { x = mCur.X, y = mCur.Y }
                        local dist = segmentToSegmentDist(bPrev.x, bPrev.y, bCur.X, bCur.Y, mPrev.x, mPrev.y, mCur.X, mCur.Y)
                        if dist <= INTERCEPT_RADIUS_PX then
                            forceDetonateMunition(mun, bolt)
                            break
                        end
                    end
                end
            end
        end
    end

    -- Update previous positions for next frame's continuous segment check
    local nextPrev = {}
    for b = 1, #ciwsBolts do
        local bolt = ciwsBolts[b]
        if not bolt.Removed then
            local p = bolt.WorldPosition
            nextPrev[bolt] = { x = p.X, y = p.Y }
        end
    end
    for m = 1, #incomingMunitions do
        local mun = incomingMunitions[m]
        if not mun.Removed then
            local p = mun.WorldPosition
            nextPrev[mun] = { x = p.X, y = p.Y }
        end
    end
    trackedPrevPos = nextPrev

    -- 2. Target acquisition & turret aiming/firing (~30 Hz for ultra-responsive tracking)
    radarAccum = radarAccum + (1.0 / 60.0)
    if radarAccum < 0.033 then return end
    radarAccum = 0.0

    for i = 1, #activeBoxes do
        local entry = activeBoxes[i]
        local box = entry.box
        local st = entry.state
        local tItem = entry.tItem
        local tComp = entry.tComp
        local tPos = tItem.WorldPosition
        local boxSub = box.Submarine
        local projSpeedPx = math.max(2500.0, (tComp.LaunchImpulse or 80.0) * 100.0)

        -- PRIORITY 1: Closest approaching heavy munition inside firing arc
        local bestAngle = nil
        local bestScore = math.huge
        local bestIsMunition = false

        for m = 1, #incomingMunitions do
            local mun = incomingMunitions[m]
            if not mun.Removed and not detonatedSet[mun] then
                local mPos = mun.WorldPosition
                local dx = mPos.X - tPos.X
                local dy = mPos.Y - tPos.Y
                local dist = math.sqrt(dx * dx + dy * dy)
                if dist <= MUNITION_DETECT_RANGE_PX and dist > 40.0 then
                    local vel = mun.body.LinearVelocity
                    local vx = vel.X * 100.0
                    local vy = vel.Y * 100.0
                    -- Must be moving toward turret / submarine
                    local toTx = tPos.X - mPos.X
                    local toTy = tPos.Y - mPos.Y
                    local dot = vx * toTx + vy * toTy
                    local vSq = vx * vx + vy * vy
                    if dot > 0.0 and vSq > 100.0 then
                        -- Check closest-point-of-approach to turret
                        local tCpa = dot / vSq
                        local cpaX = (mPos.X + vx * tCpa) - tPos.X
                        local cpaY = (mPos.Y + vy * tCpa) - tPos.Y
                        local cpaDist = math.sqrt(cpaX * cpaX + cpaY * cpaY)
                        if cpaDist <= APPROACH_CPA_LIMIT_PX then
                            local lx, ly = computeLeadPoint(tPos.X, tPos.Y, mPos.X, mPos.Y, vx, vy, projSpeedPx)
                            local ang = vectorToTurretDeg(lx - tPos.X, ly - tPos.Y)
                            if isAngleInTurretArc(tComp, ang) and hasClearLOS(tPos, mPos) then
                                -- Prioritize shortest time-to-impact
                                local tti = dist / math.max(500.0, math.sqrt(vSq))
                                if tti < bestScore then
                                    bestScore = tti
                                    bestAngle = ang
                                    bestIsMunition = true
                                end
                            end
                        end
                    end
                end
            end
        end

        -- PRIORITY 2: Close-range hostile monsters when no munitions are incoming
        if bestAngle == nil then
            for char in Character.CharacterList do
                if char ~= nil and not char.Removed and not char.IsDead and char.Submarine == nil then
                    local isHostile = (not char.IsHuman)
                    if not isHostile and boxSub ~= nil then
                        isHostile = (char.TeamID ~= boxSub.TeamID and char.TeamID ~= CharacterTeamType.FriendlyNPC)
                    end
                    if isHostile then
                        local cPos = char.WorldPosition
                        local dx = cPos.X - tPos.X
                        local dy = cPos.Y - tPos.Y
                        local dist = math.sqrt(dx * dx + dy * dy)
                        if dist <= MONSTER_DETECT_RANGE_PX and dist > 30.0 then
                            local vx, vy = 0.0, 0.0
                            pcall(function()
                                if char.AnimController ~= nil and char.AnimController.Collider ~= nil then
                                    local cv = char.AnimController.Collider.LinearVelocity
                                    vx = cv.X * 100.0
                                    vy = cv.Y * 100.0
                                end
                            end)
                            local lx, ly = computeLeadPoint(tPos.X, tPos.Y, cPos.X, cPos.Y, vx, vy, projSpeedPx)
                            local ang = vectorToTurretDeg(lx - tPos.X, ly - tPos.Y)
                            if isAngleInTurretArc(tComp, ang) and hasClearLOS(tPos, cPos) then
                                if dist < bestScore then
                                    bestScore = dist
                                    bestAngle = ang
                                    bestIsMunition = false
                                end
                            end
                        end
                    end
                end
            end
        end

        -- Aim & fire if a threat is locked
        if bestAngle ~= nil then
            st.engaging = true
            local angStr = string.gsub(string.format("%.2f", bestAngle), ",", ".")
            sendPinSignal(box, angStr, "position_out", nil)

            local okRot, rotRad = pcall(function() return tComp.Rotation end)
            local canFire = true
            if okRot and rotRad ~= nil then
                local curBarrelDeg = math.deg(rotRad)
                if curBarrelDeg < 0 then curBarrelDeg = curBarrelDeg + 360.0 end
                local tol = bestIsMunition and MUNITION_FIRE_TOL_DEG or MONSTER_FIRE_TOL_DEG
                canFire = (angleDiffDeg(curBarrelDeg, bestAngle) <= tol)
            end
            if canFire then
                sendPinSignal(box, "1", "trigger_out", nil)
            end
        else
            st.engaging = false
        end

        local threatStr = st.engaging and "1" or "0"
        if st.lastThreat ~= threatStr then
            st.lastThreat = threatStr
            sendPinSignal(box, threatStr, "threat_out", nil)
        end
    end

    -- Prune removed entries from detonatedSet
    for k, _ in pairs(detonatedSet) do
        if k == nil or k.Removed then detonatedSet[k] = nil end
    end
end)

Hook.Add("roundEnd", "lhs_ciwsbox_cleanup", function()
    boxStates = {}
    trackedPrevPos = {}
    detonatedSet = {}
    cachedCiwsBoxes = {}
    lastCiwsBoxScan = -100.0
    trackedOrdnance = {}
    lastOrdnanceScan = -100.0
end)
