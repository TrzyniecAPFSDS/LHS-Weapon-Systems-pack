-- LHS Turret Fire Control / Triangulation Computer (lhs_firecontrolbox)
-- Wires 1 Periscope to up to 4 turrets and dynamically triangulates each
-- turret's exact converging aim angle onto the gunner's live cursor position.
-- Includes:
--   - Singleplayer + Multiplayer cursor synchronization
--   - Automatic Periscope FocusTarget routing to Turret 1
--   - Smart rotation-limit arc safety on per-turret trigger outputs
--   - Fallback convergence projection for bots or raw angle signals

local NET_CURSOR_ID = "lhs_fcc_cursor"
local MAX_CHANNELS = 4
local DEFAULT_FALLBACK_RANGE_M = 20.0
local ARC_TOLERANCE_DEG = 3.0

local boxStates = {}       -- [boxItem] = { inArc = {}, fallbackRangeM = 20.0, lastRangeOut = 0 }
local mpCursors = {}       -- [character] = { x = number, y = number, time = number }

-- Safely create a Barotrauma Signal preserving original gunner sender (for Weapons skill & XP)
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

local function getBoxState(boxItem)
    local st = boxStates[boxItem]
    if st == nil then
        st = {
            inArc = { true, true, true, true },
            fallbackRangeM = DEFAULT_FALLBACK_RANGE_M,
            lastRangeSend = 0.0,
        }
        boxStates[boxItem] = st
    end
    return st
end

local function findConnection(item, connName)
    if item == nil or item.Removed then return nil end
    local panel = item.GetComponentString("ConnectionPanel")
    if panel == nil or panel.Connections == nil then return nil end
    for conn in panel.Connections do
        if conn.Name == connName then
            return conn
        end
    end
    return nil
end

-- Returns table { [1..4] = { item = Item, turret = Turret } } for wired turret channels
local function getWiredTurrets(boxItem)
    local turrets = {}
    local panel = boxItem.GetComponentString("ConnectionPanel")
    if panel == nil or panel.Connections == nil then return turrets end

    for conn in panel.Connections do
        local idxStr = string.match(conn.Name, "^turret(%d+)_pos$")
        if idxStr ~= nil then
            local idx = tonumber(idxStr)
            if idx and idx >= 1 and idx <= MAX_CHANNELS and conn.Recipients ~= nil then
                for recipient in conn.Recipients do
                    local tItem = recipient and recipient.Item
                    if tItem ~= nil and not tItem.Removed then
                        local tComp = tItem.GetComponentString("Turret")
                        if tComp ~= nil then
                            turrets[idx] = { item = tItem, turret = tComp }
                            break
                        end
                    end
                end
            end
        end
    end
    return turrets
end

-- Check if a Periscope is wired to any lhs_firecontrolbox, and return that box
local function getConnectedFireControlBox(periscopeItem)
    local posOut = findConnection(periscopeItem, "position_out")
    if posOut == nil or posOut.Recipients == nil then return nil, false end

    local foundBox = nil
    local hasDirectTurret = false
    for recipient in posOut.Recipients do
        local rItem = recipient and recipient.Item
        if rItem ~= nil and not rItem.Removed then
            if rItem.Prefab.Identifier == "lhs_firecontrolbox" then
                foundBox = rItem
            elseif rItem.GetComponentString("Turret") ~= nil then
                hasDirectTurret = true
            end
        end
    end
    return foundBox, hasDirectTurret
end

-- Redirect Periscope camera focus to Turret 1 when Periscope is wired only through the box
local function ensurePeriscopeFocus(periscopeItem, boxItem, turrets)
    if periscopeItem == nil or periscopeItem.Removed then return end
    local ctrl = periscopeItem.GetComponentString("Controller")
    if ctrl == nil then return end

    local _, hasDirectTurret = getConnectedFireControlBox(periscopeItem)
    if hasDirectTurret then return end

    local primary = nil
    for i = 1, MAX_CHANNELS do
        if turrets[i] ~= nil then
            primary = turrets[i].item
            break
        end
    end
    if primary ~= nil and ctrl.FocusTarget ~= primary then
        pcall(function()
            ctrl.FocusTarget = primary
        end)
    end
end

-- Check if desired angle (degrees, 0..360) lies within the turret's MinRotation..MaxRotation arc
local function isAngleInTurretArc(turretComp, angleDeg)
    local ok, minRad, maxRad = pcall(function()
        return turretComp.MinRotation, turretComp.MaxRotation
    end)
    if not ok or minRad == nil or maxRad == nil then
        return true
    end

    local minDeg = math.deg(minRad)
    local maxDeg = math.deg(maxRad)
    local span = maxDeg - minDeg
    if span >= 358.0 or span <= 0.1 then
        return true
    end

    -- Normalize angleDeg into [minDeg, minDeg + 360)
    local norm = angleDeg
    while norm < minDeg do norm = norm + 360.0 end
    while norm >= (minDeg + 360.0) do norm = norm - 360.0 end

    if norm <= (maxDeg + ARC_TOLERANCE_DEG) then
        return true
    end
    -- Also allow small tolerance just below minDeg (wrapping from minDeg + 360)
    if (norm - 360.0) >= (minDeg - ARC_TOLERANCE_DEG) then
        return true
    end
    return false
end

