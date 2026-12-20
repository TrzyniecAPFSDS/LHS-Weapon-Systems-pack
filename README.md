# LHS Weapon Systems pack

Personal Barotrauma weapon systems and submarine electronics pack from TrzyniecAPFSDS's brilliant imagination.

## Requirements

- **Barotrauma** (base game)
- **[Lua For Barotrauma](https://steamcommunity.com/sharedfiles/filedetails/?id=2559634234)** — Required for the **Turret Fire Control Computer** triangulation system and active thermal overheat lockout on the **Crimson Laser CIWS**. *(Pure XML weapons still load and function without Lua.)*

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

### Turret Fire Control Computer (`lhs_firecontrolbox`)
A wall-mountable electrical triangulation computer that lets **1 Periscope** control and dynamically converge **up to 4 turrets** directly onto the gunner's live cursor position—no manual coordinate setup or vanilla math-component walls required.

- **Dynamic Cursor Triangulation:** Automatically reads each wired turret's live world position and computes individual converging angles to the player's cursor (Singleplayer direct + Multiplayer 25 Hz client-to-server cursor sync).
- **Automatic Camera Focus:** Automatically routes the Periscope's `FocusTarget` to Turret 1 when wired exclusively through the box (also compatible with direct Periscope → Turret 1 + Box wiring).
- **Smart Arc Safety:** Per-turret trigger outputs (`turret1..4_trigger`) automatically hold fire on any turret whose rotation limits prevent it from reaching the cursor. A shared `trigger_out` bypass pin is also provided.
- **Bot / Signal Fallback:** Falls back to projecting along `position_in` at `20m` (configurable via `range_in`) when no human cursor is active, and outputs live target range in meters on `range_out`.

#### Quick Wiring Guide
1. `Periscope.position_out` → `FireControlBox.position_in`
2. `Periscope.trigger_out` → `FireControlBox.trigger_in`
3. For each turret (`1`–`4`):
   - `FireControlBox.turretN_pos` → `TurretN.position_in`
   - `FireControlBox.turretN_trigger` → `TurretN.trigger_in` *(or use `trigger_out` to ignore arc limits)*
4. *(Optional)* Wire a Memory component to `range_in` (meters) for bot fallback convergence, or a Text Display to `range_out` for a live rangefinder.

---

## Project Structure

```text
LHS Weapon Systems pack/
├── filelist.xml
├── README.md
├── Assets/
│   ├── Systems/FireControlBox/
│   └── Weapons/
│       ├── GrenadeLauncher/
│       └── LaserAutogun/
├── Items/
│   ├── Systems/FireControlBox.xml
│   └── Weapons/
│       ├── GrenadeLauncher.xml
│       └── LaserAutogun.xml
├── Lua/
│   ├── Autorun/init.lua
│   └── Scripts/Shared/
│       ├── FireControlBox.lua
│       └── LaserAutogunHeat.lua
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
