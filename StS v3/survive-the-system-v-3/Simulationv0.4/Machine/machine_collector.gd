class_name Collector
extends Machine
## Biomass collector (mission machine).
##
## Near it (ring on the ground), with the Action key:
##   carrying a vacuum: its tank is emptied into the collector (you keep the vacuum)
##   carrying an agent (grass, berry, sheep...): it's consumed, its biomass collected
##   carrying another item (ALIFE_ITEM, e.g. a seed bag): refused
## Collected = biomass x factor, up to `capacity`. Never overfilled: something that would go
## past it is refused (no_room_message). Full (within full_tolerance): it takes nothing
## more and says full_message, until it's emptied (CashOutButton: empty() -> money).
##
## Scene: same children as before (all optional):
##   sign/signlabel            Label3D  what to do next
##   collected_amount_Label3D  Label3D  "Biomass collected x / capacity"
##   InsideMesh                MeshInstance3D  fills up with the biomass
##
## InsideMesh: place it in the editor AS IT SHOULD LOOK WHEN FULL (size, scale, position).
## Its bounds are measured at start; it then grows from its bottom up to that full shape.
## Keep it unrotated (or under an unrotated parent): it grows along its local Y.
##
## Online: the host collects; the clients get the amounts and the tank (_net_collector).

signal became_full(capacity: float)
signal emptied(amount: float)

@export var factor := 0.001                    # collected = biomass x factor
@export var capacity := 1000.0                 # how much it holds
## Counts as full when this close to the capacity (fraction of it: 0.02 = the last 2%).
## Nothing that overshoots is taken, so without a margin it would rarely fill exactly.
@export var full_tolerance := 0.02
## After being emptied, the next fill is bigger: capacity x this (1 = same size).
@export var capacity_mult_after_empty := 1.0
@export_group("Messages")
## Shown when it's full, and when someone tries to give it something then.
@export var full_message := "Collector full, deliver back to Catnation"
## Shown when what you give would go past the capacity (it's not taken).
@export var no_room_message := "Not enough place left for this"
@export var message_time := 3.0                # seconds the popup stays
@export var popup_font_size := 22

var biomass_collected := 0.0
var collecting := true                         # false = full, waiting to be emptied
## Upgrades (CollectorUpgradeShop): money per unit when cashed out (x this), and levels.
var value_mult := 1.0
var capacity_level := 0
var value_level := 0

var _popup_layer := CanvasLayer.new()
var _popup := PanelContainer.new()
var _popup_text := Label.new()
var _message_left := 0.0

# InsideMesh "full" shape, measured at start
var _inside_scale := Vector3.ONE
var _inside_aabb_y := 0.0
var _inside_bottom := 0.0
var _inside_pos := Vector3.ZERO

@onready var _sign: Label3D = get_node_or_null("sign/signlabel")
@onready var _amount: Label3D = get_node_or_null("collected_amount_Label3D")
@onready var _inside: MeshInstance3D = get_node_or_null("InsideMesh")


func _ready() -> void:
	if machine_name == "Machine":
		machine_name = "Collector"
	_measure_inside()                          # before super(), in case it moves things
	super()
	_label.visible = false                     # the scene has its own labels
	_build_popup()
	if not SceneMemory.collector.is_empty() and not _net_client():
		load_state(SceneMemory.collector)       # came from another scene: same load
	_update_texts()


## Its state, to carry it to the next scene (SceneMemory).
func save_state() -> Dictionary:
	return {"collected": biomass_collected, "capacity": capacity, "collecting": collecting,
			"value_mult": value_mult, "capacity_level": capacity_level, "value_level": value_level}


func load_state(d: Dictionary) -> void:
	biomass_collected = d.get("collected", 0.0)
	capacity = d.get("capacity", capacity)
	collecting = d.get("collecting", true)
	value_mult = d.get("value_mult", 1.0)
	capacity_level = d.get("capacity_level", 0)
	value_level = d.get("value_level", 0)


## Upgrade: a bigger tank (capacity x mult). A full collector has room again.
func upgrade_capacity(mult: float) -> void:
	capacity *= mult
	capacity_level += 1
	if not collecting and biomass_collected < capacity * (1.0 - full_tolerance):
		collecting = true
	_update_texts()


