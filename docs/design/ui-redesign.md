# MuzicBox UI redesign — "Console" theme

Status: **proposal, not implemented.** No Swift source was changed. Mockups:

- Canvas (all 16 boards, private to the owner): <https://claude.ai/artifact/K2d2VM1DxDQ62jkpvgXGr5>
- PNG exports of the same boards: [ui-redesign/](ui-redesign/) (`01-…` to `16-…`)
- CSS used by the mockups, as a token/measurement reference: [ui-redesign/mockup-kit.css](ui-redesign/mockup-kit.css)

The mockups are static HTML. Fonts in them (Barlow Condensed, IBM Plex Mono) are stand-ins for the
system fonts the app would use (see Typography).

## Decisions taken with the user

| Question | Decision |
|---|---|
| Visual direction | Dark studio look, then refined to an **audio-engineer / console language** rather than a generic rounded "app" look |
| Layout | **May be reorganised** |
| Light theme | **Dark only**; tokens are named so a light set can be added later |
| Deliverable | **Design only**; SwiftUI work starts after approval |

## What is wrong today

1. Fourteen page tabs in one row, each with its own colour, mix three different things: pages of the
   selected channel, bus pages, and system pages (SETUP, PRESET, DEBUG).
2. Empty channels take the same width as used ones. With two sources, six dimmed strips fill 60 % of
   the console.
3. At launch everything is muted, so the window opens as a wall of red keys, including on channels
   that have no source.
4. The global safety keys (MUTE ALL, PANIC) sit inside the MAIN strip, next to two more red keys, and
   SUB OUT mute exists twice (MAIN strip and SUB strip).
5. Labels go down to 7–8 pt. Red means MAIN, mute, clip and error at once; orange means FX, preamp
   and warning; yellow means mic, solo and meter.

## Layout

Three zones, top to bottom. The console is always visible; no page ever covers the faders.

### 1. Top bar (52 pt) — transport, safety, scene, health

Left to right:

- Traffic lights inside the bar (hidden title bar), wordmark.
- **START / STOP**, **MIC ON / MIC OFF**.
- Engine state light: `ĐÃ DỪNG` · `ĐANG MỞ…` · `MUTED` · `ON AIR` · `LỖI`.
- **MUTE ALL (Space)** and **PANIC (Esc)**. They move here from the MAIN strip, so they are in the
  same place on every page and match the menu-bar panel (MIC · MUTE ALL · PANIC, same order).
- Scene picker, `đã sửa` marker, `Lưu…`.
- Health: `TRỄ`, `CPU` (number + bar), `DROP`, `IN → OUT` route. Clicking health opens Chẩn đoán;
  clicking the route opens Thiết lập.
- Remote indicator, Thiết lập, minimise to menu bar.

Narrow tiers keep the current rule: route first, then SR/BUF, then captions drop out. MUTE ALL,
PANIC, START and MIC never drop out.

### 2. Editor ("màn hình", 320 pt default, resizable and collapsible as today)

- **Context selector** replaces the tab row: `KÊNH · FX · MON · SUB · MAIN`. Clicking a strip also
  selects its context.
- In the channel context, chips `1…8` pick the channel (underlined in the source colour).
- **Signal-chain bar**: the blocks of the current context in signal order. Each block has its bypass
  LED, a one-line readout and opens its page. It replaces the page tabs and the "signal flow" help
  text, and makes bypass available without opening a page.
  - Channel: `NGUỒN › HPF › GATE › PRE COMP › CHỐNG HÚ › TUNE › EQ › COMP › FADER`
  - FX: `FX SEND › DELAY › REVERB › RETURN › MAIN`
  - MON: `MON SEND › PFL › MON MASTER › THIẾT BỊ`
  - SUB: `MAIN › SUBSONIC › X-OVER › EQ › Ø · DELAY › LEVEL › THIẾT BỊ`
  - MAIN: `KÊNH + FX › MAIN EQ › LIMITER › MASTER › LOA`
- System pages leave the tab row: **THIẾT LẬP** (tabs `Thiết bị & kết nối`, `Chẩn đoán`) from the
  top-bar button, **SCENE** from `Lưu…` / the scene picker. They show in the editor zone with a
  `Về mixer` key.

### 3. Console

- **Channel bank**: channels with a source are full strips (112–176 pt). Channels without a source
  collapse to a narrow `+ Chọn nguồn` slot (52–96 pt) that opens the source menu.
