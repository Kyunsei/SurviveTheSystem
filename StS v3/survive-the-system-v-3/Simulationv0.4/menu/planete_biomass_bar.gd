class_name PlanetBiomassBar
extends CanvasLayer
## Progress bar at the top of the screen: the biomass left on this planet, every species
## (cats included, corpses too), against what the planet had when its world was generated:
## "Planet biomass: 12 345 / 20 000 (62 %)".
## The host counts (every count_every seconds) and sends it to the clients (they only see
## the agents around them). The starting amount is kept per scene (SceneMemory, saved).
## Add it from the sim manager: add_child(PlanetBiomassBar.new()) (host AND client).

@export var title := "Planet biomass"
@export var bar_size := Vector2(320, 12)
@export var top := 50.0                        # pixels from the top (under the DeliveryBar)
@export var fill_color := Color(0.35, 0.75, 1.0)
@export var low_color := Color(1.0, 0.35, 0.25) # the fill turns this colour as it runs out
@export var back_color := Color(0, 0, 0, 0.55)
@export var font_size := 13
@export var count_every := 0.5                 # seconds between two counts (host)

var current := 0.0
var start := 0.0

var _box := VBoxContainer.new()
var _label := Label.new()
var _back := ColorRect.new()
var _fill := ColorRect.new()
var _t := 0.0
var _am: AlifeManager = null


func _ready() -> void:
	name = "PlanetBiomassBar"                  # same path on host and clients (RPC)
	layer = 80
	_box.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE)
	_box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_box.offset_top = top
	_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box.add_theme_constant_override("separation", 2)
	add_child(_box)
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.add_theme_font_size_override("font_size", font_size)
	_label.add_theme_color_override("font_color", Color(1, 1, 1, 0.95))
	_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	_label.add_theme_constant_override("outline_size", 4)
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box.add_child(_label)
	_back.color = back_color
	_back.custom_minimum_size = bar_size
	_back.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box.add_child(_back)
	_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_back.add_child(_fill)
	_box.visible = false                       # until the first count


func _process(delta: float) -> void:
	if _host():
		_t -= delta
		if _t <= 0.0:
			_t = count_every
			_count()
	_draw_bar()


## Host / solo: every species' biomass (living and corpses, carried too).
func _count() -> void:
	if _am == null or not is_instance_valid(_am):
		_am = _find_am(get_tree().root)
	if _am == null or not _am.world_generated:
		return
	# (between frames a tick may be running: counted right after it, when the arrays are free)
	_am.when_free(_count_now)


func _count_now() -> void:
	if not is_inside_tree() or _am == null:
		return
	var total := 0.0
	var wild := 0.0                                # without the players' characters
	for sp in _am.species_array:
		var act: PackedInt32Array = sp.active_alife_array
		var bio = sp.current_biomass
		var pid: PackedInt32Array = sp.pilot_id if "pilot_id" in sp else PackedInt32Array()
		for i in mini(sp.entity_count, act.size()):
			if act[i] != 0:
				var b := maxf(bio[i], 0.0)
				total += b
				if i >= pid.size() or pid[i] < 0:
					wild += b
	current = total
	SceneMemory.planet_left[get_tree().current_scene.scene_file_path] = wild   # EndScreen
	# What the planet had when it was made (first count of this scene, kept and saved)
	var path := get_tree().current_scene.scene_file_path
	start = SceneMemory.planet_start.get(path, 0.0)
	if start <= 0.0:
		start = total
		SceneMemory.planet_start[path] = start
	if multiplayer.has_multiplayer_peer() and not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer) \
			and not multiplayer.get_peers().is_empty():
		_net_amount.rpc(current, start)


@rpc("authority", "call_remote", "unreliable_ordered")
func _net_amount(c: float, s: float) -> void:
	current = c
	start = s


func _draw_bar() -> void:
	if start <= 0.0:
		_box.visible = false
		return
	_box.visible = true
	var r := clampf(current / start, 0.0, 1.0)
	_label.text = "%s: %s / %s  (%d %%)" % [title, _fmt(current), _fmt(start), roundi(current / start * 100.0)]
	_fill.size = Vector2(bar_size.x * r, bar_size.y)
	_fill.color = low_color.lerp(fill_color, r)


## 12345.6 -> "12 346"
func _fmt(v: float) -> String:
	var s := str(roundi(v))
	var out := ""
	while s.length() > 3:
		out = " " + s.substr(s.length() - 3) + out
		s = s.substr(0, s.length() - 3)
	return s + out


func _host() -> bool:
	return not multiplayer.has_multiplayer_peer() \
			or multiplayer.multiplayer_peer is OfflineMultiplayerPeer or multiplayer.is_server()


func _find_am(node: Node) -> AlifeManager:
	if node is AlifeManager:
		return node
	for c in node.get_children():
		var f := _find_am(c)
		if f != null:
			return f
	return null