## Upgrade: more money per unit when cashed out (value_mult + add).
func upgrade_value(add: float) -> void:
	value_mult += add
	value_level += 1
	_update_texts()


func is_full() -> bool:
	return not collecting


## Empties it (host / solo): returns what was in it (collected units), ready to fill again.
## Used by the CashOutButton.
func empty() -> float:
	if _net_client():
		return 0.0
	var amount := biomass_collected
	if amount <= 0.0:
		return 0.0
	if not collecting:
		capacity *= capacity_mult_after_empty   # the next load is bigger
	biomass_collected = 0.0
	collecting = true
	print("COLLECTOR: emptied (%.1f)" % amount)
	emptied.emit(amount)
	_update_texts()
	return amount


## Records InsideMesh's full shape (as placed in the editor).
func _measure_inside() -> void:
	if _inside == null:
		return
	_inside_scale = _inside.scale
	_inside_pos = _inside.position
	var box := _inside.get_aabb()
	_inside_aabb_y = box.position.y
	_inside_bottom = _inside.position.y + box.position.y * _inside_scale.y


# --- Machine overrides -------------------------------------------------------------

func interact(agent_species, agent_index: int, held_species, held_index: int) -> bool:
	var peer := _peer_of(agent_species, agent_index)
	if not collecting:
		_say(full_message, peer)
		return false
	if held_species == null:
		return false                           # nothing to give (no start / stop)

	# Vacuum: its tank goes in until the collector is full; the rest stays in the vacuum
	if held_species.has_method("empty_tank"):
		var tank := _tank_of(held_species, held_index)
		if tank <= 0.0:
			return false
		var room := maxf(capacity - biomass_collected, 0.0) / maxf(factor, 1e-9)   # in biomass
		if tank <= room:
			_collect(held_species.empty_tank(held_index), "vacuum tank")
		else:
			_take_from_tank(held_species, held_index, room)
			_collect(room, "vacuum tank (part)")
		return false

	# Other items (tools) aren't biomass
	if held_species is ALIFE_ITEM:
		print("COLLECTOR: you try to give an item")
		return false

	# An agent: consumed, with its parts (a tree's hanging fruits...), if it fits
	var b: float = held_species.biomass_with_parts(held_index)
	if not _fits(b):
		_say(no_room_message, peer)
		return false
	var n: int = held_species.remove_with_parts(held_index)
	_collect(b, held_species.species_name + (" + %d parts" % (n - 1) if n > 1 else ""))
	return true


func start() -> void:
	pass                                       # never "runs"


func status_text() -> String:
	return "%s   ·   %d / %d biomass" % [machine_name, roundi(biomass_collected), roundi(capacity)]


## Controller's status line: what the Action key does here.
func use_label(_carrying: bool) -> String:
	return "give"


# --- Collecting ----------------------------------------------------------------------

func _collect(biomass: float, what: String) -> void:
	var gained := biomass * factor
	biomass_collected += gained
	print("COLLECTOR: +%.2f from %s  ->  %d / %d" % [gained, what,
			roundi(biomass_collected), roundi(capacity)])
	if collecting and biomass_collected >= capacity * (1.0 - full_tolerance):
		collecting = false
		print("COLLECTOR: full")
		_say(full_message, 0)                    # everyone
		became_full.emit(capacity)
	_update_texts()


## Would `biomass` (before the factor) fit without going past the capacity?
func _fits(biomass: float) -> bool:
	return biomass_collected + biomass * factor <= capacity + 0.0001


## Takes `amount` biomass out of vacuum i's tank (the rest stays in it); its item count
## goes down in proportion.
func _take_from_tank(sp, i: int, amount: float) -> void:
	var b: float = sp.stored_biomass[i]
	if b <= 0.0:
		return
	var left := maxf(b - amount, 0.0)
	if "stored_count" in sp and i < sp.stored_count.size():
		sp.stored_count[i] = ceili(sp.stored_count[i] * left / b)
	sp.stored_biomass[i] = left


