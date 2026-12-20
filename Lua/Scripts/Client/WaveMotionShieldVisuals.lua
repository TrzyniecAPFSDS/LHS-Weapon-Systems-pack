-- ============================================================================
-- Wave Motion Shield Client Visuals (Yamato 2199 Cyan-Blue Hex Barrier)
-- Renders conformal hull-hugging energy barrier, ambient hexagonal rim facets,
-- bright expanding hexagonal impact ripples, overload shatter bursts, and a
-- compact top-center status gauge when the submarine's shield is engaged.
-- ============================================================================

if not CLIENT then return end

LHS = LHS or {}
LHS.WaveMotionShield = LHS.WaveMotionShield or {}

local WMS = LHS.WaveMotionShield

local SQRT3 = math.sqrt(3.0)
local TWO_PI = math.pi * 2.0

-- Precomputed unit hexagon corner offsets (pointy-top)
local HEX_COS = {}
local HEX_SIN = {}
for i = 1, 6 do
    local a = (math.pi / 3.0) * (i - 1) + (math.pi / 6.0)
    HEX_COS[i] = math.cos(a)
    HEX_SIN[i] = math.sin(a)
end

-- Precomputed 19-cell honeycomb axial offsets (center + ring 1 + ring 2)
local HONEYCOMB = {}
for q = -2, 2 do
    for r = -2, 2 do
        local s = -q - r
        local dist = math.max(math.abs(q), math.abs(r), math.abs(s))
        if dist <= 2 then
            -- Axial to unit pixel center (hex radius = 1)
            local ux = SQRT3 * (q + r * 0.5)
            local uy = 1.5 * r
            table.insert(HONEYCOMB, {
                ux = ux,
                uy = uy,
                ring = dist,
                radial = math.sqrt(ux * ux + uy * uy),
            })
        end
    end
end

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function lerp(a, b, t)
    return a + (b - a) * t
end

-- Draw a single hexagon in screen space around world point (wx, wy)
local function drawWorldHex(sb, cam, wx, wy, worldRadius, color, lineWidth)
    local sc = cam.WorldToScreen(Vector2(wx, wy))
    local sr = worldRadius * cam.Zoom
    if sr < 1.5 then return end

    local prevX = sc.X + HEX_COS[6] * sr
    local prevY = sc.Y - HEX_SIN[6] * sr
    for i = 1, 6 do
        local nx = sc.X + HEX_COS[i] * sr
        local ny = sc.Y - HEX_SIN[i] * sr
        GUI.DrawLine(sb, Vector2(prevX, prevY), Vector2(nx, ny), color, 0, lineWidth)
        prevX, prevY = nx, ny
    end
end

-- Draw an N-sided shockwave ring in screen space around world point (wx, wy)
local function drawWorldRing(sb, cam, wx, wy, worldRadius, sides, color, lineWidth)
    local sc = cam.WorldToScreen(Vector2(wx, wy))
    local sr = worldRadius * cam.Zoom
    if sr < 2.0 then return end

    local step = TWO_PI / sides
    local prevX = sc.X + sr
    local prevY = sc.Y
    for i = 1, sides do
        local a = step * i
        local nx = sc.X + math.cos(a) * sr
        local ny = sc.Y - math.sin(a) * sr
        GUI.DrawLine(sb, Vector2(prevX, prevY), Vector2(nx, ny), color, 0, lineWidth)
        prevX, prevY = nx, ny
    end
end

-- Pick barrier tint based on shield health / state
local function getShieldPalette(st, now)
    local ratio = clamp(st.ratio or 0.0, 0.0, 1.0)
    local flicker = 1.0
    if not st.powered then
        flicker = 0.55 + 0.45 * math.sin(now * 22.0)
    elseif ratio < 0.28 then
        flicker = 0.65 + 0.35 * math.sin(now * 18.0)
    end

    -- Healthy Yamato cyan-blue -> strained ice-cyan -> critical amber-cyan
    local rOuter, gOuter, bOuter = 15, 180, 255
    local rCore, gCore, bCore = 155, 245, 255
    if ratio < 0.30 then
        local t = clamp((0.30 - ratio) / 0.30, 0.0, 1.0)
        rOuter = math.floor(lerp(15, 245, t))
        gOuter = math.floor(lerp(180, 130, t))
        bOuter = math.floor(lerp(255, 55, t))
        rCore = math.floor(lerp(155, 255, t))
        gCore = math.floor(lerp(245, 210, t))
        bCore = math.floor(lerp(255, 130, t))
    end

    -- Activation flash boost
    local actBoost = 0.0
    if st.activateTime ~= nil and (now - st.activateTime) < 0.9 then
        actBoost = 1.0 - ((now - st.activateTime) / 0.9)
    end

    -- Recent hit luminescence boost
    local hitBoost = 0.0
    if st.lastHitTime ~= nil and (now - st.lastHitTime) < 0.65 then
        hitBoost = (1.0 - ((now - st.lastHitTime) / 0.65)) * 0.55
    end

    return rOuter, gOuter, bOuter, rCore, gCore, bCore, flicker, actBoost, hitBoost
