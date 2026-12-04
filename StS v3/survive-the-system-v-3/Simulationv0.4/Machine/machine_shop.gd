class_name Shop
extends Machine
## Shop: a machine whose currency is BIOMASS.
##
## Near the shop (ring on the ground), with the Action key:
##   carrying a vacuum (or anything with empty_tank): its tank is emptied into credits
##   carrying a coin (ALIFE_MONEY):                   its value into your wallet
##   carrying any other agent:                        sold, its biomass becomes credits
##   empty hands:                                     opens the shop menu (click to buy)
## A bought item appears in front of the shop (or at spawn_point, or in your hands).
## Follows the view like every machine (inside a ship with follow_view: same setting).
##
## Credits belong to each player (Wallet), kept by the host; shown in the player's HUD.
## Make a scene: a Node3D with this script and a mesh child, like any machine.
## Set the catalog in the inspector: species_name -> price, e.g. {"VACUUM": 50, "SEEDBAG": 10}
## Money (ALIFE_MONEY) can be bought too, to give to other players: the coin is worth its
## price ("MONEY": 50), or the value after a colon ("MONEY:100": 100, "MONEY:500": 510).

signal credits_changed(credits: float)
signal bought(species_name: String, price: int)
signal sold                                   # something sold / emptied from the menu (for a sound)


## What the shop sells, in menu order: drag the lines to reorder (ShopItem: species, price,
## icon). Empty: `catalog` below is used instead.
@export var items: Array[ShopItem] = []
## Old way (kept for existing shops): species_name -> price. Ignored when `items` has lines.
@export var catalog := {"CAT_RATION":10, "VACUUM": 50, "GOLD_VACUUM": 1000, "SEEDBAG": 10,
"CLAWS": 0, "POWER_FRUIT":0}
@export var credits_per_biomass := .10        # credits for one unit of biomass
## DNA fruits (DnaBoosts): one line per boost, shown "???" until its DNA is discovered at
## the DnaMachine. Needs the DNA_FRUIT species in the codex.
@export var sell_dna_fruits := true
@export var dna_fruit_price := 150
@export var close_distance_margin := 0.5      # menu closes when you walk out of range
## false: a bought item appears in front of the shop. true: straight in your hands.
@export var spawn_in_hands := false
## Optional: a Marker3D (e.g. a child of the shop) where bought items appear.
## Empty: spawn_distance in front of the shop (its -Z, the blue arrow's opposite).
@export var spawn_point: Node3D
## How far in front of the shop a bought item appears (world units).
@export var spawn_distance := 2.0
## Random spread around that spot, so several items don't stack exactly (world units).
@export var spawn_spread := 0.3
## Items per row in the menu (2: long catalogs stay on the screen).
@export var columns := 2
## Icon size in the menu, in pixels.
@export var icon_size := 28
## false: the Action key always opens the menu, even with something in your hands (sell it
## with the menu's Sell button). true: carrying something, the Action key sells it at once.
@export var action_sells := false
## Optional pictures: species_name -> Texture2D. Others show their species' own sprite
## (first frame if it's a sprite sheet).
@export var icons := {}

var _menu := CanvasLayer.new()
var _panel := PanelContainer.new()
var _credits_label := Label.new()
var _list := GridContainer.new()
var _customer_sp = null                       # who has the menu open
var _customer_i := -1
var _player: PlayerController = null          # found in the scene: frees / restores the mouse
var _pad := false                             # last input came from a controller: buttons take focus
var _dragging := false
var _moved := false                           # dragged by the player: it stays where it was put
# Network
var _remote_menu := false                     # client: our menu, opened by the host
var _remote_customers := {}                   # host: peer -> [species, index] it opened the menu with
var _remote_sell_text := ""                   # client: the Sell button's text (from the host)
var _sell_button: Button


func _ready() -> void:
	machine_name = machine_name if machine_name != "Machine" else "Shop"
	super()                                       # Machine: follow_view from the parent too
	_catalog_from_items()
	if sell_dna_fruits:
		for id in DnaBoosts.ALL:
			catalog["DNA_FRUIT:%d" % id] = dna_fruit_price
	_build_menu()


## `items` (ordered list) -> catalog (a Dictionary keeps its insertion order: the menu order).
func _catalog_from_items() -> void:
	if items.is_empty():
		return
	catalog = {}
	for it in items:
		if it == null or not it.enabled or it.species == "":
			continue
		catalog[it.species] = it.price
		if it.icon != null:
			icons[it.species] = it.icon




