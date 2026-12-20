-- LHS Fire Control Director & Triangulation Computer (lhs_fcsdirector / lhs_firecontrolbox)
-- Mount lhs_fcsdirector on the exterior hull (like a Searchlight/Camera) and wire 1 Periscope
-- into position_in & trigger_in. Wire turret1..4_pos & turret1..4_trigger to up to 4 turrets.
-- Dynamically triangulates every wired turret's exact converging angle onto the gunner's
-- live mouse cursor in both Singleplayer and Multiplayer, with smart rotation-limit arc safety.

local NET_CURSOR_ID = "lhs_fcc_cursor"
local MAX_CHANNELS = 4
local DEFAULT_FALLBACK_RANGE_M = 20.0
local ARC_TOLERANCE_DEG = 3.0

local boxStates = {}       -- [fcsItem] = { inArc = {}, fallbackRangeM = 20.0, lastRangeSend = 0, lastActiveUser = nil }
local mpCursors = {}       -- [character] = { x = number, y = number, time = number }
local localCursor = nil    -- { x = number, y = number } updated on CLIENT every frame
local cachedFcsItems = {}  -- Cached list of lhs_fcsdirector / lhs_firecontrolbox items
local lastFcsScan = -100.0

local SignalClass = nil
pcall(function()
    SignalClass = LuaUserData.CreateStatic("Barotrauma.Items.Components.Signal", true)
end)

local function isFcsItem(item)
    if item == nil or item.Removed then return false end
    local id = item.Prefab.Identifier
    return id == "lhs_fcsdirector" or id == "lhs_firecontrolbox"
end

local function registerFcsItem(item)
    if not isFcsItem(item) then return end
    for i = 1, #cachedFcsItems do
        if cachedFcsItems[i] == item then return end
    end
    table.insert(cachedFcsItems, item)
end

local function refreshFcsCache(now)
    if (now - lastFcsScan) < 3.0 then return end
    lastFcsScan = now
    cachedFcsItems = {}
    for item in Item.ItemList do
        if isFcsItem(item) then
            table.insert(cachedFcsItems, item)
        end
    end
end

Hook.Add("item.created", "lhs_fcs_item_created", function(item)
    registerFcsItem(item)
end)

local function formatFloat(val)
    return (string.gsub(string.format("%.2f", val), ",", "."))
end

local function sendPinSignal(fcsItem, valueStr, pinName, sender)
    if fcsItem == nil or fcsItem.Removed then return end
    if SignalClass ~= nil and sender ~= nil then
        local ok = pcall(function()
            local sig = SignalClass(valueStr, 1, sender, fcsItem)
            fcsItem.SendSignal(sig, pinName)
        end)
        if ok then return end
    end
    fcsItem.SendSignal(valueStr, pinName)
end

local function getBoxState(fcsItem)
    local st = boxStates[fcsItem]
    if st == nil then
        st = {
            inArc = { true, true, true, true },
            fallbackRangeM = DEFAULT_FALLBACK_RANGE_M,
            lastRangeSend = 0.0,
            lastActiveUser = nil,
        }
        boxStates[fcsItem] = st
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

-- Follow through an inline lhs_ciwsbox if an FCS channel feeds into one
local function resolveTurretFromRecipient(rItem)
    if rItem == nil or rItem.Removed then return nil, nil end
    if rItem.Prefab.Identifier == "lhs_fcsdirector" then return nil, nil end

    local tComp = rItem.GetComponentString("Turret")
    if tComp ~= nil then return rItem, tComp end

    if rItem.Prefab.Identifier == "lhs_ciwsbox" then
        local outConn = findConnection(rItem, "position_out")
        if outConn ~= nil and outConn.Recipients ~= nil then
            for subRec in outConn.Recipients do
                local subItem = subRec and subRec.Item
                if subItem ~= nil and not subItem.Removed then
                    local subTurret = subItem.GetComponentString("Turret")
                    if subTurret ~= nil then
                        return subItem, subTurret
                    end
                end
            end
        end
    end
    return nil, nil
