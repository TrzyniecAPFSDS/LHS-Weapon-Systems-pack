-- Client-side tactical HUD for the Optical Fire Control Director (lhs_fcsdirector).
-- Displays live battery/supercapacitor charge, current ammo type & count/percentage,
-- firing-arc lock status, and cursor range for every wired turret (T1..T4) while
-- looking through the Director via a Periscope.

if not CLIENT then return end

local MAX_CHANNELS = 4
local ARC_TOLERANCE_DEG = 3.0

-- Resolve GUI & font safely across LuaCsForBarotrauma versions
local function getFont()
    local ok, font = pcall(function()
        if GUIStyle ~= nil and GUIStyle.SmallFont ~= nil then return GUIStyle.SmallFont end
        if GUI ~= nil and GUI.SmallFont ~= nil then return GUI.SmallFont end
        if GUIStyle ~= nil and GUIStyle.Font ~= nil then return GUIStyle.Font end
        return nil
    end)
    if ok then return font end
    return nil
end

local function drawRect(sb, x, y, w, h, color, filled)
    if w <= 0 or h <= 0 then return end
    pcall(function()
        GUI.DrawRectangle(sb, Rectangle(math.floor(x), math.floor(y), math.floor(w), math.floor(h)), color, filled)
    end)
end

local function drawText(sb, font, text, x, y, color)
    if text == nil or text == "" then return end
    pcall(function()
        if font ~= nil then
            font.DrawString(sb, tostring(text), Vector2(math.floor(x), math.floor(y)), color)
        else
            GUI.DrawString(sb, Vector2(math.floor(x), math.floor(y)), tostring(text), color)
        end
    end)
end

local function getScreenSize()
    local ok, w, h = pcall(function()
        if GameMain ~= nil and GameMain.GraphicsWidth ~= nil and GameMain.GraphicsHeight ~= nil then
            return GameMain.GraphicsWidth, GameMain.GraphicsHeight
        end
        if Screen ~= nil and Screen.Selected ~= nil and Screen.Selected.Cam ~= nil then
            local res = Screen.Selected.Cam.Resolution
            return res.X, res.Y
        end
        return 1920, 1080
    end)
    if ok and w and h and w > 0 and h > 0 then return w, h end
    return 1920, 1080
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
                    if subTurret ~= nil then return subItem, subTurret end
                end
            end
        end
    end
    return nil, nil
end

local function getWiredTurrets(directorItem)
    local list = {}
    local panel = directorItem.GetComponentString("ConnectionPanel")
    if panel == nil or panel.Connections == nil then return list end

    local byChannel = {}
    for conn in panel.Connections do
        local idxStr = string.match(conn.Name, "^turret(%d+)_pos$")
        if idxStr ~= nil then
            local idx = tonumber(idxStr)
            if idx and idx >= 1 and idx <= MAX_CHANNELS and conn.Recipients ~= nil then
                for recipient in conn.Recipients do
                    local tItem, tComp = resolveTurretFromRecipient(recipient and recipient.Item)
                    if tItem ~= nil and tComp ~= nil then
                        byChannel[idx] = { channel = idx, item = tItem, turret = tComp }
                        break
                    end
                end
            end
        end
    end

    for i = 1, MAX_CHANNELS do
        if byChannel[i] ~= nil then
            table.insert(list, byChannel[i])
        end
    end
    return list
end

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

-- Gather remaining battery / supercapacitor charge connected to a turret's power_in (up to 2 hops)
local function getTurretBatteryInfo(turretItem)
    local totalCharge = 0.0
    local totalCap = 0.0
    local visited = {}

    local function scanPowerItem(item, depth)
        if item == nil or item.Removed or visited[item] or depth > 2 then return end
        visited[item] = true

        local pc = item.GetComponentString("PowerContainer")
        if pc ~= nil then
            local ok, ch, cap = pcall(function() return pc.Charge, pc.Capacity end)
            if ok and ch ~= nil and cap ~= nil and cap > 0 then
                totalCharge = totalCharge + ch
                totalCap = totalCap + cap
            end
            return
        end

        if depth < 2 then
            local panel = item.GetComponentString("ConnectionPanel")
            if panel ~= nil and panel.Connections ~= nil then
                for conn in panel.Connections do
                    if conn.Name == "power_in" or conn.Name == "power" then
                        if conn.Recipients ~= nil then
                            for rec in conn.Recipients do
                                scanPowerItem(rec and rec.Item, depth + 1)
                            end
                        end
                    end
                end
            end
        end
    end

    local pIn = findConnection(turretItem, "power_in")
    if pIn ~= nil and pIn.Recipients ~= nil then
        for rec in pIn.Recipients do
            scanPowerItem(rec and rec.Item, 1)
        end
    end

    if totalCap <= 0 then
        return nil, "NO PWR"
    end
    local ratio = math.max(0.0, math.min(1.0, totalCharge / totalCap))
    return ratio, string.format("%d%%", math.floor(ratio * 100.0 + 0.5))