# --- Machine overrides -------------------------------------------------------------

## Action key near the shop.
func interact(agent_species, agent_index: int, held_species, held_index: int) -> bool:
	# Quick sell (action_sells): carrying something, it's sold right away
	if action_sells and held_species != null:
		return _sell_held(agent_species, agent_index)

	# Open the menu ON THE SCREEN OF WHOEVER PRESSED (a client: through the network)
	var peer := _peer_of(agent_species, agent_index)
	if peer != multiplayer.get_unique_id():
		_remote_customers[peer] = [agent_species, agent_index]
		_remote_open.rpc_id(peer, Wallet.get_credits(peer), _sell_text(agent_species, agent_index))
		return false
	if _menu.visible:
		close_menu()
	else:
		open_menu(agent_species, agent_index)
	return false


## What agent i of sp carries: [species, index], or [] (empty hands).
func _held_of(sp, i: int) -> Array:
	if sp == null or i < 0 or i >= sp.entity_count or not ("holding" in sp) or sp.holding[i] == -1:
		return []
	return sp.alifemanager.split_cid(sp.holding[i])


## Sells (or empties, or deposits) what agent i of sp carries. Host / solo.
## True if the item left the hands.
func _sell_held(sp, i: int) -> bool:
	var h := _held_of(sp, i)
	if h.is_empty():
		return false
	var hsp = h[0]
	var j: int = h[1]
	var peer := _peer_of(sp, i)
	# A vacuum: empty its tank into credits, keep the vacuum
	if hsp.has_method("empty_tank"):
		var b: float = hsp.empty_tank(j)
		_add_credits(peer, b * credits_per_biomass, "vacuum tank (%.1f biomass)" % b)
		return false
	# A coin: its value into the wallet (not sold as biomass)
	if hsp.has_method("collect_amount"):
		var v: float = hsp.collect_amount(j)
		hsp.alifemanager.unlink(hsp, j)
		hsp.Remove_Life(j)
		_add_credits(peer, v, "a coin")
		return true
	# Anything else: sold with its parts (a tree's hanging fruits...)
	var b: float = hsp.biomass_with_parts(j)
	var sold_name: String = hsp.species_name
	var n: int = hsp.remove_with_parts(j)         # out of the hands too
	_add_credits(peer, b * credits_per_biomass,
			"%s%s (%.1f biomass)" % [sold_name, " + %d parts" % (n - 1) if n > 1 else "", b])
	return true


## The Sell button's text for what agent i of sp carries ("" = empty hands: no button).
func _sell_text(sp, i: int) -> String:
	var h := _held_of(sp, i)
	if h.is_empty():
		return ""
	var hsp = h[0]
	var j: int = h[1]
	if hsp.has_method("empty_tank"):
		return "Empty the vacuum tank"
	if hsp.has_method("collect_amount"):
		return "Deposit the coin"
	var b: float = hsp.biomass_with_parts(j)
	return "Sell %s   +%d" % [hsp.species_name.capitalize(), roundi(b * credits_per_biomass)]


## Menu's Sell button.
func sell_from_menu() -> void:
	if _customer_sp == null:
		return
	if _remote_menu:
		_sell_request.rpc_id(1)
		return
	_sell_held(_customer_sp, _customer_i)
	sold.emit()


func start() -> void:
	pass                                      # a shop never "runs": no energy used


func status_text() -> String:
	return machine_name


## Controller's status line: what the use key does here.
func use_label(carrying: bool) -> String:
	return "sell" if carrying else "open shop"


func _update_label() -> void:
	_label.text = machine_name
	_label.modulate = Color(1.0, 0.85, 0.3)


func _process(delta: float) -> void:
	super(delta)
	if _menu.visible:
		_refresh_menu()
		_place_panel()
		# Walked away, died, or released the agent: close
		# (pilot_id, not player_index: player_index is only set for old species without pilots)
		var gone: bool
		if _remote_menu:
			# Client: our agent is the mirror the camera follows (its index may change)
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


# --- Credits / buying ----------------------------------------------------------------

## Credits into the wallet of player `peer` (it sold / emptied something here).
func _add_credits(peer: int, amount: float, what: String) -> void:
	Wallet.add(peer, amount)
	print("SHOP: +%.1f credits for %s  ->  %d credits" % [amount, what, roundi(Wallet.get_credits(peer))])
	credits_changed.emit(Wallet.get_credits(peer))


