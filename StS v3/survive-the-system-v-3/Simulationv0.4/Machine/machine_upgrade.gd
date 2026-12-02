class_name CollectorUpgradeShop
extends Machine
## Collector upgrade shop: Action near it opens a menu to buy upgrades for the collector,
## paid with your credits (Wallet):
##   Bigger tank        capacity x capacity_mult per level
##   Better conversion  money per unit when cashed out +value_step per level
## Each level costs more (price x price_growth per level). The levels are kept in the
## collector (they travel with it, and are saved).
## Make a scene: a Node3D with this script and a mesh child, like any machine.
## Online: the host owns the bank and the collector; a client's menu asks it (_buy_request).

## The collector to upgrade. Empty: the first Collector found in the scene.
@export var collector: Collector

@export_group("Bigger tank")
@export var capacity_mult := 1.5              # capacity x this per level
@export var capacity_price := 200             # price of the first level
@export var capacity_max_level := 10          # 0 = no limit

@export_group("Better conversion")
@export var value_step := 0.25                # money per unit +25% per level
@export var value_price := 300
@export var value_max_level := 10

@export_group("Prices")
@export var price_growth := 1.8               # each level costs this much more than the last
@export var close_distance_margin := 0.5      # the menu closes when you walk away

const UPGRADES := ["capacity", "value"]

var _menu := CanvasLayer.new()
var _panel := PanelContainer.new()
var _credits_label := Label.new()
var _info_label := Label.new()
var _buttons := {}                            # upgrade -> Button
var _customer_sp = null
var _customer_i := -1
var _remote_menu := false                     # client: our menu, opened by the host
var _remote_customers := {}                   # host: peer -> [species, index]
var _player: PlayerController = null


func _ready() -> void:
	if machine_name == "Machine":
		machine_name = "Collector upgrades"
	super()
	_build_menu()


# --- Machine overrides -------------------------------------------------------------

func interact(agent_species, agent_index: int, _held_species, _held_index: int) -> bool:
	var peer := _peer_of(agent_species, agent_index)
	print("%s: Action from peer %d" % [machine_name, peer])
	if peer != multiplayer.get_unique_id():
		_remote_customers[peer] = [agent_species, agent_index]
		_remote_open.rpc_id(peer, Wallet.get_credits(peer))
		return false
	if _menu.visible:
		close_menu()
	else:
		open_menu(agent_species, agent_index)
	return false


func feed(_sp, _j: int) -> bool:
	return false


func start() -> void:
	pass


func status_text() -> String:
	return machine_name


func use_label(_carrying: bool) -> String:
	return "upgrades"


## Just its name (not the base machine's energy and ON / OFF: it never runs).
func _update_label() -> void:
	if _label == null:
		return
	_label.text = machine_name
	_label.modulate = Color(0.5, 0.9, 1.0)


# --- Upgrades ----------------------------------------------------------------------

func _level(col: Collector, what: String) -> int:
	return col.capacity_level if what == "capacity" else col.value_level


func _max_level(what: String) -> int:
	return capacity_max_level if what == "capacity" else value_max_level


## Price of the next level of `what` (-1 = maxed out).
func price_of(what: String) -> int:
	var col := _collector()
	if col == null:
		return -1
	var lv := _level(col, what)
	var mx := _max_level(what)
	if mx > 0 and lv >= mx:
		return -1
	var base := capacity_price if what == "capacity" else value_price
	return roundi(base * pow(price_growth, lv))


## Buys the next level of `what` for player `peer` (host / solo). True if it worked.
func _buy_for(peer: int, what: String) -> bool:
	var col := _collector()
	var price := price_of(what)
	if col == null or price < 0:
		return false
	if Wallet.get_credits(peer) < price:
		print("UPGRADES: not enough credits (%d / %d)" % [roundi(Wallet.get_credits(peer)), price])
		return false
	Wallet.add(peer, -price)
	if what == "capacity":
		col.upgrade_capacity(capacity_mult)
	else:
		col.upgrade_value(value_step)
	print("UPGRADES: %s level %d for %d credits" % [what, _level(col, what), price])
	return true


## Menu button.
func buy(what: String) -> void:
	if _remote_menu:
		_buy_request.rpc_id(1, what)
		return
	_buy_for(multiplayer.get_unique_id(), what)


# --- Network -------------------------------------------------------------------------------

func _peer_of(sp, i: int) -> int:
	if sp != null and "pilot_id" in sp and i < sp.pilot_id.size() and sp.pilot_id[i] >= 0:
		var pl = sp.get_pilot(i)
		if pl != null:
			return pl.peer_id
	return multiplayer.get_unique_id()


@rpc("authority", "call_remote", "reliable")
func _remote_open(c: float) -> void:
	Wallet.receive(c)
	var p := _find_player()
	print("%s: the host opens our menu (player found %s, controlling %s)" % [machine_name,
			p != null, p != null and p.is_controlling()])
	if p == null or not p.is_controlling():
		return
	if _menu.visible:
		close_menu()
		return
	_remote_menu = true
	open_menu(p.controlled_species, p.controlled_index)


