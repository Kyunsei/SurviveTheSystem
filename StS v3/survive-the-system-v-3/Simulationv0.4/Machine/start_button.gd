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
## CARGO: what is in the ship when it leaves (items, animals... not the players, not the
## collector) goes with it: removed from this world, put back at the same place in the
## ship of the next scene (by that scene's LaunchButton, once its world is ready).
@export var carry_cargo := true
## Species never taken along (e.g. "GRASS" growing on the deck).
@export var cargo_ignore: Array[String] = ["GRASS"]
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
var _last_at := Vector3.ZERO
var _unload_wait := false
var _wait_start := 0
var _wait_said := false                     # cargo to put in this ship once the world is ready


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
	# Cargo from the last scene: unloaded here (whatever carry_cargo says: that's for leaving)
	_unload_wait = not SceneMemory.cargo.is_empty()
	print("%s ready in %s: cargo in memory %d" % [machine_name, get_tree().current_scene.scene_file_path
			if get_tree().current_scene else "?", SceneMemory.cargo.size()])
	if _unload_wait:
		print("%s: %d cargo agents waiting to be unloaded" % [machine_name, SceneMemory.cargo.size()])
		_wait_and_unload()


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
	if carry_cargo:
		_load_cargo()                             # before the scene is saved (it skips them)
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


# --- Cargo: what travels in the ship ------------------------------------------------------

## Per-agent arrays NOT copied with the cargo: places, links to other agents, scratch.
const _CARGO_SKIP := ["position_array", "active_alife_array", "holding", "held_by", "pilot_id",
		"current_grid_id", "current_sungrid_id", "floor_y", "parent_id", "color_packed",
		"current_velocity", "new_velocity", "last_health",
		# not per agent (only the same length by chance)
		"free_indices", "growth_cost", "food_sp_id", "danger_sp_id", "friend_sp_id",
		# links to other agents / clocks of the scene it left: meaningless in the next one
		"hunt_target", "charge_end", "hunt_timer", "hunt_dir", "last_action"]


## Leaving: every agent in the ship -> SceneMemory.cargo (its place in the ship, its values).
## They're left out of this world when it's saved (SceneMemory skips them).
func _load_cargo() -> void:
	var am := alifemanager if alifemanager != null else _find_am(get_tree().root)
	if am == null or ship == null:
		return
	if am.tick_running():
		am.wait_simulation()
	SceneMemory.cargo.clear()
	SceneMemory.cargo_from = get_tree().current_scene.scene_file_path
	var inv := ship.global_transform.affine_inverse()
	var sp0 := ship.global_position
	var ws := WorldWrap.size
	for sp in am.species_array:
		if sp.species_name in am.transient_species or sp.species_name in cargo_ignore:
			continue
		var arrays := _cargo_arrays(sp)
		for i in sp.entity_count:
			var st: int = sp.active_alife_array[i]
			if st != AlifeManager.ACTIVE and st != AlifeManager.HELD:
				continue                          # pool, hanging fruit, flying...
			if i < sp.pilot_id.size() and sp.pilot_id[i] >= 0:
				continue                          # a player: travels on its own
			if sp.has_method("can_be_carried") and not sp.can_be_carried(i):
				continue                          # rooted (a grown tree, a bush)
			var p: Vector3 = sp.position_array[i]
			if st == AlifeManager.HELD and i < sp.held_by.size() and sp.held_by[i] != -1:
				var c := am.split_cid(sp.held_by[i])   # carried: where its carrier stands
				if "pilot_id" in c[0] and c[1] < c[0].pilot_id.size() and c[0].pilot_id[c[1]] >= 0:
					continue                      # in a player's hands: travels with it
				p = c[0].position_array[c[1]]
			if not _in_ship(p):
				continue
			var d := p - sp0
			if WorldWrap.mask.x > 0.0: d.x -= ws.x * roundf(d.x / ws.x)
			if WorldWrap.mask.z > 0.0: d.z -= ws.z * roundf(d.z / ws.z)
			var values := {}
			for name in arrays:
				values[name] = sp.get(name)[i]
			SceneMemory.cargo.append({"species": sp.species_name, "index": i,
					"local": inv * (sp0 + d), "values": values})
	var names := {}
	for c in SceneMemory.cargo:
		names[c["species"]] = names.get(c["species"], 0) + 1
	print("%s: cargo loaded in %s (zone %s): %s" % [machine_name, ship.name, _zone, names])


