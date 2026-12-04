class_name SettingsPanel
extends CanvasLayer
## "Settings" button (top right) + controls_open (F1): opens the settings window, with
## tabs General / Controls / Sound. The game is paused while it's open.
## F1 or Esc (ui_cancel) closes it.
##
## Settings are saved in user://settings.cfg and applied at start.
## Key bindings are still saved by ConfigurationSettings (the remap menu).
##
## Set `player` so the settings reach the PlayerController (view, planet curve...).

signal opened
signal closed
signal debug_mode_changed(on: bool)
## Its own "Settings" button (top right). Off: open it from your own button (open_panel()).
@export var show_button := true
## Own file: user://settings.cfg belongs to ConfigurationSettings (key bindings).
const SAVE_PATH := "user://game_settings.cfg"

@export var player: PlayerController
## Scene loaded by "Return to menu" (empty = the button is hidden).
@export_file("*.tscn") var main_menu_scene := "res://Menus/Network/client_menu.tscn"

@export_group("Colors")
@export var panel_color := Color(0.86, 0.88, 0.92, 0.97)
@export var tab_color := Color(0.95, 0.96, 0.98)
@export var text_color := Color(0.1, 0.11, 0.13)
@export var heading_color := Color(0.72, 0.38, 0.04)
@export var note_color := Color(0.1, 0.11, 0.13, 0.6)
## Darkening of the game behind the window (low = you see camera changes better).
@export var dim_alpha := 0.15

## Debug mode, readable from anywhere: SettingsPanel.debug_mode
## (for the console commands later). Also shows the attack boxes.
static var debug_mode := false

var _cfg := ConfigFile.new()
var _saved_mouse_mode := Input.MOUSE_MODE_VISIBLE
var _saved_cam_process := Node.PROCESS_MODE_INHERIT
var _saved_move_keys := true
var _was_paused := false
var _remap: SettingsRemapMenu

var _button := Button.new()
var _dim := ColorRect.new()
var _window := PanelContainer.new()
var _tabs := TabContainer.new()

# General tab widgets (refreshed every time the window opens)
var _view_option := OptionButton.new()
var _planet_check := CheckBox.new()
var _hints_check := CheckBox.new()
var _fullscreen_check := CheckBox.new()
var _vsync_check := CheckBox.new()
var _debug_check := CheckBox.new()
var _hitbox_check := CheckBox.new()
var _sens_slider := HSlider.new()
var _sens_label := Label.new()
var _invert_check := CheckBox.new()
var _fov_slider := HSlider.new()
var _fov_label := Label.new()

## FlyCamera property names tried for each setting (first one found is used).
## Put your own names first if they differ.
const SENS_PROPS := ["mouse_sensitivity", "look_sensitivity", "sensitivity", "mouse_speed"]
const INVERT_PROPS := ["invert_y", "invert_mouse_y", "mouse_invert_y"]
var _sens_prop := ""
var _invert_prop := ""
var _base_sens := 1.0                            # camera's own value = 100 %


func _ready() -> void:
	_button.visible = show_button
	process_mode = Node.PROCESS_MODE_ALWAYS          # works while the game is paused
	if layer == 1:
		layer = 90                                   # same layer as the HUD
	if player == null:
		player = _find_player(get_tree().root)       # not set in the Inspector: look for it
		if player == null:
			push_warning("SettingsPanel: no PlayerController found, set `player`")
	_cfg.load(SAVE_PATH)                             # no file yet = defaults
	_find_camera_props()
	_build_button()
	_build_window()
	_apply_saved()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("controls_open"):
		if is_instance_valid(_remap):
			_remap._on_back()                        # remap menu on top: close it first
		else:
			toggle_panel()
		get_viewport().set_input_as_handled()
	elif _window.visible and not is_instance_valid(_remap) \
			and event.is_action_pressed("ui_cancel"):
		close_panel()
		get_viewport().set_input_as_handled()


# --- Open / close ------------------------------------------------------------------

