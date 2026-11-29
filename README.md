# XP Bar Enhanced

A World of Warcraft addon that replaces and enhances the default experience bar with richer visuals, quest XP overlays, session statistics, a lifetime history per character, and full color customization.

**Retail and Classic branches** · Vanilla 1.15 · Forever 1.60 · Burning Crusade 2.xx · Wrath 3.xx · Cataclysm 4.xx · Mists 5.xx · Retail 12.xx

## Features

- **Multiple Bar Styles** — None (Blizzard default), Classic, Flat, Vertical, Circular, Minimap Ring, Terminal, Orb, and Ring
- **Quest XP Overlay** — See pending and completed quest XP directly on the bar
- **Session Tracking** — Track XP gained, time played, levels gained, and XP/hour rate
- **Session Breakdown & Rate Window** — Session stats include quest XP vs other XP totals; XP/hour and the time to level are measured over the last 15 minutes, the last hour (default) or the whole session
- **Kills to Level** — How many kills you still need to level, from the average XP of your last kills with rested XP counted, in the tooltip, the Stats window, the LibDataBroker tooltip and optionally under the bar; works in every game language
- **Level Time Without /played** — Time on the current level is counted by the addon from your level-up and kept across reloads and logouts; until it is exact it shows as "1h 12m+". The server is only asked for played time if you turn that on, and its reply stays out of chat
- **Statistics Window & Session Charts** — Detailed breakdown of your leveling progress, with an XP/hour histogram and a quest-vs-other split chart
- **History** — A History tab in the Stats window keeps lifetime figures per character: when you play, XP by source (quests, kills, the rest), rested XP used, quests accepted, turned in and abandoned with their colors, the best-paying quests, the time each level took, and every character with a history; lifetime XP/hour in the minimap and LibDataBroker tooltips
- **Profile System** — Create, rename, delete, and switch between named settings profiles; Blizzard-style dropdown with inline actions and a global shared profile option
- **Bar Size Presets** — Scale the Flat and Vertical bars to Small, Default, Large, or Huge without distorting text or overlays
- **Reputation, Companion, Housing, Honor, and Profession Tracking** — The secondary bar can track watched faction progress (including Delve companion flavor), Housing Favor, Honor (PvP) levels, or a profession's skill
- **Secondary Source Selector** — Choose `Reputation`, `Housing Favor`, `Honor`, or `Profession` as the secondary bar source (with a first/second/auto profession selector)
- **Main Bar at Max Level** — Optionally repurpose the main bar to display the selected secondary source once you reach max level
- **Style-Aware Secondary Bars** — Secondary progress display adapts to the active style (Classic label ticker, Vertical side bar, Circular inner arc, Minimap arc toggle, Terminal single-line phosphor bar, companion Orb, concentric Ring)
- **Color Customization** — Full control over bar and overlay colors, with an optional gradient fill on the Flat, Vertical and Classic bars
- **Minimap Button** — Quick access to options and stats
- **Animations & Celebration** — Smooth fill, flash-on-gain, two-phase level-up animations, and an optional golden-glow level-up celebration
- **Level Progress Notifications** — Announces 25%/50%/75% level progress with the estimated time to ding

### Bar styles

| Style | Description |
| --- | --- |
| **None** | Blizzard's default XP bar only |
| **Classic** | Blizzard-style bar with atlas textures and quest overlays |
| **Flat** | Wide draggable bar with milestone ticks |
| **Vertical** | Vertical bar with animated XP fill |
| **Circular** | Progress ring with configurable size, segments, and scalable center text |
| **Minimap Ring** | XP ring anchored around the minimap with optional button collection |
| **Terminal** | ASCII-style retro bar with phosphor-green progress display |
| **Orb** | Diablo-style filling sphere with glass highlight and metallic rim, plus a companion orb for the secondary source |
| **Ring** | Complete ring or arc drawn with the game's radial fill (Retail 12.1+, Forever), with a concentric secondary ring |

## Commands

| Command | What it does |
| --- | --- |
| `/xpbe options` | Open options panel |
| `/xpbe stats` | Toggle statistics window |
| `/xpbe changelog` | Show the update changelog |
| `/xpbe style <none\|classic\|flat\|vertical\|circular\|minimap_ring\|terminal\|orb\|ring>` | Change bar style |
| `/xpbe profile` | Show current profile and available profiles |
| `/xpbe profile global` | Use global shared settings |
| `/xpbe profile use <name>` | Switch to a named profile |
| `/xpbe profile new <name>` | Create and select a new profile |
| `/xpbe profile rename <new name>` | Rename the active profile |
| `/xpbe profile delete [name]` | Delete a profile |
| `/xpbe reset` | Reset the active profile to its defaults |
| `/xpbe history` | Open or close the Stats window on its History tab |
| `/xpbe resetstats` | Reset statistics |
| `/xpbe resethistory` | Clear the history of this character |
| `/xpbe resetcolors` | Reset colors to defaults |
| `/xpbe help` | Show this help |

`/xpbe` alone shows the same help. Additional slash aliases: `/xpbarenhanced`, `/xpbar`

## Options

Open the options with `/xpbe options` or the minimap button. Settings include:

- **Bar Style** — Choose between all available styles
- **Colors** — Customize XP bar, rested XP, quest XP overlays
- **Display** — Toggle text rows, quest overlays, animations, and minimap button
- **Profiles** — Manage named settings profiles; switch per character or use a shared global profile
- **Secondary Progress Bar** — Enable the secondary bar and choose its source (`Reputation`, `Housing Favor`, `Honor`, or `Profession` — with a first/second/auto profession selector); optionally attach it above the XP bar or position it freely; hide the Delve companion bar when outside a Delve
- **Session Behavior** — Optional reset of session tracking on `/reload`
- **Circular Bar** — Ring size (Small/Medium/Large/Huge), segment count, texture style, optional center text scaling, and optional full-circle secondary arc
- **Minimap Ring** — Ring padding, segment count, segment dimensions, optional minimap button collection, and optional "start minimap arc expanded" behavior for the reputation arc
- **Ring** — Complete ring or arc (arc length and which side it opens on), inner radius, width, fill direction, edge softness, track opacity (and its color, in the Colors tab), optional center text scaling, spark, ticks (4/10/20), rounded ends, and the secondary ring's placement (inside or around), width and spacing
- **Terminal** — Toggle between authentic terminal colors and custom color scheme

## For other addons

- **LibDataBroker Feed** — XP/h and time-to-level datatext for Titan Panel, Bazooka, or ElvUI, with lifetime XP/h in its tooltip

## Known limitations

- The Classic versions include the main XP bar, quest XP overlays, rested XP, session tracking, statistics and the History tab, profiles, colors, minimap access, notifications, LibDataBroker support, and the bar styles Classic, Flat, Vertical, Circular, Minimap Ring, Terminal, and Orb.
- Ring needs the radial fill of Retail 12.1+ and Forever: the other Classic versions don't offer it, and a profile set to Ring shows the Circular style there.
- Housing Favor, Delves and companion tracking, modern renown, modern reputation sources, and Honor as a secondary source need Retail; on Classic they are hidden from the options panel. Profession tracking remains available on Classic.
- The History tab counts from the first time this version runs on each character; world quests and bonus objectives exist on Retail only.

## Credits

This addon was inspired by the WeakAura from Luxthos [https://wago.io/LuxthosExperienceBar] for the flat bar design.

## License

MIT License — See [LICENSE](https://github.com/Ciaanh/XPBarEnhanced/blob/main/LICENSE) for details.