end

-- Draw conformal Yamato Wave Motion Shield barrier for a single submarine
local function drawSubmarineShield(sb, cam, sub, st, now, vpW, vpH)
    local contour = st.contour
    if contour == nil or contour.points == nil or #contour.points < 3 then return end

    local sp = sub.Position
    local zoom = cam.Zoom

    -- Quick viewport bounds check
    local tl = cam.WorldToScreen(Vector2(sp.X + contour.minX - 240, sp.Y + contour.maxY + 240))
    local br = cam.WorldToScreen(Vector2(sp.X + contour.maxX + 240, sp.Y + contour.minY - 240))
    if br.X < -60 or tl.X > (vpW + 60) or br.Y < -60 or tl.Y > (vpH + 60) then
        return
    end

    local pts = contour.points
    local n = #pts

    -- 1. Active conformal hull barrier + ambient hex rim shimmer
    if st.active and st.integrity > 0 then
        local rOut, gOut, bOut, rCore, gCore, bCore, flicker, actBoost, hitBoost = getShieldPalette(st, now)
        local breath = 0.82 + 0.18 * math.sin(now * 2.6)
        local boost = math.min(1.0, actBoost + hitBoost)

        local screenPts = {}
        local innerPts = {}
        local cxW = sp.X + contour.cx
        local cyW = sp.Y + contour.cy

        for i = 1, n do
            local wx = sp.X + pts[i].x
            local wy = sp.Y + pts[i].y
            screenPts[i] = cam.WorldToScreen(Vector2(wx, wy))

            -- Slightly inset inner harmonic contour (~16 world px toward center)
            local dx = wx - cxW
            local dy = wy - cyW
            local dl = math.sqrt(dx * dx + dy * dy)
            local inset = (dl > 30.0) and ((dl - 16.0) / dl) or 0.95
            innerPts[i] = cam.WorldToScreen(Vector2(cxW + dx * inset, cyW + dy * inset))
        end

        local outerW = math.max(4.0, 15.0 * zoom)
        local midW   = math.max(2.4, 7.0 * zoom)
        local coreW  = math.max(1.2, 2.3 * zoom)
        local innerW = math.max(1.0, 1.4 * zoom)

        local baseOuterA = clamp(math.floor((42 + 46 * boost) * breath * flicker), 12, 140)
        local baseMidA   = clamp(math.floor((88 + 75 * boost) * breath * flicker), 25, 210)
        local baseCoreA  = clamp(math.floor((165 + 75 * boost) * breath * flicker), 55, 250)

        local colOuter = Color(rOut, gOut, bOut, baseOuterA)
        local colMid   = Color(math.floor((rOut + rCore) * 0.5), math.floor((gOut + gCore) * 0.5), bOut, baseMidA)
        local colCore  = Color(rCore, gCore, bCore, baseCoreA)

        for i = 1, n do
            local j = (i % n) + 1
            local p1 = screenPts[i]
            local p2 = screenPts[j]

            -- Travelling crush-depth / wave-motion shimmer per segment
            local segWave = 0.5 + 0.5 * math.sin(now * (st.crushActive and 7.5 or 3.2) - i * 0.55)
            local segInnerA = clamp(math.floor((36 + 52 * segWave + 55 * boost) * flicker), 14, 185)
            local colInner = Color(rCore, gCore, bCore, segInnerA)

            GUI.DrawLine(sb, p1, p2, colOuter, 0, outerW)
            GUI.DrawLine(sb, p1, p2, colMid, 0, midW)
            GUI.DrawLine(sb, p1, p2, colCore, 0, coreW)
            GUI.DrawLine(sb, innerPts[i], innerPts[j], colInner, 0, innerW)
        end

        -- Ambient Yamato hexagonal facets gently pulsing along the hull envelope
        local hexRad = 34.0
        local hexLineW = math.max(1.0, 1.35 * zoom)
        local spacing = 125.0
        local phaseIdx = 0

        for i = 1, n do
            local j = (i % n) + 1
            local ax, ay = sp.X + pts[i].x, sp.Y + pts[i].y
            local bx, by = sp.X + pts[j].x, sp.Y + pts[j].y
            local ex, ey = bx - ax, by - ay
            local len = math.sqrt(ex * ex + ey * ey)
            local steps = math.max(1, math.floor(len / spacing))
            for k = 0, steps - 1 do
                phaseIdx = phaseIdx + 1
                local u = (k + 0.5) / steps
                local hx = ax + ex * u
                local hy = ay + ey * u

                -- Gentle organic wave shimmer so facets subtly phase in & out along the hull
                local wave = 0.5 + 0.5 * math.sin(now * 2.1 + phaseIdx * 1.17)
                local hexAlpha = math.floor((14 + 48 * wave * wave + 65 * boost) * flicker)
                if st.crushActive then
                    hexAlpha = math.min(185, hexAlpha + math.floor(45 * (0.5 + 0.5 * math.sin(now * 8.0 + phaseIdx))))
                end
                if hexAlpha > 14 then
                    local hCol = Color(
                        math.floor(lerp(rOut, rCore, wave * 0.65)),
                        math.floor(lerp(gOut, gCore, wave * 0.65)),
                        math.floor(lerp(bOut, bCore, wave * 0.65)),
                        clamp(hexAlpha, 0, 220)
                    )
                    drawWorldHex(sb, cam, hx, hy, hexRad, hCol, hexLineW)
                end
            end
        end
    end

    -- 2. Bright expanding hexagonal impact ripples & overload collapse bursts
    if st.ripples ~= nil and #st.ripples > 0 then
        local hexW = math.max(1.2, 2.2 * zoom)
        local ringW = math.max(1.5, 3.0 * zoom)

        for idx = 1, #st.ripples do
            local rip = st.ripples[idx]
            local age = now - rip.startTime
            if age >= 0.0 and age < rip.duration then
                local p = age / rip.duration
                local fade = (1.0 - p) * (1.0 - p)
                local strength = rip.strength or 1.0
                local wx = sp.X + rip.lx
                local wy = sp.Y + rip.ly

                local baseHexR = (rip.isCollapse and 48.0 or 32.0) * (0.85 + 0.25 * strength)
                local waveDist = p * (rip.isCollapse and 5.2 or 3.6)

                -- Honeycomb hexagonal ripple cluster centered at exact impact point
                for h = 1, #HONEYCOMB do
                    local cell = HONEYCOMB[h]
                    local dWave = math.abs(cell.radial - waveDist)
                    local crest = math.max(0.0, 1.0 - dWave / 1.45)
                    local centerGlow = (cell.ring == 0) and (1.0 - p) or 0.0
                    local intensity = math.min(1.0, (crest * 0.95 + centerGlow * 0.8) * fade * strength)

                    if intensity > 0.05 then
                        local cx = wx + cell.ux * baseHexR
                        local cy = wy + cell.uy * baseHexR
                        local col
                        if rip.isCollapse then
                            col = Color(
                                255,
                                math.floor(lerp(75, 225, centerGlow)),
                                math.floor(lerp(25, 160, centerGlow)),
                                clamp(math.floor(245 * intensity), 0, 255)
                            )
                        else
                            -- Iconic Yamato 2199 blazing white-cyan center fading into electric blue hexes
                            local hot = clamp(centerGlow * 1.15 + crest * 0.45, 0.0, 1.0)
                            col = Color(
                                math.floor(lerp(20, 225, hot)),
                                math.floor(lerp(185, 252, hot)),
                                255,
                                clamp(math.floor(245 * intensity), 0, 255)
                            )
                        end
                        drawWorldHex(sb, cam, cx, cy, baseHexR * 0.94, col, hexW * (0.85 + 0.65 * crest))
                    end
                end

                -- Crisp expanding energy shockwave ring
                local ringR = (20.0 + p * (rip.isCollapse and 340.0 or 165.0) * strength)
                local ringA = clamp(math.floor(220 * fade), 0, 240)
                local ringCol = rip.isCollapse
                    and Color(255, 125, 45, ringA)
                    or Color(135, 245, 255, ringA)
                drawWorldRing(sb, cam, wx, wy, ringR, 18, ringCol, ringW)
            end
        end
    end