end

-- Returns table { [1..4] = { item = Item, turret = Turret } } for wired turret channels
local function getWiredTurrets(fcsItem)
    local turrets = {}
    local count = 0
    local panel = fcsItem.GetComponentString("ConnectionPanel")
    if panel == nil or panel.Connections == nil then return turrets, 0 end

    for conn in panel.Connections do
        local idxStr = string.match(conn.Name, "^turret(%d+)_pos$")
        if idxStr ~= nil then
            local idx = tonumber(idxStr)
            if idx and idx >= 1 and idx <= MAX_CHANNELS and conn.Recipients ~= nil then
                for recipient in conn.Recipients do
                    local tItem, tComp = resolveTurretFromRecipient(recipient and recipient.Item)
                    if tItem ~= nil and tComp ~= nil then
                        turrets[idx] = { item = tItem, turret = tComp }
                        count = count + 1
                        break
                    end
                end
            end
        end
    end
    return turrets, count
end

-- Check if a Periscope is wired to an FCS Director or Fire Control Box
local function getConnectedFcs(periscopeItem)
    for _, outPin in ipairs({ "position_out", "trigger_out" }) do
        local conn = findConnection(periscopeItem, outPin)
        if conn ~= nil and conn.Recipients ~= nil then
            for recipient in conn.Recipients do
                local rItem = recipient and recipient.Item
                if isFcsItem(rItem) then
                    return rItem
                end
            end
        end
    end
    return nil
end

-- Find the active gunner (Character) operating any Periscope wired into this FCS
local function getActivePeriscopeUser(fcsItem)
    for _, inPin in ipairs({ "position_in", "trigger_in" }) do
        local conn = findConnection(fcsItem, inPin)
        if conn ~= nil and conn.Recipients ~= nil then
            for recipient in conn.Recipients do
                local srcItem = recipient and recipient.Item
                if srcItem ~= nil and not srcItem.Removed then
                    local ctrl = srcItem.GetComponentString("Controller")
                    if ctrl ~= nil then
                        local ok, u = pcall(function() return ctrl.User end)
                        if ok and u ~= nil and not u.Removed then
                            return u, srcItem
                        end
                    end
                end
            end
        end
    end
    return nil, nil
end

-- ==================== PREVENT DIRECTOR DRY-FIRE / OUT-OF-AMMO WARNING ====================
-- lhs_fcsdirector uses a Searchlight-style Turret component strictly for native Periscope
-- camera focus, 360-degree panning, spotlight, and crosshair. Suppress TryLaunch on it so
-- clicking trigger_in never dry-fires the director itself.
Hook.Patch(
    "lhs_fcsdirector_nofire",
    "Barotrauma.Items.Components.Turret",
    "TryLaunch",
    function(instance, ptable)
        local tItem = instance and instance.Item
        if tItem ~= nil and tItem.Prefab.Identifier == "lhs_fcsdirector" then
            ptable.PreventExecution = true
            return false
        end
    end,
    Hook.HookMethodType.Before
)

-- Read exact local mouse cursor in world space on CLIENT
local function getClientMouseWorldPos(char)
    if not CLIENT then return nil, nil end
    local ok, pos = pcall(function()
        local cam = (Screen and Screen.Selected and Screen.Selected.Cam)
            or (Game and Game.GameScreen and Game.GameScreen.Cam)
        if cam ~= nil and PlayerInput ~= nil then
            return cam.ScreenToWorld(PlayerInput.MousePosition)
        end
        return nil
    end)
    if ok and pos ~= nil then
        return pos.X, pos.Y
    end

    if char ~= nil and not char.Removed then
        local ok2, cp = pcall(function() return char.CursorPosition end)
        if ok2 and cp ~= nil then
            if char.Submarine ~= nil then
                local sp = char.Submarine.Position
                return cp.X + sp.X, cp.Y + sp.Y
            end
            return cp.X, cp.Y
        end
    end
    return nil, nil
