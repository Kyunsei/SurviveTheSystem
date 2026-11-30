class_name Bank
extends Machine
## Bank: keeps credits SAFE. Credits in the bank are never dropped when your character dies
## (only the ones you carry, in your wallet). One account per player, the same at every bank.
##
## Near it, with the Action key:
##   carrying a coin (ALIFE_MONEY): its value goes straight into your account
##   empty hands: opens the bank menu (mouse or controller):
##     deposit / withdraw between your wallet and your account,
##     cash out: a coin (ALIFE_MONEY) made from your account, to give / trade / drop
## Online: the menu opens on the player's own screen; the host does the transfers.
## Make a scene: a Node3D with this script and a mesh child, like any machine.

## Deposit / withdraw buttons (credits), plus "All".
@export var amounts: Array[int] = [100, 1000]
@export var close_distance_margin := 0.5      # the menu closes when you walk out of range
@export_group("Cash out")
## Species of the coins made by "Cash out" (ALIFE_MONEY).
@export var money_species := "MONEY"
## true: the coin goes straight into your hands (if they're free). false: in front of the bank.
@export var coin_in_hands := false
## Optional: a Marker3D (e.g. a child of the bank, on its counter) where coins appear.
## Empty: coin_distance in front of the bank (its -Z, the blue arrow's opposite).
@export var coin_spawn_position: Node3D
## In front of the bank (its -Z), this far (world units), when there's no coin_spawn_position.
@export var coin_distance := 1.5
## Cashed out credits are split into coins worth at most this (0 = one coin with all).
@export var max_coin_value := 100.0
## Several coins: scattered this wide around the spot (world units).
@export var coin_scatter := 0.6


var _menu := CanvasLayer.new()
var _panel := PanelContainer.new()
var _info := Label.new()
var _buttons: Array[Button] = []
var _customer_sp = null
var _customer_i := -1
var _remote_menu := false                     # client: our menu, opened by the host
var _remote_customers := {}                   # host: peer -> [species, index]
var _pad := false                             # last input from a controller: buttons take focus
var _player: PlayerController = null


func _ready() -> void:
	if machine_name == "Machine":
		machine_name = "Bank"
	super()
	_build_menu()


# --- Machine overrides -------------------------------------------------------------

func interact(agent_species, agent_index: int, held_species, held_index: int) -> bool:
	var peer := _peer_of(agent_species, agent_index)
	# A coin: straight into the account
	if held_species != null and held_species.has_method("collect_amount"):
		var v: float = held_species.collect_amount(held_index)
		held_species.alifemanager.unlink(held_species, held_index)
		held_species.Remove_Life(held_index)
		Wallet.set_bank(peer, Wallet.get_bank(peer) + v)
		_send_balance(peer)
		print("BANK: +%d deposited  ->  %d in the bank" % [roundi(v), roundi(Wallet.get_bank(peer))])
		return true
	if held_species != null:
		return false                              # only coins are taken
	# Empty hands: the menu, on the screen of whoever pressed
	if peer != multiplayer.get_unique_id():
		_remote_customers[peer] = [agent_species, agent_index]
		_remote_open.rpc_id(peer, Wallet.get_credits(peer), Wallet.get_bank(peer))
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


func stop() -> void:
	pass


func status_text() -> String:
	return machine_name


func use_label(carrying: bool) -> String:
	return "deposit" if carrying else "open bank"


func _update_label() -> void:
	if _label != null:
		_label.text = machine_name
		_label.modulate = Color(0.6, 1.0, 0.7)


func _process(delta: float) -> void:
	super(delta)
	if not _menu.visible:
		return
	_refresh()
	_place_panel()
	# Walked away, died, or released the agent: close
	var gone: bool
	if _remote_menu:
		var pc := _find_player()
		gone = pc == null or not pc.is_controlling()
		if not gone:
			_customer_sp = pc.controlled_species
			_customer_i = pc.controlled_index
	else:
		gone = _customer_sp == null or _customer_sp.active_alife_array[_customer_i] == 0 \
				or _customer_sp.pilot_id[_customer_i] < 0
	if not gone:
		var p: Vector3 = _customer_sp.position_array[_customer_i]
		gone = WorldWrap.nearest_image(global_position, p).distance_to(p) \
				> interact_range + close_distance_margin
	if gone:
		close_menu()
	else:
		_keep_cursor_free()


# --- Transfers -----------------------------------------------------------------------

## A button: amount > 0 deposit, < 0 withdraw, INF / -INF everything.
## coin: cash out instead (amount > 0, from the account into a coin).
func _op(amount: float, coin := false) -> void:
	if _remote_menu:
		_request.rpc_id(1, amount, coin)          # the host owns the accounts
		return
	var peer := multiplayer.get_unique_id()
	if coin:
		_cash_out(peer, _customer_sp, _customer_i, amount)
	else:
		var moved := Wallet.transfer(peer, amount)
		print("BANK: %s %d" % ["deposited" if moved > 0.0 else "withdrew", roundi(absf(moved))])
	_refresh()