end

-- Draw compact top-center Wave Motion Shield status bar when the player's sub shield is ON/Overloaded
local function drawShieldStatusPill(sb, st, now, vpW)
    if st == nil or (not st.enabled and not st.overloaded) then return end

    local font = GUIStyle and (GUIStyle.SmallFont or GUIStyle.Font) or nil
    if font == nil then return end

    local boxW = 228
    local boxH = 38
    local x = math.floor((vpW - boxW) * 0.5)
    local y = 14

    local ratio = clamp(st.ratio or 0.0, 0.0, 1.0)
    local pct = math.floor(ratio * 100.0 + 0.5)

    local label = "WAVE MOTION SHIELD"
    local borderCol = Color(40, 215, 255, 210)
    local barCol = Color(45, 225, 255, 235)
    local textCol = Color(185, 245, 255, 245)

    if st.overloaded then
        local pulse = 0.55 + 0.45 * math.sin(now * 8.0)
        label = "WMS OVERLOAD - REBOOT"
        borderCol = Color(255, math.floor(90 * pulse), 40, 225)
        barCol = Color(255, 110, 45, 235)
        textCol = Color(255, 165, 110, 245)
    elseif not st.powered then
        label = "WMS LOW POWER"
        borderCol = Color(245, 185, 55, 220)
        barCol = Color(245, 185, 55, 235)
        textCol = Color(255, 220, 120, 245)
    elseif st.crushActive then
        label = "WMS CRUSH GUARD"
        borderCol = Color(130, 248, 255, 235)
        barCol = Color(120, 245, 255, 245)
        textCol = Color(215, 252, 255, 255)
    elseif ratio < 0.30 then
        borderCol = Color(245, 155, 65, 225)
        barCol = Color(245, 155, 65, 235)
    end

    GUI.DrawRectangle(sb, Rectangle(x, y, boxW, boxH), Color(7, 14, 24, 190), true)
    GUI.DrawRectangle(sb, Rectangle(x, y, boxW, boxH), borderCol, false, 0, 1.5)

    GUI.DrawString(sb, Vector2(x + 8, y + 4), label, textCol, nil, 0, font)
    local pctText = string.format("%d%%", pct)
    GUI.DrawString(sb, Vector2(x + boxW - 38, y + 4), pctText, textCol, nil, 0, font)

    -- Integrity bar + 35% overload recovery marker
    local barX = x + 8
    local barY = y + 23
    local barW = boxW - 16
    local barH = 8
    GUI.DrawRectangle(sb, Rectangle(barX, barY, barW, barH), Color(20, 32, 46, 220), true)
    local fillW = math.floor(barW * ratio + 0.5)
    if fillW > 0 then
        GUI.DrawRectangle(sb, Rectangle(barX, barY, fillW, barH), barCol, true)
    end
    if st.overloaded then
        local threshX = barX + math.floor(barW * 0.35)
        GUI.DrawLine(sb, Vector2(threshX, barY - 2), Vector2(threshX, barY + barH + 2), Color(255, 245, 180, 220), 0, 1.5)
    end