end

local function shortenAmmoName(item)
    if item == nil then return "EMPTY" end
    local id = tostring(item.Prefab.Identifier)
    if id == "lhs_grenadeammobox_he" then return "HE"
    elseif id == "lhs_grenadeammobox_heat" then return "HEAT"
    elseif id == "lhs_grenadeammobox_physicorium" then return "PHYS"
    elseif id == "lhs_grenadeammobox_cluster" then return "CLUST"
    elseif id == "lhs_grenadeammobox_proxfrag" then return "PROX"
    elseif id == "lhs_grenadeammobox_beehive" then return "HIVE"
    elseif id == "lhs_lasercore_crimson" then return "CORE"
    end
    local name = tostring(item.Name or id)
    name = string.gsub(name, " Ammunition Box", "")
    name = string.gsub(name, " Ammo Box", "")
    name = string.gsub(name, " Shell", "")
    if #name > 11 then name = string.sub(name, 1, 10) .. "." end
    return name
end

-- Gather remaining ammo / thermal headroom from the turret's linked loader(s)
local function getTurretAmmoInfo(turretItem)
    local hasLoader = false
    local isBoxLoader = false
    local boxItem = nil
    local shellCount = 0
    local shellCapacity = 0
    local sampleShell = nil

    if turretItem.linkedTo ~= nil then
        for linked in turretItem.linkedTo do
            if linked ~= nil and not linked.Removed and linked.OwnInventory ~= nil then
                local inv = linked.OwnInventory
                local cap = inv.Capacity or 0
                if cap > 0 then
                    hasLoader = true
                    if cap == 1 then
                        isBoxLoader = true
                        local loaded = inv.GetItemAt(0)
                        if loaded ~= nil and not loaded.Removed then
                            boxItem = loaded
                        end
                    else
                        shellCapacity = shellCapacity + cap
                        for s = 0, cap - 1 do
                            local sh = inv.GetItemAt(s)
                            if sh ~= nil and not sh.Removed and sh.Condition > 0 then
                                shellCount = shellCount + 1
                                if sampleShell == nil then sampleShell = sh end
                            end
                        end
                    end
                end
            end
        end
    end

    if not hasLoader then
        return nil, "NO LOADER"
    end

    if isBoxLoader then
        if boxItem == nil then
            return 0.0, "EMPTY"
        end
        local pct = math.max(0.0, math.min(100.0, boxItem.ConditionPercentage or 0.0))
        local ratio = pct / 100.0
        local shortName = shortenAmmoName(boxItem)
        local id = tostring(boxItem.Prefab.Identifier)

        if pct <= 0.01 then
            return 0.0, shortName .. " EMPTY"
        end
        -- Exact round counter for 50-round LHS Grenade Launcher boxes (condition -2 per shot)
        if string.sub(id, 1, 19) == "lhs_grenadeammobox_" then
            local rds = math.min(50, math.ceil(pct / 2.0))
            return ratio, string.format("%s %d/50", shortName, rds)
        end
        return ratio, string.format("%s %d%%", shortName, math.floor(pct + 0.5))
    else
        local ratio = (shellCapacity > 0) and (shellCount / shellCapacity) or 0.0
        if shellCount == 0 then
            return 0.0, string.format("EMPTY 0/%d", shellCapacity)
        end
        local shortName = shortenAmmoName(sampleShell)
        return ratio, string.format("%s %d/%d", shortName, shellCount, shellCapacity)
    end
end

local function barColorForRatio(ratio, isBattery)
    if ratio == nil then return Color(140, 140, 145, 220) end
    if ratio <= 0.01 then return Color(235, 55, 55, 240) end
    if ratio < 0.25 then return Color(245, 95, 55, 240) end
    if ratio < 0.55 then return Color(245, 195, 55, 240) end
    if isBattery then
        return Color(70, 210, 245, 240)
    else
        return Color(105, 225, 115, 240)
    end
end

local function getCursorWorldPos()
    local ok, pos = pcall(function()
        local cam = (Screen and Screen.Selected and Screen.Selected.Cam)
            or (Game and Game.GameScreen and Game.GameScreen.Cam)
        if cam ~= nil and PlayerInput ~= nil then
            return cam.ScreenToWorld(PlayerInput.MousePosition)
        end
        return nil
    end)
    if ok and pos ~= nil then return pos.X, pos.Y end
    return nil, nil
end