- **Masters** pinned right: FX, MON, SUB (104 pt), MAIN (140 pt).
- Strip, top to bottom: scribble (solid colour: number + name, `PFL` / `CLIP` tag) → source menu →
  GAIN · PAN/BAL · Ø / MAIN → input meter → processing keys (HPF GATE EQ / COMP FB TUNE) → MON · SUB ·
  FX sends with PRE → MUTE · SOLO → EQ column (EQ key + LO/LM/HM/HI gain knobs) beside fader and
  output meter → level readout (LCD) + GR → status line.
- The per-strip EDIT keys go away: clicking the scribble selects the strip's context.
- MAIN strip keeps MAIN OUT mute, MAIN EQ / LIMIT keys, limiter GR, the master fader, L/R meters and
  the large readout. SUB OUT mute lives only on the SUB strip.

Density tiers (`full / medium / compact`) and the console scaling rules in `Layout.swift` stay.

## Visual system

### Principles

- **A faceplate, not cards.** Graphite panels with black hairline edges and a 1 px top highlight.
  Corner radius 2–4 pt. No soft shadows, no pill badges, no tinted translucent fills.
- **Colour is a code, like on a console.** Each processing block and bus has one pigment, used for its
  knob ring, lit key, chain LED and graph curve. Sources colour the scribble strip.
- **Red, yellow and green are reserved.** Red = mute, clip, error. Yellow = solo/PFL. Green = running
  and meter. Nothing else uses them (MAIN is off-white, not red).
- **Readouts look like readouts.** Levels sit in amber LCD windows; meters are LED segments.

### Colour tokens (dark)

| Token | Hex | Use |
|---|---|---|
| `bg` | `#0F0F10` | window |
| `s1` | `#1B1B1C` | strips, editor panel |
| `s2` | `#242425` | cards, selected strip, editor header |
| `s3` | `#2F2F31` | keys (off), selected chain block |
| `s4` | `#3F3F42` | key highlight, dashed outlines |
| `well` | `#050505` | graphs, menus, slots, meter background |
| `edge` | `#000000` | 1 px outline of every panel and key |
| `t1` | `#EAE7E0` | primary text, pointer lines |
| `t2` | `#B0ACA3` | secondary text, key captions (off) |
| `t3` | `#9C9890` | silk-screen labels (≥ 4.5:1 on `s1`–`s3`) |
| `dis` | `#5E5B56` | disabled |
| `lcd` | `#F5A623` on `#150E03` | level readouts, default accent, selected scene |

Section code:

| Token | Hex | Blocks |
|---|---|---|
| `in` | `#E8C547` | mic/interface scribble, GAIN, MIC ON |
| `app` | `#D77BBE` | app-source scribble |
| `flt` | `#4FB7C4` | HPF, GATE |
| `dyn` | `#E8893A` | PRE COMP, COMP, LIMITER, GR meters |
| `fb` | `#D9D5CC` | CHỐNG HÚ |
| `tune` | `#A98BE8` | TUNE |
| `eq` | `#5FBF6A` | EQ, MAIN EQ |
| `mon` | `#5B9BE6` | MON bus and sends |
| `sub` | `#A9C24F` | SUB bus and sends |
| `fx` | `#3FC1A8` | FX bus and sends, DELAY, REVERB |
| `main` | `#E6E3DC` | MAIN scribble and fader |

Status:

| Token | Hex | Use |
|---|---|---|
| `mute` | `#E8382C` | MUTE lit, MUTED, clip LED, error |
| `solo` | `#F2C230` | SOLO lit, PFL |
| `warn` | `#F28C28` | warnings, `đã sửa`, feedback notches |
| `ok` | `#39C25A` | START, ON AIR, meter low range |
| `mid` | `#F0B429` | meter −12…−3 dBFS |

Text on a lit key is near-black (`#151515`), never white.

### Typography

| Role | Mockup | In the app |
|---|---|---|
| Labels, keys, scribble | Barlow Condensed 600–700, upper case, +0.06–0.12 em | SF Pro with `.fontWidth(.condensed)` |
| Values, readouts | IBM Plex Mono 500 | SF Mono / `.monospaced()` |
| Help text | Barlow 400 | SF Pro Text |

Both app faces ship with macOS, so no font files and no third-party code are needed.

Sizes (pt): section title 15 · scribble 16 · key 13 (small 12) · key-cap 10 · label 10 · value 11
(small 10) · master readout 19 · help 11. **Minimum 9 pt** (fader scale only); today's 7–8 pt labels
go away.