func toggle_panel() -> void:
	if _window.visible:
		close_panel()
	else:
		open_panel()


func open_panel() -> void:
	if _window.visible:
		return
	_refresh_general()
	if AudioServer.bus_count != _sound_buses:
		_fill_sound()                                # buses added since: a slider for each
	if player != null and player.picker != null:
		player.picker._tooltip.visible = false       # its _process stops while paused
	_saved_mouse_mode = Input.mouse_mode
	_free_cursor()
	# Freeze the game so the keys pressed in the menu don't move anything...
	_was_paused = get_tree().paused
	get_tree().paused = true
	# ...but keep the camera running, so view / FOV changes show up right away
	# (its movement keys are off, the mouse doesn't turn it)
	if player != null and player.camera != null:
		_saved_cam_process = player.camera.process_mode
		_saved_move_keys = player.camera.move_keys_enabled
		player.camera.process_mode = Node.PROCESS_MODE_ALWAYS
		player.camera.move_keys_enabled = false
	_dim.visible = true
	_window.visible = true
	opened.emit()


func close_panel() -> void:
	if not _window.visible:
		return
	if is_instance_valid(_remap):
		_remap._on_back()
	_window.visible = false
	_dim.visible = false
	if player != null and player.camera != null:
		player.camera.process_mode = _saved_cam_process
		player.camera.move_keys_enabled = _saved_move_keys
	get_tree().paused = _was_paused
	Input.mouse_mode = _saved_mouse_mode
	_restore_mouse_look()
	closed.emit()


## Visible, free cursor (and the camera stops turning with the mouse).
func _free_cursor() -> void:
	if player != null and player.camera != null:
		player.camera.set_mouse_look(false)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _process(_delta: float) -> void:
	# Window open: nothing may grab the mouse back
	if _window.visible and Input.mouse_mode != Input.MOUSE_MODE_VISIBLE:
		_free_cursor()


## The PlayerController is paused while the window is open: apply its visual
## state now (planet curve, wrap-around) instead of waiting for its next frame.
func _apply_player_visuals() -> void:
	if player == null:
		return
	player._update_planet()
	player._update_wrap_view()


func _restore_mouse_look() -> void:
	if player == null:
		return
	if player.picker != null:
		player.picker._update_mouse_look()           # also knows whether its menu is open
	elif player.camera != null:
		player.camera.set_mouse_look(player.wants_mouse_look())


# --- Build -------------------------------------------------------------------------

func _build_button() -> void:
	_button.text = "Settings"
	_button.tooltip_text = "Settings (%s)" % _key("controls_open", "F1")
	_button.focus_mode = Control.FOCUS_NONE          # never steals Space / Enter
	_button.custom_minimum_size = Vector2(28, 28)
	_button.pressed.connect(toggle_panel)
	add_child(_button)
	_button.set_anchors_and_offsets_preset(
			Control.PRESET_TOP_RIGHT, Control.PRESET_MODE_MINSIZE, 12)
	_button.grow_horizontal = Control.GROW_DIRECTION_BEGIN


func _build_window() -> void:
	# Dark screen behind the window (also blocks clicks on the game)
	_dim.color = Color(0, 0, 0, dim_alpha)
	_dim.mouse_filter = Control.MOUSE_FILTER_STOP
	_dim.visible = false
	add_child(_dim)
	_dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var style := StyleBoxFlat.new()
	style.bg_color = panel_color
	style.set_corner_radius_all(8)
	style.set_content_margin_all(16)
	_window.add_theme_stylebox_override("panel", style)
	_window.custom_minimum_size = Vector2(560, 480)
	_window.theme = _make_theme()
	_window.visible = false
	add_child(_window)
	_window.set_anchors_and_offsets_preset(Control.PRESET_CENTER, Control.PRESET_MODE_MINSIZE)
	_window.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_window.grow_vertical = Control.GROW_DIRECTION_BOTH

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 10)
	_window.add_child(col)

	var title := Label.new()
	title.text = "Settings"
	title.add_theme_font_size_override("font_size", 20)
	col.add_child(title)

	_tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	col.add_child(_tabs)
	_tabs.add_child(_build_general())                # the node name is the tab title
	_tabs.add_child(_build_controls())
	_tabs.add_child(_build_sound())

	var close := Button.new()
	close.text = "Close"
	close.size_flags_horizontal = Control.SIZE_SHRINK_END
	close.pressed.connect(close_panel)
	col.add_child(close)