## Menu button: buys one `sname` for the customer. A client asks the host (which owns the
## world and the bank) and gets the answer in _buy_result. Returns true if it worked / was asked.
func buy(sname: String) -> bool:
	if not catalog.has(sname) or _customer_sp == null:
		return false
	if _remote_menu:
		_buy_request.rpc_id(1, sname)
		return true
	if not _buy_for(_customer_sp, _customer_i, sname):
		return false
	_after_buy(sname)
	return true


## The menu after a purchase (here, or the host's answer on a client).
func _after_buy(sname: String) -> void:
	bought.emit(sname, catalog.get(sname, 0))     # e.g. the "buy" sound, on the buyer's machine
	if spawn_in_hands:
		close_menu()                              # hands full now: nothing more to buy
	elif _pad:
		_keep_focus.call_deferred()               # controller: stay on a button you can use


## The purchase itself (solo / host): credits, the new item. Returns true if it worked.
func _buy_for(sp, i: int, sname: String) -> bool:
	if not catalog.has(sname) or not _available(sname):
		return false
	var price: int = catalog[sname]
	var peer := _peer_of(sp, i)                   # the buyer's own wallet
	if Wallet.get_credits(peer) < price:
		print("SHOP: not enough credits for %s (%d / %d)" % [sname, roundi(Wallet.get_credits(peer)), price])
		return false
	var am: AlifeManager = sp.alifemanager
	var isp = am.codex.species.get(_species_of(sname))
	if isp == null:
		push_warning("Shop: no species named %s" % _species_of(sname))
		return false

	# New item in front of the shop (Build_New_Life doesn't return the index: next free slot)
	var at := _spawn_spot(isp, am)
	var j: int = isp.free_indices[isp.free_indices.size() - 1] if isp.free_indices.size() > 0 \
			else isp.entity_count
	var before: int = isp.active_entity_count
	isp.Build_New_Life(at, isp.seed_energy)
	if isp.active_entity_count == before:
		print("SHOP: the world is full, can't make %s" % sname)
		return false
	if isp.has_method("set_amount"):
		isp.set_amount(j, _coin_value(sname, price))   # money: what the coin is worth

	Wallet.add(peer, -price)
	credits_changed.emit(Wallet.get_credits(peer))
	if spawn_in_hands:
		am.pick_up(sp, i, isp, j)                 # straight into the hands (if they're free)
	print("SHOP: bought %s for %d  ->  %d credits left" % [sname, price, roundi(Wallet.get_credits(peer))])
	return true


# --- Network: the host owns the world and the bank ------------------------------------

func _online() -> bool:
	return multiplayer.has_multiplayer_peer() \
			and not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer)


## Who plays agent i of sp (1 = solo / host).
func _peer_of(sp, i: int) -> int:
	if "pilot_id" in sp and i < sp.pilot_id.size() and sp.pilot_id[i] >= 0:
		var pl = sp.get_pilot(i)
		if pl != null:
			return pl.peer_id
	return multiplayer.get_unique_id()


## Client: the host says "your agent pressed Action at this shop": open the menu here.
@rpc("authority", "call_remote", "reliable")
func _remote_open(c: float, sell_text: String) -> void:
	Wallet.receive(c)                             # our credits, up to date for the menu
	_remote_sell_text = sell_text
	var p := _find_player()
	if p == null or not p.is_controlling():
		return
	if _menu.visible:
		close_menu()                              # pressed again: close, like solo
		return
	_remote_menu = true
	open_menu(p.controlled_species, p.controlled_index)


## Host: a client's menu button. Bought for the agent that opened that menu, if it's still
## there and near the shop.
@rpc("any_peer", "call_remote", "reliable")
func _buy_request(sname: String) -> void:
	if not multiplayer.is_server():
		return
	var peer := multiplayer.get_remote_sender_id()
	var c = _remote_customers.get(peer)
	var ok := false
	if c != null and _still_here(c[0], c[1], peer):
		ok = _buy_for(c[0], c[1], sname)
	_buy_result.rpc_id(peer, sname, ok)


