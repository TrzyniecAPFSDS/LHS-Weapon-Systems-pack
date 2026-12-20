-- ============================================================================
-- Wave Motion Shield Client Visuals (Yamato 2199 Cyan-Blue Hex Barrier)
-- Ultra-lightweight renderer using pre-rendered glowing cyan hex & honeycomb
-- ripple sprites (1 draw call per hex/ripple) + compact conformal hull barrier.
-- ============================================================================

if not CLIENT then return end

LHS = LHS or {}
LHS.WaveMotionShield = LHS.WaveMotionShield or {}

local WMS = LHS.WaveMotionShield
local TWO_PI = math.pi * 2.0

-- Lazy-loaded glowing Yamato hex & honeycomb ripple sprites
local spritesLoaded = false
local hexSprite = nil
local rippleSprite = nil

-- Precomputed unit hexagon offsets for fallback only
local HEX_COS = {}
local HEX_SIN = {}
for i = 1, 6 do
    local a = (math.pi / 3.0) * (i - 1) + (math.pi / 6.0)
    HEX_COS[i] = math.cos(a)
    HEX_SIN[i] = math.sin(a)
end

local function ensureSprites()
    if spritesLoaded then return end
    spritesLoaded = true
    if LHS.Path == nil then return end
    pcall(function()
        local base = LHS.Path .. "/Assets/Systems/WaveMotionShield/"
        hexSprite = Sprite(base .. "WaveMotionHex.png", Vector2(0.5, 0.5))
        rippleSprite = Sprite(base .. "WaveMotionRipple.png", Vector2(0.5, 0.5))
    end)
end

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function lerp(a, b, t)
    return a + (b - a) * t
end