## Light theme for the window: dark text, light tab page (the check boxes' icons are
## dark, so they need a light background). Anything not set here keeps the project theme.
func _make_theme() -> Theme:
	var t := Theme.new()
	t.set_color("font_color", "Label", text_color)
	for c in ["font_color", "font_pressed_color", "font_hover_color",
			"font_hover_pressed_color", "font_focus_color"]:
		t.set_color(c, "CheckBox", text_color)
	var page := StyleBoxFlat.new()
	page.bg_color = tab_color
	page.set_corner_radius_all(6)
	page.set_content_margin_all(12)
	t.set_stylebox("panel", "TabContainer", page)
	return t


func _tab(title: String) -> VBoxContainer:
	var box := VBoxContainer.new()
	box.name = title
	box.add_theme_constant_override("separation", 6)
	return box


func _section(box: Control, text: String) -> void:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 14)
	l.add_theme_color_override("font_color", heading_color)
	box.add_child(l)


func _row(box: Control, text: String, widget: Control) -> void:
	var row := HBoxContainer.new()
	var l := Label.new()
	l.text = text
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(l)
	widget.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(widget)
	box.add_child(row)


func _note(box: Control, text: String) -> void:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_color_override("font_color", note_color)
	l.add_theme_font_size_override("font_size", 12)
	box.add_child(l)


# --- General tab -------------------------------------------------------------------

func _build_general() -> Control:
	var box := _tab("General")

	_section(box, "Camera")
	_view_option.add_item("North view", PlayerController.ControlView.NORTH)
	_view_option.add_item("Camera view", PlayerController.ControlView.CAMERA)
	_view_option.add_item("First person", PlayerController.ControlView.FIRST_PERSON)
	_view_option.item_selected.connect(_on_view_selected)
	_row(box, "View", _view_option)
	_planet_check.text = "Little-planet curve"
	_planet_check.toggled.connect(_set_planet)
	box.add_child(_planet_check)

	_fov_slider.min_value = 50.0
	_fov_slider.max_value = 110.0
	_fov_slider.step = 1.0
	_fov_slider.value_changed.connect(_set_fov)
	_row(box, "Field of view", _slider_with_label(_fov_slider, _fov_label))

	_section(box, "Mouse")
	_sens_slider.min_value = 10.0                     # % of the camera's own sensitivity
	_sens_slider.max_value = 300.0
	_sens_slider.step = 5.0
	_sens_slider.value = 100.0
	_sens_slider.value_changed.connect(_set_sensitivity)
	_row(box, "Sensitivity", _slider_with_label(_sens_slider, _sens_label))
	_invert_check.text = "Invert vertical look"
	_invert_check.toggled.connect(_set_invert)
	box.add_child(_invert_check)
	if _sens_prop == "":
		_sens_slider.editable = false
		_sens_slider.tooltip_text = "FlyCamera has no sensitivity property (see SENS_PROPS)"
	if _invert_prop == "":
		_invert_check.disabled = true
		_invert_check.tooltip_text = "FlyCamera has no invert property (see INVERT_PROPS)"

	_section(box, "Display")
	_fullscreen_check.text = "Fullscreen"
	_fullscreen_check.toggled.connect(_set_fullscreen)
	box.add_child(_fullscreen_check)
	_vsync_check.text = "VSync"
	_vsync_check.toggled.connect(_set_vsync)
	box.add_child(_vsync_check)
	_hints_check.text = "Show key hints"
	_hints_check.toggled.connect(_set_hints)
	box.add_child(_hints_check)

	_section(box, "Debug")
	_debug_check.text = "Debug mode"
	_debug_check.toggled.connect(_set_debug)
	box.add_child(_debug_check)
	_note(box, "Console commands will come here later.")
	_hitbox_check.text = "Show attack boxes"
	_hitbox_check.toggled.connect(_set_hitbox)
	box.add_child(_hitbox_check)

	_section(box, "Game")
	var game := HBoxContainer.new()
	game.add_theme_constant_override("separation", 8)
	if main_menu_scene != "":
		var menu := Button.new()
		menu.text = "Return to menu"
		menu.pressed.connect(_return_to_menu)
		game.add_child(menu)
	var quit := Button.new()
	quit.text = "Quit game"
	quit.pressed.connect(_quit_game)
	game.add_child(quit)
	# New game: the save is erased (two clicks: the first one asks to confirm)
	var reset := Button.new()
	reset.text = "Reset save"
	reset.tooltip_text = "Forget every world, the credits and the character: a new game"
	reset.pressed.connect(_on_reset_pressed.bind(reset))
	game.add_child(reset)
	box.add_child(game)

	# Scrolls when the window is too small for every setting
	var scroll := ScrollContainer.new()
	scroll.name = "General"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	box.name = "Content"
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(box)
	return scroll