end

-- Check if desired angle (degrees, 0..360) lies within the turret's RotationLimits (Vector2 in degrees)
local function isAngleInTurretArc(turretComp, angleDeg)
    local ok, lim = pcall(function()
        return turretComp.RotationLimits
    end)
    if not ok or lim == nil then
        return true
    end

    local minDeg = lim.X
    local maxDeg = lim.Y
    if maxDeg < minDeg then
        maxDeg = maxDeg + 360.0
    end
    local span = maxDeg - minDeg
    if span >= 358.0 or span <= 0.1 then
        return true
    end

    local norm = angleDeg
    while norm < minDeg do norm = norm + 360.0 end
    while norm >= (minDeg + 360.0) do norm = norm - 360.0 end

    if norm <= (maxDeg + ARC_TOLERANCE_DEG) then
        return true
    end
    if (norm - 360.0) >= (minDeg - ARC_TOLERANCE_DEG) then
        return true
    end
    return false
end

-- Resolve target world coordinates (tx, ty) from live mouse cursor or fallback angle projection
local function resolveTargetWorldPos(sender, inAngleDeg, fcsItem, turrets, state)
    if Game.IsSingleplayer then
        local mx, my = getClientMouseWorldPos(sender)
        if mx ~= nil and my ~= nil then
            return mx, my
        end
        if localCursor ~= nil then
            return localCursor.x, localCursor.y
        end
    elseif SERVER and sender ~= nil and not sender.Removed then
        local rec = mpCursors[sender]
        if rec ~= nil and (Timer.GetTime() - rec.time) <= 0.5 then
            return rec.x, rec.y
        end
    elseif CLIENT then
        local mx, my = getClientMouseWorldPos(sender)
        if mx ~= nil and my ~= nil then
            return mx, my
        end
    end

    if inAngleDeg == nil then return nil, nil end
    local refPos = fcsItem.WorldPosition
    local distPx = math.max(200.0, state.fallbackRangeM * 100.0)
    local rad = math.rad(inAngleDeg)
    return refPos.X + math.cos(rad) * distPx, refPos.Y - math.sin(rad) * distPx
end

local function triangulateAndSend(fcsItem, state, turrets, tx, ty)
    local refPos = fcsItem.WorldPosition
    local rdx = tx - refPos.X
    local rdy = ty - refPos.Y
    local refDistM = math.sqrt(rdx * rdx + rdy * rdy) / 100.0

    local firstAngleStr = nil
    for i = 1, MAX_CHANNELS do
        local entry = turrets[i]
        if entry ~= nil then
            local tPos = entry.item.WorldPosition
            local dx = tx - tPos.X
            local dy = ty - tPos.Y
            local angleDeg = math.deg(math.atan2(-dy, dx))
            if angleDeg < 0 then angleDeg = angleDeg + 360.0 end

            local angleStr = formatFloat(angleDeg)
            if firstAngleStr == nil then firstAngleStr = angleStr end
            state.inArc[i] = isAngleInTurretArc(entry.turret, angleDeg)
            -- Send position_in as a clean circuit signal (sender = nil) so Barotrauma's Turret.cs
            -- rotates immediately while the gunner's ViewTarget is on the Fire Control Director!
            fcsItem.SendSignal(angleStr, "turret" .. i .. "_pos")
        else
            state.inArc[i] = false
        end
    end

    local now = Timer.GetTime()
    if (now - state.lastRangeSend) >= 0.1 then
        state.lastRangeSend = now
        fcsItem.SendSignal(formatFloat(refDistM), "range_out")
    end
    return firstAngleStr
end