### Spacing and shape

4 pt grid: 2 · 4 · 8 · 12 · 16 · 24. Strip padding 7, strip gap 4, editor padding 12. Radius: keys and
panels 3, small keys / menus / LCD 2, editor 4. Every panel and key has a 1 px black edge.

### Controls

| Control | Spec |
|---|---|
| Knob | 270° ring (3 pt) in the section colour on a `#48484B` track; bipolar ranges fill from the centre. Black domed cap, white pointer. Sizes 22 / 28 / 36 / 44. At default or send off: grey ring. Disabled: 40 % opacity. |
| Fader | Black 4 pt slot, printed scale on the left (unity mark emphasised), ridged cap 26 × 36 with a centre stripe in the strip's scribble colour. MAIN: 32 × 40 cap, 0 dB at the top. |
| Meter | LED segments (4 pt + 1 pt gap). Green to −12 dBFS, amber −12…−3, red above. Unlit segments stay faintly visible. Clip: red outline and glow, held 2 s. |
| GR meter | Same segments, `dyn` orange, filling from the right. |
| Key (large) | 28 pt, moulded gradient, black edge. Lit = solid colour with dark text and a slight glow. |
| Key (small) | 16 pt (14 for PRE). Off = `s3`. Lit = solid section colour. Locked = disabled text. |
| MUTE / SOLO | 24 pt, lit solid red / solid yellow. |
| Switch | Slide switch, 30 × 16; lit thumb in the section colour. |
| Segmented | Recessed well, lit segment in the section colour. |
| Menu | Recessed black window, mono text, chevron. |
| LCD | Amber mono on `#150E03`, inset shadow; red text on dark red when the strip is muted. |
| State light | Rectangular, LED dot + text, on black. |

## States

| State | Appearance |
|---|---|
| No source | Collapsed `+ Chọn nguồn` slot. No MUTE key shown, so nothing red. |
| Stopped | Full strip, meters dark, status `Bấm START`. |
| Running | Meters live; status line empty. |
| Waiting for the app | Status `Đang chờ…`. |
| Selected | White 1 px outline, `s2` background; its number chip is lit in the editor. |
| Muted | MUTE lit red, fader stripe red, LCD red, output meter dark. **Input meter keeps showing signal in grey**, so "signal present but muted" is visible (the input meter is pre-mute in `mixer.c`). |
| Solo | SOLO lit yellow, `PFL` tag on the scribble, MON strip shows `PFL · n`. |
| Clipping | Meter outlined red, `CLIP` tag on the scribble for 2 s; click clears. |
| MIC OFF | Scribble desaturated, controls at 45 %, status `MIC OFF` in orange. |
| Block bypassed | Chain LED dark, small key off, its knobs grey. |
| Limit reached (CHỐNG HÚ / TUNE on 2 channels) | Key shows the locked style; tooltip explains. |
| MUTE ALL on | State light `MUTED`, the key reads `MUTED ALL` lit red, MAIN scribble carries a `MUTED` tag, MAIN LCD red, status `Space để mở tiếng`. |
| Start-up | The above, plus MAIN OUT and SUB muted. Only channels with a source add red keys. |
| Engine error | State light `LỖI` (solid red) and a red banner under the top bar with the message and a `THIẾT LẬP` key. |
| Warnings | Orange banner (mic permission, output device with its own inputs). |

## Screens and the views they map to

| Board | Screen | Existing view |
|---|---|---|
| 01 | Start-up, channel EQ | `MixerView`, `TopBar`, `ScreenView`, `EQPage` / `PEQEditor`, `ConsoleRow` |
| 02 | Live, CHỐNG HÚ | `FeedbackView`, `SpectrumView`, `NotchList` |
| 03 | Live, TUNE | `TunePage`, `CentsNeedle` |
| 04 | HPF / GATE (+ new ĐẦU VÀO card: gain, Ø, input level) | `InputPage` |
| 05 | PRE COMP | `PreampPage` |
| 06 | COMP | `CompPage`, `TransferCurve`, `GRColumn` |
| 07 | FX bus | `FXPage`, `SendGrid` |
| 08 | MON bus | `MonitorPage`, `SendGrid` |
| 09 | SUB | `SubPage` |
| 10 | MAIN EQ | `MainEQPage` / `PEQEditor` |
| 11 | MAIN limiter | `MainPage` |
| 12 | THIẾT LẬP | `SetupPage`, `RoutingView`, `SessionInfoView`, `RemotePanel` |
| 13 | SCENE | `PresetPage`, `PresetBar` |
| 14 | Chẩn đoán | `DebugView` |
| 15 | Menu-bar panel, volume HUD, banners, web remote | `QuickMixerView`, `HUDView`, `PermissionBanner`, `RemotePage` |
| 16 | Design system: colour, type, controls, strip states | `Console`, `Controls.swift`, `MeterLayers.swift` |