-- ==================== DIRECTOR HUD DRAW PATCH ====================
Hook.Patch(
    "lhs_fcsdirector_hud",
    "Barotrauma.Items.Components.Turret",
    "DrawHUD",
    function(instance, ptable)
        local dirItem = instance and instance.Item
        if dirItem == nil or dirItem.Removed or dirItem.Prefab.Identifier ~= "lhs_fcsdirector" then return end

        local sb = ptable and ptable["spriteBatch"]
        if sb == nil then return end

        local turrets = getWiredTurrets(dirItem)
        local count = #turrets
        if count == 0 then return end

        local font = getFont()
        local sw, sh = getScreenSize()
        local cx, cy = getCursorWorldPos()

        local cardW = 240
        local cardH = 74
        local gap = 10
        local totalW = count * cardW + (count - 1) * gap
        local startX = math.floor((sw - totalW) / 2)
        local startY = sh - cardH - 36

        -- Compact header bar with Director title & live target range
        local headerH = 22
        local headerY = startY - headerH - 4
        drawRect(sb, startX, headerY, totalW, headerH, Color(10, 16, 22, 210), true)
        drawRect(sb, startX, headerY, totalW, headerH, Color(75, 145, 175, 190), false)

        local rngStr = "---"
        if cx ~= nil and cy ~= nil then
            local dPos = dirItem.WorldPosition
            local dx = cx - dPos.X
            local dy = cy - dPos.Y
            local distM = math.sqrt(dx * dx + dy * dy) / 100.0
            rngStr = string.format("%.1fm", distM)
        end
        drawText(sb, font, "FIRE CONTROL DIRECTOR  |  RNG " .. rngStr, startX + 10, headerY + 3, Color(175, 230, 250, 255))

        -- Draw one status card per wired turret (T1..T4)
        for idx = 1, count do
            local entry = turrets[idx]
            local x = startX + (idx - 1) * (cardW + gap)
            local y = startY

            local inArc = true
            if cx ~= nil and cy ~= nil then
                local tPos = entry.item.WorldPosition
                local dx = cx - tPos.X
                local dy = cy - tPos.Y
                local ang = math.deg(math.atan2(-dy, dx))
                if ang < 0 then ang = ang + 360.0 end
                inArc = isAngleInTurretArc(entry.turret, ang)
            end

            -- Card background & border (bright border when in firing arc, muted when out of arc)
            local borderCol = inArc and Color(80, 195, 155, 220) or Color(120, 100, 75, 160)
            drawRect(sb, x, y, cardW, cardH, Color(12, 18, 24, 215), true)
            drawRect(sb, x, y, cardW, cardH, borderCol, false)

            -- Title row: Channel + Turret Name + Arc Tag
            local tName = tostring(entry.item.Name or ("Turret " .. entry.channel))
            if #tName > 18 then tName = string.sub(tName, 1, 17) .. "." end
            drawText(sb, font, string.format("T%d %s", entry.channel, tName), x + 8, y + 6, Color(230, 240, 245, 255))

            local arcTag = inArc and "LOCK" or "ARC"
            local arcCol = inArc and Color(95, 245, 130, 255) or Color(235, 165, 70, 220)
            drawText(sb, font, arcTag, x + cardW - 42, y + 6, arcCol)

            -- Row 2: Battery / Supercapacitor Charge
            local batRatio, batText = getTurretBatteryInfo(entry.item)
            local barX = x + 44
            local barW = 104
            local barH = 12

            drawText(sb, font, "BAT", x + 8, y + 28, Color(155, 210, 235, 255))
            drawRect(sb, barX, y + 30, barW, barH, Color(28, 36, 44, 230), true)
            if batRatio ~= nil and batRatio > 0 then
                drawRect(sb, barX + 1, y + 31, (barW - 2) * batRatio, barH - 2, barColorForRatio(batRatio, true), true)
            end
            drawRect(sb, barX, y + 30, barW, barH, Color(75, 105, 125, 200), false)
            local batTxtCol = (batRatio ~= nil and batRatio < 0.25) and Color(255, 95, 75, 255) or Color(215, 235, 245, 255)
            drawText(sb, font, batText, barX + barW + 8, y + 28, batTxtCol)

            -- Row 3: Ammo / Core Headroom
            local ammoRatio, ammoText = getTurretAmmoInfo(entry.item)
            drawText(sb, font, "AMO", x + 8, y + 49, Color(210, 220, 175, 255))
            drawRect(sb, barX, y + 51, barW, barH, Color(28, 36, 44, 230), true)
            if ammoRatio ~= nil and ammoRatio > 0 then
                drawRect(sb, barX + 1, y + 52, (barW - 2) * ammoRatio, barH - 2, barColorForRatio(ammoRatio, false), true)
            end
            drawRect(sb, barX, y + 51, barW, barH, Color(95, 110, 95, 200), false)
            local ammoTxtCol = (ammoRatio ~= nil and ammoRatio <= 0.01) and Color(255, 70, 70, 255) or Color(235, 240, 225, 255)
            drawText(sb, font, ammoText, barX + barW + 8, y + 49, ammoTxtCol)
        end
    end,
    Hook.HookMethodType.After
)
