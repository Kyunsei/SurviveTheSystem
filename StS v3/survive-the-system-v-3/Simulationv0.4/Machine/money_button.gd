class_name CashOutButton
extends Machine
## Cash-out button (e.g. at Catnation): Action near it empties the collector and turns
## what it held into money: coins (ALIFE_MONEY) scattered around the collector, or straight
## into the wallet of whoever pressed it.
## Make a scene: a Node3D with this script and a mesh child, like any machine.

## Emitted after a cash out (host / solo), once the delivered total is updated (EndScreen).
signal cashed_out(amount: float)

## The collector to empty. Empty: the first Collector found in the scene.
@export var collector: Collector
## Credits for one unit in the collector (its "collected" amount, already x its factor).
@export var credits_per_unit := 1.0
## Only when the collector is full. Off: whatever is in it.
@export var require_full := true
## The collector must be this close to the button (world units). 0 = anywhere.
@export var max_distance := 0.0
@export_group("Money")
## true: coins scattered around the collector (anyone can pick them up). false: credits go
## straight into the wallet of the player who pressed.
@export var as_coins := true
@export var money_species := "MONEY"
@export var max_coin_value := 100.0           # each coin worth at most this
@export var coin_radius := 3.0                # ring around the collector: from this far...
@export var coin_spread := 1.5                # ...to coin_radius + this
@export var coin_height := 1.0                # dropped from this high: they fall to the floor
## Optional: empty = found in the scene.
@export var alifemanager: AlifeManager
@export_group("Messages")
@export var prompt_text := "Press %s to cash out the collector"
@export var not_full_message := "The collector isn't full yet"
@export var empty_message := "The collector is empty"
@export var too_far_message := "The collector isn't here"
## Popup after a cash out, e.g. "+%d credits" (%d = the credits). Empty = no popup.
@export var paid_message := ""
@export var message_time := 3.0
@export var popup_font_size := 22

var _popup_layer := CanvasLayer.new()
var _popup := PanelContainer.new()
var _popup_text := Label.new()
var _message_left := 0.0
var _highlighted := false


func _ready() -> void:
	if machine_name == "Machine":
		machine_name = "Cash out"
	super()
	_build_popup()
	_update_label()


# --- Machine overrides -------------------------------------------------------------

func interact(agent_species, agent_index: int, _held_species, _held_index: int) -> bool:
	var peer := _peer_of(agent_species, agent_index)
	var col := _collector()
	if col == null:
		push_warning("%s: no collector" % machine_name)
		return false
	if max_distance > 0.0:
		var d := WorldWrap.nearest_image(global_position, col.global_position) \
				.distance_to(col.global_position)
		if d > max_distance:
			_say(too_far_message, peer)
			return false
	if col.biomass_collected <= 0.0:
		_say(empty_message, peer)
		return false
	if require_full and not col.is_full():
		_say(not_full_message + " (%d / %d)" % [roundi(col.biomass_collected),
				roundi(col.capacity)], peer)
		return false

	var amount := col.empty()
	SceneMemory.delivered += amount                # the DeliveryBar on top of the screen
	Network.sync_delivered()
	cashed_out.emit.call_deferred(amount)          # (after the payout below)
	var credits := amount * credits_per_unit * col.value_mult   # (upgrades: value_mult)
	if credits <= 0.0:
		return false
	if as_coins:
		var am := _am()
		if am == null:
			push_warning("%s: no AlifeManager: %d credits lost" % [machine_name, roundi(credits)])
			return false
		am.when_free(_drop_coins.bind(am, credits, col.global_position))   # arrays may be busy
	else:
		Wallet.add(peer, credits)
	if paid_message != "":
		_say(paid_message % roundi(credits), 0)   # everyone sees the payout
	else:
		print("%s: +%d credits" % [machine_name, roundi(credits)])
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
	var col := _collector()
	if col == null:
		return machine_name
	return "%s   ·   collector %d / %d" % [machine_name, roundi(col.biomass_collected),
			roundi(col.capacity)]


func use_label(_carrying: bool) -> String:
	return "cash out"


func _update_label() -> void:
	if _label == null:
		return
	_label.text = machine_name
	if _highlighted:
		_label.text += "\n" + prompt_text % _key("Action")


# --- Money -------------------------------------------------------------------------------

func _drop_coins(am: AlifeManager, credits: float, around: Vector3) -> void:
	var msp = am.codex.species.get(money_species)
	if msp == null or not msp.has_method("set_amount"):
		push_warning("%s: no money species %s: %d credits lost" % [machine_name, money_species,
				roundi(credits)])
		return
	var values: PackedFloat32Array = msp.split(credits, max_coin_value)
	var n := values.size()
	var start := randf() * TAU
	for k in n:
		# A ring around the collector: never inside it, evenly around, a bit random
		var a := start + TAU * k / n + randf_range(-0.3, 0.3) / maxf(n, 1)
		var r := coin_radius + randf() * coin_spread
		var at := am.keep_in_world(around + Vector3(cos(a) * r, coin_height, sin(a) * r))
		var fl: float = msp.floor_under(at + Vector3.UP)
		if not is_nan(fl):
			at.y = fl
		var j: int = msp.free_indices[msp.free_indices.size() - 1] if msp.free_indices.size() > 0 \
				else msp.entity_count
		var before: int = msp.active_entity_count
		msp.Build_New_Life(at, msp.seed_energy)
		if msp.active_entity_count == before:
			push_warning("%s: world full, coins lost" % machine_name)
			return
		msp.set_amount(j, values[k])
	print("%s: %d credits dropped as %d coins around the collector" % [machine_name,
			roundi(credits), n])


func _collector() -> Collector:
	if collector == null:
		collector = _find_collector(get_tree().root)
	return collector


func _find_collector(node: Node) -> Collector:
	if node is Collector:
		return node
	for c in node.get_children():
		var f := _find_collector(c)
		if f != null:
			return f
	return null


func _am() -> AlifeManager:
	if alifemanager == null:
		alifemanager = _find_am(get_tree().root)
	return alifemanager


func _find_am(node: Node) -> AlifeManager:
	if node is AlifeManager:
		return node
	for c in node.get_children():
		var f := _find_am(c)
		if f != null:
			return f
	return null


## Who plays agent i of sp (1 = solo / host).
func _peer_of(sp, i: int) -> int:
	if sp != null and "pilot_id" in sp and i < sp.pilot_id.size() and sp.pilot_id[i] >= 0:
		var pl = sp.get_pilot(i)
		if pl != null:
			return pl.peer_id
	return multiplayer.get_unique_id()


func _key(action: String) -> String:
	if not InputMap.has_action(action):
		return action
	var e := ConfigurationSettings.get_event(action, ConfigurationSettings.Slot.KEYBOARD_MOUSE)
	if e == null:
		e = ConfigurationSettings.get_event(action, ConfigurationSettings.Slot.CONTROLLER)
	return ConfigurationSettings.event_to_text(e)


# --- Messages (popup in the middle of the screen) -----------------------------------------

## Shows `text` to player `peer` (its own screen), or to everyone with peer 0.
func _say(text: String, peer: int) -> void:
	print("%s: %s" % [machine_name, text])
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
	_popup_layer.layer = 110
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
		_popup.modulate.a = clampf(_message_left / 0.5, 0.0, 1.0)
		if _message_left <= 0.0:
			_popup_layer.visible = false