Page content (parameters, ranges, help text) is unchanged except where listed below.

## What would change in the code

No engine, DSP, preset or remote-protocol change. Everything is in `Sources/MuzicBox/UI` and
`Sources/MuzicBox/Remote/RemotePage.swift`.

1. **Tokens** — `Controls.swift`: replace the `Console` palette with the tokens above (surfaces, text,
   section code, status, LCD); add font helpers (condensed label, mono value). Remove ad-hoc
   `.red / .orange / .yellow / .green` literals across the views in favour of status tokens.
2. **Controls** — `Controls.swift`: restyle `Knob`, `MiniKnob`, `Fader`, `LitButton`, `TinyToggle`,
   `StripPanel`, `Scribble`; add `LCDReadout`, `StateLight`, `SlideSwitch`, `SegmentedKeys`,
   `ConsoleMenu` (styled `Menu` label). `MeterLayers.swift`: segment mask, new thresholds
   (−12 / −3 dBFS), clip outline with 2 s hold, grey "ghost" mode.
3. **Top bar** — `MixerView.swift`: hidden title bar in `MuzicBoxApp.swift`; add MUTE ALL / PANIC and
   the state light; move device names into one route readout; health cluster opens Chẩn đoán.
   `TopBarTier` keeps its breakpoints with the new drop-out order.
4. **Editor navigation** — `MixerView.swift` / `ScreenView.swift`: add a `MixerContext`
   (`channel, fx, monitor, sub, main, system`) derived from `MixerPage`; replace the tab row with the
   context selector, channel chips and a `SignalChainBar` (blocks = name, bypass binding, readout,
   target page). `MixerPage` stays, so `AppModel.page`, `select(_:page:)` and snapshots keep working.
   `setup` and `debug` become two tabs of THIẾT LẬP; `presets` becomes SCENE.
5. **Console** — `Strips.swift`: collapsed slot for channels whose source is off; scribble as a solid
   block; LCD readout; grey input meter when muted; `PFL` / `CLIP` tags; remove EDIT keys; MAIN strip
   loses MUTE ALL, PANIC and SUB OUT. `Layout.swift`: width split between full strips and collapsed
   slots (52–96 pt), everything else unchanged.
6. **Pages** — `ScreenView.swift`, `FeedbackView.swift`, `Shared.swift`, `PresetBar.swift`,
   `RemotePanel.swift`: restyle with the new controls. Layout changes: PEQ band table beside the graph
   (instead of cards under it); `InputPage` gains the ĐẦU VÀO card; feedback parameters use the
   console slider; system `Picker` / `Toggle` / `GroupBox` are replaced by the console controls (this
   also fixes the snapshot placeholders `ImageRenderer` draws for AppKit-backed controls).
7. **Satellites** — `MenuBar.swift`, `MediaKeys.swift` (`HUDView`), `PermissionBanner`: same tokens and
   keys. `RemotePage.swift`: the CSS variables and control styles of the embedded page follow the same
   tokens; structure and protocol stay.
8. **New user-visible strings (Vietnamese)** — `Chọn nguồn` (slot), `Về mixer`,
   `Thiết bị & kết nối`, `Chẩn đoán`, `ĐẦU VÀO`, `Mức vào (sau gain)`, `Space để mở tiếng`,
   `Ring out (học)`, context names `KÊNH`, `THIẾT LẬP`, `SCENE`. Existing strings are kept.
9. **Docs and snapshots** — `docs/DEVELOPMENT.md` "8-channel mixer UI" section; `Snapshot.swift` page list.

Suggested order: 1 → 2 (visible everywhere, no behaviour change) → 5 → 3 → 4 → 6 → 7.

## Open points

- `ON AIR` is green here because red is reserved for mute and clip. A red on-air light is the
  broadcast convention; say so if you prefer it.
- The strip EQ column is one column of four knobs (LO, LM, HM, HI) with values. Band captions are
  two letters; full names stay in tooltips.
- Clip hold time (2 s) and the −12 / −3 dBFS meter thresholds are proposals.