## Host: a client's Sell button.
@rpc("any_peer", "call_remote", "reliable")
func _sell_request() -> void:
	if not multiplayer.is_server():
		return
	var peer := multiplayer.get_remote_sender_id()
	var c = _remote_customers.get(peer)
	if c == null or not _still_here(c[0], c[1], peer):
		return
	_sell_held(c[0], c[1])
	_sell_result.rpc_id(peer, Wallet.get_credits(peer), _sell_text(c[0], c[1]))


## Client: the host sold it; our credits and the Sell button (hands may be empty now).
@rpc("authority", "call_remote", "reliable")
func _sell_result(c: float, sell_text: String) -> void:
	Wallet.receive(c)
	_remote_sell_text = sell_text
	if _menu.visible:
		sold.emit()


@rpc("authority", "call_remote", "reliable")
func _buy_result(sname: String, ok: bool) -> void:
	if ok and _menu.visible:
		_after_buy(sname)


## Host: the customer of a client's menu is still alive, still played by it, still near.
func _still_here(sp, i: int, peer: int) -> bool:
	if i >= sp.entity_count or sp.active_alife_array[i] == 0 or _peer_of(sp, i) != peer:
		return false
	var p: Vector3 = sp.position_array[i]
	return WorldWrap.nearest_image(global_position, p).distance_to(p) \
			<= interact_range + close_distance_margin + 1.0


# --- Menu (built by script) --------------------------------------------------------------

var _close_button: Button


## Middle right of the screen, or where the player dragged it (kept on screen).
func _place_panel() -> void:
	if not _menu.visible or _dragging:
		return
	_panel.reset_size()
	var screen := _panel.get_viewport_rect().size
	var pos := _panel.position
	if not _moved:
		pos = Vector2(screen.x - _panel.size.x - 24.0, (screen.y - _panel.size.y) * 0.5)
	_panel.position = pos.clamp(Vector2.ZERO, (screen - _panel.size).max(Vector2.ZERO)).round()


## Drag the window with the left mouse button (the buttons keep their own clicks).
func _on_panel_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		_dragging = event.pressed
		_panel.accept_event()
	elif event is InputEventMouseMotion and _dragging:
		_moved = true
		var screen := _panel.get_viewport_rect().size
		_panel.position = (_panel.position + event.relative).clamp(
				Vector2.ZERO, (screen - _panel.size).max(Vector2.ZERO))
		_panel.accept_event()


## Controller: arrow pad moves the selection (ui_up / ui_down), A buys (ui_accept),
## B closes (ui_cancel). Keyboard or mouse again: the selection goes, keys move the agent.
func _input(event: InputEvent) -> void:
	if not _menu.visible:
		return
	var from_pad := event is InputEventJoypadButton \
			or (event is InputEventJoypadMotion and absf(event.axis_value) > 0.5)
	var from_keys = (event is InputEventKey and event.pressed) \
			or (event is InputEventMouseButton and event.pressed)
	if from_pad and not _pad:
		_set_pad(true)
		_focus_first()
		_panel.get_viewport().set_input_as_handled()   # this press only selects
		return
	if from_keys and _pad:
		_set_pad(false)                           # the key goes on to the agent / the click
	# A (ui_accept, or jump): press the selected button. Done here, not left to the GUI,
	# so it works whatever A is bound to, and only once.
	if _pad and from_pad and (event.is_action_pressed("ui_accept") \
			or (InputMap.has_action("jump") and event.is_action_pressed("jump"))):
		var f := _panel.get_viewport().gui_get_focus_owner()
		if f is Button and _panel.is_ancestor_of(f) and not f.disabled:
			f.pressed.emit()                      # buy that item (or Close)
		_panel.get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("ui_cancel"):
		close_menu()                              # B on a pad, Esc on the keyboard
		_panel.get_viewport().set_input_as_handled()


func _set_pad(on: bool) -> void:
	_pad = on
	var mode := Control.FOCUS_ALL if on else Control.FOCUS_NONE
	for b in _list.get_children():
		if b is Button:
			b.focus_mode = mode
	if _close_button != null:
		_close_button.focus_mode = mode
	if _sell_button != null:
		_sell_button.focus_mode = mode
	if not on:
		var f := _panel.get_viewport().gui_get_focus_owner()
		if f != null and _panel.is_ancestor_of(f):
			f.release_focus()