## The per-agent packed arrays of sp worth carrying over (energy, health, life, size,
## biomass, color, and the species' own: a vacuum's tank, a coin's value...).
func _cargo_arrays(sp) -> Array:
	var out := []
	for pr in sp.get_property_list():
		if pr.usage & PROPERTY_USAGE_SCRIPT_VARIABLE == 0:
			continue
		var n: String = pr.name
		if n in _CARGO_SKIP or n.begins_with("_") or n.begins_with("FIELD") \
				or n.begins_with("pending") or n == "SCENT":
			continue
		var v = sp.get(n)
		if (v is PackedFloat32Array or v is PackedFloat64Array or v is PackedInt32Array \
				or v is PackedColorArray or v is PackedVector3Array or v is PackedByteArray) \
				and v.size() == sp.entity_count and v.size() > 0:
			out.append(n)
	return out


## New scene: once its world is ready (generated or restored, no tick running), the
## cargo is put in this ship, at the same places. Host / solo (clients get it from the host).
## Every frame until it's done. Driven by the SceneTree's frames, not this node's _process
## (a machine's processing may be off, e.g. while the ship places it).
func _wait_and_unload() -> void:
	while _unload_wait and is_inside_tree():
		_try_unload()
		if not _unload_wait:
			return
		await get_tree().process_frame


func _try_unload() -> void:
	if Network.is_client() or SceneMemory.cargo.is_empty():
		_unload_wait = false
		return
	if ship == null:
		push_warning("%s: cargo waiting, but no `ship` set on this LaunchButton" % machine_name)
		_unload_wait = false                      # kept in SceneMemory.cargo for another ship
		return
	var am := alifemanager if alifemanager != null else _find_am(get_tree().root)
	if am == null or not am.world_generated:
		if _wait_start == 0:
			_wait_start = Time.get_ticks_msec()
		elif Time.get_ticks_msec() - _wait_start > 60000 and not _wait_said:
			_wait_said = true
			push_warning("%s: cargo still waiting after 60 s (AlifeManager %s, world generated %s)" % [
					machine_name, am != null, am != null and am.world_generated])
		return
	_unload_wait = false
	print("%s: world ready, unloading the cargo" % machine_name)
	am.when_free(_unload.bind(am))                # right now, or right after the running tick


## Puts the cargo in this ship (main thread, no tick running: called through when_free).
func _unload(am: AlifeManager) -> void:
	var xf := ship.global_transform
	var made := 0
	for c in SceneMemory.cargo:
		var sp = am.codex.species.get(c["species"])
		if sp == null:
			continue
		var at: Vector3 = am.keep_in_world(xf * (c["local"] as Vector3))
		# On the floor there (the deck), like the shop: the species' height grid, else the
		# walk area. Neither: kept at its height in the ship (not dropped to the ground,
		# which is under the deck)
		var hg = sp.get("height_grid") if "height_grid" in sp else null
		if hg == null and am.walk_grid != null and am.walk_species.has(sp):
			hg = am.walk_grid
		if hg != null:
			var fl: float = hg.floor_at(at.x, at.z, at.y + 1.0)
			if not is_nan(fl):
				at.y = fl
		var j: int = sp.free_indices[sp.free_indices.size() - 1] if sp.free_indices.size() > 0 \
				else sp.entity_count
		var before: int = sp.active_entity_count
		var vals: Dictionary = c["values"]
		sp.Build_New_Life(at, vals.get("current_energy_array", sp.seed_energy))
		if sp.active_entity_count == before:
			continue                              # world full
		for name in vals:
			var arr = sp.get(name)
			if arr != null and j < arr.size():
				arr[j] = vals[name]
				sp.set(name, arr)
		if "floor_y" in sp and j < sp.floor_y.size():
			sp.floor_y[j] = at.y
		made += 1
		_last_at = at
	SceneMemory.cargo.clear()
	print("%s: %d cargo agents unloaded in %s at %s (last one at %s)" % [machine_name, made,
			ship.name, ship.global_position, _last_at])