## Host: a client's button. Done for the agent that opened the menu, if still here.
@rpc("any_peer", "call_remote", "reliable")
func _request(amount: float, coin: bool) -> void:
	if not multiplayer.is_server():
		return
	var peer := multiplayer.get_remote_sender_id()
	var c = _remote_customers.get(peer)
	if c == null or not _still_here(c[0], c[1], peer):
		return
	if coin:
		_cash_out(peer, c[0], c[1], amount)
	else:
		Wallet.transfer(peer, amount)
	_send_balance(peer)


## Host / solo: `amount` (INF: everything) from player peer's account into a coin, in front
## of the bank (or in the hands of its agent sp / i).
func _cash_out(peer: int, sp, i: int, amount: float) -> void:
	var v := minf(amount, Wallet.get_bank(peer))
	if v <= 0.0 or sp == null:
		return
	var am: AlifeManager = sp.alifemanager
	var msp = am.codex.species.get(money_species)
	if msp == null or not msp.has_method("drop_coins"):
		push_warning("Bank: no money species %s (add ALIFE_MONEY to the codex)" % money_species)
		return
	Wallet.set_bank(peer, Wallet.get_bank(peer) - v)
	am.when_free(_make_coin.bind(am, msp, v, sp, i))   # arrays may be busy (a tick)
	print("BANK: %d cashed out as a coin" % roundi(v))


func _make_coin(am: AlifeManager, msp, v: float, sp, i: int) -> void:
	var at: Vector3
	if coin_spawn_position != null:
		at = _real_position(coin_spawn_position) + Vector3.UP * 0.5   # just above: lands on it
	else:
		var fwd := -global_transform.basis.z
		fwd.y = 0.0
		fwd = fwd.normalized() if fwd.length_squared() > 1e-6 else Vector3.FORWARD
		at = global_position + fwd * coin_distance + Vector3.UP
	var made: Array[int] = msp.drop_coins(am.keep_in_world(at), v, max_coin_value, coin_scatter)
	# In the hands: the first coin (one item at a time), if they're free
	if coin_in_hands and not made.is_empty() and i < sp.entity_count and sp.active_alife_array[i] != 0:
		am.pick_up(sp, i, msp, made[0])


## Where a node really is for the game: a visual child moved by the view (this bank's, or
## its parent's, e.g. a marker on the ship) is read from its place in the scene, not from
## where it's drawn on the little planet.
func _real_position(n: Node3D) -> Vector3:
	var p := n.get_parent()
	if p != null and "_base_xf" in p and p._base_xf.has(n):
		return (p.global_transform * p._base_xf[n]).origin
	return n.global_position


## Host: a client's bank balance to it (its wallet is sent by the Wallet itself).
func _send_balance(peer: int) -> void:
	if peer != multiplayer.get_unique_id() and _net_online() and multiplayer.is_server() \
			and peer in multiplayer.get_peers():
		_net_balance.rpc_id(peer, Wallet.get_bank(peer))


@rpc("authority", "call_remote", "reliable")
func _net_balance(bank: float) -> void:
	Wallet.receive_bank(bank)


## Client: the host says "your agent pressed Action at this bank": open the menu here.
@rpc("authority", "call_remote", "reliable")
func _remote_open(credits: float, bank: float) -> void:
	Wallet.receive(credits)
	Wallet.receive_bank(bank)
	var p := _find_player()
	if p == null or not p.is_controlling():
		return
	if _menu.visible:
		close_menu()
		return
	_remote_menu = true
	open_menu(p.controlled_species, p.controlled_index)


func _peer_of(sp, i: int) -> int:
	if "pilot_id" in sp and i < sp.pilot_id.size() and sp.pilot_id[i] >= 0:
		var pl = sp.get_pilot(i)
		if pl != null:
			return pl.peer_id
	return multiplayer.get_unique_id()


func _still_here(sp, i: int, peer: int) -> bool:
	if i >= sp.entity_count or sp.active_alife_array[i] == 0 or _peer_of(sp, i) != peer:
		return false
	var p: Vector3 = sp.position_array[i]
	return WorldWrap.nearest_image(global_position, p).distance_to(p) \
			<= interact_range + close_distance_margin + 1.0


# --- Menu ----------------------------------------------------------------------------

func open_menu(sp, i: int) -> void:
	_customer_sp = sp
	_customer_i = i
	_refresh()
	_menu.visible = true
	_keep_cursor_free()
	_place_panel.call_deferred()
	if _pad:
		_focus_first.call_deferred()


func close_menu() -> void:
	var was_open := _menu.visible
	var f := _panel.get_viewport().gui_get_focus_owner()
	if f != null and _panel.is_ancestor_of(f):
		f.release_focus()
	_menu.visible = false
	_remote_menu = false
	_customer_sp = null
	_customer_i = -1
	if was_open:
		_restore_mouse_look()


func _refresh() -> void:
	var w := Wallet.mine()
	var b := Wallet.mine_bank()
	_info.text = "Carried: %d credits   (dropped if you die)\nIn the bank: %d credits   (safe)" % [
			roundi(w), roundi(b)]
	for btn in _buttons:
		var amount: float = btn.get_meta("amount")
		if btn.get_meta("coin", false):
			btn.disabled = b <= 0.0                # cash out: from the account
		else:
			btn.disabled = (amount > 0.0 and w <= 0.0) or (amount < 0.0 and b <= 0.0)