-- Resolve target world coordinates (tx, ty) from player cursor or fallback angle projection
local function resolveTargetWorldPos(sender, inAngleDeg, boxItem, turrets, state)
    if sender ~= nil and not sender.Removed then
        if Game.IsSingleplayer then
            local ok, cpos = pcall(function() return sender.CursorWorldPosition end)
            if ok and cpos ~= nil then
                return cpos.X, cpos.Y
            end
        elseif SERVER then
            local rec = mpCursors[sender]
            if rec ~= nil and (Timer.GetTime() - rec.time) <= 0.5 then
                return rec.x, rec.y
            end
        end
    end

    -- Fallback: project along incoming angle at fallbackRangeM from reference turret
    if inAngleDeg == nil then return nil, nil end
    local refItem = boxItem
    for i = 1, MAX_CHANNELS do
        if turrets[i] ~= nil then
            refItem = turrets[i].item
            break
        end
    end
    local refPos = refItem.WorldPosition
    local distPx = math.max(200.0, state.fallbackRangeM * 100.0)
    local rad = math.rad(inAngleDeg)
    return refPos.X + math.cos(rad) * distPx, refPos.Y - math.sin(rad) * distPx
end

-- ==================== SIGNAL HANDLER ====================
Hook.Add("signalReceived.lhs_firecontrolbox", "lhs_firecontrolbox_signal", function(signal, connection)
    local boxItem = connection and connection.Item
    if boxItem == nil or boxItem.Removed then return end

    local pin = connection.Name
    local state = getBoxState(boxItem)

    if pin == "range_in" then
        local r = tonumber(signal.value)
        if r ~= nil and r > 0 then
            state.fallbackRangeM = math.max(2.0, math.min(200.0, r))
        end
        return
    end

    if pin == "position_in" then
        local turrets = getWiredTurrets(boxItem)

        -- Ensure Periscope camera focuses on primary turret automatically
        if signal.source ~= nil then
            ensurePeriscopeFocus(signal.source, boxItem, turrets)
        end

        local inAngle = tonumber(signal.value)
        local tx, ty = resolveTargetWorldPos(signal.sender, inAngle, boxItem, turrets, state)
        if tx == nil or ty == nil then return end

        local refDistM = nil
        for i = 1, MAX_CHANNELS do
            local entry = turrets[i]
            if entry ~= nil then
                local tPos = entry.item.WorldPosition
                local dx = tx - tPos.X
                local dy = ty - tPos.Y
                local angleDeg = math.deg(math.atan2(-dy, dx))
                if angleDeg < 0 then angleDeg = angleDeg + 360.0 end

                state.inArc[i] = isAngleInTurretArc(entry.turret, angleDeg)
                sendPinSignal(boxItem, string.format("%.2f", angleDeg), "turret" .. i .. "_pos", signal.sender)

                if refDistM == nil then
                    refDistM = math.sqrt(dx * dx + dy * dy) / 100.0
                end
            else
                state.inArc[i] = false
            end
        end

        if refDistM ~= nil then
            local now = Timer.GetTime()
            if (now - state.lastRangeSend) >= 0.1 then
                state.lastRangeSend = now
                sendPinSignal(boxItem, string.format("%.1f", refDistM), "range_out", signal.sender)
            end
        end
        return
    end

    if pin == "trigger_in" then
        local val = signal.value
        if val == nil or val == "" then return end

        -- Always pass through to shared bypass trigger_out
        sendPinSignal(boxItem, val, "trigger_out", signal.sender)

        -- Per-turret arc-safe triggers
        for i = 1, MAX_CHANNELS do
            if state.inArc[i] then
                sendPinSignal(boxItem, val, "turret" .. i .. "_trigger", signal.sender)
            end
        end
        return
    end
end)

-- ==================== MULTIPLAYER CURSOR SYNC & CLIENT CAMERA FOCUS ====================
if SERVER then
    Networking.Receive(NET_CURSOR_ID, function(message, client)
        local x = message.ReadSingle()
        local y = message.ReadSingle()
        if client ~= nil and client.Character ~= nil and not client.Character.Removed then
            mpCursors[client.Character] = { x = x, y = y, time = Timer.GetTime() }
        end
    end)
end

if CLIENT then
    local syncAccum = 0.0
    Hook.Add("think", "lhs_firecontrolbox_client_sync", function()
        syncAccum = syncAccum + (1.0 / 60.0)
        if syncAccum < 0.04 then return end
        syncAccum = 0.0

        local char = Character.Controlled
        if char == nil or char.Removed then return end

        -- Check if player is operating a Periscope connected to a Fire Control Box
        local peri = char.SelectedSecondaryItem or char.SelectedItem
        if peri == nil or peri.Removed then return end

        local boxItem = getConnectedFireControlBox(peri)
        if boxItem == nil then return end

        -- Keep client-side camera focus pointed at Turret 1
        local turrets = getWiredTurrets(boxItem)
        ensurePeriscopeFocus(peri, boxItem, turrets)

        -- In Multiplayer, stream exact CursorWorldPosition to server while on Periscope
        if not Game.IsSingleplayer then
            local ok, cpos = pcall(function() return char.CursorWorldPosition end)
            if ok and cpos ~= nil then
                local msg = Networking.Start(NET_CURSOR_ID)
                msg.WriteSingle(cpos.X)
                msg.WriteSingle(cpos.Y)
                Networking.Send(msg)
            end
        end
    end)
end

-- Periodic cleanup of removed items/characters
Hook.Add("roundEnd", "lhs_firecontrolbox_cleanup", function()
    boxStates = {}
    mpCursors = {}
end)
