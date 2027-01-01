# OSC subtitle dual-pane appearance editor — design

## Intent
Make subtitle appearance tuning faster by keeping track selection visible beside the controls, so a viewer can try settings without repeatedly backing through nested menus.

## Goals
- Opening the Subtitles control shows a track panel on the left and an Appearance panel on the right whenever the window is wide enough.
- The selected supported text track drives the Appearance panel immediately; changing tracks updates the panel without closing it.
- Put presets and the individual controls directly in the Appearance panel. Apply each choice live and keep both panels open.
- Preserve the current text-track/ASS limitations, effective-startup reset behavior, media lifecycle reset behavior, and temporary OSC position lift.
- Keep all controls usable with mouse and keyboard. On narrow windows, use a compact single-column panel switcher instead of squeezing both columns.

## Proposed layout

```text
┌─ Subtitles ───────────┬─ Appearance ──────────────────┐
│ Off                   │ Presets: Default · Dark · …  │
│ RU · subrip           │ Font:      Sans · Inter · …  │
│ ZH · subrip           │ Size:        [−] 36 [+]      │
│ EN · subrip           │ Text color: swatches          │
│ ● VIE · Vietnamese…   │ Position:    [−] 98 [+]      │
│                       │ Box: On · color · opacity     │
└───────────────────────┴──────────────────────────────┘
```

- **Track panel:** retain Off and track rows/current-selection marker. Selecting a track changes it immediately without dismissing the paired panels.
- **Appearance panel:** show compact direct controls rather than nested submenus. Size changes by 2 points, position by 5 points, with existing clamps. Font/text/background colors, opacity, box toggle, and reset remain available inline. The box color/opacity controls are visually disabled while the box is off; enabling the box makes them active.
- With no selected supported text track (including bitmap tracks), show a short explanation instead of editable controls. For ASS/SSA with override off, show the existing warning and an explicit enable action; enabling reveals the editor without closing the panels.
- Narrow-window fallback keeps both functions accessible through a Tracks/Appearance switcher in one panel; it does not restore multi-level navigation.

## Presets
Keep **Default** (restore effective startup values) and **Dark box** (75% black). Add:
- **Soft black:** 50% black box.
- **Solid black:** 90% black box.
- **Warm charcoal:** 75% charcoal box and warm-white text.

Non-default presets update box style/color/opacity and any explicitly named text color; they leave font, size, and position unchanged. All choices preview immediately and are not persisted between media items.

## Approaches
1. **Inline paired editor (selected):** both panels stay open and controls are directly adjustable. This matches the screenshot and avoids repeated navigation; it uses more vertical space and needs a narrow-window fallback.
2. **Paired panels with nested setting pages:** less dense, but still makes users leave and re-enter a setting to compare values. It does not address the navigation complaint as directly.

## Non-goals and constraints
- Do not alter burned-in captions, add arbitrary color entry, custom outline/shadow controls, OCR, or persistent preferences.
- Preserve authored ASS styling unless the viewer explicitly enables the override.
- Keep the OSC bar unchanged; this is a popup/editor change.
- Preserve existing selection behavior for audio, speed, and other menus.

## Builder calls
- Use one dual-panel menu state while the subtitle popup is open; track selection updates the right panel rather than dismissing it.
- Put presets first, then font, size, text color, position, and background controls; allow the Appearance panel to scroll if needed.
- Retain the existing key navigation model with a clear active panel/focus indication; Escape closes the paired popup.