## Biomass in a vacuum's tank, without emptying it.
func _tank_of(sp, i: int) -> float:
	if "stored_biomass" in sp and i < sp.stored_biomass.size():
		return sp.stored_biomass[i]
	return 0.0


## Who plays agent i of sp (1 = solo / host).
func _peer_of(sp, i: int) -> int:
	if sp != null and "pilot_id" in sp and i < sp.pilot_id.size() and sp.pilot_id[i] >= 0:
		var pl = sp.get_pilot(i)
		if pl != null:
			return pl.peer_id
	return multiplayer.get_unique_id()


# --- Visuals --------------------------------------------------------------------------

func _fill() -> float:
	if not collecting:
		return 1.0
	return clampf(biomass_collected / maxf(capacity, 0.001), 0.0, 1.0)


func _update_texts() -> void:
	if _amount:
		_amount.text = ("Full: %d / %d biomass" if not collecting
				else "Biomass collected %d / %d") % [roundi(biomass_collected), roundi(capacity)]
	if _sign:
		_sign.text = full_message if not collecting \
				else "%d biomass left to fill" % roundi(maxf(capacity - biomass_collected, 0.0))
	if _inside:
		# Scale relative to the editor's (full) scale; never 0: a zero scale breaks the mesh.
		var sy := _inside_scale.y * maxf(_fill(), 0.001)
		var xf := Transform3D(Basis.from_scale(Vector3(_inside_scale.x, sy, _inside_scale.z)),
				Vector3(_inside_pos.x, _inside_bottom - _inside_aabb_y * sy, _inside_pos.z))
		if _base_xf.has(_inside):
			_base_xf[_inside] = xf                 # following the view: placed from this
		else:
			_inside.transform = xf
	_send_state()


func _update_label() -> void:
	pass                                       # base label hidden: texts above instead


# --- Messages (popup in the middle of the screen) -----------------------------------------

## Shows `text` to player `peer` (its own screen), or to everyone with peer 0.
func _say(text: String, peer: int) -> void:
	print("COLLECTOR: %s" % text)
	if _net_online() and multiplayer.is_server():
		if peer == 0:
			if not multiplayer.get_peers().is_empty():
				_net_say.rpc(text)
		elif peer != multiplayer.get_unique_id():
			_net_say.rpc_id(peer, text)
			return
	_show_message(text)


@rpc("authority", "call_remote", "reliable")
func _net_say(text: String) -> void:
	_show_message(text)


func _show_message(text: String) -> void:
	_popup_text.text = text
	_popup.modulate.a = 1.0
	_popup_layer.visible = true
	_message_left = message_time


func _build_popup() -> void:
	_popup_layer.layer = 110                      # above the HUD and the menus
	_popup_layer.visible = false
	add_child(_popup_layer)
	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_popup_layer.add_child(center)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.08, 0.1, 0.85)
	style.border_color = Color(1.0, 0.85, 0.4)
	style.set_border_width_all(2)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(16)
	_popup.add_theme_stylebox_override("panel", style)
	_popup.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center.add_child(_popup)
	_popup_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_popup_text.add_theme_font_size_override("font_size", popup_font_size)
	_popup_text.add_theme_color_override("font_color", Color(1.0, 0.9, 0.7))
	_popup.add_child(_popup_text)


func _process(delta: float) -> void:
	super(delta)
	if _message_left > 0.0:
		_message_left -= delta
		_popup.modulate.a = clampf(_message_left / 0.5, 0.0, 1.0)   # fades out at the end
		if _message_left <= 0.0:
			_popup_layer.visible = false


# --- Network: the host collects, the clients show it ---------------------------------------

func _send_state() -> void:
	if _net_online() and multiplayer.is_server() and not multiplayer.get_peers().is_empty():
		_net_collector.rpc(biomass_collected, capacity, collecting, value_mult,
				capacity_level, value_level)


@rpc("authority", "call_remote", "reliable")
func _net_collector(collected: float, cap: float, is_collecting: bool, vm: float,
		cl: int, vl: int) -> void:
	biomass_collected = collected
	capacity = cap
	collecting = is_collecting
	value_mult = vm
	capacity_level = cl
	value_level = vl
	_update_texts()