## Widgets show the current state (the view may have changed with keys 1 / 2 / 3).
func _refresh_general() -> void:
	if player != null:
		_view_option.select(_view_option.get_item_index(player.control_view))
		_planet_check.set_pressed_no_signal(player.planet_view)
		_hints_check.set_pressed_no_signal(player.show_key_hints)
		_hitbox_check.set_pressed_no_signal(player.show_hitbox)
	var cam := _cam3d()
	if cam != null:
		_fov_slider.set_value_no_signal(cam.fov)
	_update_slider_labels()
	if _invert_prop != "":
		_invert_check.set_pressed_no_signal(player.camera.get(_invert_prop))
	var mode := DisplayServer.window_get_mode()
	_fullscreen_check.set_pressed_no_signal(mode == DisplayServer.WINDOW_MODE_FULLSCREEN
			or mode == DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN)
	_vsync_check.set_pressed_no_signal(
			DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED)
	_debug_check.set_pressed_no_signal(debug_mode)


func _on_view_selected(idx: int) -> void:
	_set_view(_view_option.get_item_id(idx))


func _set_view(v: int) -> void:
	if player == null:
		return
	if player.is_controlling():
		player.set_control_view(v as PlayerController.ControlView)
		_apply_player_visuals()                  # wrap-around is off in first person
		if _window.visible:
			_free_cursor()                           # the view turned mouse look back on
	else:
		player.control_view = v as PlayerController.ControlView   # used at next control
	_save("general", "control_view", v)


func _set_planet(on: bool) -> void:
	if player != null:
		player.planet_view = on
		_apply_player_visuals()
	_save("general", "planet_view", on)


func _set_hints(on: bool) -> void:
	if player != null:
		player.show_key_hints = on
	_save("general", "show_key_hints", on)


func _set_fullscreen(on: bool) -> void:
	DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_FULLSCREEN if on
			else DisplayServer.WINDOW_MODE_WINDOWED)
	_save("general", "fullscreen", on)


func _set_vsync(on: bool) -> void:
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED if on
			else DisplayServer.VSYNC_DISABLED)
	_save("general", "vsync", on)


func _set_debug(on: bool) -> void:
	debug_mode = on
	debug_mode_changed.emit(on)
	_save("general", "debug_mode", on)


func _set_hitbox(on: bool) -> void:
	if player != null:
		player.show_hitbox = on
	_save("general", "show_hitbox", on)


# --- Camera: FOV, mouse sensitivity, invert --------------------------------------

## The Camera3D drawing the game: the FlyCamera itself if it is one, else the viewport's.
func _cam3d() -> Camera3D:
	if player != null and player.camera is Camera3D:
		return player.camera as Camera3D
	return get_viewport().get_camera_3d()