end

-- ==================== CLIENT RENDER PATCH ====================
Hook.Patch(
    "lhs_wms_draw_barrier",
    "Barotrauma.CharacterHUD",
    "Draw",
    function(instance, ptable)
        local sb = ptable and ptable["spriteBatch"]
        local cam = ptable and ptable["cam"]
        if sb == nil or cam == nil then return end
        if WMS.subStates == nil then return end

        local now = Timer.GetTime()
        local vpW = (GameMain and GameMain.GraphicsWidth) or 1920
        local vpH = (GameMain and GameMain.GraphicsHeight) or 1080

        pcall(function()
            for sub, st in pairs(WMS.subStates) do
                if sub ~= nil and not sub.Removed and st ~= nil then
                    if st.active or (st.ripples ~= nil and #st.ripples > 0) then
                        drawSubmarineShield(sb, cam, sub, st, now, vpW, vpH)
                    end
                end
            end

            -- Compact status gauge for the player's current submarine
            local char = ptable["character"] or Character.Controlled
            if char ~= nil and not char.Removed and char.Submarine ~= nil then
                local myState = WMS.subStates[char.Submarine]
                if myState ~= nil then
                    drawShieldStatusPill(sb, myState, now, vpW)
                end
            end
        end)
    end,
    Hook.HookMethodType.Before
)