## After a purchase: the selected item may be too expensive now (greyed out, no focus):
## move to the first one you can still afford.
func _keep_focus() -> void:
	_refresh_menu()                               # greyed-out buttons follow the new credits
	var f :=_panel.get_viewport().gui_get_focus_owner()
	if f is Button and _panel.is_ancestor_of(f) and not f.disabled:
		return
	_focus_first()


## The first item you can afford gets the selection (else Sell, else Close).
func _focus_first() -> void:
	if not _menu.visible or not _pad:
		return
	if _sell_button != null and _sell_button.visible:
		_sell_button.grab_focus()
		return
	for b in _list.get_children():
		if b is Button and not b.is_queued_for_deletion() and not b.disabled:
			b.grab_focus()
			return
	if _close_button != null:
		_close_button.grab_focus()

func open_menu(sp, i: int) -> void:
	_customer_sp = sp
	_customer_i = i
	_rebuild_list()
	_menu.visible = true
	_keep_cursor_free()
	_place_panel.call_deferred()                  # once the new buttons have their size
	if _pad:
		_focus_first.call_deferred()


func close_menu() -> void:
	var was_open := _menu.visible
	_dragging = false
	var f := _panel.get_viewport().gui_get_focus_owner()
	if f != null and _panel.is_ancestor_of(f):
		f.release_focus()
	_menu.visible = false
	_remote_menu = false
	_remote_sell_text = ""
	_customer_sp = null
	_customer_i = -1
	if was_open:
		_restore_mouse_look()


## Camera / first-person view hide the cursor: give it back while the menu is open.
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


func _build_menu() -> void:
	_menu.layer = 95
	_menu.visible = false
	add_child(_menu)

	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.07, 0.05, 0.9)
	style.border_color = Color(1.0, 0.85, 0.3)
	style.set_border_width_all(2)
	style.set_corner_radius_all(6)
	style.set_content_margin_all(12)
	_panel.add_theme_stylebox_override("panel", style)
	_menu.add_child(_panel)
	_panel.set_anchors_preset(Control.PRESET_TOP_LEFT)   # placed by hand: _place_panel
	_panel.mouse_default_cursor_shape = Control.CURSOR_MOVE
	_panel.gui_input.connect(_on_panel_input)      # drag it anywhere but on a button
	_panel.add_to_group("blocks_player_input")     # PlayerController: no moving while it has focus

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 8)
	_panel.add_child(col)

	var title := Label.new()
	title.text = machine_name
	title.add_theme_font_size_override("font_size", 20)
	title.add_theme_color_override("font_color", Color(1.0, 0.85, 0.3))
	col.add_child(title)

	_credits_label.add_theme_font_size_override("font_size", 14)
	col.add_child(_credits_label)

	_sell_button = Button.new()
	_sell_button.name = "Sell"
	_sell_button.custom_minimum_size = Vector2(240, icon_size + 8)
	_sell_button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	_sell_button.focus_mode = Control.FOCUS_NONE
	_sell_button.add_theme_color_override("font_color", Color(0.6, 1.0, 0.6))
	_sell_button.pressed.connect(sell_from_menu)
	_sell_button.visible = false
	col.add_child(_sell_button)

	_list.columns = maxi(columns, 1)
	_list.add_theme_constant_override("h_separation", 6)
	_list.add_theme_constant_override("v_separation", 4)
	col.add_child(_list)

	var close := Button.new()
	close.name = "Close"
	close.text = "Close"
	close.focus_mode = Control.FOCUS_NONE        # keys keep moving the agent (pad: see _set_pad)
	close.pressed.connect(close_menu)
	col.add_child(close)
	_close_button = close


func _rebuild_list() -> void:
	for c in _list.get_children():
		c.queue_free()
	for sname in catalog:
		var b := Button.new()
		b.focus_mode = Control.FOCUS_ALL if _pad else Control.FOCUS_NONE
		b.custom_minimum_size = Vector2(240, icon_size + 8)
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.icon = _icon_for(sname)
		b.expand_icon = true                      # scaled to the button's height...
		b.add_theme_constant_override("icon_max_width", icon_size)   # ...never wider than this
		b.set_meta("species", sname)
		b.pressed.connect(buy.bind(sname))
		_list.add_child(b)
	_refresh_menu()


