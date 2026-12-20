LHS = LHS or {}
LHS.Path = table.pack(...)[1]

-- Shared scripts
dofile(LHS.Path .. "/Lua/Scripts/Shared/LaserAutogunHeat.lua")
dofile(LHS.Path .. "/Lua/Scripts/Shared/FireControlBox.lua")
dofile(LHS.Path .. "/Lua/Scripts/Shared/CiwsBox.lua")
dofile(LHS.Path .. "/Lua/Scripts/Shared/WaveMotionShield.lua")

if SERVER then
    -- Server-only scripts
elseif CLIENT then
    -- Client-only scripts
    dofile(LHS.Path .. "/Lua/Scripts/Client/FireControlDirectorHUD.lua")
    dofile(LHS.Path .. "/Lua/Scripts/Client/WaveMotionShieldVisuals.lua")
end
