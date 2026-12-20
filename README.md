# LHS Weapon Systems pack

Personal Barotrauma weapon systems and submarine electronics pack from TrzyniecAPFSDS's brilliant imagination.

## Requirements

- **Barotrauma** (base game)
- **[Lua For Barotrauma](https://steamcommunity.com/sharedfiles/filedetails/?id=2559634234)** — Required for the **Turret Fire Control Computer**, **CIWS Point-Defense Computer**, and active thermal overheat lockout on the **Crimson Laser CIWS**. *(Pure XML weapons still load and function without Lua.)*

---

## Included Weapons

### 1. Automatic Grenade Launcher (`lhs_grenadelauncher`)
A small-hardpoint (`basicturret`), box-fed **350 RPM** automatic grenade launcher inspired by Mk 19 / AGS launchers, firing lobbed ballistic grenades with visible gravity drop, color-coded smoke trails, and glowing tracer lights.

- **Loader:** `lhs_grenadelauncherloader` — Holds 1 ammunition box (`capacity="1"`) with 6 live charge/ammo LEDs.
- **Ammunition Boxes (50 rounds each, craftable & recyclable, fits vanilla ammo shelves):**
  | Ammo Box | Identifier | Role |
  | --- | --- | --- |
  | **HE** | `lhs_grenadeammobox_he` | Wide-radius high-explosive blast for general anti-creature and hull damage. |
  | **HEAT** | `lhs_grenadeammobox_heat` | Faster, flatter-arc shaped-charge anti-armor round (`0.85` penetration) with burn damage. |
  | **Physicorium** | `lhs_grenadeammobox_physicorium` | Heavy high-impact, high-penetration physicorium grenade with shock blast. |
  | **Cluster** | `lhs_grenadeammobox_cluster` | Splits mid-arc into 6 tumbling explosive submunitions to saturate an area. |
  | **Proximity-Fuzed Frag** | `lhs_grenadeammobox_proxfrag` | Embedded motion sensor airbursts near creatures in a 360° cloud of 12 frag shrapnel pieces. |
  | **Beehive** | `lhs_grenadeammobox_beehive` | Point-defense canister round immediately unleashing a tight forward cone of 12 fast flechettes. |

### 2. Crimson Laser CIWS (`lhs_laserautogun`)
A small-hardpoint (`basicturret`), rapid-slewing single-barrel **~522 RPM** close-in weapon system designed for dramatic WWII AA-style tracer streams and point defense against fast swarms.

- **Power-Only Operation:** Requires no expendable ammunition—draws directly from submarine supercapacitors (`95` power/shot) and manages heat through its reusable, self-cooling **Crimson Laser Capacitor Core** (`lhs_lasercore_crimson`) housed in the **Laser CIWS Capacitor Bay** (`lhs_laserautogunloader`).
- **Thermal Management (`LaserAutogunHeat.lua`):** Sustained firing drains thermal headroom (displayed on the bay's 6 LEDs). Passive cooling restores headroom automatically; with Lua enabled, hitting overheat (`<= 3%`) triggers steam venting and locks out firing until cooled back to `35%`.
- **Ballistics & Visuals:** Wide `6.0` AA spread, zero-gravity high-velocity bolts (~95 m/s, ~95m close-in range), and full-bright emissive glowing crimson bolts with additive dynamic lighting.

---

## Included Systems

### Optical Fire Control Director (`lhs_fcsdirector`) & Fire Control Computer (`lhs_firecontrolbox`)
A dedicated exterior 360° naval optical/radar gun director (`lhs_fcsdirector`, mounted on the hull like a Searchlight/Camera) that lets **1 Periscope** natively view the ocean with a panoramic `950` offset + targeting spotlight and dynamically converge **up to 4 turrets** directly onto the gunner's live cursor position—with zero `"No signal"` issues and no vanilla math-component walls.

- **Native Periscope View, HUD & 360° Aiming:** Uses Barotrauma's native `focusonselected="true"` searchlight-style director mechanics (`powerconsumption="0"`, dry-fire muted via Lua) so your Periscope gets instant camera zoom, free cursor movement, a toggleable spotlight beam, and a live bottom-center HUD (`FireControlDirectorHUD.lua`) displaying target range, firing-arc lock status, battery/supercapacitor charge, and remaining ammo/core headroom for every wired turret (`T1`–`T4`).
- **Dynamic Cursor Triangulation:** Automatically reads each wired turret's live world position and computes individual converging angles to the player's cursor (Singleplayer direct + Multiplayer 25 Hz client-to-server cursor sync).
- **Smart Arc Safety:** Per-turret trigger outputs (`turret1..4_trigger`) automatically hold fire on any turret whose rotation limits prevent it from reaching the cursor. A shared `trigger_out` bypass pin is also provided.
- **Bot / Signal Fallback:** Falls back to projecting along `position_in` at `20m` (configurable via `range_in`) when no human cursor is active, and outputs live target range in meters on `range_out`.

#### Quick Wiring Guide (Optical Fire Control Director)
1. Mount `lhs_fcsdirector` on the exterior hull (e.g., conning tower / spine).
2. `Periscope.position_out` → `Director.position_in`
3. `Periscope.trigger_out` → `Director.trigger_in`
4. For each turret (`1`–`4`):
   - `Director.turretN_pos` → `TurretN.position_in`
   - `Director.turretN_trigger` → `TurretN.trigger_in` *(or use `trigger_out` to ignore arc limits)*
5. *(Optional)* Wire a Button/Switch to `toggle_light`/`set_light`, a Memory component to `range_in` (meters) for bot fallback convergence, or a Text Display to `range_out` for a live rangefinder.

### CIWS Point-Defense Computer (`lhs_ciwsbox`)
An automated point-defense radar box that tracks, leads, and intercepts incoming heavy ordnance—forcing early mid-air detonation—and engages close-range monsters when clear. Can be wired standalone or inline between a Periscope / Fire Control Computer and a turret.

- **Target Priority:**
  1. **Incoming Heavy Munitions (40m radar range):** Railgun shells, nuclear shells, torpedoes, depth charges, grenades, flak/mortar shells, and large creature projectiles (ignores small coilgun/chaingun/laser bolts and friendly fire).
  2. **Close-Range Monsters (24m range):** Hostile creatures and enemy personnel within the turret's firing arc and clear line-of-sight when no munitions are incoming.
- **Continuous Mid-Air Force-Detonation (`CiwsBox.lua`):** Runs a 60 Hz segment-to-segment intercept check between CIWS turret shots and incoming ordnance (preventing high-speed tunneling) and triggers the intercepted munition's actual payload/explosion early mid-air.
- **On/Off & Manual Pass-Through:** Toggle directly via the box UI switch, a wired Lever (`set_state`), or a Button (`toggle_state`). Passes manual `position_in` / `trigger_in` through whenever turned OFF or idle.

#### Quick Wiring Guide
1. `CiwsBox.position_out` → `Turret.position_in`
2. `CiwsBox.trigger_out` → `Turret.trigger_in`
3. *(Optional On/Off)* Wire a Switch/Lever to `set_state` or a Button to `toggle_state` (or click the box UI directly).
4. *(Optional Manual Pass-Through)* Wire `Periscope` (or `FireControlBox`) `position_out` / `trigger_out` into `CiwsBox.position_in` / `trigger_in`.
5. *(Optional Indicators)* Wire `state_out` (armed) or `threat_out` (engaging) to alarm/status lights.

---

## Project Structure

```text
LHS Weapon Systems pack/
├── filelist.xml
├── README.md
├── Assets/
│   ├── Systems/
│   │   ├── CiwsBox/
│   │   ├── FireControlBox/
│   │   └── FireControlDirector/
│   └── Weapons/
│       ├── GrenadeLauncher/
│       └── LaserAutogun/
├── Items/
│   ├── Systems/
│   │   ├── CiwsBox.xml
│   │   ├── FireControlBox.xml
│   │   └── FireControlDirector.xml
│   └── Weapons/
│       ├── GrenadeLauncher.xml
│       └── LaserAutogun.xml
├── Lua/
│   ├── Autorun/init.lua
│   └── Scripts/
│       ├── Client/
│       │   └── FireControlDirectorHUD.lua
│       └── Shared/
│           ├── CiwsBox.lua
│           ├── FireControlBox.lua
│           └── LaserAutogunHeat.lua
├── CSharp/
│   ├── Client/
│   ├── Server/
│   └── Shared/
└── Text/
    └── English.xml
```

## Installation (Local Mod)

1. Place this folder inside `<Barotrauma>/LocalMods/LHS Weapon Systems pack/`.
2. Enable **LHS Weapon Systems pack** (and **Lua For Barotrauma**) in the Barotrauma Mods menu.
