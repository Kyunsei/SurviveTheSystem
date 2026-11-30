extends Machine
class_name LaunchButton
## Travel button: Action near it loads next_scene (through Network when online, so
## everyone goes together) ONLY when the collector and every player are in the ship.
## Otherwise a popup in the middle of the screen says who is missing ("Collector not in the
## ship", "2 players not in the ship"), on every player's screen.
## "In the ship": inside the ship's flat zone (its flat_zone_size / center, else the box of its
## meshes), as seen from above, up to ship_zone_height above it.
## Follows the view like every machine (inside a ship with follow_view: same setting).

## The scene to load, as a FILE PATH (not a PackedScene: two scenes pointing at each other
## with PackedScene exports is a cyclic load, and one of them silently becomes empty).
@export_file("*.tscn") var next_scene := ""
## The ship (any Node3D; a Machine's flat zone is used if it has one).
@export var ship: Node3D
## The ship's area, in its own space. Size zero: the ship's flat zone / mesh box.
@export var ship_zone_size := Vector3.ZERO
@export var ship_zone_center := Vector3.ZERO
## How high above the ship's floor still counts as inside (jumping...).
@export var ship_zone_height := 4.0
## The collector that must be on board. Empty: not checked.
@export var collector: Node3D
## Optional: empty = found in the scene. (The players' pilots are found through it: the
## PilotSystem is made at runtime, there is nothing to link.)
@export var alifemanager: AlifeManager
## Shown above it while you stand next to it. %s = the Action key.
@export var prompt_text := "Press %s to travel"
## How long the "not in the ship" popup stays (seconds).
@export var message_time := 3.0
@export var popup_font_size := 22

var pilots: PilotSystem = null               # found at runtime (AlifeManager's "Pilots")
var _popup_layer := CanvasLayer.new()
var _popup := PanelContainer.new()
var _popup_text := Label.new()

var _leaving := false
var _highlighted := false
var _message := ""
var _message_left := 0.0
var _zone := AABB()


func _ready() -> void:
	if machine_name == "Machine":
		machine_name = "Launch"
	_inherit_follow_view()
	if ride_on != null:
		process_priority = ride_on.process_priority + 1   # after the ship it rides on
	add_to_group("machines")
	_build_ring()
	_build_label()
	_build_popup()
	_update_label()


# --- Called by the player controller ------------------------------------------------

func interact(_agent_species, _agent_index: int, _held_species, _held_index: int) -> bool:
	if next_scene == "" or _leaving:
		if next_scene == "":
			push_warning("%s: no next_scene set" % machine_name)
		return false
	var missing := _missing()
	if missing != "":
		_say(missing)
		return false
	_leaving = true
	var net := get_node_or_null("/root/Network")
	if net != null:
		net.change_scene(next_scene)
	else:
		get_tree().change_scene_to_file.call_deferred(next_scene)
	return false


func feed(_sp, _j: int) -> bool:
	return false


func start() -> void:
	pass


func stop() -> void:
	pass


func set_highlight(on: bool) -> void:
	_ring.visible = on
	_highlighted = on
	_update_label()


func status_text() -> String:
	return "%s   ·   to %s" % [machine_name, _destination()]


func use_label(_carrying: bool) -> String:
	return "travel"


# --- Who is on board ---------------------------------------------------------------------

## "" when everyone is aboard, else what is missing.
func _missing() -> String:
	var parts := PackedStringArray()
	if collector != null and not _in_ship(collector.global_position):
		parts.append("Collector not in the ship")
	var out := 0
	var ps := _pilots()
	if ps != null:
		for pl in ps.pilots:
			if pl == null or pl.species == null or pl.index >= pl.species.entity_count:
				continue
			if pl.species.active_alife_array[pl.index] == 0:
				continue                          # no agent (dead): not waited for
			if not _in_ship(pl.species.position_array[pl.index]):
				out += 1
	if out == 1:
		parts.append("1 player not in the ship")
	elif out > 1:
		parts.append("%d players not in the ship" % out)
	return "\n".join(parts)