func _find_player(node: Node) -> PlayerController:
	if node is PlayerController:
		return node
	for c in node.get_children():
		var found := _find_player(c)
		if found != null:
			return found
	return null


func _find_camera_props() -> void:
	if player == null or player.camera == null:
		return
	for prop in SENS_PROPS:
		if prop in player.camera:
			_sens_prop = prop
			_base_sens = float(player.camera.get(prop))
			break
	for prop in INVERT_PROPS:
		if prop in player.camera:
			_invert_prop = prop
			break
	if _sens_prop == "" or _invert_prop == "":
		# Help to fill SENS_PROPS / INVERT_PROPS: the camera's mouse-looking properties
		var names := PackedStringArray()
		for p in player.camera.get_property_list():
			var n: String = p.name
			for w in ["sens", "invert", "mouse", "look", "speed"]:
				if w in n.to_lower():
					names.append(n)
					break
		push_warning("SettingsPanel: FlyCamera sensitivity / invert not found. Candidates: %s"
				% ", ".join(names))


func _set_fov(v: float) -> void:
	var cam := _cam3d()
	if cam != null:
		cam.fov = v
	_update_slider_labels()
	_save("camera", "fov", v)


func _set_sensitivity(percent: float) -> void:
	if _sens_prop != "":
		player.camera.set(_sens_prop, _base_sens * percent / 100.0)
	_update_slider_labels()
	_save("camera", "sensitivity_percent", percent)


func _set_invert(on: bool) -> void:
	if _invert_prop != "":
		player.camera.set(_invert_prop, on)
	_save("camera", "invert_y", on)


func _slider_with_label(slider: HSlider, label: Label) -> HBoxContainer:
	var box := HBoxContainer.new()
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	label.custom_minimum_size.x = 48
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	box.add_child(slider)
	box.add_child(label)
	return box


func _update_slider_labels() -> void:
	_fov_label.text = "%d°" % roundi(_fov_slider.value)
	_sens_label.text = "%d%%" % roundi(_sens_slider.value)


func _return_to_menu() -> void:
	get_tree().paused = false
	SceneMemory.save_and_write(get_tree())        # this world kept for next time (+ disk)
	# Leave the online game, if any
	if not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer):
		multiplayer.multiplayer_peer.close()
		multiplayer.multiplayer_peer = null
	get_tree().change_scene_to_file(main_menu_scene)


## Quit: the game is saved first (quit() doesn't go through the window's close request).
func _quit_game() -> void:
	SceneMemory.save_and_write(get_tree())
	get_tree().quit()


var _reset_armed := false

## First click: "Sure?" for 3 seconds. Second click: reset (the scene reloads).
## A client can't reset the host's game: the button only says so.
func _on_reset_pressed(btn: Button) -> void:
	if Network.is_client():
		btn.text = "Only the host can reset"
		get_tree().create_timer(2.0).timeout.connect(func(): btn.text = "Reset save")
		return
	if not _reset_armed:
		_reset_armed = true
		btn.text = "Sure? Click again"
		get_tree().create_timer(3.0).timeout.connect(func():
			_reset_armed = false
			if is_instance_valid(btn):
				btn.text = "Reset save")
		return
	_reset_armed = false
	btn.text = "Reset save"
	close_panel()
	get_tree().paused = false
	SceneMemory.reset(get_tree())


# --- Controls tab ------------------------------------------------------------------

func _build_controls() -> Control:
	var box := _tab("Controls")
	_section(box, "Key bindings")
	_note(box, "Change which key or controller button does each action.")
	var edit := Button.new()
	edit.text = "Edit key bindings…"
	edit.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	edit.pressed.connect(_open_remap)
	box.add_child(edit)
	return box


func _open_remap() -> void:
	if is_instance_valid(_remap):
		return
	_remap = SettingsRemapMenu.open(self)
	(_remap.get_parent() as CanvasLayer).layer = layer + 10   # above the settings window
	_remap.closed.connect(func(): _remap = null)