@rpc("any_peer", "call_remote", "reliable")
func _buy_request(what: String) -> void:
	if not multiplayer.is_server() or not (what in UPGRADES):
		return
	var peer := multiplayer.get_remote_sender_id()
	var c = _remote_customers.get(peer)
	if c == null or not _near(c[0], c[1], 1.0):
		return
	_buy_for(peer, what)                          # the collector sends its new state itself


# --- Menu --------------------------------------------------------------------------------

func open_menu(sp, i: int) -> void:
	_customer_sp = sp
	_customer_i = i
	_menu.visible = true
	_refresh()
	_keep_cursor_free()


func close_menu() -> void:
	var was_open := _menu.visible
	_menu.visible = false
	_remote_menu = false
	_customer_sp = null
	_customer_i = -1
	if was_open:
		var p := _find_player()
		if p != null:
			if p.picker != null:
				p.picker._update_mouse_look()
			elif p.camera != null:
				p.camera.set_mouse_look(p.wants_mouse_look())


func _process(delta: float) -> void:
	super(delta)
	if not _menu.visible:
		return
	_refresh()
	# Walked away, died, released: close
	var gone: bool
	if _remote_menu:
		var pc := _find_player()
		gone = pc == null or not pc.is_controlling()
		if not gone:
			_customer_sp = pc.controlled_species
			_customer_i = pc.controlled_index
	else:
		gone = _customer_sp == null or _customer_i >= _customer_sp.entity_count \
				or _customer_sp.active_alife_array[_customer_i] == 0
	if gone or not _near(_customer_sp, _customer_i, close_distance_margin):
		close_menu()
	else:
		_keep_cursor_free()


func _near(sp, i: int, margin: float) -> bool:
	if sp == null or i < 0 or i >= sp.entity_count:
		return false
	var p: Vector3 = sp.position_array[i]
	return WorldWrap.nearest_image(global_position, p).distance_to(p) <= interact_range + margin


func _refresh() -> void:
	var col := _collector()
	_credits_label.text = "Your credits: %d" % roundi(Wallet.mine())
	if col == null:
		_info_label.text = "No collector found"
		return
	_info_label.text = "Collector: %d capacity   ·   money x%.2f" % [roundi(col.capacity), col.value_mult]
	for what in UPGRADES:
		var b: Button = _buttons[what]
		var price := price_of(what)
		var lv := _level(col, what)
		if what == "capacity":
			b.text = "Bigger tank   lv %d   %d → %d" % [lv, roundi(col.capacity),
					roundi(col.capacity * capacity_mult)]
		else:
			b.text = "Better conversion   lv %d   x%.2f → x%.2f" % [lv, col.value_mult,
					col.value_mult + value_step]
		if price < 0:
			b.text += "   —   max"
			b.disabled = true
		else:
			b.text += "   —   %d" % price
			b.disabled = Wallet.mine() < price


func _build_menu() -> void:
	_menu.layer = 95
	_menu.visible = false
	add_child(_menu)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.07, 0.05, 0.9)
	style.border_color = Color(0.5, 0.9, 1.0)
	style.set_border_width_all(2)
	style.set_corner_radius_all(6)
	style.set_content_margin_all(12)
	_panel.add_theme_stylebox_override("panel", style)
	_panel.add_to_group("blocks_player_input")
	_panel.set_anchors_and_offsets_preset(Control.PRESET_CENTER_RIGHT, Control.PRESET_MODE_MINSIZE, 24)
	_panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	_menu.add_child(_panel)

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 8)
	_panel.add_child(col)
	var title := Label.new()
	title.text = machine_name
	title.add_theme_font_size_override("font_size", 20)
	title.add_theme_color_override("font_color", Color(0.5, 0.9, 1.0))
	col.add_child(title)
	_credits_label.add_theme_font_size_override("font_size", 14)
	col.add_child(_credits_label)
	_info_label.add_theme_font_size_override("font_size", 14)
	col.add_child(_info_label)
	for what in UPGRADES:
		var b := Button.new()
		b.custom_minimum_size = Vector2(340, 34)
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.focus_mode = Control.FOCUS_NONE         # keys keep moving the agent
		b.pressed.connect(buy.bind(what))
		col.add_child(b)
		_buttons[what] = b
	var close := Button.new()
	close.text = "Close"
	close.focus_mode = Control.FOCUS_NONE
	close.pressed.connect(close_menu)
	col.add_child(close)


func _keep_cursor_free() -> void:
	var p := _find_player()
	if p != null and p.camera != null and p.camera.is_mouse_look():
		p.camera.set_mouse_look(false)


func _find_player() -> PlayerController:
	if _player == null or not is_instance_valid(_player):
		_player = _find_type(get_tree().root, "PlayerController")
	return _player


func _collector() -> Collector:
	if collector == null or not is_instance_valid(collector):
		collector = _find_type(get_tree().root, "Collector")
	return collector


func _find_type(node: Node, cls: String) -> Node:
	if node.get_script() != null and node.get_script().get_global_name() == cls:
		return node
	for c in node.get_children():
		var f := _find_type(c, cls)
		if f != null:
			return f
	return null