## In front of the shop (or at spawn_point), on the floor there.
func _spawn_spot(isp, am: AlifeManager) -> Vector3:
	var at: Vector3
	if spawn_point != null:
		at = _real_position(spawn_point)
	else:
		var fwd := -global_transform.basis.z       # the shop's front
		fwd.y = 0.0
		fwd = fwd.normalized() if fwd.length_squared() > 1e-6 else Vector3.FORWARD
		at = global_position + fwd * spawn_distance
	if spawn_spread > 0.0:
		var a := randf() * TAU
		at += Vector3(cos(a), 0.0, sin(a)) * randf() * spawn_spread
	at = am.keep_in_world(at)
	# On the floor there (height grid of the item, or the generic walk area)
	var hg = isp.get("height_grid") if "height_grid" in isp else null
	if hg == null and am.walk_grid != null and am.walk_species.has(isp):
		hg = am.walk_grid
	if hg != null:
		var fl: float = hg.floor_at(at.x, at.z, at.y + 1.0)
		if not is_nan(fl):
			at.y = fl
	return at


## Where a node really is for the game: a visual child moved by the view (this shop's, or
## its parent's, e.g. a marker on the ship) is read from its place in the scene, not from
## where it's drawn on the little planet.
func _real_position(n: Node3D) -> Vector3:
	var p := n.get_parent()
	if p != null and "_base_xf" in p and p._base_xf.has(n):
		return (p.global_transform * p._base_xf[n]).origin
	return n.global_position


## Catalog key -> species name ("MONEY:100" -> "MONEY").
func _species_of(key: String) -> String:
	return key.get_slice(":", 0)


## Catalog key -> the value of a coin bought with it: after the colon, else its price.
func _coin_value(key: String, price: int) -> float:
	return key.get_slice(":", 1).to_float() if ":" in key else float(price)


## A DNA fruit whose DNA isn't discovered yet: not for sale ("???").
func _available(key: String) -> bool:
	if key.begins_with("DNA_FRUIT:"):
		return DnaBoosts.is_unlocked(key.get_slice(":", 1).to_int())
	return true


## Button text of a catalog entry: "Vacuum", "Money 100".
func _display_name(key: String) -> String:
	if key.begins_with("DNA_FRUIT:"):
		var id := key.get_slice(":", 1).to_int()
		return DnaBoosts.fruit_name(id) if DnaBoosts.is_unlocked(id) else "???"   # its effect: when eaten
	var n := _species_of(key).capitalize()
	return "%s %s" % [n, key.get_slice(":", 1)] if ":" in key else n


## Picture of an item: from `icons`, else its species' sprite (first frame of a sheet).
var _icon_cache := {}

func _icon_for(sname: String) -> Texture2D:
	if icons.has(sname):
		return icons[sname]
	if _icon_cache.has(sname):
		return _icon_cache[sname]
	var tex: Texture2D = null
	if _customer_sp != null:
		var isp = _customer_sp.alifemanager.codex.species.get(_species_of(sname))
		if isp != null and isp.sprite != null:
			tex = isp.sprite
			if isp.hframes > 1 or isp.vframes > 1:
				var a := AtlasTexture.new()       # sprite sheet: only its first frame
				a.atlas = tex
				a.region = Rect2(Vector2.ZERO, Vector2(tex.get_width() / float(isp.hframes),
						tex.get_height() / float(isp.vframes)))
				tex = a
	_icon_cache[sname] = tex
	return tex


## Prices and greyed-out buttons follow the credits.
func _refresh_menu() -> void:
	_credits_label.text = "Your credits: %d   (1 biomass = %s)" % [roundi(Wallet.mine()), str(credits_per_biomass)]
	if sell_dna_fruits:
		_credits_label.text += "\nDNA discovered: %d / %d" % [DnaBoosts.unlocked_count(), DnaBoosts.ALL.size()]
	# Sell button: what the customer carries (a client gets the text from the host)
	var st := _remote_sell_text if _remote_menu else _sell_text(_customer_sp, _customer_i)
	_sell_button.text = st
	if _sell_button.visible != (st != ""):
		if st == "" and _sell_button.has_focus():
			_focus_first.call_deferred()
		_sell_button.visible = st != ""
	for b in _list.get_children():
		if not b.has_meta("species"):
			continue
		var sname: String = b.get_meta("species")
		var price: int = catalog[sname]
		if _available(sname):
			b.text = "%s   —   %d" % [_display_name(sname), price]
			b.disabled = Wallet.mine() < price
		else:
			b.text = "???   —   bring its DNA to the DNA machine"
			b.disabled = true