-- Build ~14-18 cached ambient hex anchor points along a contour ONCE per submarine
local function ensureHexAnchors(contour)
    if contour.hexAnchors ~= nil then return contour.hexAnchors end
    local pts = contour.points
    local n = #pts
    local totalLen = 0.0
    local segLens = {}
    for i = 1, n do
        local j = (i % n) + 1
        local dx = pts[j].x - pts[i].x
        local dy = pts[j].y - pts[i].y
        local l = math.sqrt(dx * dx + dy * dy)
        segLens[i] = l
        totalLen = totalLen + l
    end

    local targetCount = clamp(math.floor(totalLen / 240.0 + 0.5), 10, 18)
    local step = totalLen / math.max(1, targetCount)
    local anchors = {}
    local nextDist = step * 0.5
    local accum = 0.0

    for i = 1, n do
        local j = (i % n) + 1
        local l = segLens[i]
        while nextDist <= (accum + l) and #anchors < targetCount do
            local u = (l > 1e-3) and ((nextDist - accum) / l) or 0.0
            table.insert(anchors, {
                x = pts[i].x + (pts[j].x - pts[i].x) * u,
                y = pts[i].y + (pts[j].y - pts[i].y) * u,
                phase = (#anchors + 1) * 1.13,
            })
            nextDist = nextDist + step
        end
        accum = accum + l
    end

    contour.hexAnchors = anchors
    return anchors
end

-- Minimal fallback hex drawer if Sprite fails to load
local function drawFallbackHex(sb, scX, scY, sr, color, lw)
    if sr < 2.0 then return end
    local prevX = scX + HEX_COS[6] * sr
    local prevY = scY - HEX_SIN[6] * sr
    for i = 1, 6 do
        local nx = scX + HEX_COS[i] * sr
        local ny = scY - HEX_SIN[i] * sr
        GUI.DrawLine(sb, Vector2(prevX, prevY), Vector2(nx, ny), color, 0, lw)
        prevX, prevY = nx, ny
    end
end

local function getShieldPalette(st, now)
    local ratio = clamp(st.ratio or 0.0, 0.0, 1.0)
    local flicker = 1.0
    if not st.powered then
        flicker = 0.55 + 0.45 * math.sin(now * 20.0)
    elseif ratio < 0.28 then
        flicker = 0.68 + 0.32 * math.sin(now * 16.0)
    end

    local rOut, gOut, bOut = 20, 185, 255
    local rCore, gCore, bCore = 175, 248, 255
    if ratio < 0.30 then
        local t = clamp((0.30 - ratio) / 0.30, 0.0, 1.0)
        rOut = math.floor(lerp(20, 245, t))
        gOut = math.floor(lerp(185, 130, t))
        bOut = math.floor(lerp(255, 55, t))
        rCore = math.floor(lerp(175, 255, t))
        gCore = math.floor(lerp(248, 210, t))
        bCore = math.floor(lerp(255, 130, t))
    end

    local boost = 0.0
    if st.activateTime ~= nil and (now - st.activateTime) < 0.85 then
        boost = 1.0 - ((now - st.activateTime) / 0.85)
    end
    if st.lastHitTime ~= nil and (now - st.lastHitTime) < 0.60 then
        boost = math.max(boost, (1.0 - ((now - st.lastHitTime) / 0.60)) * 0.55)
    end

    return rOut, gOut, bOut, rCore, gCore, bCore, flicker, boost
end

local function drawSubmarineShield(sb, cam, sub, st, now, vpW, vpH)
    local contour = st.contour
    if contour == nil or contour.points == nil or #contour.points < 3 then return end

    local sp = sub.Position
    local zoom = cam.Zoom

    -- Viewport cull entire submarine barrier
    local tl = cam.WorldToScreen(Vector2(sp.X + contour.minX - 240, sp.Y + contour.maxY + 240))
    local br = cam.WorldToScreen(Vector2(sp.X + contour.maxX + 240, sp.Y + contour.minY - 240))
    if br.X < -60 or tl.X > (vpW + 60) or br.Y < -60 or tl.Y > (vpH + 60) then
        return
    end

    local pts = contour.points
    local n = #pts

    -- 1. Conformal Yamato hull energy shell (2 crisp passes: soft halo + bright core)
    if st.active and st.integrity > 0 then
        local rOut, gOut, bOut, rCore, gCore, bCore, flicker, boost = getShieldPalette(st, now)
        local breath = 0.84 + 0.16 * math.sin(now * 2.6)
        local crushPulse = st.crushActive and (0.28 * (0.5 + 0.5 * math.sin(now * 8.0))) or 0.0

        local screenPts = {}
        for i = 1, n do
            screenPts[i] = cam.WorldToScreen(Vector2(sp.X + pts[i].x, sp.Y + pts[i].y))
        end

        local haloW = math.max(4.0, 13.0 * zoom)
        local coreW = math.max(1.4, 2.6 * zoom)

        local haloA = clamp(math.floor((58 + 52 * boost + 45 * crushPulse) * breath * flicker), 16, 165)
        local coreA = clamp(math.floor((175 + 70 * boost + 40 * crushPulse) * breath * flicker), 60, 250)

        local colHalo = Color(rOut, gOut, bOut, haloA)
        local colCore = Color(rCore, gCore, bCore, coreA)

        for i = 1, n do
            local j = (i % n) + 1
            local p1 = screenPts[i]
            local p2 = screenPts[j]
            -- Skip edges fully outside screen
            if not ((p1.X < -40 and p2.X < -40) or (p1.X > vpW + 40 and p2.X > vpW + 40)
                or (p1.Y < -40 and p2.Y < -40) or (p1.Y > vpH + 40 and p2.Y > vpH + 40)) then
                GUI.DrawLine(sb, p1, p2, colHalo, 0, haloW)
                GUI.DrawLine(sb, p1, p2, colCore, 0, coreW)
            end
        end

        -- 2. Ambient glowing Yamato hex facets along the rim (1 Sprite.Draw call per visible hex)
        local anchors = ensureHexAnchors(contour)
        local hexScale = 0.72 * zoom
        local hexWaveSpeed = st.crushActive and 6.5 or 2.2
        local tintR = math.floor(lerp(255, rOut, (st.ratio < 0.30) and 0.85 or 0.15))
        local tintG = math.floor(lerp(255, gOut, (st.ratio < 0.30) and 0.85 or 0.15))
        local tintB = math.floor(lerp(255, bOut, (st.ratio < 0.30) and 0.85 or 0.15))

        for i = 1, #anchors do
            local a = anchors[i]
            local wave = 0.5 + 0.5 * math.sin(now * hexWaveSpeed + a.phase)
            local alpha = math.floor((22 + 78 * wave * wave + 85 * boost) * flicker)
            if alpha > 24 then
                local sc = cam.WorldToScreen(Vector2(sp.X + a.x, sp.Y + a.y))
                if sc.X >= -90 and sc.X <= (vpW + 90) and sc.Y >= -90 and sc.Y <= (vpH + 90) then
                    local hCol = Color(tintR, tintG, tintB, clamp(alpha, 0, 225))
                    if hexSprite ~= nil then
                        hexSprite.Draw(sb, sc, hCol, hexSprite.Origin, 0.0, hexScale)
                    else
                        drawFallbackHex(sb, sc.X, sc.Y, 36.0 * zoom, hCol, math.max(1.0, 1.5 * zoom))
                    end
                end
            end
        end
    end

    -- 3. Bright Yamato honeycomb impact ripples & overload collapse bursts (1 Sprite.Draw per ripple!)
    if st.ripples ~= nil and #st.ripples > 0 then
        for i = 1, #st.ripples do
            local rip = st.ripples[i]
            local age = now - rip.startTime
            if age >= 0.0 and age < rip.duration then
                local p = age / rip.duration
                local fade = (1.0 - p) * (1.0 - p)
                local strength = rip.strength or 1.0
                local sc = cam.WorldToScreen(Vector2(sp.X + rip.lx, sp.Y + rip.ly))

                if sc.X >= -280 and sc.X <= (vpW + 280) and sc.Y >= -280 and sc.Y <= (vpH + 280) then
                    local alpha = clamp(math.floor(250 * fade * math.min(1.25, strength)), 0, 255)
                    if alpha > 8 then
                        local rCol = rip.isCollapse
                            and Color(255, 115, 45, alpha)
                            or Color(210, 250, 255, alpha)
                        local scale = (0.45 + p * (rip.isCollapse and 2.15 or 1.15)) * (0.8 + 0.25 * strength) * zoom

                        if rippleSprite ~= nil then
                            rippleSprite.Draw(sb, sc, rCol, rippleSprite.Origin, p * 0.25, scale)
                        else
                            drawFallbackHex(sb, sc.X, sc.Y, (42.0 + p * 110.0) * zoom, rCol, math.max(1.4, 2.5 * zoom))
                        end
                    end
                end
            end
        end
    end
end

-- Compact top-center Wave Motion Shield status bar (only when shield is ON or Overloaded)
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
    GUI.DrawString(sb, Vector2(x + boxW - 38, y + 4), string.format("%d%%", pct), textCol, nil, 0, font)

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

        ensureSprites()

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
