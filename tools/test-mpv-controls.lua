-- Run from repository root: luajit tools/test-mpv-controls.lua
-- Exercise the actual OSC with a minimal mpv host, including geometry/rendering.
local observers, sections, calls, events, messages, enabled = {}, {}, {}, {}, {}, {}
local mouse_x, mouse_y, now = 0, 0, 1
local function noop() end
local function record(...) calls[#calls + 1] = {...} end
local properties = {
    ["sub-font"] = "sans-serif", ["sub-font-size"] = 36,
    ["sub-color"] = "#FFFFFFFF", ["sub-pos"] = 98,
    ["sub-border-style"] = "outline-and-shadow", ["sub-back-color"] = "#E0000000",
    ["sub-outline-color"] = "#FF101010", ["sub-outline-size"] = 0.75,
    ["sub-shadow-offset"] = 2.0, ["sub-ass-override"] = "no",
}
local function set_property(name, value)
    record(name, value)
    properties[name] = value
end
local timer, overlay
package.preload["mp.assdraw"] = function()
    return {ass_new = function()
        return setmetatable({text = "", append = function(self, text) self.text = self.text .. text end},
            {__index = function() return noop end})
    end}
end
package.preload["mp.msg"] = function() return {warn = noop} end
package.preload["mp.options"] = function() return {read_options = noop} end
package.preload["mp.utils"] = function() return {parse_json = function()
    return {available=true, disabled=false, width=256, height=144}
end} end
mp = {
    set_property = set_property, set_property_number = set_property, set_property_native = set_property,
    get_property = function(name, default)
        local value = properties[name]
        return value == nil and default or tostring(value)
    end,
    get_property_number = function(name, default)
        local value = properties[name]
        return value == nil and default or tonumber(value)
    end,
    commandv = record, command_native_async = noop,
    command_native = function(command)
        if command[1] == "escape-ass" then
            return command[2]:gsub("\\", "\\\239\187\191"):gsub("{", "\\{"):gsub("}", "\\}")
        end
        record(command)
    end,
    create_osd_overlay = function() overlay = {update = noop}; return overlay end,
    get_time = function() return now end,
    get_mouse_pos = function() return mouse_x, mouse_y end,
    set_mouse_area = noop,
    observe_property = function(name, _, callback) observers[name] = callback end,
    register_event = function(name, callback) events[name] = callback end,
    register_script_message = function(name, callback) messages[name] = callback end,
    set_key_bindings = function(value, name) sections[name] = value end,
    enable_key_bindings = function(name) enabled[name] = true end,
    disable_key_bindings = function(name) enabled[name] = false end,
    add_timeout = function(_, callback)
        timer = {callback = callback, enabled = false}
        function timer:is_enabled() return self.enabled end
        function timer:resume() self.enabled = true end
        function timer:kill() self.enabled = false end
        return timer
    end,
}
dofile("Resources/mpv/scripts/solfin-osc.lua")
local function captured(fn, wanted)
    for i=1,100 do
        local name, value = debug.getupvalue(fn, i)
        if not name then break end
        if name == wanted then return value end
    end
end
local state = assert(captured(timer.callback, "state"))
local render = assert(captured(timer.callback, "render"))
local keys
local function boxes() return assert(captured(render, "hitboxes")) end
local function observe(name, value) observers[name](name, value) end
local function tick(dt) now = now + (dt or 0); timer.callback() end
local function move(x, y)
    mouse_x, mouse_y = x, y
    observe("mouse-pos", {hover=true})
    tick()
end
local mouse = sections["solfin-osc-mouse"][1]
local function click(x, y) move(x,y); mouse[3](); mouse[2](); tick() end
local function click_box(name)
    local b = assert(boxes()[name], name)
    click((b.x1+b.x2)/2, (b.y1+b.y2)/2)
end
local function menu_key(name)
    for _, binding in ipairs(keys or {}) do
        if binding[1] == name and type(binding[2]) == "function" then
            binding[2](); tick(); return
        end
    end
    error("missing OSC menu key: " .. name)
end
local function click_appearance(name)
    click_box("appearance_" .. name)
end
local function open_subtitle_editor()
    if state.menu.open then menu_key("ESC") end
    if not state.visible then move(640,360); tick(0.3) end
    click_box("subtitle")
    tick()
    assert(state.menu.open and state.menu.kind == "subtitle", "Subtitles should open the paired editor")
end
local function scroll_inside(box_name, binding_name)
    local b = assert(boxes()[box_name], "missing scroll panel: " .. box_name)
    local callback
    for _, binding in ipairs(sections["solfin-osc-mouse"] or {}) do
        if binding[1] == binding_name then callback = binding[2]; break end
    end
    assert(callback, "missing mouse binding: " .. binding_name)
    move((b.x1+b.x2)/2, (b.y1+b.y2)/2)
    callback()
    tick()
end
local function has_menu_item(label)
    tick()
    for _, item in ipairs(state.menu.items or {}) do
        if item.label == label then return true end
    end
    return false
end
local function last_is(a,b) local c=calls[#calls]; return c and c[1]==a and c[2]==b end
observe("osd-dimensions", {w=1280,h=720})
observe("pause", true)
observe("duration", 2979)
observe("time-pos", 376)
observe("seekable", true)
tick(1)
for _, maximized in ipairs({false,true}) do
    observe("fullscreen", true); observe("window-maximized", maximized)
    click_box("maximize")
    assert(last_is("fullscreen", false))
end
observe("fullscreen", false); click_box("maximize")
assert(last_is("cycle", "window-maximized"))
print("PASS: fullscreen restore and window zoom")

local b = boxes().playpause
click((b.x1+b.x2)/2,b.y1+1)
assert(last_is("cycle", "pause"), "Play top edge must not seek")
local seek = boxes().seekbar
assert(seek.y2 < b.y1, "seek and button targets must not overlap")
assert(b.y1 - seek.y2 == 2, "timeline/button spacing should stay compact")
move((b.x1+b.x2)/2,(b.y1+b.y2)/2); mouse[3](); move(640,360); mouse[2]()
assert(last_is("cycle", "pause"), "release elsewhere must not activate another target")
local count = #calls
click(640,710); assert(#calls==count, "empty chrome must not pause")
print("PASS: disjoint targets, press/release capture and empty chrome")

click_box("subtitle")
local panel = boxes().menu_area
count = #calls
click(panel.x1+10,panel.y1+8)
assert(#calls==count and state.menu.open, "header click must be consumed")
click(640,360); assert(not state.menu.open and #calls==count, "outside dismiss must not pause")
observe("track-list", {{type="sub",id=1,title="English",codec="subrip",selected=true},
    {type="audio",id=2,title="Stereo",lang="en",codec="aac",selected=true}})
click_box("subtitle")
assert(enabled["solfin-osc-menu"])
keys = sections["solfin-osc-menu"]
keys[2][2](); keys[4][2]()
assert(last_is("sid", "no") and state.menu.open and enabled["solfin-osc-menu"],
    "subtitle selection should keep the paired editor active")
click_box("audio"); tick(); keys[1][2](); assert(not state.menu.open)
print("PASS: menus capture background, outside dismiss and keyboard navigation")

observe("seekable", false)
count = #calls; click_box("skip_fwd"); click_box("seekbar")
assert(#calls==count and state.feedback=="Seeking unavailable")
observe("seekable", true); click_box("seekbar")
assert(calls[#calls][1]=="seek" and calls[#calls][3]=="absolute+exact")
observe("volume-max", 130)
b=boxes().volslider; click(b.x2,(b.y1+b.y2)/2)
assert(last_is("volume",130), "slider must expose configured headroom")
print("PASS: seekability gating, exact seek and volume boost")

observe("sub-pos",98); tick()
assert(last_is("sub-pos",86), "visible controls raise text subtitles")
observe("track-list", {{type="sub",id=1,codec="ass",selected=true}}); tick()
assert(last_is("sub-pos",98), "authored ASS must retain original position")
observe("track-list", {{type="sub",id=1,codec="subrip",selected=true}}); tick()
state.menu.open=false; observe("pause",false); move(640,360)
tick(2); assert(state.anim=="out")
tick(0.1); local opacity=state.opacity
move(641,360); assert(state.anim=="in" and math.abs(state.opacity-opacity)<0.001)
tick(0.3); assert(state.visible and state.opacity==1)
tick(2); tick(0.3)
assert(not state.visible and last_is("sub-pos",98), "hide restores subtitle position")
move(640,360); tick(0.3)
assert(timer.timeout==0.1, "static controls must not render at 60 Hz")
print("PASS: fade reversal, subtitle restoration and idle scheduling")

-- The Subtitles popup keeps track selection and appearance controls visible together.
observe("osd-dimensions", {w=1280,h=720})
observe("track-list", {})
open_subtitle_editor()
assert(boxes().subtitle_tracks_panel and boxes().subtitle_appearance_panel,
    "wide subtitle popup should render simultaneous track and appearance panels")
assert(overlay.data:find("Select a text subtitle",1,true), "empty selection should explain how to enable appearance controls")
assert(not boxes().appearance_reset, "empty selection must not expose active appearance controls")
menu_key("ESC")

observe("track-list", {{type="sub",id=9,title="PGS",codec="hdmv_pgs_subtitle",selected=true}})
open_subtitle_editor()
assert(boxes().subtitle_tracks_panel and boxes().subtitle_appearance_panel)
assert(overlay.data:find("Bitmap",1,true), "bitmap selection should explain why appearance editing is unavailable")
assert(not boxes().appearance_reset, "bitmap subtitles must not expose appearance actions")
menu_key("ESC")

local editor_tracks = {
    {type="sub",id=1,title="English",lang="en",codec="subrip",selected=true},
    {type="sub",id=2,title="French",lang="fr",codec="webvtt",selected=false},
}
observe("track-list", editor_tracks)
open_subtitle_editor()
local panel_boxes = boxes()
assert(state.subtitle_editor and state.subtitle_editor.active_panel == "tracks"
    and state.subtitle_editor.track_focus == 2,
    "focus should start on the selected track")
local popup_frame = assert(panel_boxes.subtitle_popup_frame,
    "wide layout should draw one shared subtitle popup frame")
assert(math.abs((popup_frame.x1 + popup_frame.x2) / 2 - 640) < 1,
    "the shared popup should be horizontally centered on the video")
assert(popup_frame.y1 >= 76 and popup_frame.y2 <= 720 * 0.76,
    "the shared popup should sit above the lower subtitle preview area")
assert(panel_boxes.subtitle_tracks_panel.x2 < panel_boxes.subtitle_appearance_panel.x1,
    "the track list must be left of Appearance in separate columns")
assert(panel_boxes.subtitle_tracks_panel.x1 >= popup_frame.x1
    and panel_boxes.subtitle_appearance_panel.x2 <= popup_frame.x2
    and panel_boxes.subtitle_tracks_panel.y1 == popup_frame.y1
    and panel_boxes.subtitle_appearance_panel.y1 == popup_frame.y1
    and panel_boxes.subtitle_tracks_panel.y2 == popup_frame.y2
    and panel_boxes.subtitle_appearance_panel.y2 == popup_frame.y2,
    "both columns should share the bounds of the single popup")
local popup_height = popup_frame.y2 - popup_frame.y1
assert(popup_height <= 310,
    "compact Appearance rows should keep the unified popup short")
assert(has_menu_item("Off") and has_menu_item("EN  ·  English"),
    "the left panel should retain track rows and Off")
for _, name in ipairs({"preset_default", "preset_dark_box", "preset_soft_black", "preset_solid_black",
        "preset_warm_charcoal", "font_sans_serif", "font_inter", "font_arial", "font_monospace",
        "size_minus", "size_plus", "text_color_white", "text_color_warm_white", "text_color_yellow",
        "text_color_cyan", "position_minus", "position_plus", "position_reset", "background_toggle",
        "background_color_black", "background_color_charcoal", "background_color_navy",
        "background_opacity_25", "background_opacity_50", "background_opacity_75",
        "background_opacity_90", "reset"}) do
    assert(boxes()["appearance_" .. name], "inline Appearance should expose " .. name)
end
for _, item in ipairs(state.menu.items) do
    assert(item.label ~= "Appearance ›", "Appearance must not be a nested track-menu item")
end

-- Selecting another subtitle updates the right panel without closing the editor.
click_box("subtitle_track_row_3")
assert(last_is("sid", 2) and state.menu.open, "track selection should change sid and keep both panels open")
observe("track-list", {
    {type="sub",id=1,title="English",lang="en",codec="subrip",selected=false},
    {type="sub",id=2,title="French",lang="fr",codec="webvtt",selected=true},
})
tick()
assert(state.menu.open and boxes().appearance_size_plus, "the new selected text track should keep the editor active")

-- Direct controls stay in place through repeated comparisons.
click_appearance("font_inter")
assert(properties["sub-font"] == "Inter" and state.menu.open)
click_appearance("font_arial")
assert(properties["sub-font"] == "Arial" and state.menu.open, "font choices should not require backing out")
click_appearance("size_plus")
assert(properties["sub-font-size"] == 38 and state.menu.open)
click_appearance("size_plus")
assert(properties["sub-font-size"] == 40, "repeated size changes should apply in place")
click_appearance("size_minus")
assert(properties["sub-font-size"] == 38)
click_appearance("text_color_warm_white")
state.opacity = 1
tick()
assert(boxes().appearance_text_color_warm_white.selected == true,
    "the selected text color should remain clearly indicated")
assert(not overlay.data:find("\\1c&HFFFFFF&\\1a&HE4&", 1, true),
    "Appearance focus should not add a white backdrop behind the selected option")
click_appearance("text_color_yellow")
assert(properties["sub-color"] == "#FFFFFF00" and state.menu.open)
click_appearance("position_minus")
assert(state.subtitle_base == 93 and properties["sub-pos"] == 86,
    "position should retain a lower base while the visible OSC temporarily lifts it")
click_appearance("position_reset")
assert(state.subtitle_base == 98 and properties["sub-pos"] == 86,
    "position reset should preserve the temporary OSC lift")

-- Background color/opacity cannot be edited until the box is enabled.
local configured_back_color = properties["sub-back-color"]
assert(boxes().appearance_background_color_navy.enabled == false)
click_appearance("background_color_navy")
assert(properties["sub-back-color"] == configured_back_color,
    "disabled background colors must not change the configured background")
click_appearance("background_toggle")
assert(properties["sub-border-style"] == "background-box" and state.menu.open)
click_appearance("background_color_navy")
assert(properties["sub-back-color"] == "#E0102040", "background color should preserve opacity")
click_appearance("background_opacity_25")
assert(properties["sub-back-color"] == "#40102040", "opacity should preserve background color")
click_appearance("background_toggle")
assert(properties["sub-border-style"] == "outline-and-shadow")
assert(properties["sub-back-color"] == "#E0000000" and properties["sub-outline-size"] == 0.75)

-- Contrast presets change only their named properties, and selection reflects the active preset.
click_appearance("font_inter")
click_appearance("size_plus")
click_appearance("position_minus")
click_appearance("text_color_yellow")
local font_before_preset = properties["sub-font"]
local size_before_preset = properties["sub-font-size"]
local position_before_preset = state.subtitle_base
click_appearance("preset_dark_box")
assert(properties["sub-back-color"] == "#BF000000" and properties["sub-border-style"] == "background-box")
assert(properties["sub-color"] == "#FFFFFF00" and properties["sub-font"] == font_before_preset
    and properties["sub-font-size"] == size_before_preset and state.subtitle_base == position_before_preset,
    "Dark box should preserve text color, font, size, and position")
assert(boxes().appearance_preset_dark_box.selected == true, "active preset should be visibly selected")
click_appearance("preset_soft_black")
assert(properties["sub-back-color"] == "#80000000" and properties["sub-color"] == "#FFFFFF00")
click_appearance("preset_solid_black")
assert(properties["sub-back-color"] == "#E6000000" and properties["sub-color"] == "#FFFFFF00")
click_appearance("preset_warm_charcoal")
assert(properties["sub-back-color"] == "#BF202020" and properties["sub-color"] == "#FFFFE8D0")
assert(properties["sub-font"] == font_before_preset and properties["sub-font-size"] == size_before_preset
    and state.subtitle_base == position_before_preset,
    "Warm charcoal should preserve font, size, and position")
assert(boxes().appearance_preset_warm_charcoal.selected == true)
click_appearance("preset_default")
assert(properties["sub-font"] == "sans-serif" and properties["sub-font-size"] == 36)
assert(properties["sub-color"] == "#FFFFFFFF" and state.subtitle_base == 98)
assert(properties["sub-border-style"] == "outline-and-shadow" and properties["sub-back-color"] == "#E0000000")
assert(properties["sub-outline-color"] == "#FF101010" and properties["sub-outline-size"] == 0.75)
assert(properties["sub-shadow-offset"] == 2.0 and state.menu.open,
    "Default should restore captured values without closing the paired editor")

-- Authored ASS remains untouched until opt-in; enabling is in-place and Reset restores startup.
observe("track-list", {{type="sub",id=3,title="Styled",codec="ass",selected=true}})
tick()
assert(overlay.data:find("May change ASS layout/effects",1,true))
assert(boxes().appearance_ass_override_enable and not boxes().appearance_font_inter)
click_box("appearance_ass_override_enable")
assert(properties["sub-ass-override"] == "force" and state.menu.open)
assert(boxes().appearance_font_inter, "ASS editor should appear immediately after opt-in")
click_appearance("reset")
assert(properties["sub-ass-override"] == "no" and state.menu.open)
menu_key("ENTER")
assert(properties["sub-ass-override"] == "force",
    "keyboard focus should return to the ASS opt-in row after Reset collapses controls")
click_appearance("reset")
assert(properties["sub-ass-override"] == "no" and state.menu.open)

-- A long track list scrolls independently from the Appearance panel.
local long_tracks = {}
for id=1,30 do
    long_tracks[id] = {type="sub",id=id,title="Track " .. id,codec="subrip",selected=id==1}
end
observe("track-list", long_tracks)
tick()
assert(state.subtitle_editor.track_visible_count == state.subtitle_editor.appearance_visible_count
    and state.subtitle_editor.track_visible_count > 5 and #state.menu.items == 31,
    "a long track list should fill the shared panel's available rows and scroll the rest")
local appearance_scroll_before = state.subtitle_editor.appearance_scroll
local track_scroll_before = state.subtitle_editor.track_scroll
scroll_inside("subtitle_tracks_panel", "wheel_down")
assert(state.subtitle_editor.track_scroll > track_scroll_before,
    "wheel scrolling over tracks should scroll the track panel")
assert(state.subtitle_editor.appearance_scroll == appearance_scroll_before,
    "track scrolling must not move the Appearance panel")
local track_scroll_after = state.subtitle_editor.track_scroll
scroll_inside("subtitle_appearance_panel", "wheel_down")
assert(state.subtitle_editor.track_scroll == track_scroll_after,
    "wheel scrolling over Appearance must not move the track list")

-- Opening the editor should reveal the selected row when it is below the initial viewport.
menu_key("ESC")
local selected_far_tracks = {}
for id=1,30 do
    selected_far_tracks[id] = {type="sub",id=id,title="Track " .. id,codec="subrip",selected=id==25}
end
observe("track-list", selected_far_tracks)
tick()
open_subtitle_editor()
local selected_row_index = 26 -- Off occupies the first row.
assert(state.subtitle_editor.track_focus == selected_row_index and state.menu.items[selected_row_index].selected,
    "the opened editor should focus the selected subtitle")
assert(boxes()["subtitle_track_row_" .. selected_row_index],
    "the selected subtitle row should be visible when the editor opens")

-- Narrow windows switch panels without clipping; keyboard focus remains usable.
observe("osd-dimensions", {w=640,h=720})
observe("track-list", {{type="sub",id=1,title="English",codec="subrip",selected=true}})
tick()
local narrow_boxes = boxes()
assert(not (narrow_boxes.subtitle_tracks_panel and narrow_boxes.subtitle_appearance_panel),
    "narrow layout should not squeeze both panels")
assert(narrow_boxes.subtitle_popup_frame,
    "narrow tabs should stay inside the shared popup frame")
assert(narrow_boxes.subtitle_tab_tracks and narrow_boxes.subtitle_tab_appearance)
local narrow_tabs_y = narrow_boxes.subtitle_tab_tracks.y1
click_box("subtitle_tab_tracks")
assert(state.subtitle_editor.active_panel == "tracks" and state.menu.open)
assert(boxes().subtitle_tab_tracks.y1 == narrow_tabs_y,
    "the tab row should stay fixed when switching between differently sized panels")
click_box("subtitle_tab_appearance")
assert(state.subtitle_editor.active_panel == "appearance" and state.menu.open)
click_appearance("size_plus")
local size_after_mouse = properties["sub-font-size"]
menu_key("RIGHT")
assert(properties["sub-font-size"] == size_after_mouse + 2,
    "Left/Right should repeatedly adjust the focused inline value")
menu_key("TAB")
assert(state.subtitle_editor.active_panel == "tracks", "Tab should move focus between panels")
menu_key("ESC")
assert(not state.menu.open, "Escape should close the paired editor")

observe("osd-dimensions", {w=1280,h=720})
print("PASS: dual-panel subtitle editor, inline adjustments, presets, and responsive navigation")

observe("media-title", "A {\\bord99} title\\Nnext\nline")
tick()
assert(not overlay.data:find("{\\bord99}",1,true), "metadata must not inject ASS tags")
assert(not overlay.data:find("\\Nnext",1,true), "metadata must not inject line breaks")
local volume_box = boxes().volume
move((volume_box.x1+volume_box.x2)/2,(volume_box.y1+volume_box.y2)/2)
assert(overlay.data:find("Mute",1,true), "hover tooltip must appear without advancing time")
observe("speed",1.5); tick()
assert(overlay.data:find("Speed 1.5×",1,true))
print("PASS: escaped metadata, immediate tooltips and action feedback")

local fullscreen_icon = assert(captured(render,"icon_fullscreen"))
for _, fullscreen in ipairs({false,true}) do
    local rectangles=0
    local icon_ass = setmetatable({
        rect_cw=function(_,x1,y1,x2,y2)
            rectangles=rectangles+1
            assert(x2>x1 and y2>y1 and (x2-x1<=1.61 or y2-y1<=1.61))
        end,
        line_to=function() error("fullscreen brackets must not use closing stroke paths") end,
    },{__index=function() return noop end})
    fullscreen_icon(icon_ass,0,0,"FFFFFF",0,fullscreen)
    assert(rectangles==8, "four fullscreen brackets require eight explicit bars")
end
print("PASS: fullscreen icon uses clean rectangular brackets")

for _, dim in ipairs({{w=800,h=720},{w=560,h=720},{w=320,h=900},{w=1920,h=1080}}) do
    observe("osd-dimensions",dim); tick()
    local all=boxes()
    for name,box in pairs(all) do
        assert(box.x1>=0 and box.x2<=state.playresx+1, name.." must fit horizontally")
    end
    local names={"prev","skip_back","playpause","skip_fwd","next","speed","audio","subtitle","media_info","fullscreen","volume","volslider","more"}
    for i,name in ipairs(names) do
        local a=all[name]
        if a then for j=i+1,#names do
            local c=all[names[j]]
            if c then assert(a.x2<=c.x1 or c.x2<=a.x1 or a.y2<=c.y1 or c.y2<=a.y1,
                name.." overlaps "..names[j]) end
        end end
    end
    if state.compact then
        assert(all.more and not all.audio)
        -- Convert the mock cursor's virtual hitbox coordinates to real pixels.
        local original_scale = state.scale
        local more = all.more
        click((more.x1+more.x2)/2/original_scale,(more.y1+more.y2)/2/original_scale)
        tick()
        local panel=boxes().menu_area
        assert(panel.y1>=0)
        local row=boxes().menu_row_1
        click((row.x1+row.x2)/2/original_scale,(row.y1+row.y2)/2/original_scale)
        tick()
        assert(state.menu.open and state.menu.kind=="audio", "nested More menu navigation")
        keys[1][2](); tick()
    end
end
print("PASS: responsive controls and overflow menu")

for _, height in ipairs({720,1080,1440,2160}) do
    observe("osd-dimensions",{w=height*16/9,h=height}); tick()
    assert(math.abs(1/state.scale-height/720)<0.001,
        "OSC must scale proportionally with output height, without a 4K size cap")
    local timeline,button=boxes().seekbar,boxes().playpause
    local timeline_y=timeline.y1+10
    local button_y=button.y1+10
    assert(math.abs((button_y-timeline_y)/state.scale/height-20/720)<0.001,
        "compact timeline spacing must remain proportional at every resolution")
    assert(timeline.y2<button.y1, "scaled timeline and button targets must stay separate")
end
print("PASS: proportional 720p through 4K scaling with compact spacing")

observe("osd-dimensions",{w=1280,h=720}); tick()
messages["thumbfast-info"]("metadata")
click_box("seekbar")
local preview_box = boxes().seekbar
move(1200,(preview_box.y1+preview_box.y2)/2); tick()
assert(calls[#calls][2]=="thumbfast" and calls[#calls][3]=="thumb")
events["end-file"]()
assert(calls[#calls][2]=="thumbfast" and calls[#calls][3]=="clear")
print("PASS: thumbfast preview routing and cleanup")