## Is world point p inside the ship's area (seen from above, up to ship_zone_height)?
func _in_ship(p: Vector3) -> bool:
	if ship == null:
		return true
	if _zone.size == Vector3.ZERO:
		_zone = _ship_zone()
	var sp := ship.global_position
	var d := p - sp                               # shortest way through wrapped borders
	var ws := WorldWrap.size
	if WorldWrap.mask.x > 0.0: d.x -= ws.x * roundf(d.x / ws.x)
	if WorldWrap.mask.z > 0.0: d.z -= ws.z * roundf(d.z / ws.z)
	var loc := ship.global_transform.affine_inverse() * (sp + d)
	return loc.x >= _zone.position.x and loc.x <= _zone.end.x \
			and loc.z >= _zone.position.z and loc.z <= _zone.end.z \
			and loc.y >= _zone.position.y - 0.5 and loc.y <= _zone.end.y + ship_zone_height


func _ship_zone() -> AABB:
	var size := ship_zone_size
	var center := ship_zone_center
	if size == Vector3.ZERO and "flat_zone_size" in ship and ship.flat_zone_size != Vector3.ZERO:
		size = ship.flat_zone_size
		center = ship.flat_zone_center
	if size == Vector3.ZERO and "_aabb" in ship and ship._aabb.size != Vector3.ZERO:
		return ship._aabb                         # measured by the ship before the view moved it
	return ViewBend.flat_zone(ship, size, center, Vector3.ZERO)


func _pilots() -> PilotSystem:
	if pilots == null:
		var am := alifemanager
		if am == null:
			am = _find_am(get_tree().root)
		if am != null:
			pilots = PilotSystem.ensure(am)
	return pilots


func _find_am(node: Node) -> AlifeManager:
	if node is AlifeManager:
		return node
	for c in node.get_children():
		var found := _find_am(c)
		if found != null:
			return found
	return null


# --- Message above the button (everyone sees it) -------------------------------------------

func _say(text: String) -> void:
	print("%s: %s" % [machine_name, text.replace("\n", ", ")])
	if _net_online() and multiplayer.is_server() and not multiplayer.get_peers().is_empty():
		_net_say.rpc(text)
	_show(text)


@rpc("authority", "call_remote", "reliable")
func _net_say(text: String) -> void:
	_show(text)


func _show(text: String) -> void:
	_message = text
	_message_left = message_time
	_popup_text.text = text
	_popup.modulate.a = 1.0
	_popup_layer.visible = true
	_update_label()


## Popup in the middle of the screen, a bit above the center (built in code).
func _build_popup() -> void:
	_popup_layer.layer = 110                      # above the HUD and the menus
	_popup_layer.visible = false
	add_child(_popup_layer)
	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_popup_layer.add_child(center)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.1, 0.05, 0.05, 0.85)
	style.border_color = Color(1.0, 0.45, 0.35)
	style.set_border_width_all(2)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(16)
	_popup.add_theme_stylebox_override("panel", style)
	_popup.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center.add_child(_popup)
	_popup_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_popup_text.add_theme_font_size_override("font_size", popup_font_size)
	_popup_text.add_theme_color_override("font_color", Color(1.0, 0.8, 0.75))
	_popup.add_child(_popup_text)


func _update_label() -> void:
	if _label == null:
		return
	_label.text = machine_name
	_label.modulate = Color.WHITE
	if _message != "":
		_label.text += "\n" + _message
		_label.modulate = Color(1.0, 0.45, 0.35)
	elif _highlighted:
		_label.text += "\n" + prompt_text % _key("Action")


func _destination() -> String:
	return next_scene.get_file().get_basename() if next_scene != "" else "?"


func _key(action: String) -> String:
	if not InputMap.has_action(action):
		return action
	var e := ConfigurationSettings.get_event(action, ConfigurationSettings.Slot.KEYBOARD_MOUSE)
	if e == null:
		e = ConfigurationSettings.get_event(action, ConfigurationSettings.Slot.CONTROLLER)
	return ConfigurationSettings.event_to_text(e)


func _process(delta: float) -> void:
	if follow_view:
		_follow_view()
	if _message_left > 0.0:
		_message_left -= delta
		_popup.modulate.a = clampf(_message_left / 0.5, 0.0, 1.0)   # fades out at the end
		if _message_left <= 0.0:
			_message = ""
			_popup_layer.visible = false
			_update_label()
