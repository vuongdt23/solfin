# OSC subtitle appearance controls — design

## Intent
Make selectable text subtitles easier to read during playback, especially when their text blends into the picture. Keep the OSC control bar uncluttered by placing appearance settings in a popup.

## Scope and constraints
- Applies to selectable SRT, WebVTT, and ASS/SSA text tracks. Burned-in captions are pixels in the video and cannot be styled by these controls.
- Changes apply immediately in the current playback and reset to the effective mpv subtitle values loaded at player startup (Solfin bundled settings followed by the user override file) when a new media item starts or playback ends. They are not saved as user preferences.
- Preserve authored ASS/SSA styling by default. Offer an explicit override for users who want Solfin's font, color, size, position, and background settings on ASS; warn that this may change authored placement and effects.
- Keep the existing OSC bar unchanged. Use the existing popup/menu pattern and expose appearance controls only when a supported text subtitle is selected. Keep current track selection behavior.
- Retain the OSC's current automatic upward movement for ordinary text subtitles while controls are visible; do not add an auto-raise toggle. The position control sets the resting position, which the OSC temporarily raises as needed to clear its controls and restores after they hide.
- mpv uses one border style at a time. `background-box` draws a background and retains the configured outline behavior, but replaces the drop shadow; the shadow-offset value becomes box spacing. The first version prioritizes the background box and defers custom outline/shadow controls.

## Proposed experience
Add an `Appearance ›` row to the OSC Subtitles menu. Its submenu contains:
- Contrast presets, including the configured default and a translucent background box.
- Font, text size, and text color.
- Vertical position (raise/lower and reset).
- Background box on/off, background color, and opacity/transparency.
- Reset appearance.

Enabling the background box applies mpv's `background-box` border style, retaining Solfin's configured outline and using the back color for the box. Disabling it restores Solfin's configured outline-and-shadow defaults. Settings should show their current selection and take effect as selected. Use a curated font/color list and discrete size, position, and opacity steps that fit the OSC menu interaction model. A full arbitrary color-entry UI is not part of this design.

## Approaches considered
1. Presets only: simplest, but too limiting for the requested font/size/color/position flexibility.
2. One flat menu with every value: flexible, but crowded and difficult to navigate.
3. Nested Appearance popup with quick presets and grouped controls: selected because it keeps the main OSC uncluttered while retaining useful customization.

## Goals and non-goals
- Goal: live, reversible appearance adjustments for selectable text subtitles, including background-box opacity and position.
- Goal: keep current settings discoverable and provide a one-step reset.
- Non-goal: add custom outline/shadow controls, alter burned-in captions, add OCR/video processing, change tracks, or save global preferences.
- Anti-goal: silently override authored ASS layout or fill the main OSC bar with controls.

## Implementation notes
Use mpv's runtime subtitle properties and the existing Lua OSC popup. Capture the effective subtitle property values once at script startup for Reset and per-item restoration, so user mpv overrides remain respected. Respect track codec/style capabilities; do not claim an appearance control affects a track when mpv cannot apply it without ASS override. Extend `tools/test-mpv-controls.lua` to exercise menu availability, background/color/opacity, font/size/text color/position adjustments, reset behavior, ASS override opt-in, and position handling alongside the OSC's current auto-position behavior.