# --- Sound tab (one volume slider per audio bus) -----------------------------------

var _sound_box: VBoxContainer
var _sound_buses := -1                           # bus count the sliders were made for

func _build_sound() -> Control:
	var box := _tab("Sound")
	_sound_box = box
	_fill_sound()
	return box


## One slider per audio bus. Rebuilt when the window opens if buses were added since
## (e.g. by a script, or a bus layout loaded after the game started).
func _fill_sound() -> void:
	var box := _sound_box
	for c in box.get_children():
		box.remove_child(c)
		c.queue_free()
	_sound_buses = AudioServer.bus_count
	_section(box, "Volume")
	for i in AudioServer.bus_count:
		var slider := HSlider.new()
		slider.min_value = 0.0
		slider.max_value = 100.0
		slider.step = 1.0
		slider.custom_minimum_size.x = 220
		slider.value = db_to_linear(AudioServer.get_bus_volume_db(i)) * 100.0
		slider.value_changed.connect(_set_volume.bind(i))
		_row(box, AudioServer.get_bus_name(i), slider)
	#_note(box, "Add Music / Effects buses in the Audio tab of Godot: they show up here.")


func _set_volume(value: float, bus: int) -> void:
	_apply_volume(bus, value)
	_save("audio", AudioServer.get_bus_name(bus), value)


func _apply_volume(bus: int, value: float) -> void:
	AudioServer.set_bus_volume_db(bus, linear_to_db(maxf(value, 0.001) / 100.0))
	AudioServer.set_bus_mute(bus, value <= 0.0)


# --- Save / load -------------------------------------------------------------------

func _save(section: String, key: String, value) -> void:
	_cfg.set_value(section, key, value)
	_cfg.save(SAVE_PATH)


func _apply_saved() -> void:
	if player != null:
		player.control_view = _cfg.get_value("general", "control_view",
				player.control_view) as PlayerController.ControlView
		player.planet_view = _cfg.get_value("general", "planet_view", player.planet_view)
		player.show_key_hints = _cfg.get_value("general", "show_key_hints", player.show_key_hints)
	if _cfg.has_section_key("general", "fullscreen"):
		_set_fullscreen(_cfg.get_value("general", "fullscreen"))
	if _cfg.has_section_key("general", "vsync"):
		_set_vsync(_cfg.get_value("general", "vsync"))
	_set_debug(_cfg.get_value("general", "debug_mode", false))
	if player != null:
		player.show_hitbox = _cfg.get_value("general", "show_hitbox", player.show_hitbox)
	# Camera
	if _cfg.has_section_key("camera", "fov"):
		_set_fov(_cfg.get_value("camera", "fov"))
	_sens_slider.set_value_no_signal(_cfg.get_value("camera", "sensitivity_percent", 100.0))
	_set_sensitivity(_sens_slider.value)
	if _cfg.has_section_key("camera", "invert_y"):
		_set_invert(_cfg.get_value("camera", "invert_y"))
	# Volumes (the sliders were built before: update them too)
	var sound := _tabs.get_node("Sound")
	for i in AudioServer.bus_count:
		var bus_name := AudioServer.get_bus_name(i)
		if _cfg.has_section_key("audio", bus_name):
			_apply_volume(i, _cfg.get_value("audio", bus_name))
	for row in sound.get_children():
		if row is HBoxContainer:
			var slider := row.get_child(1) as HSlider
			var bus := AudioServer.get_bus_index((row.get_child(0) as Label).text)
			slider.set_value_no_signal(db_to_linear(AudioServer.get_bus_volume_db(bus)) * 100.0)


func _key(action: String, fallback := "") -> String:
	if not InputMap.has_action(action):
		return fallback
	var e := ConfigurationSettings.get_event(action, ConfigurationSettings.Slot.KEYBOARD_MOUSE)
	if e == null:
		e = ConfigurationSettings.get_event(action, ConfigurationSettings.Slot.CONTROLLER)
	return ConfigurationSettings.event_to_text(e)
