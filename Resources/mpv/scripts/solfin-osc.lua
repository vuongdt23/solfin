-- solfin-osc.lua — bespoke on-screen controller for the solfin Jellyfin client.
--
-- Pointer-first, web/VLC-like OSC written from scratch for mpv. This replaces the
-- vendored ModernZ script. mpv.conf sets `osc=no` so this script owns all on-screen
-- drawing. Seek previews use Solfin's patched thumbfast worker.
--
-- Coordinate system
-- -----------------
-- We use a 720-unit reference canvas so controls scale proportionally with the
-- output height, including 4K and Retina backing resolutions. Compact spacing is
-- independent of that scale. Real pixel <-> virtual conversions go through scale.
--
-- Licensed under LGPLv2.1 (consistent with mpv's osc.lua lineage).

local assdraw = require "mp.assdraw"
local msg      = require "mp.msg"
local opt      = require "mp.options"
local utils    = require "mp.utils"

mp.set_property("osc", "no")

--------------------------------------------------------------------------------
-- User options (override in script-opts/solfin-osc.conf)
--------------------------------------------------------------------------------

local user_opts = {
    accent_color      = "#FF4F0F", -- solar orange, matches the SwiftUI app tint
    solar_gold_color  = "#FFAD29", -- warm highlight for the Solfin sun motif
    solar_red_color   = "#F2140F", -- hot inner accent for the Solfin sun motif
    logo_path         = "",        -- optional raw BGRA Jellyfin logo rendered in the top bar
    logo_width        = 0,         -- source pixel width for logo_path
    logo_height       = 0,         -- source pixel height for logo_path
    logo_overlay_id   = 43,        -- mpv overlay id reserved for the title logo
    hidetimeout       = 1800,      -- ms of pointer stillness before the OSC hides
    fadeduration      = 200,       -- ms fade in/out
    seek_precise      = true,      -- exact seeks from the seekbar (accurate, slower)
    jump_amount       = 10,        -- seconds for the skip-back / skip-forward buttons
}

--------------------------------------------------------------------------------
-- Design system (virtual units; mirrors Sources/App/DesignSystem.swift intent)
--------------------------------------------------------------------------------

local DS = {
    playresy      = 720,        -- virtual canvas height
    bar_height    = 70,         -- bottom control bar height
    bar_pad_x     = 20,         -- horizontal padding inside the bar
    seek_height   = 3,          -- seekbar track thickness
    seek_handle_r = 4,          -- seek handle radius
    row_gap       = 7,          -- gap between seekbar row and button row
    btn_size      = 32,         -- clickable button box (square)
    icon_size     = 20,         -- visual size independent of generous hit targets
    btn_gap       = 6,         -- gap between buttons
    time_size     = 13,         -- timecode font size
    control_size  = 13,         -- compact text-control font size
    now_title_size = 12,        -- small media title above the progress bar
    title_size    = 24,         -- top-bar title font size
    corner_r      = 3,          -- rounded-rect radius for the seekbar
    scrim_alpha   = 0x60,       -- bottom gradient scrim opacity (00=opaque)
    top_alpha     = 0x78,       -- top gradient scrim opacity
    track_alpha   = 0x40,       -- seekbar background track opacity
    buffer_alpha  = 0x74,       -- buffered range tint opacity
    buffer_hi_alpha = 0xA8,     -- buffered range inner highlight opacity
    top_height    = 68,         -- top bar height
    vol_slider_w  = 60,         -- compact volume slider width (shown on hover)
    font          = "Inter",    -- bundled UI font (Resources/mpv/fonts/Inter.ttf)
}

--------------------------------------------------------------------------------
-- Color helpers  (ASS uses &HBBGGRR& / alpha &HAA& where 00 = opaque)
--------------------------------------------------------------------------------

-- "#RRGGBB" -> "BBGGRR" for use inside \1c&H...&
local function hex_to_ass(hex)
    local r, g, b = hex:match("^#(%x%x)(%x%x)(%x%x)$")
    if not r then return "FFFFFF" end
    return b .. g .. r
end

local COL = {}
local function rebuild_colors()
    COL.accent = hex_to_ass(user_opts.accent_color)
    COL.gold   = hex_to_ass(user_opts.solar_gold_color)
    COL.red    = hex_to_ass(user_opts.solar_red_color)
    COL.white  = "FFFFFF"
    COL.track  = "FFFFFF"
    COL.black  = "000000"
end
rebuild_colors()

--------------------------------------------------------------------------------
-- Runtime state
--------------------------------------------------------------------------------

local state = {
    osd_w = 0, osd_h = 0,          -- real output pixel size
    scale = 1,                     -- virtual units per real pixel (playresy / osd_h)
    playresx = 1280,               -- virtual canvas width (aspect-adjusted)

    pause        = false,
    time_pos     = nil,
    duration     = nil,
    seekable     = false,
    speed        = 1.0,
    volume       = 100,
    volume_max   = 130,
    mute         = false,
    fullscreen   = false,
    window_maximized = false,
    title        = "",
    cache_ranges = {},             -- {{start=,stop=}, ...} buffered seconds (demuxer-cache-state)
    chapters     = {},             -- {{title=,time=}, ...}
    audio_tracks = {},             -- {{id,title,lang,codec,selected}, ...}
    sub_tracks   = {},
    queue_index  = 0,              -- zero-based index supplied by Solfin
    queue_count  = 1,
    menu         = { open = false, kind = nil, items = {}, scroll = 0 },  -- popup track/settings menu
    subtitle_editor = {
        active_panel = "tracks", track_scroll = 0, appearance_scroll = 0,
        track_focus = 1, appearance_focus = 1, choice_focus = 1,
        controls = {}, hitbox_names = {}, control_hit_actions = {},
    },
    thumbfast    = nil,            -- worker dimensions/availability
    thumb_request = nil,
    thumb_shown  = false,          -- whether we currently have a thumbnail requested
    logo_shown   = false,          -- whether the top-bar logo overlay is currently visible
    logo_draw    = nil,            -- last rendered logo geometry/path to avoid overlay spam

    mouse_x      = -1,             -- virtual coords, -1 when outside window
    mouse_y      = -1,
    mouse_down   = false,
    drag         = nil,            -- nil | "seek" | "volume" (active drag target)

    visible      = false,
    show_time    = 0,              -- mp.get_time() of last activity
    anim         = nil,            -- "in" | "out" | nil
    anim_start   = 0,
    opacity      = 0,              -- 0..1 current fade level

    hovered      = nil,            -- name of element under pointer
    tick_timer   = nil,
    tick_last    = 0,
    initialized  = false,
    feedback = nil,
    feedback_until = 0,
    subtitle_base = nil,
    subtitle_applied = nil,
    menu_focus = nil,
    press_target = nil,
    press_active = false,
}

local overlay = mp.create_osd_overlay("ass-events")
local clear_thumb
local clear_logo

-- Hit-testable elements, rebuilt each layout pass: name -> {x1,y1,x2,y2}
local hitboxes = {}

--------------------------------------------------------------------------------
-- Geometry helpers
--------------------------------------------------------------------------------

local function update_scale()
    if state.osd_h and state.osd_h > 0 then
        state.scale = math.max(DS.playresy / state.osd_h,
                               480 / math.max(state.osd_w, 1))
        state.playresx = state.osd_w * state.scale
    end
end

-- real pixel -> virtual
local function to_virt(px) return px * state.scale end
-- virtual -> real pixel
local function to_real(v)  return v / state.scale end

local function point_in(box, x, y)
    return box and x >= box.x1 and x <= box.x2 and y >= box.y1 and y <= box.y2
end

local function clamp(v, lo, hi)
    if v < lo then return lo elseif v > hi then return hi else return v end
end

--------------------------------------------------------------------------------
-- Time formatting
--------------------------------------------------------------------------------

local function format_time(seconds)
    if not seconds then return "--:--" end
    seconds = math.floor(seconds + 0.5)
    local h = math.floor(seconds / 3600)
    local m = math.floor((seconds % 3600) / 60)
    local s = seconds % 60
    if h > 0 then
        return string.format("%d:%02d:%02d", h, m, s)
    end
    return string.format("%02d:%02d", m, s)
end

--------------------------------------------------------------------------------
-- Visibility / fade
--------------------------------------------------------------------------------

local function request_tick()
    if not state.tick_timer then return end
    if not state.tick_timer:is_enabled() then
        state.tick_timer.timeout = 0
        state.tick_timer:resume()
    end
end

local function register_activity()
    state.show_time = mp.get_time()
    if not state.visible or state.anim == "out" then
        state.visible = true
        if user_opts.fadeduration > 0 then
            state.anim = "in"
            state.anim_start = mp.get_time() - state.opacity * user_opts.fadeduration / 1000
        else
            state.anim = nil
            state.opacity = 1
        end
    end
    request_tick()
end

local function feedback(text)
    state.feedback = text
    state.feedback_until = mp.get_time() + 1.2
    register_activity()
end

local function begin_hide()
    if not state.visible then return end
    clear_thumb()
    if user_opts.fadeduration > 0 then
        state.anim = "out"
        state.anim_start = mp.get_time()
    else
        state.visible = false
        state.opacity = 0
    end
    request_tick()
end

-- Advance the fade animation; returns true while still animating.
local function advance_opacity()
    if not state.anim then return false end
    local dur = user_opts.fadeduration / 1000
    local t = (mp.get_time() - state.anim_start) / dur
    if t >= 1 then
        if state.anim == "in" then
            state.opacity = 1
        else
            state.opacity = 0
            state.visible = false
        end
        state.anim = nil
        return false
    end
    state.opacity = (state.anim == "in") and t or (1 - t)
    return true
end

--------------------------------------------------------------------------------
-- Layout + render
--------------------------------------------------------------------------------

-- Build one ASS event header for a filled shape at (an7) origin.
local function shape_style(color, alpha)
    return string.format("{\\bord0\\shad0\\1c&H%s&\\1a&H%02X&}", color, alpha or 0)
end

local function seek_fraction()
    if not state.duration or state.duration <= 0 or not state.time_pos then return 0 end
    return clamp(state.time_pos / state.duration, 0, 1)
end

-- Title of the chapter containing time `t` (chapters are start times), or nil.
local function chapter_at(t)
    local title
    for _, c in ipairs(state.chapters) do
        if c.time <= t then title = c.title else break end
    end
    return title
end

-- Rough text width in virtual units (no font metrics available in ASS).
local function text_chars(text)
    local chars = {}
    for char in tostring(text):gmatch("[%z\1-\127\194-\244][\128-\191]*") do chars[#chars + 1] = char end
    return chars
end

local function estimate_text_width(text, size)
    return #text_chars(text) * size * 0.62
end

local function fit_text(text, size, width)
    local chars = text_chars(tostring(text):gsub("[\r\n]", " "))
    local count = math.max(1, math.floor(width / (size * 0.62)))
    if #chars > count then return table.concat(chars, "", 1, count - 1) .. "…" end
    return table.concat(chars)
end

-- Use mpv's own ASS escaping for untrusted media metadata.
local function ass_text(text)
    local single_line = tostring(text):gsub("[\r\n]", " ")
    return mp.command_native({"escape-ass", single_line}) or ""
end

local function can_seek()
    return state.seekable and state.duration and state.duration > 0
end

local function update_subtitle_position()
    if not state.subtitle_base then return end
    local plain = false
    for _, tr in ipairs(state.sub_tracks) do
        if tr.selected then
            plain = tr.codec == "subrip" or tr.codec == "srt" or tr.codec == "webvtt"
                or tr.codec == "text" or tr.codec == "mov_text"
        end
    end
    local desired = state.subtitle_base
    if state.visible and plain then desired = math.min(desired, 86) end
    if state.subtitle_applied ~= desired then
        state.subtitle_applied = desired
        mp.set_property_number("sub-pos", desired)
    end
end

local function logo_available()
    return user_opts.logo_path ~= "" and user_opts.logo_width > 0 and user_opts.logo_height > 0
end

local function logo_virtual_size(max_w, max_h)
    local lw, lh = user_opts.logo_width, user_opts.logo_height
    local scale = math.min(max_w / lw, max_h / lh, 1)
    return lw * scale, lh * scale
end

clear_logo = function()
    if state.logo_shown then
        mp.command_native_async({"overlay-remove", user_opts.logo_overlay_id}, function() end)
        state.logo_shown = false
        state.logo_draw = nil
    end
end

local function render_logo(x, y, w, h)
    if not logo_available() then
        clear_logo()
        return
    end
    local draw = {
        path = user_opts.logo_path,
        x = math.floor(to_real(x)),
        y = math.floor(to_real(y)),
        w = math.floor(to_real(w)),
        h = math.floor(to_real(h)),
        src_w = user_opts.logo_width,
        src_h = user_opts.logo_height,
    }
    local prev = state.logo_draw
    if prev and prev.path == draw.path and prev.x == draw.x and prev.y == draw.y
       and prev.w == draw.w and prev.h == draw.h
       and prev.src_w == draw.src_w and prev.src_h == draw.src_h then
        return
    end
    mp.command_native_async({"overlay-add", user_opts.logo_overlay_id,
                             draw.x, draw.y,
                             draw.path, 0, "bgra",
                             draw.src_w, draw.src_h,
                             draw.src_w * 4,
                             draw.w, draw.h}, function() end)
    state.logo_shown = true
    state.logo_draw = draw
end

-- Vertical gradient scrim built from stacked bands (ASS has no native gradient).
local function draw_scrim(ass, W, y_top, y_bot, max_alpha, alpha_fn)
    local bands = 14
    local h = (y_bot - y_top) / bands
    for i = 0, bands - 1 do
        -- 0 at top (fully transparent) -> 1 at bottom
        local frac = (i + 1) / bands
        local band_alpha = math.floor(0xFF - (0xFF - max_alpha) * frac)
        ass:new_event()
        ass:append(shape_style(COL.black, alpha_fn(band_alpha)))
        ass:pos(0, 0)
        ass:draw_start()
        ass:rect_cw(0, y_top + i * h, W, y_top + (i + 1) * h + 1)
        ass:draw_stop()
    end
end

-- Seek to the fraction under the given virtual x within the seekbar box.
local function seekbar_fraction_at(x)
    local box = hitboxes.seekbar
    if not box then return nil end
    return clamp((x - box.x1) / (box.x2 - box.x1), 0, 1)
end

--------------------------------------------------------------------------------
-- Icon glyphs (vector; slim SF/VLC-inspired controls)
--------------------------------------------------------------------------------

local stroked_icon_style

local function icon_subtitle(ass, cx, cy, color, ab)
    ass:new_event()
    ass:append(stroked_icon_style(color, ab, 1.6))
    ass:pos(cx, cy)
    ass:draw_start()
    ass:round_rect_cw(-10, -7, 10, 7, 2.5)
    ass:move_to(-6, 1); ass:line_to(-1, 1)
    ass:move_to(3, 1);  ass:line_to(7, 1)
    ass:move_to(-6, 5); ass:line_to(6, 5)
    ass:draw_stop()
end

-- Volume speaker; shows mute/level state.
local function icon_volume(ass, cx, cy, color, ab, muted, level)
    ass:new_event()
    ass:append(stroked_icon_style(color, ab, 1.6))
    ass:pos(cx, cy)
    ass:draw_start()
    ass:move_to(-7, -3); ass:line_to(-4, -3); ass:line_to(0, -6)
    ass:line_to(0, 6);   ass:line_to(-4, 3);  ass:line_to(-7, 3); ass:line_to(-7, -3)
    ass:draw_stop()
    ass:new_event()
    ass:append(stroked_icon_style(color, ab, 1.4))
    ass:pos(cx, cy)
    ass:draw_start()
    if muted or (level and level <= 0) then
        ass:move_to(4, -4); ass:line_to(10, 4); ass:move_to(10, -4); ass:line_to(4, 4)
    else
        if not level or level > 0 then
            ass:move_to(4, -3); ass:line_to(4, 3)
        end
        if not level or level > 45 then
            ass:move_to(8, -5); ass:line_to(8, 5)
        end
    end
    ass:draw_stop()
end

-- Audio-track selection: compact sliders icon, clearer than a large music note.
local function icon_tracks(ass, cx, cy, color, ab)
    ass:new_event()
    ass:append(stroked_icon_style(color, ab, 1.7))
    ass:pos(cx, cy)
    ass:draw_start()
    ass:move_to(-10, -6); ass:line_to(10, -6)
    ass:move_to(-10, 0);  ass:line_to(10, 0)
    ass:move_to(-10, 6);  ass:line_to(10, 6)
    ass:draw_stop()
    ass:new_event()
    ass:append(shape_style(color, ab))
    ass:pos(cx, cy)
    ass:draw_start()
    ass:round_rect_cw(-5, -9, -1, -3, 2)
    ass:round_rect_cw(3, -3, 7, 3, 2)
    ass:round_rect_cw(-8, 3, -4, 9, 2)
    ass:draw_stop()
end

function stroked_icon_style(color, ab, width)
    return string.format("{\\bord%.1f\\shad0\\3c&H%s&\\3a&H%02X&\\1a&HFF&}", width or 1.8, color, ab)
end

local function icon_fullscreen(ass, cx, cy, color, ab, is_fs)
    ass:new_event()
    ass:append(shape_style(color, ab))
    ass:pos(cx, cy)
    ass:draw_start()
    -- Filled L brackets: ASS closes stroked subpaths, which turned the previous
    -- open corners into triangles. Explicit bars cannot acquire diagonal edges.
    local outer, inner, weight = 8, 3, 1.6
    for _, sx in ipairs({-1, 1}) do
        for _, sy in ipairs({-1, 1}) do
            local edge = is_fs and inner or outer
            local offset = is_fs and weight or -weight
            local function bar(x1, y1, x2, y2)
                x1, x2, y1, y2 = x1 * sx, x2 * sx, y1 * sy, y2 * sy
                ass:rect_cw(math.min(x1, x2), math.min(y1, y2), math.max(x1, x2), math.max(y1, y2))
            end
            bar(inner, edge, outer, edge + offset)
            bar(edge, inner, edge + offset, outer)
        end
    end
    ass:draw_stop()
end

local function icon_minimize(ass, cx, cy, color, ab)
    ass:new_event()
    ass:append(stroked_icon_style(color, ab, 1.35))
    ass:pos(cx, cy)
    ass:draw_start()
    ass:move_to(-5, 4); ass:line_to(5, 4)
    ass:draw_stop()
end

local function icon_window(ass, cx, cy, color, ab, restore)
    ass:new_event()
    ass:append(stroked_icon_style(color, ab, 1.35))
    ass:pos(cx, cy)
    ass:draw_start()
    if restore then
        ass:rect_cw(-2.5, -6, 5.5, 2)
        ass:rect_cw(-5.5, -2, 2.5, 6)
    else
        ass:rect_cw(-5.5, -5.5, 5.5, 5.5)
    end
    ass:draw_stop()
end

local function icon_solar_mark(ass, cx, cy, radius, alpha_fn, hot)
    -- Small Solfin signature: a warm sun tucked into the progress track.
    -- Layered circles fake a radial glow with ASS primitives.
    local glow_alpha = hot and 0xA8 or 0xC4
    local mid_alpha = hot and 0x48 or 0x64

    ass:new_event()
    ass:append(shape_style(COL.gold, alpha_fn(glow_alpha)))
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(cx - radius * 2.1, cy - radius * 2.1,
                      cx + radius * 2.1, cy + radius * 2.1, radius * 2.1)
    ass:draw_stop()

    ass:new_event()
    ass:append(shape_style(COL.accent, alpha_fn(mid_alpha)))
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(cx - radius * 1.35, cy - radius * 1.35,
                      cx + radius * 1.35, cy + radius * 1.35, radius * 1.35)
    ass:draw_stop()

    ass:new_event()
    ass:append(shape_style(hot and COL.red or COL.gold, alpha_fn(0)))
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(cx - radius, cy - radius, cx + radius, cy + radius, radius)
    ass:draw_stop()

    ass:new_event()
    ass:append(shape_style(COL.gold, alpha_fn(hot and 0x18 or 0x28)))
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(cx - radius * 0.42, cy - radius * 0.42,
                      cx + radius * 0.42, cy + radius * 0.42, radius * 0.42)
    ass:draw_stop()
end

local function icon_close(ass, cx, cy, color, ab)
    ass:new_event()
    ass:append(string.format("{\\bord1.8\\shad0\\3c&H%s&\\3a&H%02X&\\1a&HFF&}", color, ab))
    ass:pos(cx, cy)
    ass:draw_start()
    ass:move_to(-7, -7); ass:line_to(7, 7); ass:move_to(7, -7); ass:line_to(-7, 7)
    ass:draw_stop()
end

local function icon_queue_prev_next(ass, cx, cy, color, ab, forward)
    ass:new_event()
    ass:append(shape_style(color, ab))
    ass:pos(cx, cy)
    ass:draw_start()
    if forward then
        -- >>| : two play chevrons plus a stop bar. Keep the bar close to,
        -- but not overlapping, the chevrons so disabled/alpha rendering stays crisp.
        ass:move_to(-10, -7); ass:line_to(-3, 0); ass:line_to(-10, 7); ass:line_to(-10, -7)
        ass:move_to(-2, -7);  ass:line_to(5, 0);  ass:line_to(-2, 7);  ass:line_to(-2, -7)
        ass:rect_cw(7, -7, 9, 7)
    else
        -- |<< : mirror of the forward icon with matching non-overlapping spacing.
        ass:rect_cw(-9, -7, -7, 7)
        ass:move_to(2, -7);  ass:line_to(-5, 0); ass:line_to(2, 7);  ass:line_to(2, -7)
        ass:move_to(10, -7); ass:line_to(3, 0);  ass:line_to(10, 7); ass:line_to(10, -7)
    end
    ass:draw_stop()
end

--------------------------------------------------------------------------------
-- Popup menu
--------------------------------------------------------------------------------

local MENU = { row_h = 34, pad = 8, width = 320, title_h = 32, scroll_h = 28, top_margin = 76 }
local SUBTITLE_MENU = {
    row_h = 26, pad = 6, title_h = 26, scroll_h = 22, top_margin = MENU.top_margin,
    min_track_rows = 5,
}

local function track_label(tr)
    local parts = {}
    if tr.lang and #tr.lang > 0 then parts[#parts + 1] = tr.lang:upper() end
    if tr.title and #tr.title > 0 then parts[#parts + 1] = tr.title
    elseif tr.codec and #tr.codec > 0 then parts[#parts + 1] = tr.codec end
    local s = table.concat(parts, "  ·  ")
    if #s == 0 then s = "Track " .. tostring(tr.id) end
    return s
end

local SPEEDS = { 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0 }

-- "1×", "1.5×", "0.5×"
local function speed_text(v)
    if math.abs(v - math.floor(v)) < 0.001 then
        return string.format("%d×", math.floor(v))
    end
    local s = string.format("%.2f", v):gsub("0+$", ""):gsub("%.$", "")
    return s .. "×"
end

local open_menu

-- mpv loads the user's include after Solfin's bundled mpv.conf. Capture effective
-- values once so Reset and media transitions honor those configured overrides.
local APPEARANCE_DEFAULTS = {
    ["sub-font"] = mp.get_property("sub-font", "sans-serif"),
    ["sub-font-size"] = mp.get_property_number("sub-font-size", 36) or 36,
    ["sub-color"] = mp.get_property("sub-color", "#FFFFFFFF"),
    ["sub-pos"] = mp.get_property_number("sub-pos", 98) or 98,
    ["sub-border-style"] = mp.get_property("sub-border-style", "outline-and-shadow"),
    ["sub-back-color"] = mp.get_property("sub-back-color", "#E0000000"),
    ["sub-outline-color"] = mp.get_property("sub-outline-color", "#FF000000"),
    ["sub-outline-size"] = mp.get_property_number("sub-outline-size", 0.5) or 0.5,
    ["sub-shadow-offset"] = mp.get_property_number("sub-shadow-offset", 1.5) or 1.5,
    ["sub-ass-override"] = mp.get_property("sub-ass-override", "no"),
}
local APPEARANCE_DEFAULT_ORDER = {
    "sub-font", "sub-font-size", "sub-color", "sub-border-style", "sub-back-color",
    "sub-outline-color", "sub-outline-size", "sub-shadow-offset", "sub-ass-override", "sub-pos",
}
local APPEARANCE_TEXT_CODECS = {
    subrip = true, srt = true, webvtt = true, text = true, mov_text = true, ass = true, ssa = true,
}
local APPEARANCE_FONTS = { "sans-serif", "Inter", "Arial", "monospace" }
local APPEARANCE_TEXT_COLORS = {
    { label = "White", value = "#FFFFFFFF" },
    { label = "Warm white", value = "#FFFFE8D0" },
    { label = "Yellow", value = "#FFFFFF00" },
    { label = "Cyan", value = "#FF00FFFF" },
}
local APPEARANCE_BACKGROUND_COLORS = {
    { label = "Black", rgb = "000000" },
    { label = "Charcoal", rgb = "202020" },
    { label = "Navy", rgb = "102040" },
}
local APPEARANCE_OPACITY = {
    { label = "25%", alpha = "40" },
    { label = "50%", alpha = "80" },
    { label = "75%", alpha = "BF" },
    { label = "90%", alpha = "E6" },
}

local function subtitle_property(name)
    return mp.get_property(name, tostring(APPEARANCE_DEFAULTS[name] or ""))
end

local function subtitle_number_property(name)
    return mp.get_property_number(name, APPEARANCE_DEFAULTS[name]) or APPEARANCE_DEFAULTS[name]
end

local function selected_subtitle_track()
    for _, tr in ipairs(state.sub_tracks) do
        if tr.selected then return tr end
    end
end

local function supported_subtitle_track()
    local tr = selected_subtitle_track()
    local codec = tr and tostring(tr.codec or ""):lower()
    if tr and APPEARANCE_TEXT_CODECS[codec] then return tr end
end

local function selected_subtitle_is_ass()
    local tr = selected_subtitle_track()
    local codec = tr and tostring(tr.codec or ""):lower()
    return codec == "ass" or codec == "ssa"
end

local function subtitle_appearance_is_default()
    for _, name in ipairs(APPEARANCE_DEFAULT_ORDER) do
        local expected = APPEARANCE_DEFAULTS[name]
        local actual
        if name == "sub-pos" then
            actual = state.subtitle_base or subtitle_number_property(name)
        elseif type(expected) == "number" then
            actual = subtitle_number_property(name)
        else
            actual = subtitle_property(name)
        end
        if type(expected) == "number" then
            if not actual or math.abs(actual - expected) > 0.01 then return false end
        elseif tostring(actual):upper() ~= tostring(expected):upper() then
            return false
        end
    end
    return true
end

local function set_subtitle_property(name, value)
    if type(value) == "number" then mp.set_property_number(name, value)
    else mp.set_property(name, value) end
end

local function reset_subtitle_appearance()
    for _, name in ipairs(APPEARANCE_DEFAULT_ORDER) do
        set_subtitle_property(name, APPEARANCE_DEFAULTS[name])
    end
    state.subtitle_base = APPEARANCE_DEFAULTS["sub-pos"]
    state.subtitle_applied = nil
    update_subtitle_position()
    request_tick()
end

local function reset_subtitle_appearance_for_item()
    state.menu.open = false
    state.menu.kind = nil
    state.menu.items = {}
    state.menu.scroll = 0
    state.menu_focus = nil
    mp.disable_key_bindings("solfin-osc-menu")
    reset_subtitle_appearance()
end

local function set_subtitle_base_position(value)
    state.subtitle_base = clamp(value, 0, 100)
    state.subtitle_applied = nil
    update_subtitle_position()
    request_tick()
end

local function current_background_color()
    local value = tostring(subtitle_property("sub-back-color"))
    local alpha, rgb = value:match("^#(%x%x)(%x%x%x%x%x%x)$")
    return alpha or "E0", rgb or "000000"
end

local function set_background_color(rgb)
    local alpha = current_background_color()
    mp.set_property("sub-back-color", "#" .. alpha .. rgb)
end

local SUBTITLE_PRESETS = {
    { id = "default", label = "Default" },
    { id = "dark_box", label = "Dark 75%" },
    { id = "soft_black", label = "Soft 50%" },
    { id = "solid_black", label = "Solid 90%" },
    { id = "warm_charcoal", label = "Warm" },
}

local function is_bitmap_subtitle(track)
    local codec = tostring(track and track.codec or ""):lower()
    return codec:find("pgs", 1, true) or codec:find("dvd", 1, true)
        or codec:find("dvb", 1, true) or codec:find("bitmap", 1, true)
end

local function subtitle_preset_selected(id)
    if id == "default" then return subtitle_appearance_is_default() end
    if subtitle_property("sub-border-style") ~= "background-box" then return false end
    local alpha, rgb = current_background_color()
    if id == "dark_box" then return alpha:upper() == "BF" and rgb == "000000" end
    if id == "soft_black" then return alpha:upper() == "80" and rgb == "000000" end
    if id == "solid_black" then return alpha:upper() == "E6" and rgb == "000000" end
    if id == "warm_charcoal" then
        return alpha:upper() == "BF" and rgb == "202020"
            and subtitle_property("sub-color"):upper() == "#FFFFE8D0"
    end
    return false
end

local function apply_subtitle_preset(id)
    if id == "default" then
        reset_subtitle_appearance()
    elseif id == "dark_box" or id == "soft_black" or id == "solid_black" or id == "warm_charcoal" then
        local colors = {
            dark_box = "#BF000000", soft_black = "#80000000",
            solid_black = "#E6000000", warm_charcoal = "#BF202020",
        }
        mp.set_property("sub-border-style", "background-box")
        mp.set_property("sub-back-color", colors[id])
        mp.set_property_number("sub-shadow-offset", APPEARANCE_DEFAULTS["sub-shadow-offset"])
        if id == "warm_charcoal" then mp.set_property("sub-color", "#FFFFE8D0") end
        request_tick()
    end
end

local function build_subtitle_appearance_controls()
    local track = supported_subtitle_track()
    local rows = {}
    local editor = state.subtitle_editor
    if not track then
        editor.status = selected_subtitle_track() and is_bitmap_subtitle(selected_subtitle_track())
            and "Bitmap subtitles cannot be styled here."
            or (selected_subtitle_track() and "This subtitle format cannot be styled here."
                or "Select a text subtitle to adjust appearance.")
        return rows
    end

    local is_ass = selected_subtitle_is_ass()
    local ass_override_enabled = subtitle_property("sub-ass-override") ~= "no"
    if is_ass and not ass_override_enabled then
        editor.status = "May change ASS layout/effects"
        rows[1] = { id = "ass_override", label = "ASS styles", choices = {
            { id = "ass_override_enable", label = "Enable ASS override", enabled = true,
                apply = function() mp.set_property("sub-ass-override", "force"); request_tick() end },
        } }
        return rows
    end
    editor.status = nil

    local function choice(id, label, selected, enabled, apply)
        return { id = id, label = label, selected = selected == true,
            enabled = enabled ~= false, apply = apply }
    end
    local function row(id, label, choices)
        rows[#rows + 1] = { id = id, label = label, choices = choices }
    end

    local preset_choices = {}
    for _, preset in ipairs(SUBTITLE_PRESETS) do
        local id = preset.id
        preset_choices[#preset_choices + 1] = choice("preset_" .. id, preset.label,
            subtitle_preset_selected(id), true, function() apply_subtitle_preset(id) end)
    end
    row("presets", "Presets", preset_choices)

    local current_font = subtitle_property("sub-font")
    local font_ids = { "sans_serif", "inter", "arial", "monospace" }
    local font_labels = { "Sans", "Inter", "Arial", "Mono" }
    local font_choices = {}
    for index, value in ipairs(APPEARANCE_FONTS) do
        local font = value
        font_choices[#font_choices + 1] = choice("font_" .. font_ids[index], font_labels[index],
            current_font == font, true, function() mp.set_property("sub-font", font); request_tick() end)
    end
    row("font", "Font", font_choices)

    local current_size = clamp(subtitle_number_property("sub-font-size"), 24, 60)
    row("size", "Size", {
        choice("size_minus", "−2", false, current_size > 24, function()
            mp.set_property_number("sub-font-size", clamp(current_size - 2, 24, 60)); request_tick()
        end),
        choice("size_value", string.format("%.0f pt", current_size), false, false),
        choice("size_plus", "+2", false, current_size < 60, function()
            mp.set_property_number("sub-font-size", clamp(current_size + 2, 24, 60)); request_tick()
        end),
    })

    local current_text_color = subtitle_property("sub-color"):upper()
    local text_choices = {}
    for _, entry in ipairs(APPEARANCE_TEXT_COLORS) do
        local color = entry
        local id = color.label:lower():gsub("%s+", "_")
        local label = id == "warm_white" and "Warm" or color.label
        text_choices[#text_choices + 1] = choice("text_color_" .. id, label,
            current_text_color == color.value, true, function()
                mp.set_property("sub-color", color.value); request_tick()
            end)
    end
    row("text_color", "Text color", text_choices)

    local current_position = clamp(state.subtitle_base or subtitle_number_property("sub-pos"), 0, 100)
    row("position", "Position", {
        choice("position_minus", "Raise", false, current_position > 0,
            function() set_subtitle_base_position(current_position - 5) end),
        choice("position_value", string.format("%d%%", math.floor(current_position + 0.5)), false, false),
        choice("position_plus", "Lower", false, current_position < 100,
            function() set_subtitle_base_position(current_position + 5) end),
        choice("position_reset", "Reset", false, current_position ~= APPEARANCE_DEFAULTS["sub-pos"],
            function() set_subtitle_base_position(APPEARANCE_DEFAULTS["sub-pos"]) end),
    })

    local background_enabled = subtitle_property("sub-border-style") == "background-box"
    row("background_toggle", "Background box", {
        choice("background_toggle", background_enabled and "On" or "Off", background_enabled, true, function()
            if background_enabled then
                mp.set_property("sub-border-style", APPEARANCE_DEFAULTS["sub-border-style"])
                mp.set_property("sub-back-color", APPEARANCE_DEFAULTS["sub-back-color"])
                mp.set_property("sub-outline-color", APPEARANCE_DEFAULTS["sub-outline-color"])
                mp.set_property_number("sub-outline-size", APPEARANCE_DEFAULTS["sub-outline-size"])
                mp.set_property_number("sub-shadow-offset", APPEARANCE_DEFAULTS["sub-shadow-offset"])
            else
                mp.set_property("sub-border-style", "background-box")
                mp.set_property_number("sub-shadow-offset", APPEARANCE_DEFAULTS["sub-shadow-offset"])
            end
            request_tick()
        end),
    })

    local current_alpha, current_rgb = current_background_color()
    local background_choices = {}
    local color_ids = { black = "Black", charcoal = "Charcoal", navy = "Navy" }
    for _, entry in ipairs(APPEARANCE_BACKGROUND_COLORS) do
        local color = entry
        local id = color.rgb == "000000" and "black"
            or (color.rgb == "202020" and "charcoal" or "navy")
        background_choices[#background_choices + 1] = choice("background_color_" .. id,
            color_ids[id], current_rgb == color.rgb, background_enabled, function()
                set_background_color(color.rgb); request_tick()
            end)
    end
    row("background_color", "Box color", background_choices)

    local current_alpha_upper = current_alpha:upper()
    local opacity_choices = {}
    for _, entry in ipairs(APPEARANCE_OPACITY) do
        local opacity = entry
        local percent = opacity.label:match("%d+")
        opacity_choices[#opacity_choices + 1] = choice("background_opacity_" .. percent,
            opacity.label, current_alpha_upper == opacity.alpha, background_enabled, function()
                mp.set_property("sub-back-color", "#" .. opacity.alpha .. current_rgb); request_tick()
            end)
    end
    row("background_opacity", "Box opacity", opacity_choices)

    if is_ass then
        row("ass_override", "ASS styles", {
            choice("ass_override_disable", "Disable override", false, true, function()
                mp.set_property("sub-ass-override", "no"); request_tick()
            end),
        })
    end
    row("reset", "All settings", {
        choice("reset", "Reset appearance", false, true, reset_subtitle_appearance),
    })
    return rows
end

local function build_menu_items(kind)
    local items = {}
    local function add_item(label, apply, selected, enabled)
        local item = { label = label }
        if apply then item.apply = apply end
        if selected ~= nil then item.selected = selected end
        if enabled == false then item.enabled = false end
        items[#items + 1] = item
    end

    if kind == "more" then
        add_item("Audio", function() open_menu("audio") end)
        add_item("Subtitles", function() open_menu("subtitle") end)
        add_item("Playback speed", function() open_menu("speed") end)
        add_item("Playback information", function() mp.commandv("script-binding", "stats/display-stats-toggle") end)
        add_item((state.time_pos or 0) > 5 and "Restart" or "Previous episode",
            function() mp.commandv("script-message", "solfin-prev"); feedback("Restart / Previous episode") end,
            nil, state.queue_index > 0 or (state.time_pos or 0) > 5)
        add_item("Next episode", function() mp.commandv("script-message", "solfin-next"); feedback("Next episode") end,
            nil, state.queue_index + 1 < state.queue_count)
        add_item("Volume −5%", function() mp.commandv("add", "volume", -5) end)
        add_item("Volume +5%", function()
            mp.commandv("add", "volume", 5)
            mp.set_property_native("mute", false)
        end)
    elseif kind == "speed" then
        for _, v in ipairs(SPEEDS) do
            local speed = v
            add_item(speed_text(speed) .. (speed == 1.0 and "   Normal" or ""),
                function() mp.set_property_number("speed", speed) end,
                math.abs(state.speed - speed) < 0.01)
        end
    elseif kind == "audio" then
        for _, tr in ipairs(state.audio_tracks) do
            local track = tr
            add_item(track_label(track), function() mp.set_property_number("aid", track.id) end, track.selected)
        end
    elseif kind == "subtitle" then
        local none = true
        for _, tr in ipairs(state.sub_tracks) do if tr.selected then none = false end end
        add_item("Off", function() mp.set_property("sid", "no") end, none)
        for _, tr in ipairs(state.sub_tracks) do
            local track = tr
            add_item(track_label(track), function() mp.set_property_number("sid", track.id) end, track.selected)
        end
    end
    for index, item in ipairs(items) do item.index = index end
    return items
end

local MENU_TITLES = {
    audio = "Audio", subtitle = "Subtitles", speed = "Playback speed", more = "More controls",
}

local function enable_menu_keys()
    if state.menu.open then mp.enable_key_bindings("solfin-osc-menu")
    else mp.disable_key_bindings("solfin-osc-menu") end
end

local function apply_menu_item(item)
    if not item then return end
    if item.enabled == false then feedback("Unavailable"); return end
    local kind = state.menu.kind
    if kind == "subtitle" then
        if item.apply then item.apply() end
        state.subtitle_editor.active_panel = "tracks"
        state.subtitle_editor.track_focus = item.index or state.subtitle_editor.track_focus
        feedback("Subtitles: " .. item.label)
        request_tick()
        return
    end
    state.menu.open = false
    state.menu_focus = nil
    enable_menu_keys()
    item.apply()
    if kind == "audio" or kind == "subtitle" then
        feedback((kind == "audio" and "Audio: " or "Subtitles: ") .. item.label)
    end
    request_tick()
end

local function add_editor_hitbox(name, box)
    hitboxes[name] = box
    local names = state.subtitle_editor.hitbox_names
    names[#names + 1] = name
end

local function render_subtitle_editor(ass, a, W, bar_top)
    local editor = state.subtitle_editor
    local items = build_menu_items("subtitle")
    for index, item in ipairs(items) do item.index = index end
    state.menu.items = items
    editor.controls = build_subtitle_appearance_controls()
    editor.appearance_focus = clamp(editor.appearance_focus or 1, 1, math.max(1, #editor.controls))
    local focused_row = editor.controls[editor.appearance_focus]
    if focused_row and focused_row.choices and #focused_row.choices > 0 then
        editor.choice_focus = clamp(editor.choice_focus or 1, 1, #focused_row.choices)
    else
        editor.choice_focus = 1
    end
    editor.hitbox_names = {}
    editor.control_hit_actions = {}

    local entries = {}
    if editor.status then entries[#entries + 1] = { kind = "status", text = editor.status } end
    for index, control in ipairs(editor.controls) do
        entries[#entries + 1] = { kind = "control", control = control, control_index = index }
    end
    editor.appearance_entries = entries
    editor.appearance_status_lines = editor.status and 1 or 0

    local edge = DS.bar_pad_x
    local gap = 16
    local available_width = math.max(1, W - edge * 2)
    local candidate_width = (available_width - gap) / 2
    local dual = candidate_width >= 320
    local panel_width = dual and math.min(420, candidate_width) or math.min(420, available_width)
    local total_width = dual and panel_width * 2 + gap or panel_width
    local x1 = clamp((W - total_width) / 2, edge, W - edge - total_width)
    local x2 = x1 + total_width
    local appearance_x1 = dual and (x1 + panel_width + gap) or x1
    local header_height = SUBTITLE_MENU.title_h + (dual and 0 or SUBTITLE_MENU.row_h)
    local video_height = bar_top + DS.bar_height
    local safe_top = SUBTITLE_MENU.top_margin
    local safe_bottom = math.min(bar_top - 12, video_height * 0.76)
    local safe_height = math.max(SUBTITLE_MENU.row_h, safe_bottom - safe_top)
    local max_content_h = math.max(SUBTITLE_MENU.row_h,
        safe_height - header_height - SUBTITLE_MENU.pad - SUBTITLE_MENU.scroll_h)
    local max_rows = math.max(1, math.floor(max_content_h / SUBTITLE_MENU.row_h))
    local appearance_visible_rows = math.min(#entries, max_rows)
    local track_row_target = math.max(SUBTITLE_MENU.min_track_rows, appearance_visible_rows)
    local track_visible_rows = math.min(#items, track_row_target, max_rows)
    local track_max_scroll = math.max(0, #items - track_visible_rows)
    local appearance_max_scroll = math.max(0, #entries - appearance_visible_rows)
    if editor.scroll_focused_track_on_open then
        editor.track_scroll = clamp(editor.track_focus - track_visible_rows, 0, track_max_scroll)
        editor.scroll_focused_track_on_open = false
    end
    editor.track_scroll = clamp(editor.track_scroll or 0, 0, track_max_scroll)
    editor.appearance_scroll = clamp(editor.appearance_scroll or 0, 0, appearance_max_scroll)
    editor.track_visible_count = track_visible_rows
    editor.appearance_visible_count = appearance_visible_rows
    editor.track_total_count = #items
    editor.appearance_total_count = #entries
    editor.narrow = not dual

    local track_overflow = track_max_scroll > 0
    local appearance_overflow = appearance_max_scroll > 0
    local track_footer = track_overflow and SUBTITLE_MENU.scroll_h or 0
    local appearance_footer = appearance_overflow and SUBTITLE_MENU.scroll_h or 0
    local track_panel_height = header_height + track_visible_rows * SUBTITLE_MENU.row_h
        + SUBTITLE_MENU.pad + track_footer
    local appearance_panel_height = header_height + appearance_visible_rows * SUBTITLE_MENU.row_h
        + SUBTITLE_MENU.pad + appearance_footer
    local panel_height = math.max(track_panel_height, appearance_panel_height)
    local panel_y1 = safe_top + math.max(0, (safe_height - panel_height) / 2)
    local panel_y2 = panel_y1 + panel_height
    local frame = { x1 = x1, y1 = panel_y1, x2 = x2, y2 = panel_y2 }
    hitboxes.menu_area = frame
    hitboxes.subtitle_popup_frame = frame

    local function popup_background()
        ass:new_event()
        ass:append(shape_style(COL.black, a(0x14)))
        ass:pos(0, 0)
        ass:draw_start(); ass:round_rect_cw(x1, panel_y1, x2, panel_y2, 12); ass:draw_stop()

        ass:new_event()
        ass:append(string.format("{\\an4\\fs16\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}",
            DS.font, COL.white, a(0x30)))
        ass:pos(x1 + 16, panel_y1 + SUBTITLE_MENU.title_h / 2 + 2)
        ass:append("Subtitles")

        if dual then
            ass:new_event()
            ass:append(string.format("{\\an4\\fs16\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}",
                DS.font, COL.white, a(0x30)))
            ass:pos(appearance_x1 + 16, panel_y1 + SUBTITLE_MENU.title_h / 2 + 2)
            ass:append("Appearance")

            ass:new_event(); ass:append(shape_style(COL.white, a(0xE8))); ass:pos(0, 0)
            ass:draw_start()
            ass:rect_cw(x1 + panel_width + gap / 2, panel_y1 + SUBTITLE_MENU.title_h,
                x1 + panel_width + gap / 2 + 1, panel_y2 - 12)
            ass:draw_stop()
        end
    end

    local function tab_button(name, label, bx1, bx2, py1, selected)
        local by1, by2 = py1 + SUBTITLE_MENU.title_h, py1 + header_height
        add_editor_hitbox(name, { x1 = bx1, y1 = by1, x2 = bx2, y2 = by2 })
        local hovered = editor.active_panel == (name == "subtitle_tab_tracks" and "tracks" or "appearance")
            or state.hovered == name
        if hovered then
            ass:new_event(); ass:append(shape_style(COL.white, a(selected and 0xC0 or 0xD8)))
            ass:pos(0, 0); ass:draw_start()
            ass:round_rect_cw(bx1 + 4, by1 + 2, bx2 - 4, by2 - 2, 6); ass:draw_stop()
        end
        ass:new_event()
        ass:append(string.format("{\\an5\\fs13\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}",
            DS.font, selected and COL.accent or COL.white, a(selected and 0 or 0x30)))
        ass:pos((bx1 + bx2) / 2, (by1 + by2) / 2)
        ass:append(label)
    end

    local function draw_scroll_controls(px1, px2, py2, footer_height, name_prefix,
                                        can_scroll, scroll, max_scroll)
        if footer_height == 0 then return end
        local sy1, sy2 = py2 - footer_height, py2
        ass:new_event(); ass:append(shape_style(COL.white, a(0xDD))); ass:pos(0, 0)
        ass:draw_start(); ass:rect_cw(px1 + 10, sy1, px2 - 10, sy1 + 1); ass:draw_stop()
        if not can_scroll then return end
        local half = (px2 - px1) / 2
        local up_name, down_name = name_prefix .. "_scroll_up", name_prefix .. "_scroll_down"
        add_editor_hitbox(up_name, { x1 = px1, y1 = sy1, x2 = px1 + half, y2 = sy2 })
        add_editor_hitbox(down_name, { x1 = px1 + half, y1 = sy1, x2 = px2, y2 = sy2 })
        local up_color = scroll > 0 and COL.white or COL.track
        local down_color = scroll < max_scroll and COL.white or COL.track
        if state.hovered == up_name and scroll > 0 then up_color = COL.accent end
        if state.hovered == down_name and scroll < max_scroll then down_color = COL.accent end
        for _, entry in ipairs({ { "▲", up_color, 0.25 }, { "▼", down_color, 0.75 } }) do
            ass:new_event()
            ass:append(string.format("{\\an5\\fs14\\b1\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}",
                DS.font, entry[2], a(0)))
            ass:pos(px1 + (px2 - px1) * entry[3], sy1 + footer_height / 2 + 1)
            ass:append(entry[1])
        end
    end

    local function draw_panel_rows(px1, px2, panel_kind, py1, panel_header_height, visible_rows, first_line)
        local content_y = py1 + panel_header_height
        local panel_active = editor.active_panel == panel_kind
        local panel_items = panel_kind == "tracks" and items or entries
        for visual = 1, visible_rows do
            local index = first_line + visual
            local item = panel_items[index]
            if item then
                local ry1 = content_y + (visual - 1) * SUBTITLE_MENU.row_h
                local ry2 = ry1 + SUBTITLE_MENU.row_h
                if panel_kind == "tracks" then
                    local name = "subtitle_track_row_" .. tostring(item.index)
                    add_editor_hitbox(name, { x1 = px1, y1 = ry1, x2 = px2, y2 = ry2, item_index = item.index })
                    local is_focused = editor.track_focus == item.index and panel_active
                    if state.hovered == name or is_focused then
                        ass:new_event(); ass:append(shape_style(COL.white, a(0xC4))); ass:pos(0, 0)
                        ass:draw_start(); ass:round_rect_cw(px1 + 5, ry1 + 2, px2 - 5, ry2 - 2, 7); ass:draw_stop()
                    end
                    if item.selected then
                        ass:new_event(); ass:append(shape_style(COL.accent, a(0))); ass:pos(px1 + 20, (ry1 + ry2) / 2)
                        ass:draw_start(); ass:round_rect_cw(-3.5, -3.5, 3.5, 3.5, 3.5); ass:draw_stop()
                    end
                    local label_color = item.selected and COL.accent or COL.white
                    ass:new_event()
                    ass:append(string.format("{\\an4\\fs14\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&\\clip(%d,%d,%d,%d)}",
                        DS.font, label_color, a(item.enabled == false and 0x86 or 0),
                        math.floor(px1 + 36), math.floor(ry1), math.floor(px2 - 10), math.floor(ry2)))
                    ass:pos(px1 + 36, (ry1 + ry2) / 2)
                    ass:append(ass_text(fit_text(item.label, 14, px2 - px1 - 52)))
                elseif item.kind == "status" then
                    ass:new_event()
                    ass:append(string.format("{\\an4\\fs12\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&\\clip(%d,%d,%d,%d)}",
                        DS.font, COL.white, a(0x35), math.floor(px1 + 12), math.floor(ry1),
                        math.floor(px2 - 9), math.floor(ry2)))
                    ass:pos(px1 + 12, (ry1 + ry2) / 2)
                    ass:append(ass_text(fit_text(item.text, 12, px2 - px1 - 24)))
                else
                    local control = item.control
                    local control_index = item.control_index
                    local focused_row = panel_active and editor.appearance_focus == control_index
                    local label_w = math.min(100, math.max(64, (px2 - px1) * 0.24))
                    local label_x = px1 + 12
                    local buttons_x1 = label_x + label_w + 4
                    local buttons_x2 = px2 - 10
                    ass:new_event()
                    ass:append(string.format("{\\an4\\fs11\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&\\clip(%d,%d,%d,%d)}",
                        DS.font, COL.white, a(0x30), math.floor(label_x), math.floor(ry1),
                        math.floor(buttons_x1 - 3), math.floor(ry2)))
                    ass:pos(label_x, (ry1 + ry2) / 2)
                    ass:append(ass_text(fit_text(control.label, 11, label_w)))
                    local choices = control.choices or {}
                    local choice_gap = 2
                    local button_w = (#choices > 0 and (buttons_x2 - buttons_x1 - choice_gap * (#choices - 1)) / #choices or 0)
                    for choice_index, option in ipairs(choices) do
                        local bx1 = buttons_x1 + (choice_index - 1) * (button_w + choice_gap)
                        local bx2 = bx1 + button_w
                        local name = "appearance_" .. option.id
                        add_editor_hitbox(name, { x1 = bx1, y1 = ry1 + 2, x2 = bx2, y2 = ry2 - 2,
                            enabled = option.enabled ~= false, selected = option.selected == true })
                        editor.control_hit_actions[name] = {
                            choice = option, row_index = control_index, choice_index = choice_index,
                        }
                        local focused_choice = focused_row and editor.choice_focus == choice_index
                        if option.selected or state.hovered == name or focused_choice then
                            local fill = option.selected and COL.accent or COL.white
                            local alpha = option.selected and 0xA0 or 0xCF
                            ass:new_event(); ass:append(shape_style(fill, a(alpha))); ass:pos(0, 0)
                            ass:draw_start(); ass:round_rect_cw(bx1, ry1 + 2, bx2, ry2 - 2, 5); ass:draw_stop()
                        end
                        local text_alpha = option.enabled == false and 0x70 or 0
                        ass:new_event()
                        ass:append(string.format("{\\an5\\fs10\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&\\clip(%d,%d,%d,%d)}",
                            DS.font, COL.white, a(text_alpha), math.floor(bx1 + 2), math.floor(ry1 + 2),
                            math.floor(bx2 - 2), math.floor(ry2 - 2)))
                        ass:pos((bx1 + bx2) / 2, (ry1 + ry2) / 2)
                        ass:append(ass_text(fit_text(option.label, 10, button_w - 8)))
                    end
                end
            end
        end
    end

    local function draw_column(px1, px2, panel_kind, visible_rows, can_scroll, scroll,
                               max_scroll, footer_height)
        draw_panel_rows(px1, px2, panel_kind, panel_y1, header_height, visible_rows,
            panel_kind == "tracks" and editor.track_scroll or editor.appearance_scroll)
        draw_scroll_controls(px1, px2, panel_y2, footer_height,
            panel_kind == "tracks" and "subtitle_tracks" or "subtitle_appearance",
            can_scroll, scroll, max_scroll)
    end

    popup_background()
    if dual then
        draw_column(x1, x1 + panel_width, "tracks", track_visible_rows, track_overflow,
            editor.track_scroll, track_max_scroll, track_footer)
        draw_column(appearance_x1, x2, "appearance", appearance_visible_rows, appearance_overflow,
            editor.appearance_scroll, appearance_max_scroll, appearance_footer)
        hitboxes.subtitle_tracks_panel = { x1 = x1, y1 = panel_y1, x2 = x1 + panel_width, y2 = panel_y2 }
        hitboxes.subtitle_appearance_panel = { x1 = appearance_x1, y1 = panel_y1, x2 = x2, y2 = panel_y2 }
        hitboxes.subtitle_menu_panel = nil
        hitboxes.subtitle_tab_tracks, hitboxes.subtitle_tab_appearance = nil, nil
    else
        local half = (x2 - x1) / 2
        tab_button("subtitle_tab_tracks", "Tracks", x1, x1 + half, panel_y1, editor.active_panel == "tracks")
        tab_button("subtitle_tab_appearance", "Appearance", x1 + half, x2, panel_y1,
            editor.active_panel == "appearance")
        hitboxes.subtitle_tracks_panel, hitboxes.subtitle_appearance_panel = nil, nil
        hitboxes.subtitle_menu_panel = frame
        if editor.active_panel == "tracks" then
            draw_column(x1, x2, "tracks", track_visible_rows, track_overflow,
                editor.track_scroll, track_max_scroll, track_footer)
        else
            draw_column(x1, x2, "appearance", appearance_visible_rows, appearance_overflow,
                editor.appearance_scroll, appearance_max_scroll, appearance_footer)
        end
    end
end

local function render_menu(ass, a, W, bar_top)
    if not state.menu.open then
        hitboxes.menu_area = nil
        hitboxes.subtitle_popup_frame = nil
        hitboxes.subtitle_tracks_panel, hitboxes.subtitle_appearance_panel, hitboxes.subtitle_menu_panel = nil, nil, nil
        hitboxes.subtitle_tab_tracks, hitboxes.subtitle_tab_appearance = nil, nil
        return
    end
    if state.menu.kind == "subtitle" then
        render_subtitle_editor(ass, a, W, bar_top)
        return
    end
    local items = build_menu_items(state.menu.kind)
    state.menu.items = items
    if #items == 0 then items = {{label = "No tracks available", enabled = false}} end
    state.menu.items = items

    local mw = math.min(MENU.width, W - DS.bar_pad_x * 2)
    local max_content_h = math.max(MENU.row_h, bar_top - MENU.top_margin - MENU.title_h - MENU.pad - MENU.scroll_h - 12)
    local visible_count = math.max(1, math.min(#items, math.floor(max_content_h / MENU.row_h)))
    local can_scroll = #items > visible_count
    state.menu.scroll = clamp(state.menu.scroll or 0, 0, math.max(0, #items - visible_count))
    state.menu.visible_start = state.menu.scroll + 1
    state.menu.visible_count = visible_count

    local mh = MENU.title_h + visible_count * MENU.row_h + MENU.pad + (can_scroll and MENU.scroll_h or 0)
    local anchor = hitboxes[state.menu.kind]
    local ax = anchor and (anchor.x1 + anchor.x2) / 2 or (W - 160)
    local mx1 = clamp(ax - mw / 2, DS.bar_pad_x, W - DS.bar_pad_x - mw)
    local my2 = bar_top - 12
    local my1 = my2 - mh
    hitboxes.menu_area = { x1 = mx1, y1 = my1, x2 = mx1 + mw, y2 = my2 }

    -- Panel background
    ass:new_event()
    ass:append(shape_style(COL.black, a(0x14)))
    ass:pos(0, 0)
    ass:draw_start(); ass:round_rect_cw(mx1, my1, mx1 + mw, my2, 12); ass:draw_stop()

    -- Title
    ass:new_event()
    ass:append(string.format("{\\an4\\fs20\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}",
                             DS.font, COL.white, a(0x30)))
    ass:pos(mx1 + 18, my1 + MENU.title_h / 2 + 2)
    ass:append(MENU_TITLES[state.menu.kind] or "")

    if can_scroll then
        local count_text = string.format("%d–%d / %d", state.menu.visible_start,
                                         state.menu.visible_start + visible_count - 1, #items)
        ass:new_event()
        ass:append(string.format("{\\an6\\fs15\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}",
                                 DS.font, COL.white, a(0x70)))
        ass:pos(mx1 + mw - 18, my1 + MENU.title_h / 2 + 2)
        ass:append(count_text)
    end

    -- Rows
    for visual = 1, visible_count do
        local i = state.menu.visible_start + visual - 1
        local item = items[i]
        local ry1 = my1 + MENU.title_h + (visual - 1) * MENU.row_h
        local ry2 = ry1 + MENU.row_h
        hitboxes["menu_row_" .. visual] = { x1 = mx1, y1 = ry1, x2 = mx1 + mw, y2 = ry2, item_index = i }
        local hovered = (state.hovered == "menu_row_" .. visual) or state.menu_focus == i

        if hovered then
            ass:new_event()
            ass:append(shape_style(COL.white, a(0xC4)))
            ass:pos(0, 0)
            ass:draw_start()
            ass:round_rect_cw(mx1 + 6, ry1 + 3, mx1 + mw - 6, ry2 - 3, 8)
            ass:draw_stop()
        end

        -- Selected dot
        if item.selected then
            ass:new_event()
            ass:append(shape_style(COL.accent, a(0)))
            ass:pos(mx1 + 22, (ry1 + ry2) / 2)
            ass:draw_start(); ass:round_rect_cw(-4, -4, 4, 4, 4); ass:draw_stop()
        end

        -- Label
        local lcol = item.selected and COL.accent or COL.white
        ass:new_event()
        ass:append(string.format("{\\an4\\fs18\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&\\clip(%d,%d,%d,%d)}",
                                 DS.font, lcol, a(item.enabled == false and 0x86 or 0),
                                 math.floor(mx1 + 40), math.floor(ry1), math.floor(mx1 + mw - 12), math.floor(ry2)))
        ass:pos(mx1 + 40, (ry1 + ry2) / 2)
        ass:append(ass_text(fit_text(item.label, 18, mw - 58)))
    end

    if can_scroll then
        local sy1, sy2 = my2 - MENU.scroll_h, my2
        local half = mw / 2
        hitboxes.menu_scroll_up = { x1 = mx1, y1 = sy1, x2 = mx1 + half, y2 = sy2 }
        hitboxes.menu_scroll_down = { x1 = mx1 + half, y1 = sy1, x2 = mx1 + mw, y2 = sy2 }

        ass:new_event()
        ass:append(shape_style(COL.white, a(0xDD)))
        ass:pos(0, 0)
        ass:draw_start(); ass:rect_cw(mx1 + 10, sy1, mx1 + mw - 10, sy1 + 1); ass:draw_stop()

        local up_col = state.menu.scroll > 0 and COL.white or COL.track
        local down_col = state.menu.scroll < (#items - visible_count) and COL.white or COL.track
        if state.hovered == "menu_scroll_up" and state.menu.scroll > 0 then up_col = COL.accent end
        if state.hovered == "menu_scroll_down" and state.menu.scroll < (#items - visible_count) then down_col = COL.accent end

        ass:new_event()
        ass:append(string.format("{\\an5\\fs18\\b1\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}",
                                 DS.font, up_col, a(0)))
        ass:pos(mx1 + mw * 0.25, sy1 + MENU.scroll_h / 2 + 1)
        ass:append("▲")

        ass:new_event()
        ass:append(string.format("{\\an5\\fs18\\b1\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}",
                                 DS.font, down_col, a(0)))
        ass:pos(mx1 + mw * 0.75, sy1 + MENU.scroll_h / 2 + 1)
        ass:append("▼")
    else
        hitboxes.menu_scroll_up, hitboxes.menu_scroll_down = nil, nil
    end
end

open_menu = function(kind)
    if state.menu.open and state.menu.kind == kind then
        state.menu.open = false
    else
        state.menu.open, state.menu.kind = true, kind
        state.menu.scroll = 0
        if kind == "subtitle" then
            local editor = state.subtitle_editor
            editor.active_panel = "tracks"
            editor.track_scroll, editor.appearance_scroll = 0, 0
            editor.scroll_focused_track_on_open = true
            editor.appearance_focus, editor.choice_focus = 1, 1
            state.menu.items = build_menu_items("subtitle")
            editor.track_focus = 1
            for index, item in ipairs(state.menu.items) do
                if item.selected then editor.track_focus = index end
            end
        end
    end
    state.menu_focus = nil
    enable_menu_keys()
    register_activity()
    request_tick()
end

local function close_menu()
    if state.menu.open then
        state.menu.open = false
        state.menu_focus = nil
        enable_menu_keys()
        request_tick()
    end
end

--------------------------------------------------------------------------------
-- Thumbfast integration (patched worker draws its own companion overlay)
--------------------------------------------------------------------------------

local function thumb_usable()
    local tf = state.thumbfast
    return tf and tf.available and not tf.disabled and (tf.width or 0) > 0 and (tf.height or 0) > 0
end

local function thumb_virtual_size()
    local tf = state.thumbfast
    if not tf then return 0, 0 end
    return tf.width * state.scale, tf.height * state.scale
end

clear_thumb = function()
    if state.thumb_shown then mp.commandv("script-message-to", "thumbfast", "clear") end
    state.thumb_shown = false
    state.thumb_request = nil
end

local function request_thumb(time, x_v, top_v)
    local rx = math.floor(to_real(x_v) + 0.5)
    local ry = math.floor(to_real(top_v) + 0.5)
    local signature = tostring(time) .. ":" .. rx .. ":" .. ry
    if state.thumb_request == signature then return end
    state.thumb_request = signature
    -- Explicit coordinates: thumbfast uses mpv's raw overlay API directly.
    mp.commandv("script-message-to", "thumbfast", "thumb",
                tostring(time), tostring(rx), tostring(ry))
    state.thumb_shown = true
end

local function render()
    hitboxes = {}
    local ass = assdraw.ass_new()

    local W, H = state.playresx, state.osd_h * state.scale
    local compact = W < 850
    local minimal = W < 600
    state.compact = compact
    update_subtitle_position()
    local alpha_mul = state.opacity            -- 0..1
    if alpha_mul <= 0 then
        clear_thumb()
        clear_logo()
        if overlay.data ~= "" then overlay.data = ""; overlay:update() end
        return
    end
    -- Convert opacity to an ASS alpha byte (00 opaque .. FF transparent).
    local function a(base) return math.floor(base + (0xFF - base) * (1 - alpha_mul)) end

    local bar_top = H - DS.bar_height

    ----------------------------------------------------------------------------
    -- Bottom gradient scrim
    ----------------------------------------------------------------------------
    draw_scrim(ass, W, bar_top - 56, H, DS.scrim_alpha, a)

    ----------------------------------------------------------------------------
    -- Top bar: title + window controls (top scrim fades downward)
    ----------------------------------------------------------------------------
    do
        local bands = 12
        local h = DS.top_height / bands
        for i = 0, bands - 1 do
            local frac = (i + 1) / bands            -- 0 opaque at top .. 1 transparent at bottom
            local band_alpha = math.floor(DS.top_alpha + (0xFF - DS.top_alpha) * frac)
            ass:new_event()
            ass:append(shape_style(COL.black, a(band_alpha)))
            ass:pos(0, 0)
            ass:draw_start(); ass:rect_cw(0, i * h, W, (i + 1) * h + 1); ass:draw_stop()
        end
        local top_y = DS.top_height / 2
        if logo_available() then
            local lw, lh = logo_virtual_size(math.min(W * 0.42, 420), 42)
            render_logo(DS.bar_pad_x, top_y - lh / 2 - 1, lw, lh)
        elseif state.title and #state.title > 0 then
            clear_logo()
            ass:new_event()
            ass:append(string.format("{\\an4\\fs%d\\b1\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&\\clip(%d,0,%d,%d)}",
                                     DS.title_size, DS.font, COL.white, a(0),
                                     DS.bar_pad_x, math.floor(W - 150), DS.top_height))
            ass:pos(DS.bar_pad_x, top_y - 2)
            ass:append(ass_text(fit_text(state.title, DS.title_size, W - 170)))
        else
            clear_logo()
        end
        local clx = W - DS.bar_pad_x - DS.btn_size / 2
        local maxx = clx - 40
        local minx = maxx - 40
        local top_hit = DS.btn_size / 2
        hitboxes.close = { x1 = clx - top_hit, y1 = top_y - top_hit, x2 = clx + top_hit, y2 = top_y + top_hit }
        hitboxes.maximize = { x1 = maxx - top_hit, y1 = top_y - top_hit, x2 = maxx + top_hit, y2 = top_y + top_hit }
        hitboxes.minimize = { x1 = minx - top_hit, y1 = top_y - top_hit, x2 = minx + top_hit, y2 = top_y + top_hit }
        icon_minimize(ass, minx, top_y,
                      (state.hovered == "minimize") and COL.accent or COL.white, a(0))
        icon_window(ass, maxx, top_y,
                    (state.hovered == "maximize") and COL.accent or COL.white, a(0),
                    state.fullscreen or state.window_maximized)
        icon_close(ass, clx, top_y,
                   (state.hovered == "close") and COL.accent or COL.white, a(0))
    end

    ----------------------------------------------------------------------------
    -- Seekbar row
    ----------------------------------------------------------------------------
    local sb_x1 = DS.bar_pad_x
    local sb_x2 = W - DS.bar_pad_x
    local sb_w  = sb_x2 - sb_x1
    local sb_y  = H - 42
    local sb_hh = DS.seek_height / 2
    -- Compact 20-unit center spacing, with separate seek/button hit regions.
    hitboxes.seekbar = { x1 = sb_x1, y1 = sb_y - 10, x2 = sb_x2, y2 = sb_y + 8 }

    local dur = (state.duration and state.duration > 0) and state.duration or nil

    -- Small now-playing identity directly above the progress bar. For episodes this
    -- is the forced media title from Swift: “Series · S1E2 · Episode Name”. Movies
    -- use their media name. Clipped to the seekbar width so it never hits controls.
    if state.title and #state.title > 0 then
        ass:new_event()
        ass:append(string.format("{\\an1\\fs%d\\b1\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&\\clip(%d,%d,%d,%d)}",
                                 DS.now_title_size, DS.font, COL.white, a(0x24),
                                 math.floor(sb_x1), math.floor(sb_y - 28), math.floor(sb_x2), math.floor(sb_y - 8)))
        ass:pos(sb_x1, sb_y - 14)
        ass:append(ass_text(fit_text(state.title, DS.now_title_size, sb_w)))
    end

    local function time_to_x(t)
        if not dur then return sb_x1 end
        return sb_x1 + sb_w * clamp(t / dur, 0, 1)
    end

    -- Track background
    ass:new_event()
    ass:append(shape_style(COL.track, a(DS.track_alpha)))
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(sb_x1, sb_y - sb_hh, sb_x2, sb_y + sb_hh, DS.corner_r)
    ass:draw_stop()

    -- Buffered (cached) ranges: a subtle accent wash plus a soft white core keeps
    -- cache state readable over dark scenes without competing with played progress.
    if dur then
        for _, r in ipairs(state.cache_ranges) do
            local rx1, rx2 = time_to_x(r.start), time_to_x(r.stop)
            if rx2 - rx1 >= 1 then
                ass:new_event()
                ass:append(shape_style(COL.accent, a(DS.buffer_alpha)))
                ass:pos(0, 0)
                ass:draw_start()
                ass:rect_cw(rx1, sb_y - sb_hh - 1, rx2, sb_y + sb_hh + 1)
                ass:draw_stop()

                ass:new_event()
                ass:append(shape_style(COL.white, a(DS.buffer_hi_alpha)))
                ass:pos(0, 0)
                ass:draw_start()
                ass:rect_cw(rx1, sb_y - sb_hh, rx2, sb_y + sb_hh)
                ass:draw_stop()
            end
        end
    end

    -- Progress fill
    local frac = (state.drag == "seek") and (seekbar_fraction_at(state.mouse_x) or seek_fraction()) or seek_fraction()
    local fill_x = sb_x1 + sb_w * frac
    ass:new_event()
    ass:append(shape_style(COL.accent, a(0)))
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(sb_x1, sb_y - sb_hh, fill_x, sb_y + sb_hh, DS.corner_r)
    ass:draw_stop()

    -- Solar signature at the live edge of playback: replaces the old blue-only feel
    -- with Solfin's sun motif while staying tiny enough not to fight thumbnails/chapters.
    if dur and frac > 0.006 then
        icon_solar_mark(ass, fill_x, sb_y, 3.2, a, state.hovered == "seekbar" or state.drag == "seek")
    end

    -- Chapter ticks
    if dur and #state.chapters > 1 then
        for _, c in ipairs(state.chapters) do
            if c.time > 0 and c.time < dur then
                local cx = time_to_x(c.time)
                ass:new_event()
                ass:append(shape_style(COL.black, a(0x40)))
                ass:pos(0, 0)
                ass:draw_start()
                ass:rect_cw(cx - 1, sb_y - sb_hh, cx + 1, sb_y + sb_hh)
                ass:draw_stop()
            end
        end
    end

    -- Handle (shown on hover/drag)
    if state.hovered == "seekbar" or state.drag == "seek" then
        ass:new_event()
        ass:append(shape_style(COL.accent, a(0)))
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(fill_x - DS.seek_handle_r, sb_y - DS.seek_handle_r,
                          fill_x + DS.seek_handle_r, sb_y + DS.seek_handle_r, DS.seek_handle_r)
        ass:draw_stop()
    end

    -- Hover tooltip: thumbnail + time (+ chapter name) at the cursor position
    if can_seek() and (state.hovered == "seekbar" or state.drag == "seek") and state.mouse_x >= 0 then
        local hx = clamp(state.mouse_x, sb_x1, sb_x2)
        local ht = clamp((hx - sb_x1) / sb_w, 0, 1) * dur
        local label = format_time(ht)
        local chap = chapter_at(ht)
        if chap and #chap > 0 then label = label .. "  ·  " .. chap end

        local pad = 10
        local fs = 18
        label = fit_text(label, fs, sb_w - pad * 2)
        local tw = math.min(sb_w, estimate_text_width(label, fs) + pad * 2)
        local th = fs + pad
        local tx = clamp(hx, sb_x1 + tw / 2, sb_x2 - tw / 2)
        local ty = sb_y - 22 - th

        -- Thumbnail frame above the pill, only once the requested sheet is ready.
        local preview_w, preview_h = thumb_virtual_size()
        if thumb_usable() and preview_w + 6 <= sb_w and preview_h + 6 < ty - DS.top_height then
            local border = 3
            local tw_v, th_v = thumb_virtual_size()
            local cx_v = clamp(hx, sb_x1 + tw_v / 2 + border, sb_x2 - tw_v / 2 - border)
            local fb = ty - 8                       -- frame bottom
            local ft = fb - th_v - border * 2       -- frame top
            local fx1 = cx_v - tw_v / 2 - border

            ass:new_event()
            ass:append(string.format("{\\bord%d\\shad0\\1c&H%s&\\1a&H%02X&\\3c&H%s&\\3a&H%02X&}",
                                     2, COL.black, a(0x10), COL.white, a(0x80)))
            ass:pos(0, 0)
            ass:draw_start()
            ass:round_rect_cw(fx1, ft, fx1 + tw_v + border * 2, fb, 8)
            ass:draw_stop()
            request_thumb(ht, cx_v - tw_v / 2, ft + border)
        else
            clear_thumb()
        end

        ass:new_event()
        ass:append(shape_style(COL.black, a(0x20)))
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(tx - tw / 2, ty, tx + tw / 2, ty + th, 5)
        ass:draw_stop()

        ass:new_event()
        ass:append(string.format("{\\an5\\fs%d\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}",
                                 fs, DS.font, COL.white, a(0)))
        ass:pos(tx, ty + th / 2)
        ass:append(ass_text(label))
    else
        clear_thumb()
    end

    ----------------------------------------------------------------------------
    -- Button row (play/pause + jump) and timecodes
    ----------------------------------------------------------------------------
    local row_y = H - 22
    local cx = DS.bar_pad_x + DS.btn_size / 2

    -- Skip-back
    local function place_button(name)
        local box = { x1 = cx - DS.btn_size / 2, y1 = row_y - 10,
                      x2 = cx + DS.btn_size / 2, y2 = row_y + DS.btn_size / 2 }
        hitboxes[name] = box
        return box
    end

    local col_for = function(name)
        if (name == "skip_back" or name == "skip_fwd") and not can_seek() then return COL.track end
        return (state.hovered == name) and COL.accent or COL.white
    end

    -- Previous queued item. Disabled when there is no previous episode.
    if not compact then
        place_button("prev")
        local prev_enabled = state.queue_index > 0 or ((state.time_pos or 0) > 5)
        icon_queue_prev_next(ass, cx, row_y,
                             prev_enabled and col_for("prev") or COL.track,
                             a(prev_enabled and 0 or 0x86), false)
        cx = cx + DS.btn_size + DS.btn_gap
    end

    -- Skip back: text is cleaner and more legible than tiny custom vector arrows.
    place_button("skip_back")
    ass:new_event()
    ass:append(string.format("{\\an5\\fs%d\\b1\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}",
                             DS.control_size, DS.font, col_for("skip_back"), a(can_seek() and 0 or 0x86)))
    ass:pos(cx, row_y)
    ass:append("−" .. tostring(user_opts.jump_amount))

    cx = cx + DS.btn_size + DS.btn_gap

    -- Play / pause
    place_button("playpause")
    ass:new_event()
    ass:append(shape_style(col_for("playpause"), a(0)))
    ass:pos(cx, row_y)
    ass:draw_start()
    if state.pause then
        local s = DS.icon_size * 0.34
        ass:move_to(-s * 0.62, -s); ass:line_to(s * 0.85, 0); ass:line_to(-s * 0.62, s)
    else
        local s = DS.icon_size * 0.34
        local bw = s * 0.45
        ass:rect_cw(-s * 0.75, -s, -s * 0.75 + bw, s)
        ass:rect_cw(s * 0.75 - bw, -s, s * 0.75, s)
    end
    ass:draw_stop()

    cx = cx + DS.btn_size + DS.btn_gap

    -- Skip forward
    place_button("skip_fwd")
    ass:new_event()
    ass:append(string.format("{\\an5\\fs%d\\b1\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}",
                             DS.control_size, DS.font, col_for("skip_fwd"), a(can_seek() and 0 or 0x86)))
    ass:pos(cx, row_y)
    ass:append("+" .. tostring(user_opts.jump_amount))

    cx = cx + DS.btn_size + DS.btn_gap

    -- Next queued item. Disabled when this is the end of the queue.
    if not compact then
        place_button("next")
        local has_next = state.queue_index + 1 < state.queue_count
        icon_queue_prev_next(ass, cx, row_y,
                             has_next and col_for("next") or COL.track,
                             a(has_next and 0 or 0x86), true)
    end

    -- Timecodes (position / duration), left cluster
    local pos_txt = format_time(state.time_pos)
    local dur_txt = format_time(state.duration)
    ass:new_event()
    ass:append(string.format("{\\an4\\fs%d\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}",
                             DS.time_size, DS.font, COL.white, a(0)))
    ass:pos(cx + DS.btn_size / 2 + 14, row_y)
    ass:append(pos_txt .. "  /  " .. dur_txt)

    -- Right cluster (right → left): fullscreen, media info, volume(+slider), subtitle, tracks, speed
    local function place_at(name, bx)
        hitboxes[name] = { x1 = bx - DS.btn_size / 2, y1 = row_y - 10,
                           x2 = bx + DS.btn_size / 2, y2 = row_y + DS.btn_size / 2 }
    end
    local function menu_col(name)
        return (state.hovered == name or (state.menu.open and state.menu.kind == name))
               and COL.accent or COL.white
    end
    local rx = W - DS.bar_pad_x - DS.btn_size / 2

    -- Fullscreen (rightmost)
    place_at("fullscreen", rx)
    icon_fullscreen(ass, rx, row_y,
                    (state.hovered == "fullscreen") and COL.accent or COL.white, a(0), state.fullscreen)
    rx = rx - (DS.btn_size + DS.btn_gap)

    if not compact then
        -- Media info toggle
        place_at("media_info", rx)
        ass:new_event()
        ass:append(string.format("{\\an5\\fs%d\\b1\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}",
                                 DS.control_size, DS.font,
                                 (state.hovered == "media_info") and COL.accent or COL.white, a(0)))
        ass:pos(rx, row_y)
        ass:append("i")
        rx = rx - (DS.btn_size + DS.btn_gap)
    end

    -- Volume speaker
    place_at("volume", rx)
    local vhover = (state.hovered == "volume" or state.hovered == "volslider" or state.drag == "volume")
    icon_volume(ass, rx, row_y, vhover and COL.accent or COL.white, a(0),
                state.mute, state.mute and 0 or state.volume)

    -- Volume slider (to the left of the speaker)
    local vs_y  = row_y
    local vs_x2 = rx - DS.btn_size / 2 - 8
    local vs_x1 = vs_x2 - DS.vol_slider_w
    if not compact then
    hitboxes.volslider = { x1 = vs_x1, y1 = vs_y - 10, x2 = vs_x2, y2 = vs_y + 12 }
    local vfrac = state.mute and 0 or clamp(state.volume / state.volume_max, 0, 1)
    local vfx = vs_x1 + (vs_x2 - vs_x1) * vfrac
    ass:new_event()
    ass:append(shape_style(COL.white, a(DS.track_alpha)))
    ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(vs_x1, vs_y - 2, vs_x2, vs_y + 2, 2); ass:draw_stop()
    ass:new_event()
    ass:append(shape_style(COL.accent, a(0)))
    ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(vs_x1, vs_y - 2, vfx, vs_y + 2, 2); ass:draw_stop()
    if vhover then
        ass:new_event()
        ass:append(shape_style(COL.accent, a(0)))
        ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(vfx - 5, vs_y - 5, vfx + 5, vs_y + 5, 5); ass:draw_stop()
    end
    rx = vs_x1 - DS.btn_gap - DS.btn_size / 2

    local normal_x = vs_x1 + DS.vol_slider_w * math.min(100 / state.volume_max, 1)
    ass:new_event(); ass:append(shape_style(COL.white, a(0x40))); ass:pos(0, 0)
    ass:draw_start(); ass:rect_cw(normal_x - 0.5, vs_y - 4, normal_x + 0.5, vs_y + 4); ass:draw_stop()

    -- Subtitles: compact CC label avoids ambiguous glyphs.
    place_at("subtitle", rx)
    ass:new_event()
    ass:append(string.format("{\\an5\\fs%d\\b1\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}",
                             DS.control_size, DS.font, menu_col("subtitle"), a(0)))
    ass:pos(rx, row_y)
    ass:append("CC")
    rx = rx - (DS.btn_size + DS.btn_gap)

    -- Audio tracks: compact language/audio label instead of a decorative icon.
    place_at("audio", rx)
    ass:new_event()
    ass:append(string.format("{\\an5\\fs%d\\b1\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}",
                             DS.control_size, DS.font, menu_col("audio"), a(0)))
    ass:pos(rx, row_y)
    ass:append("A")
    rx = rx - (DS.btn_size + DS.btn_gap)

    else
        rx = rx - (DS.btn_size + DS.btn_gap)
        place_at("more", rx)
        ass:new_event()
        ass:append(string.format("{\\an5\\fs20\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}", DS.font, menu_col("more"), a(0)))
        ass:pos(rx, row_y); ass:append("⋯")
        rx = rx - 48
    end

    -- Keep speed directly available except in the narrowest layout.
    if not minimal then
        local sp_w = 44
        hitboxes.speed = { x1 = rx - sp_w / 2, y1 = row_y - 10,
                           x2 = rx + sp_w / 2, y2 = row_y + DS.btn_size / 2 }
        local spcol = (state.hovered == "speed" or (state.menu.open and state.menu.kind == "speed")
                       or math.abs(state.speed - 1.0) > 0.01) and COL.accent or COL.white
        ass:new_event()
        ass:append(string.format("{\\an5\\fs%d\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}",
                                 DS.control_size, DS.font, spcol, a(0)))
        ass:pos(rx, row_y)
        ass:append(speed_text(state.speed))
    end

    -- Popup menu (drawn last so it sits above the bar)
    render_menu(ass, a, W, bar_top)

    local function pill(text, x, y, max_w)
        text = fit_text(text, 15, max_w - 24)
        local width = math.min(max_w, estimate_text_width(text, 15) + 24)
        x = clamp(x, width / 2 + 8, W - width / 2 - 8)
        ass:new_event(); ass:append(shape_style(COL.black, a(0x18))); ass:pos(0, 0)
        ass:draw_start(); ass:round_rect_cw(x - width / 2, y - 16, x + width / 2, y + 16, 6); ass:draw_stop()
        ass:new_event()
        ass:append(string.format("{\\an5\\fs15\\bord0\\shad0\\fn%s\\1c&H%s&\\1a&H%02X&}", DS.font, COL.white, a(0)))
        ass:pos(x, y); ass:append(ass_text(text))
    end
    if state.feedback and mp.get_time() < state.feedback_until then
        pill(state.feedback, W / 2, DS.top_height + 28, W - 40)
    end
    if not state.menu.open and state.hovered then
        local labels = {
            playpause = state.pause and "Play" or "Pause",
            prev = (state.time_pos or 0) > 5 and "Restart" or (state.queue_index > 0 and "Previous episode" or "No previous episode"),
            next = state.queue_index + 1 < state.queue_count and "Next episode" or "No next episode",
            skip_back = can_seek() and ("Back " .. user_opts.jump_amount .. " seconds") or "Seeking unavailable",
            skip_fwd = can_seek() and ("Forward " .. user_opts.jump_amount .. " seconds") or "Seeking unavailable",
            audio = "Audio", subtitle = "Subtitles", speed = "Playback speed", more = "More controls",
            media_info = "Playback information", fullscreen = state.fullscreen and "Exit fullscreen" or "Enter fullscreen",
            minimize = "Minimize", maximize = (state.fullscreen or state.window_maximized) and "Restore window" or "Maximize window",
            close = "Close playback", volume = state.mute and "Unmute" or "Mute",
            volslider = "Volume " .. math.floor(state.volume + 0.5) .. "%" .. (state.volume > 100 and " · Boost" or ""),
            seekbar = not can_seek() and "Seeking unavailable" or nil,
        }
        local text = labels[state.hovered]
        local box = hitboxes[state.hovered]
        if text and box then
            pill(text, (box.x1 + box.x2) / 2, box.y1 < DS.top_height and DS.top_height + 24 or bar_top - 24, W - 40)
        end
    end

    local res_x, res_y = math.floor(W), math.floor(H)
    if overlay.data ~= ass.text or overlay.res_x ~= res_x or overlay.res_y ~= res_y then
        overlay.res_x, overlay.res_y = res_x, res_y
        overlay.data = ass.text
        overlay:update()
    end
end

--------------------------------------------------------------------------------
-- Hover / hit resolution
--------------------------------------------------------------------------------

local function resolve_hover()
    local x, y = state.mouse_x, state.mouse_y
    local prev = state.hovered
    state.hovered = nil
    local names = {}
    -- Menu controls/rows take precedence when the popup is open.
    if state.menu.open and state.menu.kind == "subtitle" then
        for _, name in ipairs(state.subtitle_editor.hitbox_names or {}) do names[#names + 1] = name end
    elseif state.menu.open and state.menu.items then
        names[#names + 1] = "menu_scroll_up"
        names[#names + 1] = "menu_scroll_down"
        local visible_count = state.menu.visible_count or #state.menu.items
        for i = 1, visible_count do names[#names + 1] = "menu_row_" .. i end
    end
    for _, n in ipairs({ "close", "maximize", "minimize", "playpause", "prev", "skip_back", "skip_fwd", "next", "speed", "audio",
                         "subtitle", "media_info", "fullscreen", "volume", "volslider", "more", "seekbar" }) do
        names[#names + 1] = n
    end
    for _, name in ipairs(names) do
        if point_in(hitboxes[name], x, y) then
            state.hovered = name
            break
        end
    end
    if state.menu.open and point_in(hitboxes.menu_area, x, y) and not state.hovered then
        state.hovered = "menu_area"
    end
    if state.hovered ~= prev then
        if prev == "seekbar" and state.hovered ~= "seekbar" and state.drag ~= "seek" then
            clear_thumb()
        end
        request_tick()
    end
end

--------------------------------------------------------------------------------
-- Tick
--------------------------------------------------------------------------------

local function tick()
    state.tick_last = mp.get_time()

    if state.osd_h == 0 then
        -- No dimensions yet; try again shortly.
        return
    end

    -- Auto-hide when idle (unless paused, dragging, or a menu is open).
    if state.visible and not state.anim and not state.drag
       and not state.pause and not state.menu.open then
        local idle = (mp.get_time() - state.show_time) * 1000
        if idle >= user_opts.hidetimeout and state.hovered == nil then
            begin_hide()
        end
    end

    local animating = advance_opacity()
    resolve_hover()
    render()

    -- Keep ticking while animating or visible (for the auto-hide countdown).
    if animating or state.drag then
        state.tick_timer.timeout = 1 / 60
        state.tick_timer:resume()
    elseif state.visible then
        -- Property changes refresh playback; idle UI only checks deadlines.
        state.tick_timer.timeout = 0.1
        state.tick_timer:resume()
    end
end

state.tick_timer = mp.add_timeout(0.1, tick)
state.tick_timer:kill()

--------------------------------------------------------------------------------
-- Input: pointer + click section
--------------------------------------------------------------------------------

local function update_mouse()
    local mx, my = mp.get_mouse_pos()
    if mx and my and state.osd_h > 0 and state.mouse_in_window ~= false then
        state.mouse_x = to_virt(mx)
        state.mouse_y = to_virt(my)
    else
        state.mouse_x, state.mouse_y = -1, -1
        clear_thumb()
    end
end

local function do_seek(frac)
    if not can_seek() then return end
    local flags = user_opts.seek_precise and "absolute+exact" or "absolute+keyframes"
    mp.commandv("seek", state.duration * frac, flags)
    feedback("Seek to " .. format_time(state.duration * frac))
end

local function set_volume_from_x(x)
    local box = hitboxes.volslider
    if not box then return end
    local frac = clamp((x - box.x1) / (box.x2 - box.x1), 0, 1)
    local vol = math.floor(frac * state.volume_max + 0.5)
    mp.set_property_number("volume", vol)
    if state.mute and vol > 0 then mp.set_property_native("mute", false) end
end

local function on_mouse_move()
    update_mouse()
    if state.drag == "volume" then
        set_volume_from_x(state.mouse_x)
    end
    if state.mouse_in_window ~= false then register_activity() end
    if state.drag then request_tick() end
end

local function on_mbtn_down()
    update_mouse()
    register_activity()
    local mx, my = state.mouse_x, state.mouse_y
    -- Refresh geometry before testing a press, including after auto-hide/resize.
    if state.opacity <= 0 then state.opacity = 0.001 end
    render()
    resolve_hover()
    state.press_active, state.press_target = true, state.hovered
    if state.menu.open and point_in(hitboxes.menu_area, mx, my) then return end
    if point_in(hitboxes.seekbar, mx, my) and can_seek() then
        close_menu()
        state.drag = "seek"
        request_tick()
    elseif point_in(hitboxes.volslider, mx, my) then
        state.drag = "volume"
        set_volume_from_x(mx)
        request_tick()
    end
end

local function handle_subtitle_editor_click(mx, my)
    local editor = state.subtitle_editor
    if point_in(hitboxes.subtitle_tab_tracks, mx, my) then
        editor.active_panel = "tracks"; request_tick(); return true
    elseif point_in(hitboxes.subtitle_tab_appearance, mx, my) then
        editor.active_panel = "appearance"; request_tick(); return true
    end

    for _, prefix in ipairs({ "subtitle_tracks", "subtitle_appearance" }) do
        local scroll = prefix == "subtitle_tracks" and editor.track_scroll or editor.appearance_scroll
        local visible = prefix == "subtitle_tracks" and editor.track_visible_count or editor.appearance_visible_count
        local total = prefix == "subtitle_tracks" and editor.track_total_count or editor.appearance_total_count
        local key = prefix == "subtitle_tracks" and "track_scroll" or "appearance_scroll"
        local up_name, down_name = prefix .. "_scroll_up", prefix .. "_scroll_down"
        local max_scroll = math.max(0, total - (visible or 1))
        if point_in(hitboxes[up_name], mx, my) then
            editor[key] = clamp(scroll - math.max(1, (visible or 1) - 1), 0, max_scroll)
            request_tick(); return true
        elseif point_in(hitboxes[down_name], mx, my) then
            editor[key] = clamp(scroll + math.max(1, (visible or 1) - 1), 0, max_scroll)
            request_tick(); return true
        end
    end

    local visible_tracks = editor.track_visible_count or 0
    for visual = 1, visible_tracks do
        local name = "subtitle_track_row_" .. tostring(editor.track_scroll + visual)
        local box = hitboxes[name]
        if point_in(box, mx, my) then
            local item = state.menu.items[box.item_index]
            if item then apply_menu_item(item) end
            request_tick(); return true
        end
    end

    for _, name in ipairs(editor.hitbox_names or {}) do
        local action = editor.control_hit_actions[name]
        if action and point_in(hitboxes[name], mx, my) then
            editor.active_panel = "appearance"
            if action.reset then
                reset_subtitle_appearance()
            elseif action.choice and action.choice.enabled ~= false then
                editor.appearance_focus = action.row_index
                editor.choice_focus = action.choice_index
                if action.choice.apply then action.choice.apply() end
            end
            request_tick(); return true
        end
    end

    if point_in(hitboxes.subtitle_tracks_panel, mx, my) then editor.active_panel = "tracks"; request_tick(); return true end
    if point_in(hitboxes.subtitle_appearance_panel, mx, my) then editor.active_panel = "appearance"; request_tick(); return true end
    if point_in(hitboxes.menu_area, mx, my) then return true end
    return false
end

local function on_mbtn_up()
    update_mouse()
    local mx, my = state.mouse_x, state.mouse_y
    local pressed, target = state.press_active, state.press_target
    state.press_active, state.press_target = false, nil
    resolve_hover()
    if state.drag == "seek" then
        local frac = seekbar_fraction_at(mx)
        if frac then do_seek(frac) end
        state.drag = nil
        request_tick()
        return
    elseif state.drag == "volume" then
        state.drag = nil
        request_tick()
        return
    end
    if pressed and target ~= state.hovered then return end
    -- Click actions. Controls remain clickable while visible, and a click on
    -- the video itself toggles playback. Keep this active when the OSC has
    -- auto-hidden so the video can still be used as a pause/resume surface.

    -- The paired subtitle editor owns its track and control hitboxes.
    if state.menu.open and state.menu.kind == "subtitle" then
        if handle_subtitle_editor_click(mx, my) then request_tick(); return end
    -- Menu scrolling/row selection takes precedence for the other popup menus.
    elseif state.menu.open and state.menu.items then
        if point_in(hitboxes.menu_scroll_up, mx, my) then
            state.menu.scroll = clamp((state.menu.scroll or 0) - math.max(1, (state.menu.visible_count or 1) - 1),
                                      0, math.max(0, #state.menu.items - (state.menu.visible_count or #state.menu.items)))
            request_tick()
            return
        elseif point_in(hitboxes.menu_scroll_down, mx, my) then
            state.menu.scroll = clamp((state.menu.scroll or 0) + math.max(1, (state.menu.visible_count or 1) - 1),
                                      0, math.max(0, #state.menu.items - (state.menu.visible_count or #state.menu.items)))
            request_tick()
            return
        end
        local visible_count = state.menu.visible_count or #state.menu.items
        for visual = 1, visible_count do
            local box = hitboxes["menu_row_" .. visual]
            local item = box and state.menu.items[box.item_index or visual]
            if item and point_in(box, mx, my) then
                apply_menu_item(item)
                request_tick()
                return
            end
        end
        if point_in(hitboxes.menu_area, mx, my) then return end
    end

    if point_in(hitboxes.seekbar, mx, my) then
        if not can_seek() then feedback("Seeking unavailable") end
    elseif point_in(hitboxes.playpause, mx, my) then
        mp.commandv("cycle", "pause"); close_menu()
    elseif point_in(hitboxes.prev, mx, my) then
        if state.queue_index > 0 or ((state.time_pos or 0) > 5) then
            mp.commandv("script-message", "solfin-prev")
            feedback((state.time_pos or 0) > 5 and "Restart" or "Previous episode")
        else feedback("No previous episode") end
        close_menu()
    elseif point_in(hitboxes.skip_back, mx, my) then
        if can_seek() then
            mp.commandv("seek", -user_opts.jump_amount, "relative+exact")
            feedback("−" .. user_opts.jump_amount .. " seconds")
        else feedback("Seeking unavailable") end
        close_menu()
    elseif point_in(hitboxes.skip_fwd, mx, my) then
        if can_seek() then
            mp.commandv("seek", user_opts.jump_amount, "relative+exact")
            feedback("+" .. user_opts.jump_amount .. " seconds")
        else feedback("Seeking unavailable") end
        close_menu()
    elseif point_in(hitboxes.next, mx, my) then
        if state.queue_index + 1 < state.queue_count then
            mp.commandv("script-message", "solfin-next"); feedback("Next episode")
        else feedback("No next episode") end
        close_menu()
    elseif point_in(hitboxes.more, mx, my) then
        open_menu("more")
    elseif point_in(hitboxes.audio, mx, my) then
        open_menu("audio")
    elseif point_in(hitboxes.subtitle, mx, my) then
        open_menu("subtitle")
    elseif point_in(hitboxes.speed, mx, my) then
        open_menu("speed")
    elseif point_in(hitboxes.volume, mx, my) then
        mp.commandv("cycle", "mute"); close_menu()
    elseif point_in(hitboxes.media_info, mx, my) then
        mp.commandv("script-binding", "stats/display-stats-toggle"); close_menu()
    elseif point_in(hitboxes.fullscreen, mx, my) then
        mp.commandv("cycle", "fullscreen"); close_menu()
    elseif point_in(hitboxes.minimize, mx, my) then
        mp.set_property_native("window-minimized", true); close_menu()
    elseif point_in(hitboxes.maximize, mx, my) then
        -- macOS ignores window zoom while in native fullscreen. Restore out of
        -- fullscreen first; only toggle zoom when already in a normal window.
        if state.fullscreen then
            mp.set_property_native("fullscreen", false)
        else
            mp.commandv("cycle", "window-maximized")
        end
        close_menu()
    elseif point_in(hitboxes.close, mx, my) then
        mp.commandv("quit")
    elseif state.menu.open and not point_in(hitboxes.menu_area, mx, my) then
        -- Click outside the open panel dismisses it without also toggling
        -- playback.
        close_menu()
    elseif my >= state.osd_h * state.scale - DS.bar_height or my <= DS.top_height then
        -- Empty chrome is not a playback surface.
        close_menu()
    else
        -- Any unclaimed left click is on the video frame. This deliberately
        -- uses mpv's pause property so the IPC observer keeps the app state
        -- and Jellyfin progress reporting in sync.
        mp.commandv("cycle", "pause")
        close_menu()
    end
    request_tick()
end

local function on_wheel(delta)
    update_mouse()
    register_activity()
    if state.menu.open and state.menu.kind == "subtitle" and point_in(hitboxes.menu_area, state.mouse_x, state.mouse_y) then
        local editor = state.subtitle_editor
        local panel
        if editor.narrow then
            panel = editor.active_panel
        elseif point_in(hitboxes.subtitle_tracks_panel, state.mouse_x, state.mouse_y) then
            panel = "tracks"
        elseif point_in(hitboxes.subtitle_appearance_panel, state.mouse_x, state.mouse_y) then
            panel = "appearance"
        end
        if panel == "tracks" then
            local max_scroll = math.max(0, (editor.track_total_count or 0) - (editor.track_visible_count or 1))
            editor.track_scroll = clamp((editor.track_scroll or 0) + (delta > 0 and -3 or 3), 0, max_scroll)
        elseif panel == "appearance" then
            local max_scroll = math.max(0, (editor.appearance_total_count or 0) - (editor.appearance_visible_count or 1))
            editor.appearance_scroll = clamp((editor.appearance_scroll or 0) + (delta > 0 and -3 or 3), 0, max_scroll)
        end
        request_tick()
        return
    elseif state.menu.open and state.menu.items and point_in(hitboxes.menu_area, state.mouse_x, state.mouse_y) then
        local visible_count = state.menu.visible_count or #state.menu.items
        local max_scroll = math.max(0, #state.menu.items - visible_count)
        local step = delta > 0 and -3 or 3
        state.menu.scroll = clamp((state.menu.scroll or 0) + step, 0, max_scroll)
        request_tick()
        return
    end
    mp.commandv("add", "volume", delta)
    if state.mute and delta > 0 then mp.set_property_native("mute", false) end
end

mp.set_key_bindings({
    { "mbtn_left",     on_mbtn_up, on_mbtn_down },
    { "mbtn_left_dbl", "ignore" },
    { "wheel_up",      function() on_wheel(5) end },
    { "wheel_down",    function() on_wheel(-5) end },
}, "solfin-osc-mouse", "force")
mp.enable_key_bindings("solfin-osc-mouse", "allow-vo-dragging+allow-hide-cursor")

local function focused_subtitle_choice(row, prefer_selected)
    if not row or not row.choices then return nil, nil end
    local editor = state.subtitle_editor
    local index = clamp(editor.choice_focus or 1, 1, #row.choices)
    if prefer_selected then
        for i, choice in ipairs(row.choices) do
            if choice.selected and choice.enabled ~= false then index = i; break end
        end
    end
    if row.choices[index] and row.choices[index].enabled == false then
        for i, choice in ipairs(row.choices) do
            if choice.enabled ~= false then index = i; break end
        end
    end
    editor.choice_focus = index
    return row.choices[index], index
end

local function menu_step(delta)
    if not state.menu.open then return end
    if state.menu.kind == "subtitle" then
        local editor = state.subtitle_editor
        if editor.active_panel == "tracks" then
            local count = #state.menu.items
            if count == 0 then return end
            editor.track_focus = clamp((editor.track_focus or (delta > 0 and 0 or count + 1)) + delta, 1, count)
            local visible = editor.track_visible_count or count
            if editor.track_focus <= editor.track_scroll then editor.track_scroll = editor.track_focus - 1 end
            if editor.track_focus > editor.track_scroll + visible then editor.track_scroll = editor.track_focus - visible end
        else
            local count = #editor.controls
            if count == 0 then return end
            editor.appearance_focus = clamp((editor.appearance_focus or (delta > 0 and 0 or count + 1)) + delta, 1, count)
            local control = editor.controls[editor.appearance_focus]
            focused_subtitle_choice(control, true)
            local line = editor.appearance_focus + (editor.appearance_status_lines or 0)
            local visible = editor.appearance_visible_count or count
            if line <= editor.appearance_scroll then editor.appearance_scroll = line - 1 end
            if line > editor.appearance_scroll + visible then editor.appearance_scroll = line - visible end
        end
        register_activity(); request_tick(); return
    end
    if #state.menu.items == 0 then return end
    local count = #state.menu.items
    state.menu_focus = clamp((state.menu_focus or (delta > 0 and 0 or count + 1)) + delta, 1, count)
    local visible = state.menu.visible_count or count
    if state.menu_focus <= state.menu.scroll then state.menu.scroll = state.menu_focus - 1 end
    if state.menu_focus > state.menu.scroll + visible then state.menu.scroll = state.menu_focus - visible end
    register_activity()
end

local function menu_change_panel()
    if not state.menu.open or state.menu.kind ~= "subtitle" then return end
    local editor = state.subtitle_editor
    editor.active_panel = editor.active_panel == "tracks" and "appearance" or "tracks"
    register_activity(); request_tick()
end

local function menu_adjust_subtitle(delta)
    if not state.menu.open or state.menu.kind ~= "subtitle" then return end
    local editor = state.subtitle_editor
    if editor.active_panel ~= "appearance" then return end
    local row = editor.controls[editor.appearance_focus or 1]
    if not row or not row.choices then return end
    if row.id == "size" or row.id == "position" then
        local wanted = row.id == "size" and (delta < 0 and "size_minus" or "size_plus")
            or (delta < 0 and "position_minus" or "position_plus")
        for index, choice in ipairs(row.choices) do
            if choice.id == wanted then
                editor.choice_focus = index
                if choice.enabled ~= false and choice.apply then choice.apply() end
                register_activity(); request_tick(); return
            end
        end
    end
    local _, current = focused_subtitle_choice(row, true)
    if not current then return end
    local next_index = clamp(current + delta, 1, #row.choices)
    local next_choice = row.choices[next_index]
    if next_choice and next_choice.enabled ~= false then
        editor.choice_focus = next_index
        if next_choice.apply then next_choice.apply() end
        register_activity(); request_tick()
    end
end

local function menu_enter()
    if not state.menu.open then return end
    if state.menu.kind ~= "subtitle" then
        apply_menu_item(state.menu.items[state.menu_focus or 1]); return
    end
    local editor = state.subtitle_editor
    if editor.active_panel == "tracks" then
        apply_menu_item(state.menu.items[editor.track_focus or 1]); return
    end
    local row = editor.controls[editor.appearance_focus or 1]
    local choice, index = focused_subtitle_choice(row, true)
    if choice and choice.enabled ~= false then
        editor.choice_focus = index
        if choice.apply then choice.apply() end
        request_tick()
    end
end

mp.set_key_bindings({
    {"ESC", close_menu},
    {"UP", function() menu_step(-1) end},
    {"DOWN", function() menu_step(1) end},
    {"ENTER", menu_enter},
    {"LEFT", function() menu_adjust_subtitle(-1) end},
    {"RIGHT", function() menu_adjust_subtitle(1) end},
    {"TAB", menu_change_panel},
}, "solfin-osc-menu", "force")
mp.disable_key_bindings("solfin-osc-menu")

-- Pointer movement (fires the OSC show + hover).
mp.observe_property("mouse-pos", "native", function(_, val)
    if type(val) == "table" then
        state.mouse_in_window = val.hover
    end
    on_mouse_move()
end)

--------------------------------------------------------------------------------
-- Property observers -> state
--------------------------------------------------------------------------------

mp.observe_property("osd-dimensions", "native", function(_, dim)
    if type(dim) == "table" and dim.w and dim.h then
        state.osd_w, state.osd_h = dim.w, dim.h
        -- Capture pointer events across the whole window (real pixel coords).
        mp.set_mouse_area(0, 0, dim.w, dim.h, "solfin-osc-mouse")
        update_scale()
        request_tick()
    end
end)

mp.observe_property("pause", "bool", function(_, v)
    if state.pause ~= (v == true) then feedback(v and "Paused" or "Playing") end
    state.pause = (v == true)
    if state.pause then register_activity() end   -- reveal controls when paused
    request_tick()
end)

mp.observe_property("time-pos", "number", function(_, v)
    state.time_pos = v
    if state.visible then request_tick() end
end)

mp.observe_property("duration", "number", function(_, v)
    state.duration = v
    request_tick()
end)

mp.observe_property("seekable", "bool", function(_, v)
    state.seekable = (v == true)
    if not state.seekable then state.drag = nil; clear_thumb() end
    request_tick()
end)

mp.observe_property("speed", "number", function(_, v)
    local changed = v and state.speed ~= v
    state.speed = v or 1.0
    if changed then feedback("Speed " .. speed_text(state.speed)) end
    if state.visible then request_tick() end
end)

mp.observe_property("volume", "number", function(_, v)
    if v then
        if state.volume ~= v then feedback("Volume " .. math.floor(v + 0.5) .. "%" .. (v > 100 and " · Boost" or "")) end
        state.volume = v
        if state.visible then request_tick() end
    end
end)

mp.observe_property("volume-max", "number", function(_, v)
    if v and v > 0 then state.volume_max = v; request_tick() end
end)

mp.observe_property("mute", "bool", function(_, v)
    if state.mute ~= (v == true) then feedback(v and "Muted" or "Unmuted") end
    state.mute = (v == true); request_tick()
end)

mp.observe_property("fullscreen", "bool", function(_, v)
    state.fullscreen = (v == true); request_tick()
end)

mp.observe_property("window-maximized", "bool", function(_, v)
    state.window_maximized = (v == true); request_tick()
end)

mp.observe_property("media-title", "string", function(_, v)
    state.title = v or ""; request_tick()
end)

mp.observe_property("sub-pos", "number", function(_, v)
    if v and v ~= state.subtitle_applied then
        state.subtitle_base, state.subtitle_applied = v, v
        request_tick()
    end
end)

mp.register_event("shutdown", function()
    reset_subtitle_appearance_for_item()
    clear_thumb()
    clear_logo()
end)

mp.register_script_message("set-logo", function(path, width, height)
    user_opts.logo_path = path or ""
    user_opts.logo_width = tonumber(width) or 0
    user_opts.logo_height = tonumber(height) or 0
    request_tick()
end)

mp.register_script_message("solfin-queue", function(index, count)
    state.queue_index = tonumber(index) or 0
    state.queue_count = math.max(tonumber(count) or 1, 1)
    request_tick()
end)

-- Appearance adjustments are scoped to a single media item, including queue transitions.
mp.register_event("start-file", reset_subtitle_appearance_for_item)
mp.register_event("end-file", function()
    reset_subtitle_appearance_for_item()
    clear_thumb()
end)
mp.register_script_message("thumbfast-info", function(json)
    local data = utils.parse_json(json)
    if type(data) == "table" then state.thumbfast = data; request_tick() end
end)

mp.observe_property("demuxer-cache-state", "native", function(_, val)
    local ranges = {}
    if type(val) == "table" and type(val["seekable-ranges"]) == "table" then
        for _, r in ipairs(val["seekable-ranges"]) do
            if r.start and r["end"] then
                ranges[#ranges + 1] = { start = r.start, stop = r["end"] }
            end
        end
    end
    state.cache_ranges = ranges
    if state.visible then request_tick() end
end)

mp.observe_property("chapter-list", "native", function(_, val)
    local chapters = {}
    if type(val) == "table" then
        for _, c in ipairs(val) do
            chapters[#chapters + 1] = { title = c.title, time = c.time or 0 }
        end
    end
    state.chapters = chapters
    request_tick()
end)

mp.observe_property("track-list", "native", function(_, list)
    local audio, subs = {}, {}
    if type(list) == "table" then
        for _, tr in ipairs(list) do
            local entry = { id = tr.id, title = tr.title, lang = tr.lang,
                            codec = tr.codec, selected = (tr.selected == true) }
            if tr.type == "audio" then audio[#audio + 1] = entry
            elseif tr.type == "sub" then subs[#subs + 1] = entry end
        end
    end
    state.audio_tracks = audio
    state.sub_tracks = subs
    request_tick()
end)

--------------------------------------------------------------------------------
-- Options
--------------------------------------------------------------------------------

opt.read_options(user_opts, "solfin-osc", function()
    rebuild_colors()
    request_tick()
end)
rebuild_colors()

-- Reveal briefly on load so the user sees the controls.
register_activity()