func _place_panel() -> void:
	_panel.reset_size()
	var screen := _panel.get_viewport_rect().size
	_panel.position = Vector2(screen.x - _panel.size.x - 24.0, (screen.y - _panel.size.y) * 0.5).round()


func _build_menu() -> void:
	_menu.layer = 95
	_menu.visible = false
	add_child(_menu)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.09, 0.07, 0.92)
	style.border_color = Color(0.6, 1.0, 0.7)
	style.set_border_width_all(2)
	style.set_corner_radius_all(6)
	style.set_content_margin_all(12)
	_panel.add_theme_stylebox_override("panel", style)
	_panel.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_panel.add_to_group("blocks_player_input")     # controller: the agent stands still meanwhile
	_menu.add_child(_panel)

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 8)
	_panel.add_child(col)
	var title := Label.new()
	title.text = machine_name
	title.add_theme_font_size_override("font_size", 20)
	title.add_theme_color_override("font_color", Color(0.6, 1.0, 0.7))
	col.add_child(title)
	_info.add_theme_font_size_override("font_size", 14)
	col.add_child(_info)

	for sign in [1.0, -1.0]:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 6)
		var l := Label.new()
		l.text = "Deposit" if sign > 0.0 else "Withdraw"
		l.custom_minimum_size.x = 80
		row.add_child(l)
		for a in amounts:
			row.add_child(_button(str(a), sign * a))
		row.add_child(_button("All", sign * INF))
		col.add_child(row)

	# Cash out: a coin from the account
	var cash := HBoxContainer.new()
	cash.add_theme_constant_override("separation", 6)
	var cl := Label.new()
	cl.text = "Cash out"
	cl.custom_minimum_size.x = 80
	cl.tooltip_text = "A coin made from your account: give it, trade it, drop it"
	cash.add_child(cl)
	for a in amounts:
		cash.add_child(_button(str(a), a, true))
	cash.add_child(_button("All", INF, true))
	col.add_child(cash)

	var close := _button("Close", 0.0)
	close.size_flags_horizontal = Control.SIZE_SHRINK_END
	close.pressed.connect(close_menu)
	col.add_child(close)


func _button(text: String, amount: float, coin := false) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(64, 30)
	b.focus_mode = Control.FOCUS_NONE             # keys keep moving the agent (pad: _set_pad)
	b.set_meta("amount", amount)
	b.set_meta("coin", coin)
	if amount != 0.0:
		b.pressed.connect(_op.bind(amount, coin))
		_buttons.append(b)
	return b


# --- Controller: arrow pad moves, A presses, B closes (like the shop) -------------------

func _input(event: InputEvent) -> void:
	if not _menu.visible:
		return
	var from_pad := event is InputEventJoypadButton \
			or (event is InputEventJoypadMotion and absf(event.axis_value) > 0.5)
	var from_keys: bool = (event is InputEventKey and event.pressed) \
			or (event is InputEventMouseButton and event.pressed)
	if from_pad and not _pad:
		_set_pad(true)
		_focus_first()
		_panel.get_viewport().set_input_as_handled()
		return
	if from_keys and _pad:
		_set_pad(false)
	if _pad and from_pad and (event.is_action_pressed("ui_accept") \
			or (InputMap.has_action("jump") and event.is_action_pressed("jump"))):
		var f := _panel.get_viewport().gui_get_focus_owner()
		if f is Button and _panel.is_ancestor_of(f) and not f.disabled:
			f.pressed.emit()
		_panel.get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("ui_cancel"):
		close_menu()
		_panel.get_viewport().set_input_as_handled()


func _set_pad(on: bool) -> void:
	_pad = on
	for b in _panel.find_children("*", "Button", true, false):
		b.focus_mode = Control.FOCUS_ALL if on else Control.FOCUS_NONE
	if not on:
		var f := _panel.get_viewport().gui_get_focus_owner()
		if f != null and _panel.is_ancestor_of(f):
			f.release_focus()


func _focus_first() -> void:
	if not _menu.visible or not _pad:
		return
	for b in _panel.find_children("*", "Button", true, false):
		if not b.disabled:
			b.grab_focus()
			return


# --- Cursor (camera views hide it) --------------------------------------------------------

func _keep_cursor_free() -> void:
	var p := _find_player()
	if p != null and p.camera != null and p.camera.is_mouse_look():
		p.camera.set_mouse_look(false)


func _restore_mouse_look() -> void:
	var p := _find_player()
	if p == null:
		return
	if p.picker != null:
		p.picker._update_mouse_look()
	elif p.camera != null:
		p.camera.set_mouse_look(p.wants_mouse_look())


func _find_player() -> PlayerController:
	if _player == null:
		_player = _find(get_tree().root)
	return _player


func _find(node: Node) -> PlayerController:
	if node is PlayerController:
		return node
	for c in node.get_children():
		var found := _find(c)
		if found != null:
			return found
	return null