-- ==================== SIGNAL HANDLER (DIRECTOR + BOX) ====================
local function handleFcsSignal(signal, connection)
    local fcsItem = connection and connection.Item
    if fcsItem == nil or fcsItem.Removed then return end

    local pin = connection.Name
    local state = getBoxState(fcsItem)

    if pin == "range_in" then
        local r = tonumber(signal.value)
        if r ~= nil and r > 0 then
            state.fallbackRangeM = math.max(2.0, math.min(200.0, r))
        end
        return
    end

    if pin == "position_in" then
        local turrets, count = getWiredTurrets(fcsItem)
        if count == 0 then return end
        local inAngle = tonumber(signal.value)
        local tx, ty = resolveTargetWorldPos(signal.sender, inAngle, fcsItem, turrets, state)
        if tx == nil or ty == nil then return end
        triangulateAndSend(fcsItem, state, turrets, tx, ty)
        return
    end

    if pin == "trigger_in" then
        local val = signal.value
        if val == nil or val == "" then return end

        sendPinSignal(fcsItem, val, "trigger_out", signal.sender)
        for i = 1, MAX_CHANNELS do
            if state.inArc[i] then
                sendPinSignal(fcsItem, val, "turret" .. i .. "_trigger", signal.sender)
            end
        end
        return
    end
end

Hook.Add("signalReceived.lhs_fcsdirector", "lhs_fcsdirector_signal", handleFcsSignal)
Hook.Add("signalReceived.lhs_firecontrolbox", "lhs_firecontrolbox_signal", handleFcsSignal)

-- ==================== ACTIVE 60 HZ TRACKING & MP CURSOR SYNC ====================
if SERVER then
    Networking.Receive(NET_CURSOR_ID, function(message, client)
        local x = message.ReadSingle()
        local y = message.ReadSingle()
        if client ~= nil and client.Character ~= nil and not client.Character.Removed then
            mpCursors[client.Character] = { x = x, y = y, time = Timer.GetTime() }
        end
    end)
end

local mpSyncAccum = 0.0
Hook.Add("think", "lhs_firecontrolbox_think", function()
    if CLIENT then
        local char = Character.Controlled
        if char ~= nil and not char.Removed then
            local mx, my = getClientMouseWorldPos(char)
            if mx ~= nil and my ~= nil then
                localCursor = { x = mx, y = my }
            end

            if not Game.IsSingleplayer then
                mpSyncAccum = mpSyncAccum + (1.0 / 60.0)
                if mpSyncAccum >= 0.04 then
                    mpSyncAccum = 0.0
                    local onFcsPeriscope = false
                    for _, candidate in ipairs({ char.SelectedItem, char.SelectedSecondaryItem }) do
                        if candidate ~= nil and not candidate.Removed then
                            if getConnectedFcs(candidate) ~= nil then
                                onFcsPeriscope = true
                                break
                            end
                        end
                    end
                    if onFcsPeriscope and mx ~= nil and my ~= nil then
                        local msg = Networking.Start(NET_CURSOR_ID)
                        msg.WriteSingle(mx)
                        msg.WriteSingle(my)
                        Networking.Send(msg)
                    end
                end
            end
        end
    end

    if CLIENT and not Game.IsSingleplayer then return end

    refreshFcsCache(Timer.GetTime())
    for i = #cachedFcsItems, 1, -1 do
        local item = cachedFcsItems[i]
        if item == nil or item.Removed then
            table.remove(cachedFcsItems, i)
        else
            local state = getBoxState(item)
            local user = getActivePeriscopeUser(item)
            if user ~= nil then
                local turrets, count = getWiredTurrets(item)
                if count > 0 then
                    local tx, ty = resolveTargetWorldPos(user, nil, item, turrets, state)
                    if tx ~= nil and ty ~= nil then
                        triangulateAndSend(item, state, turrets, tx, ty)
                    end
                end
            end
        end
    end
end)

Hook.Add("roundEnd", "lhs_firecontrolbox_cleanup", function()
    boxStates = {}
    mpCursors = {}
    localCursor = nil
    cachedFcsItems = {}
    lastFcsScan = -100.0
end)
