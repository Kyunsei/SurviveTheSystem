class_name PlayerController
extends Node
## The LOCAL player: keys -> PlayerInput, plus camera, views and HUD. It never moves an
## agent itself: it owns one Pilot in the PilotSystem, which does the actions, and the
## species does the movement. So each species reacts its own way to the same keys
## (speed, jump or not, which actions it has), and the same code works online.
##
## All keys are Input Map actions (remappable in the Controls menu). Default keys in ():
##
## agent_control (C): handled by AgentPicker (take the hovered / followed agent | again: release)
## In control:
##   up / down / left / right (WASD or left stick)  move the agent (analog on a stick)
##   sprint (Shift)   run            jump (Space)    jump
##   dash             short burst of speed (in the direction you move, else forward)
##   pick_up          pick up the outlined agent (the closest one in range)
##   Action           interact with the outlined agent (talk to an NPC, shake a tree...)
##   use              near a machine: feed it what you carry, or start / stop it
##   Drop / eat       drop / eat what you carry (hold eat)
##   throw (hold)     charge a throw, release to launch what you carry
##   attack           hit every agent in a box in front of you
##   view_north (1) / view_camera (2) / view_first_person (3)   views
##   free_cursor (Esc) (modes 2 / 3) give the cursor back (handled by FlyCamera)
## A species only reacts to the actions in its `control_actions`; only those are hinted.
##
## Settings that depend on WHAT you control (speed, jump, dash, attack box...) are in each
## species (ALIFE: control_speed, can_jump, attack_width...). Settings of the actions
## (throw, eat, target range) are on the PilotSystem node.
## First person needs `uniform int hidden_id = -1;` in the sprite shader.

signal control_started(species, index: int)
signal control_ended(species, index: int)
signal agent_picked_up(species, index: int, item_species, item_index: int)
signal agent_dropped(species, index: int, item_species, item_index: int)
signal agent_thrown(species, index: int, item_species, item_index: int, speed: float)
signal item_landed(item_species, item_index: int, position: Vector3)
## hits: Array of [species, local_index] that were inside the box
signal agent_attacked(species, index: int, hits: Array)
signal agent_dashed(species, index: int)

@export var alifemanager: AlifeManager
@export var camera: FlyCamera
@export var picker: AgentPicker              # hover / follow / ids (optional: without it,
											 # take control with spawn_and_control)
## Optional: empty = AlifeManager's child "Pilots" (created if missing).
@export var pilots: PilotSystem

@export_group("Control")
@export var energy_bar_size := Vector2(36, 5)
@export var arrow_color := Color(1.0, 1.0, 1.0, 0.75)
@export var arrow_scale := 1.0               # relative to the agent's width
@export var eye_ratio := 0.8                 # first person: eye height / sprite height
## Camera smoothing while controlling (higher = sticks tighter to the agent).
## The camera's own follow_smoothing is used again when control ends.
@export var control_camera_smoothing := 30.0
@export var ground_y := 0.0                  # height of spawn_and_control

@export_group("Planet")
## Little-planet look while controlling an agent: the world is drawn bent down with
## distance. Smaller = rounder planet. 0 = flat. Drop at distance d = d² / (2 × radius).
@export var planet_radius := 60.0
## Off: no little-planet bend at all, the world stays flat while controlling.
@export var planet_view := true

@export_group("Key hints")
@export var show_key_hints := true           # row of key buttons under the status line
@export var hint_font_size := 12

@export_group("Death")
## "You are dead" + Respawn button in the middle of the screen when your agent dies.
@export var show_death_screen := true
@export var death_text := "You are dead"
## While dead: the free camera's key guide (FlyCamera overlay, bottom right) is shown.
@export var show_free_camera_help := true

@export_group("Credits")
## Each player's wallet starts with this (Wallet: credits per player, kept by the host).
@export var starting_credits := 0.0
## Credits counter on screen (top right, under the Settings button) while you play an agent.
@export var show_credits := true
## Its distance from the top of the screen (pixels): room for the Settings button above it.
@export var credits_top := 48.0
## Species of the coin dropped where a played character dies, holding all its credits
## (empty = nothing dropped, the credits are just lost). See ALIFE_MONEY.
@export var money_species := "MONEY"
## The dropped credits are split into coins worth at most this (0 = one coin with all).
@export var money_max_coin := 100.0
## Scattered around where it died, this wide (world units; wider for many coins).
@export var money_drop_radius := 1.0

@export_group("Hunger")
## While your agent starves (energy at 0, losing health): the energy bar flashes red and
## starving_text shows next to it.
@export var show_hunger := true
@export var starving_text := "Starving!"
## While you lose health (starving, hits): the screen's edges pulse red.
@export var hurt_vignette := true
@export var vignette_color := Color(0.85, 0.0, 0.0, 0.45)

@export_group("Talk prompt")
## Small text above an NPC you can talk to (the outlined one, in Action range).
@export var show_talk_prompt := true
## %s = the key bound to Action.
@export var talk_prompt_text := "Press %s to talk"
@export var talk_prompt_font_size := 12

@export_group("Debug")
## Debug mode only (Settings > General): debug_gold (F4) adds this to your credits.
@export var debug_gold := 100.0

@export_group("Attack box (debug)")
@export var show_hitbox := true              # draw the box when attacking
@export var hitbox_show_time := 0.25         # seconds the debug box stays visible

enum ControlView { NORTH, CAMERA, FIRST_PERSON }
@export var control_view := ControlView.CAMERA

var _wrap_sent := -1                         # wrap view last sent to this scene's renderers (-1 = never)

## The pilot this player plays (null = not controlling).
var pilot: Pilot = null

# Read-only views of the pilot, for the picker / UI (same names as before)
var controlled_species:
	get:
		return pilot.species if pilot != null else remote_species
var controlled_index: int:
	get:
		return pilot.index if pilot != null else remote_index
# (network client: no pilot here, the host sends our targets: _net_targets)
var target_species:
	get:
		return pilot.target_species if pilot != null else _r_target_species
var target_index: int:
	get:
		return pilot.target_index if pilot != null else _r_target_index
var target_machine:
	get:
		return pilot.target_machine if pilot != null else _r_machine
var held_species:
	get:
		return _held()[0]
var held_index: int:
	get:
		return _held()[1]

var _pressed := 0                            # buttons pressed since the last input sent
## Network client: the slot of our pilot ON THE HOST (-1 = none). Set by NetSession, which
## sends our inputs there every frame. There is no local pilot on a client.
var remote_slot := -1
var remote_actions := PlayerInput.ALL        # control_actions of the agent we play on the host
## Network client: our agent's MIRROR here (drawn from the host's snapshots), followed by
## the camera. null until it appears in a snapshot.
var remote_species = null
var remote_index := -1
## Network client: our eat circle / throw charge, from the host's snapshots (-1 = none).
var remote_eat := -1.0
var remote_charge := -1.0
## Network client: our health 0..1, from the host's snapshots (-1 = unknown).
var remote_hp := -1.0
var _hp := Control.new()                     # the row of diamonds
var _hp_shown := -2.0                        # ratio last drawn (redraw only on change)
var _eat_smooth := 0.0                       # client: the circle eases between snapshots
var _seq := 0
var _highlighted_machine = null
var _eat_circle := Control.new()
var _throw_bg := ColorRect.new()             # throw charge bar (above the health diamonds)
var _throw_fill := ColorRect.new()
var _hitbox := MeshInstance3D.new()
var _hitbox_time := 0.0
var _hitbox_seen := 0                        # pilot.attack_serial already shown
var _atk_origin := Vector3.ZERO              # the attack box shown now
var _atk_basis := Basis()

# Network client: our targets, sent by the host (host species id / index / machine path)
var _r_sid := -1
var _r_hi := -1
var _r_mpath := ""
var _r_target_species = null                 # resolved to our mirror every frame
var _r_target_index := -1
var _r_machine = null
# Host: the targets last sent to each client (peer -> "sid:index:path")
var _sent_targets := {}

var _layer := CanvasLayer.new()
var _bar_bg := ColorRect.new()
var _bar_fill := ColorRect.new()
var _arrow := MeshInstance3D.new()
var _status := Label.new()
var _talk_label := Label.new()
var _death_box := VBoxContainer.new()
var _dead_species := ""                      # species_name of the agent that died
var _saved_overlay := -1                     # camera.show_overlay before death (-1 = not saved)
var _hints := HBoxContainer.new()
var _credits_label := Label.new()
var _starve_label := Label.new()
var _vignette := TextureRect.new()
var _last_hp := -1.0                         # health last frame (losing it: the red edges)
var _hurt_time := 0.0                        # > 0: lost health recently
var _hints_sig := ""                         # current content, to rebuild only on change


func _ready() -> void:
	process_priority = 20                        # after the simulation and the camera: the arrow,
												 # energy bar... use this frame's positions
	_layer.layer = 90
	add_child(_layer)
	_build_energy_bar()
	_build_arrow()
	_build_status()
	_build_hitbox()
	_build_hints()
	_build_hp()
	_build_eat_circle()
	_build_throw_bar()
	_build_talk_prompt()
	_build_death_screen()
	_build_credits()
	_build_hunger()
	Wallet.starting_credits = starting_credits
	Wallet.net_node = self                       # sends each client its own credits
	if pilots == null and alifemanager != null:
		pilots = PilotSystem.ensure(alifemanager)
	_connect_pilot_signals()


## Re-sends the PilotSystem's events about OUR pilot as this node's signals (as before).
func _connect_pilot_signals() -> void:
	if pilots == null:
		return
	pilots.pilot_removed.connect(_on_pilot_removed)
	pilots.pilot_removed.connect(_drop_money)    # any player who dies drops its credits
	pilots.picked_up.connect(_on_picked_up)
	pilots.picked_up.connect(_collect_money)     # any player picking up a coin
	pilots.dropped.connect(_on_dropped)
	pilots.thrown.connect(_on_thrown)
	pilots.item_landed.connect(_on_item_landed)
	pilots.attacked.connect(_on_attacked)
	pilots.dashed.connect(_on_dashed)


func _on_pilot_removed(pl: Pilot) -> void:
	if pl == pilot:
		_end_control()                           # released, or the agent died


# --- Credits: per player, dropped at death as a coin --------------------------------

func _authority() -> bool:
	return not multiplayer.has_multiplayer_peer() \
			or multiplayer.multiplayer_peer is OfflineMultiplayerPeer or multiplayer.is_server()


## Host / solo: a played character died (not released): its credits fall where it died.
func _drop_money(pl: Pilot) -> void:
	if not _authority():
		return
	var sp = pl.species
	var i := pl.index
	if sp == null or i < 0 or i >= sp.entity_count:
		return
	if sp.alive_array[i] != 0 and sp.active_alife_array[i] != 0:
		return                                   # released with C: keeps its credits
	var amount := Wallet.get_credits(pl.peer_id)
	Wallet.set_credits(pl.peer_id, 0.0)
	if amount <= 0.0 or money_species == "":
		return
	var at: Vector3 = sp.position_array[i]
	alifemanager.when_free(_spawn_money.bind(at, amount))   # arrays may be busy (a tick)


func _spawn_money(at: Vector3, amount: float) -> void:
	var msp = alifemanager.codex.species.get(money_species)
	if msp == null or not msp.has_method("drop_coins"):
		push_warning("PlayerController: no money species %s (add ALIFE_MONEY to the codex): %d credits lost" % [money_species, roundi(amount)])
		return
	var made: Array[int] = msp.drop_coins(at, amount, money_max_coin, money_drop_radius)
	print("%d credits dropped as %d coins" % [roundi(amount), made.size()])


## Host / solo: a coin picked up goes into that player's wallet, and disappears.
func _collect_money(pl: Pilot, isp, j: int) -> void:
	if not _authority() or not isp.has_method("collect_amount"):
		return
	var amount: float = isp.collect_amount(j)
	Wallet.add(pl.peer_id, amount)
	alifemanager.unlink(isp, j)                  # out of the hands first
	isp.Remove_Life(j)
	print("%s #%d picked up %d credits" % [pl.species.species_name, pl.index, roundi(amount)])


## Debug: debug_gold credits to this player. The host keeps the wallets: a client asks it.
func _give_debug_gold() -> void:
	if _authority():
		Wallet.add(_local_peer(), debug_gold)
		print("DEBUG: +%d credits" % roundi(debug_gold))
	else:
		_net_debug_gold.rpc_id(1)


## Host: a client asks for its debug credits. Only while the host is in debug mode too
## (a client alone can't give itself money).
@rpc("any_peer", "call_remote", "reliable")
func _net_debug_gold() -> void:
	if not _authority() or not SettingsPanel.debug_mode:
		return
	var peer := multiplayer.get_remote_sender_id()
	Wallet.add(peer, debug_gold)
	print("DEBUG: +%d credits to player %d" % [roundi(debug_gold), peer])


## Client: our credits, from the host.
@rpc("authority", "call_remote", "reliable")
func _net_credits(value: float) -> void:
	Wallet.receive(value)


func _build_credits() -> void:
	# Top right, growing to the left (the number can get longer)
	_credits_label.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT, Control.PRESET_MODE_MINSIZE, 12)
	_credits_label.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_credits_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_credits_label.offset_top = credits_top
	_credits_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_credits_label.add_theme_font_size_override("font_size", 16)
	_credits_label.add_theme_color_override("font_color", Color(1.0, 0.85, 0.3))
	_credits_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	_credits_label.add_theme_constant_override("outline_size", 4)
	_credits_label.visible = false
	_layer.add_child(_credits_label)


# --- Hunger: starving / losing health cues ------------------------------------------

func _build_hunger() -> void:
	# Red screen edges: a radial gradient, clear in the middle
	var g := Gradient.new()
	g.set_color(0, Color(1, 1, 1, 0))
	g.set_offset(0, 0.55)
	g.set_color(1, Color(1, 1, 1, 1))
	g.set_offset(1, 1.0)
	var tex := GradientTexture2D.new()
	tex.gradient = g
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(1.0, 0.5)
	tex.width = 256
	tex.height = 256
	_vignette.texture = tex
	_vignette.stretch_mode = TextureRect.STRETCH_SCALE
	_vignette.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_vignette.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_vignette.visible = false
	_layer.add_child(_vignette)
	_layer.move_child(_vignette, 0)              # under the rest of the HUD
	_vignette.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_starve_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_starve_label.add_theme_font_size_override("font_size", 12)
	_starve_label.add_theme_color_override("font_color", Color(1.0, 0.3, 0.25))
	_starve_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	_starve_label.add_theme_constant_override("outline_size", 4)
	_starve_label.visible = false
	_layer.add_child(_starve_label)


func _update_hunger(delta: float) -> void:
	var on := is_controlling()
	var starving := false
	if on:
		var sp = controlled_species
		var i := controlled_index
		starving = i < sp.current_energy_array.size() and sp.current_energy_array[i] <= 0.0
	var pulse := 0.5 + 0.5 * sin(Time.get_ticks_msec() / 1000.0 * 6.0)

	# Losing health (starving, hits): the red edges for a moment after each loss
	var hp := _hp_value() if on else -1.0
	if hp >= 0.0 and _last_hp >= 0.0 and hp < _last_hp - 0.0001:
		_hurt_time = 0.6
	_last_hp = hp
	_hurt_time = maxf(_hurt_time - delta, 0.0)
	_vignette.visible = hurt_vignette and on and _hurt_time > 0.0
	if _vignette.visible:
		var c := vignette_color
		c.a *= (0.55 + 0.45 * pulse) * clampf(_hurt_time / 0.3, 0.0, 1.0)
		_vignette.modulate = c

	# Starving: the energy bar flashes red, the text next to it
	_bar_bg.color = Color(0.75, 0.05, 0.05, 0.45 + 0.45 * pulse) if starving and show_hunger \
			else Color(0, 0, 0, 0.6)
	_starve_label.visible = show_hunger and starving and _bar_bg.visible and starving_text != ""
	if _starve_label.visible:
		_starve_label.text = starving_text
		_starve_label.reset_size()
		_starve_label.modulate.a = 0.6 + 0.4 * pulse
		_starve_label.position = (_bar_bg.position + Vector2(_bar_bg.size.x + 5.0,
				(_bar_bg.size.y - _starve_label.size.y) * 0.5)).round()


func _update_credits() -> void:
	_credits_label.visible = show_credits and is_controlling()
	if _credits_label.visible:
		_credits_label.text = "◆ %d credits" % roundi(Wallet.mine())


func _on_picked_up(pl: Pilot, isp, j: int) -> void:
	if pl == pilot:
		agent_picked_up.emit(pl.species, pl.index, isp, j)


func _on_dropped(pl: Pilot, isp, j: int) -> void:
	if pl == pilot:
		agent_dropped.emit(pl.species, pl.index, isp, j)


func _on_thrown(pl: Pilot, isp, j: int, speed: float) -> void:
	if pl == pilot:
		agent_thrown.emit(pl.species, pl.index, isp, j, speed)


func _on_item_landed(isp, j: int, pos: Vector3) -> void:
	item_landed.emit(isp, j, pos)


func _on_attacked(pl: Pilot, hits: Array) -> void:
	if pl == pilot:
		agent_attacked.emit(pl.species, pl.index, hits)
	elif _net_host() and pl.peer_id != _local_peer() and Network.players.has(pl.peer_id):
		_net_attack.rpc_id(pl.peer_id, pl.attack_origin, pl.attack_basis)   # its debug box


func _on_dashed(pl: Pilot) -> void:
	if pl == pilot:
		agent_dashed.emit(pl.species, pl.index)


# --- Public ----------------------------------------------------------------------

## We play an agent we can see (here, or our mirrored agent on a network client).
func is_controlling() -> bool:
	return pilot != null or remote_species != null


## We play an agent: here (pilot), or on the host (network client).
func has_control() -> bool:
	return pilot != null or remote_slot >= 0


## Network client: we only send inputs; the host owns every agent.
func is_net_client() -> bool:
	return multiplayer.has_multiplayer_peer() and not multiplayer.is_server()


## Buttons the agent we play reacts to.
func _control_actions() -> int:
	return pilot.species.control_actions if pilot != null else remote_actions


## True when the current view wants the mouse to turn the camera (modes 2 and 3).
func wants_mouse_look() -> bool:
	return is_controlling() and control_view != ControlView.NORTH


## [species, local index] of what the controlled agent carries, or [null, -1].
func _held() -> Array:
	if pilot == null or pilots == null:
		return [null, -1]
	return pilots.held_item(pilot)


## This player's network id (1 = solo / host).
func _local_peer() -> int:
	return multiplayer.get_unique_id()


# --- Action helpers ----------------------------------------------------------------

## Pressed this event: the Input Map action if it exists, else one of the fallback keys.
func _act_pressed(event: InputEvent, action: String, fallback_keys: Array = []) -> bool:
	if InputMap.has_action(action):
		return event.is_action_pressed(action)
	return event is InputEventKey and event.pressed and not event.echo \
			and event.physical_keycode in fallback_keys


## Name of the key bound to an action, for the hints / status line.
## Keyboard/mouse binding first, else the controller one.
func _key(action: String, fallback := "") -> String:
	if not InputMap.has_action(action):
		return fallback
	var e := ConfigurationSettings.get_event(action, ConfigurationSettings.Slot.KEYBOARD_MOUSE)
	if e == null:
		e = ConfigurationSettings.get_event(action, ConfigurationSettings.Slot.CONTROLLER)
	return ConfigurationSettings.event_to_text(e)


# --- Input -----------------------------------------------------------------------

## True while the DialogueBox autoload shows a conversation.
func _dialogue_open() -> bool:
	var box := get_node_or_null("/root/DialogueBox")
	return box != null and box.is_open


## True while a text field has the keyboard (lobby name / address...), or a menu that
## asked for it has the selection (a node in the group "blocks_player_input" or inside one,
## e.g. the shop on a controller): the keys / pad drive the menu, the agent stands still.
func _typing() -> bool:
	var f := get_viewport().gui_get_focus_owner()
	if f == null or not f.is_visible_in_tree():
		return false
	if f is LineEdit or f is TextEdit:
		return true
	var n: Node = f
	while n != null:
		if n.is_in_group("blocks_player_input"):
			return true
		n = n.get_parent()
	return false


func _unhandled_input(event: InputEvent) -> void:
	if _typing():
		return                                   # typing in a text field / menu
	# Debug mode only: free credits (action "debug_gold" if it exists, else F4)
	if SettingsPanel.debug_mode and _act_pressed(event, "debug_gold", [KEY_F4]):
		_give_debug_gold()
		get_viewport().set_input_as_handled()
		return
	if _dialogue_open() or not has_control():
		return                                   # talking (the DialogueBox has the keys)

	# Views: one at a time
	if _act_pressed(event, "view_north", [KEY_1, KEY_KP_1]):
		set_control_view(ControlView.NORTH)
		get_viewport().set_input_as_handled()
		return
	elif _act_pressed(event, "view_camera", [KEY_2, KEY_KP_2]):
		set_control_view(ControlView.CAMERA)
		get_viewport().set_input_as_handled()
		return
	elif _act_pressed(event, "view_first_person", [KEY_3, KEY_KP_3]):
		set_control_view(ControlView.FIRST_PERSON)
		get_viewport().set_input_as_handled()
		return

	# Every action is checked on its own: several actions bound to the same key all go
	# out on one press. Only the buttons the species has are taken (and the key consumed).
	var mask := _control_actions() | PlayerInput.JUMP   # jump always: struggling when carried
	var did := false
	for b in PlayerInput.ACTIONS:
		var action: String = PlayerInput.ACTIONS[b]
		if mask & b != 0 and InputMap.has_action(action) and event.is_action_pressed(action):
			_pressed |= b
			did = true
	if did:
		get_viewport().set_input_as_handled()


## Called by our Pilot every frame (pilot.poll): the keys right now, as a PlayerInput.
## Movement is turned into WORLD space here, from the view, so species never see cameras.
func _build_input() -> PlayerInput:
	var inp := PlayerInput.new()
	_seq += 1
	inp.seq = _seq
	if _typing() or not has_control():
		_pressed = 0
		return inp                               # typing: stand still, no actions
	var talking := _dialogue_open()              # talking: you can walk (away: it closes)

	# Movement: x = right, y = forward. Analog on a stick, deadzone from the Input Map.
	var stick := Input.get_vector("left", "right", "down", "up")
	var dir := Vector3.ZERO
	if control_view == ControlView.NORTH:
		dir = Vector3(stick.x, 0.0, -stick.y)        # up = north (-Z), right = east (+X)
	else:
		# Modes 2 and 3: relative to where the camera looks, flattened on the ground
		var b := camera.global_transform.basis
		var fwd := Vector3(-b.z.x, 0.0, -b.z.z).normalized()
		var right := Vector3(b.x.x, 0.0, b.x.z).normalized()
		dir = right * stick.x + fwd * stick.y
		inp.aim = Vector2(fwd.x, fwd.z)              # attacks / throws go where you look
	dir = dir.limit_length(1.0)                      # half-pushed stick = half speed
	inp.move = Vector2(dir.x, dir.z)
	if talking:
		_pressed = 0
		return inp                               # walking only: no actions while talking

	for b in PlayerInput.ACTIONS:
		var action: String = PlayerInput.ACTIONS[b]
		if InputMap.has_action(action) and Input.is_action_pressed(action):
			inp.held |= b
	inp.pressed = _pressed
	_pressed = 0
	return inp


# --- Per frame -------------------------------------------------------------------

func _process(delta: float) -> void:
	_send_remote_targets()                       # host: clients' outline / ring / prompt
	_resolve_remote_targets()                    # client: those targets on our mirrors
	_update_planet()
	_update_hitbox(delta)
	_update_hints()
	_update_wrap_view()
	if is_controlling():
		# Eye height follows the agent's size (it may grow)
		var sp = controlled_species
		var q: Vector2 = (sp.renderer3D.multimesh.mesh as QuadMesh).size
		camera.first_person_eye_height = q.y * sp.current_size[controlled_index] * eye_ratio
	_update_machine_highlight()
	_update_energy_bar()
	_update_hp()                                 # after the bar: the diamonds sit above it
	_update_throw_bar()                          # above the diamonds
	_update_credits()
	_update_hunger(delta)
	_update_eat_circle()                         # above the bar (and the diamonds)
	_update_talk_prompt()
	_update_arrow()
	_update_status()
	if picker == null:
		_update_outline()                        # no picker: the controller outlines itself


# --- Control ---------------------------------------------------------------------

## Starts playing agent i of species sp. Nothing happens if someone already plays it.
func take_control(sp, i: int) -> void:
	if is_net_client():
		push_warning("Network client: the host gives you your agent (no local control)")
		return
	if pilots == null:
		push_error("PlayerController: no PilotSystem (set alifemanager)")
		return
	release_control()
	var pl := pilots.add_pilot(sp, i, _local_peer())
	if pl == null:
		push_warning("%s #%d can't be controlled (already played, or gone)" % [sp.species_name, i])
		return
	pilot = pl
	pl.poll = _build_input
	_hide_death()
	_hitbox_seen = pl.attack_serial

	camera.move_keys_enabled = false                 # movement keys move the agent, not the camera
	_follow_agent(sp, i)
	if _saved_smoothing < 0.0:
		_saved_smoothing = camera.follow_smoothing
	camera.follow_smoothing = control_camera_smoothing
	set_control_view(control_view)
	control_started.emit(sp, i)


## Stops playing (drops what it carries). Also called when the agent dies.
func release_control() -> void:
	if pilot != null and pilots != null:
		pilots.remove_pilot(pilot)                   # -> pilot_removed -> _end_control()
	_end_control()


## Network client: the camera follows our agent's mirror, in the control view.
## Called by NetSession when it appears in a snapshot (again if its local index changes).
func start_remote_view(sp, i: int) -> void:
	if remote_species == sp and remote_index == i:
		return
	var first := remote_species == null
	_hide_death()
	remote_species = sp
	remote_index = i
	camera.move_keys_enabled = false
	_follow_agent(sp, i)
	if first:
		if _saved_smoothing < 0.0:
			_saved_smoothing = camera.follow_smoothing
		camera.follow_smoothing = control_camera_smoothing
		if spawn_zoom > 0.0:                         # same zoom as the host's own spawn
			camera.follow_distance = clampf(spawn_zoom,
					camera.follow_min_distance, camera.follow_max_distance)
	set_control_view(control_view)
	if first:
		control_started.emit(sp, i)


## Network client: our agent is gone (died, or we left).
func end_remote_view() -> void:
	if remote_species == null:
		return
	var sp = remote_species
	var i := remote_index
	remote_species = null
	remote_index = -1
	sp.renderer3D.material_override.set_shader_parameter("hidden_id", -1)
	if _saved_smoothing >= 0.0:
		camera.follow_smoothing = _saved_smoothing
		_saved_smoothing = -1.0
	camera.move_keys_enabled = true
	camera.set_yaw_lock(false)
	camera.set_mouse_look(false)
	camera.set_first_person(false)
	camera.stop_follow()
	control_ended.emit(sp, i)
	if Network.is_client():
		_show_death(sp.species_name)             # still connected: the host removed our agent


## Camera / HUD back to normal once our pilot is gone (released, or the agent died).
func _end_control() -> void:
	if pilot == null:
		return
	var sp = pilot.species
	var i := pilot.index
	# Released: the agent is still there. Died / eaten: it's gone.
	var died: bool = sp.active_alife_array[i] == 0 or sp.alive_array[i] == 0
	pilot.poll = Callable()
	pilot = null
	_pressed = 0
	sp.renderer3D.material_override.set_shader_parameter("hidden_id", -1)
	if _saved_smoothing >= 0.0:
		camera.follow_smoothing = _saved_smoothing   # back to the normal follow
		_saved_smoothing = -1.0
	camera.move_keys_enabled = true
	camera.set_yaw_lock(false)
	camera.set_mouse_look(false)
	camera.set_first_person(false)
	control_ended.emit(sp, i)
	if died:
		_show_death(sp.species_name)


var _saved_smoothing := -1.0                     # camera smoothing before control (-1 = none saved)

# Outline without a picker (with one, the picker owns the outline)
var _outlined_species = null
var _outlined_index := -1


## Outlines the target (closest agent in range), else the carried agent, else nothing.
func _update_outline() -> void:
	if target_species != null:
		_set_outline(target_species, target_index)
	elif held_species != null:
		_set_outline(held_species, held_index)
	else:
		_set_outline(null, -1)


func _set_outline(sp, i: int) -> void:
	if sp == _outlined_species and i == _outlined_index:
		return
	if _outlined_species != null:
		_outlined_species.renderer3D.material_override.set_shader_parameter("selected_id", -1)
	_outlined_species = sp
	_outlined_index = i
	if sp != null:
		sp.renderer3D.material_override.set_shader_parameter("selected_id", i)


## The camera follows this agent: through the picker (it also tracks what is followed),
## or directly when there is no picker.
func _follow_agent(sp, i: int) -> void:
	if picker != null:
		picker.follow(sp, i)
		return
	camera.follow(func():
		if sp.active_alife_array[i] == 0 or sp.alive_array[i] == 0:
			return null                                # gone: the camera goes back to fly mode
		return alifemanager.visual_position(sp, i))   # where it's drawn (smooth between ticks)


func set_control_view(view: ControlView) -> void:
	control_view = view
	camera.set_yaw_lock(view == ControlView.NORTH, 0.0)      # yaw 0 = facing north (-Z)
	camera.set_mouse_look(view != ControlView.NORTH)        # modes 2 and 3
	camera.set_first_person(view == ControlView.FIRST_PERSON)
	# Hide the agent's own sprite in first person, or you'd see it from inside
	if is_controlling():
		controlled_species.renderer3D.material_override.set_shader_parameter(
				"hidden_id", controlled_index if view == ControlView.FIRST_PERSON else -1)


var _planet_sent := NAN                      # planet_radius last sent to the shaders (NAN = never)

## Little planet: on while controlling (where the endless ground is shown), flat otherwise.
## Needs the `planet_radius` Shader Global (float) in the Project Settings.
func _update_planet() -> void:
	planet_radius = WorldWrap.size.x/4
	var r_planet := sqrt( WorldWrap.size.x * WorldWrap.size.z / (4* PI))
	planet_radius = r_planet
	var r := planet_radius if (is_controlling() and planet_view) else 0.0
	# Compared with what the SHADERS last got (not WorldWrap): the first frame always sends,
	# so the Shader Global's default in the Project Settings never stays in use
	if r == _planet_sent:
		return
	_planet_sent = r
	WorldWrap.planet_radius = r                   # GDScript side (ship, machines, bars...)
	RenderingServer.global_shader_parameter_set("planet_radius", r)   # shader side (agents)




## Wrap-around display: only in control modes 1 and 2.
## Compared with what THIS scene's renderers last got (not WorldWrap.visual: static, it
## keeps the last scene's value, and the new renderers would never be switched on).
func _update_wrap_view() -> void:
	var on := is_controlling() and control_view != ControlView.FIRST_PERSON
	if int(on) == _wrap_sent:
		return
	_wrap_sent = int(on)
	WorldWrap.visual = on
	for sp in alifemanager.species_array:
		sp.renderer3D.set_wrap_view(on)

# --- Key hints (top of the screen, in control mode) --------------------------------

func _build_hints() -> void:
	_hints.add_theme_constant_override("separation", 6)
	_hints.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hints.visible = false
	_layer.add_child(_hints)


## The control keys of what you control now, with the keys currently bound: [key, action].
## Only the actions this species has (control_actions).
func _current_hints() -> Array:
	var mask := _control_actions()
	# "WASD" when every movement key is one letter, else "W A S D" / "Up Left Down Right"
	var move := PackedStringArray([_key("up"), _key("left"), _key("down"), _key("right")])
	var short := true
	for k in move:
		short = short and k.length() == 1
	var hints := [[("" if short else " ").join(move), "move"]]
	var add := func(b: int, action: String, label: String):
		if mask & b != 0:
			hints.append([_key(action), label])
	add.call(PlayerInput.SPRINT, "sprint", "run")
	if controlled_species.can_jump:
		add.call(PlayerInput.JUMP, "jump", "jump")
	add.call(PlayerInput.DASH, "dash", "dash")
	# Use and attack: one chip when they share a key (use what you hold, else attack)
	var use := _key("use")
	if use == _key("attack") and mask & PlayerInput.USE != 0 and mask & PlayerInput.ATTACK != 0:
		hints.append([use, "attack / use"])
	else:
		add.call(PlayerInput.ATTACK, "attack", "attack")
		add.call(PlayerInput.USE, "use", "use / attack" if mask & PlayerInput.ATTACK != 0 else "use")
	add.call(PlayerInput.PICK_UP, "pick_up", "pick up")
	add.call(PlayerInput.ACTION, "Action", "talk / machine")
	add.call(PlayerInput.DROP, "Drop", "drop")
	add.call(PlayerInput.EAT, "eat", "hold to eat")
	add.call(PlayerInput.THROW, "throw", "hold to throw")
	hints.append_array([
		["%s %s %s" % [_key("view_north", "1"), _key("view_camera", "2"),
				_key("view_first_person", "3")], "view"],
		[_key("free_cursor", "Esc"), "cursor"],
	])
	return hints


func _update_hints() -> void:
	if not show_key_hints or not is_controlling() or held_species != null:   # holding: nothing on top
		_hints.visible = false
		return

	var hints := _current_hints()
	var sig := str(hints)
	if sig != _hints_sig:                        # rebuild only when the keys change
		_hints_sig = sig
		for c in _hints.get_children():
			c.queue_free()
		for h in hints:
			_hints.add_child(_make_chip(h[0], h[1]))
		_hints.reset_size()

	# Centered, just under the status line
	var screen := get_viewport().get_visible_rect().size
	var w := _hints.get_combined_minimum_size().x
	var top := _status.position.y + _status.size.y + 6.0 if _status.visible else 12.0
	_hints.position = Vector2((screen.x - w) * 0.5, top)
	_hints.visible = true


func _make_chip(key: String, action: String) -> PanelContainer:
	var chip := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0, 0, 0, 0.55)
	style.set_corner_radius_all(4)
	style.content_margin_left = 6
	style.content_margin_right = 6
	style.content_margin_top = 2
	style.content_margin_bottom = 2
	chip.add_theme_stylebox_override("panel", style)
	chip.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 5)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	chip.add_child(row)

	var k := Label.new()
	k.text = key
	k.add_theme_font_size_override("font_size", hint_font_size)
	k.add_theme_color_override("font_color", Color(1.0, 0.85, 0.4))
	k.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(k)

	var a := Label.new()
	a.text = action
	a.add_theme_font_size_override("font_size", hint_font_size)
	a.add_theme_color_override("font_color", Color(1, 1, 1, 0.8))
	a.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(a)
	return chip


# --- Debug attack box (wireframe): shown when our pilot attacks ---------------------

func _build_hitbox() -> void:
	# Unit box edges: x in [-0.5, 0.5], y in [0, 1], z in [0, 1] (z = forward)
	var c := [
		Vector3(-0.5, 0, 0), Vector3(0.5, 0, 0), Vector3(0.5, 0, 1), Vector3(-0.5, 0, 1),
		Vector3(-0.5, 1, 0), Vector3(0.5, 1, 0), Vector3(0.5, 1, 1), Vector3(-0.5, 1, 1),
	]
	var edges := [0, 1, 1, 2, 2, 3, 3, 0,  4, 5, 5, 6, 6, 7, 7, 4,  0, 4, 1, 5, 2, 6, 3, 7]
	var im := ImmediateMesh.new()
	im.surface_begin(Mesh.PRIMITIVE_LINES)
	for e in edges:
		im.surface_add_vertex(c[e])
	im.surface_end()

	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(1.0, 0.15, 0.15)
	mat.no_depth_test = true                    # visible through grass
	_hitbox.mesh = im
	_hitbox.material_override = mat
	_hitbox.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_hitbox.visible = false
	add_child(_hitbox)


func _update_hitbox(delta: float) -> void:
	if pilot != null and pilot.attack_serial != _hitbox_seen:
		_hitbox_seen = pilot.attack_serial           # a new attack: show its box
		_show_attack(pilot.attack_origin, pilot.attack_basis)
	if _hitbox_time <= 0.0 or not show_hitbox or not is_controlling():
		_hitbox.visible = false
		_hitbox_time = 0.0
		return
	_hitbox_time -= delta
	# Drawn where the attack happened, at its copy near the view, on the planet
	var center := camera.get_wrap_center()
	var p := WorldWrap.agent_view(_atk_origin, center)
	_hitbox.global_transform = Transform3D(_atk_basis, p)
	_hitbox.visible = true


func _show_attack(origin: Vector3, b: Basis) -> void:
	_atk_origin = origin
	_atk_basis = b
	_hitbox_time = hitbox_show_time


## Network client: our attack's box, from the host (attacks are done there).
@rpc("authority", "call_remote", "unreliable")
func _net_attack(origin: Vector3, b: Basis) -> void:
	_show_attack(origin, b)


# --- Network: targets (outline, machine ring, talk prompt) on the clients -------------

func _net_host() -> bool:
	return multiplayer.has_multiplayer_peer() \
			and not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer) \
			and multiplayer.is_server() and not multiplayer.get_peers().is_empty()


## Host: each client's targets (computed here by the PilotSystem), sent when they change.
func _send_remote_targets() -> void:
	if pilots == null or not _net_host():
		_sent_targets.clear()
		return
	for pl in pilots.pilots:
		if pl == null or pl.peer_id == _local_peer() or not Network.players.has(pl.peer_id):
			continue
		var sid: int = pl.target_species.species_id if pl.target_species != null else -1
		var mpath := str(pl.target_machine.get_path()) if is_instance_valid(pl.target_machine) else ""
		var key := "%d:%d:%s" % [sid, pl.target_index, mpath]
		if _sent_targets.get(pl.peer_id, "") != key:
			_sent_targets[pl.peer_id] = key
			_net_targets.rpc_id(pl.peer_id, sid, pl.target_index, mpath)


## Client: our targets, from the host (host species id / index, machine node path).
@rpc("authority", "call_remote", "reliable")
func _net_targets(sid: int, hi: int, mpath: String) -> void:
	_r_sid = sid
	_r_hi = hi
	_r_mpath = mpath


## Client, every frame: the host's target -> our mirror of it (its local index may change).
func _resolve_remote_targets() -> void:
	if pilot != null or not is_net_client():
		_r_target_species = null
		_r_target_index = -1
		_r_machine = null
		return
	_r_target_species = null
	_r_target_index = -1
	var sess = Network.session
	if _r_sid >= 0 and sess != null and _r_sid < alifemanager.species_array.size():
		var l: int = sess.local_index(_r_sid, _r_hi)
		if l >= 0:
			_r_target_species = alifemanager.species_array[_r_sid]
			_r_target_index = l
	_r_machine = get_node_or_null(_r_mpath) if _r_mpath != "" else null


# --- Machine highlight -------------------------------------------------------------

func _update_machine_highlight() -> void:
	if target_machine == _highlighted_machine:
		return
	if is_instance_valid(_highlighted_machine):
		_highlighted_machine.set_highlight(false)
	_highlighted_machine = target_machine
	if target_machine != null:
		target_machine.set_highlight(true)


# --- Facing arrow (on the ground) --------------------------------------------------

func _build_arrow() -> void:
	# Flat chevron in the XZ plane, pointing toward +Z, starting a bit ahead of the agent
	var verts := PackedVector3Array([
		Vector3(0.0, 0.0, 1.0), Vector3(-0.35, 0.0, 0.4), Vector3(0.0, 0.0, 0.55),
		Vector3(0.0, 0.0, 1.0), Vector3(0.0, 0.0, 0.55), Vector3(0.35, 0.0, 0.4),
	])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.albedo_color = arrow_color
	mesh.surface_set_material(0, mat)

	_arrow.mesh = mesh
	_arrow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_arrow.visible = false
	add_child(_arrow)


func _update_arrow() -> void:
	if pilot == null:
		_arrow.visible = false
		return
	var sp = pilot.species
	var i := pilot.index
	var facing := pilot.facing                       # kept up to date by the PilotSystem
	var q: Vector2 = (sp.renderer3D.multimesh.mesh as QuadMesh).size
	var s := maxf(q.x * sp.current_size[i], 0.3) * arrow_scale
	var angle := atan2(facing.x, facing.z)
	var basis := Basis(Vector3.UP, angle).scaled(Vector3.ONE * s)
	var center := camera.get_wrap_center()
	var p := WorldWrap.agent_view(alifemanager.visual_position(sp, i), center)
	_arrow.global_transform = Transform3D(basis, p + Vector3(0.0, 0.03, 0.0))
	_arrow.visible = true


# --- Energy bar --------------------------------------------------------------------

func _build_energy_bar() -> void:
	_bar_bg.color = Color(0, 0, 0, 0.6)
	_bar_bg.size = energy_bar_size + Vector2(2, 2)
	_bar_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_bar_bg.visible = false
	_bar_fill.position = Vector2(1, 1)
	_bar_fill.size = energy_bar_size
	_bar_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_bar_bg.add_child(_bar_fill)
	_layer.add_child(_bar_bg)


func _update_energy_bar() -> void:
	var sp = controlled_species
	var cam := get_viewport().get_camera_3d()
	if sp == null or cam == null:
		_bar_bg.visible = false
		return

	var i := controlled_index
	var ratio := clampf(sp.current_energy_array[i] / sp.max_energy_of(i), 0.0, 1.0)
	_bar_fill.size.x = energy_bar_size.x * ratio
	_bar_fill.color = Color.RED.lerp(Color.GREEN, ratio)

	# First person: the head is the camera, so show the bar as a HUD at the bottom
	if control_view == ControlView.FIRST_PERSON:
		var screen := get_viewport().get_visible_rect().size
		_bar_bg.position = Vector2(screen.x * 0.5 - _bar_bg.size.x * 0.5, screen.y - 40.0)
		_bar_bg.visible = true
		return

	var q: Vector2 = (sp.renderer3D.multimesh.mesh as QuadMesh).size
	var size: float = sp.current_size[i]
	var center := camera.get_wrap_center()
	var foot := WorldWrap.agent_view(alifemanager.visual_position(sp, i), center)
	var above: Vector3 = foot + Vector3(0.0, q.y * size + 0.2, 0.0)
	if cam.is_position_behind(above):
		_bar_bg.visible = false
		return
	_bar_bg.position = cam.unproject_position(above) - Vector2(_bar_bg.size.x * 0.5, _bar_bg.size.y)
	_bar_bg.visible = true


# --- Health (diamonds above the energy bar) ------------------------------------------

@export_group("Health")
@export var show_health := true
@export var hp_diamonds := 10                    # one diamond = max health / this
@export var hp_diamond_size := Vector2(7, 9)     # pixels (width, height)
@export var hp_gap := 1.0
@export var hp_color := Color(1.0, 0.25, 0.3)
@export var hp_empty_color := Color(0.0, 0.0, 0.0, 0.55)
@export var hp_outline_color := Color(1.0, 1.0, 1.0, 0.6)


func _build_hp() -> void:
	_hp.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hp.visible = false
	_hp.draw.connect(_draw_hp)
	_layer.add_child(_hp)


## Health 0..1 of the agent we play: ours (solo / host), else what the host sent (client).
func _hp_value() -> float:
	if pilot != null:
		var sp = pilot.species
		var i := pilot.index
		var m: float = sp.current_max_health[i]
		return clampf(sp.current_health[i] / m, 0.0, 1.0) if m > 0.0 else -1.0
	return remote_hp if is_net_client() else -1.0


func _update_hp() -> void:
	var ratio := _hp_value()
	if not show_health or ratio < 0.0 or not _bar_bg.visible:
		_hp.visible = false
		return
	var n := maxi(hp_diamonds, 1)
	_hp.size = Vector2(n * hp_diamond_size.x + (n - 1) * hp_gap, hp_diamond_size.y) + Vector2(2, 2)
	# Centered just above the energy bar
	_hp.position = Vector2(_bar_bg.position.x + _bar_bg.size.x * 0.5 - _hp.size.x * 0.5,
			_bar_bg.position.y - _hp.size.y - 2.0).round()
	_hp.visible = true
	if absf(ratio - _hp_shown) > 0.001:
		_hp_shown = ratio
		_hp.queue_redraw()


## n diamonds, filled from the left; the last one partly (cut vertically).
func _draw_hp() -> void:
	var n := maxi(hp_diamonds, 1)
	var w := hp_diamond_size.x
	var h := hp_diamond_size.y
	var fill := clampf(_hp_shown, 0.0, 1.0) * n
	for k in n:
		var left := 1.0 + k * (w + hp_gap)
		var cx := left + w * 0.5
		var cy := 1.0 + h * 0.5
		var shape := PackedVector2Array([Vector2(cx, cy - h * 0.5), Vector2(left + w, cy),
				Vector2(cx, cy + h * 0.5), Vector2(left, cy)])
		_hp.draw_colored_polygon(shape, hp_empty_color)
		var f := clampf(fill - k, 0.0, 1.0)
		if f >= 1.0:
			_hp.draw_colored_polygon(shape, hp_color)
		elif f > 0.0:
			_hp.draw_colored_polygon(_diamond_cut(left, cx, cy, w, h, left + f * w), hp_color)
		var outline := shape.duplicate()
		outline.append(shape[0])
		_hp.draw_polyline(outline, hp_outline_color, 1.0)


## The part of a diamond left of x = cut.
func _diamond_cut(left: float, cx: float, cy: float, w: float, h: float, cut: float) -> PackedVector2Array:
	var hw := w * 0.5
	var hh := h * 0.5
	if cut <= cx:
		var dy := (cut - left) / hw * hh
		return PackedVector2Array([Vector2(left, cy), Vector2(cut, cy - dy), Vector2(cut, cy + dy)])
	var dy2 := (left + w - cut) / hw * hh
	return PackedVector2Array([Vector2(left, cy), Vector2(cx, cy - hh), Vector2(cut, cy - dy2),
			Vector2(cut, cy + dy2), Vector2(cx, cy + hh)])


# --- Eat circle (above the energy bar, fills while eat is held) ---------------------

@export_group("Eat circle")
@export var eat_circle_radius := 8.0         # pixels
@export var eat_circle_color := Color(0.45, 1.0, 0.45, 0.95)

func _build_eat_circle() -> void:
	_eat_circle.size = Vector2.ONE * (eat_circle_radius * 2.0 + 4.0)
	_eat_circle.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_eat_circle.visible = false
	_eat_circle.draw.connect(_draw_eat_circle)
	_layer.add_child(_eat_circle)


func _update_eat_circle() -> void:
	var e := _eat_value()
	if e < 0.0 or not _bar_bg.visible:
		_eat_smooth = 0.0
		_eat_circle.visible = false
		return
	if pilot != null:
		_eat_smooth = e
	else:
		# Client: the host's value arrives ~15 times a second: ease toward it (no steps)
		_eat_smooth = lerpf(_eat_smooth, e, clampf(get_process_delta_time() * 12.0, 0.0, 1.0))
	# Centered above the energy bar
	var top := _hp.position.y if _hp.visible else _bar_bg.position.y
	var above_bar := Vector2(_bar_bg.position.x + _bar_bg.size.x * 0.5, top - eat_circle_radius - 6.0)
	_eat_circle.position = above_bar - _eat_circle.size * 0.5
	_eat_circle.visible = true
	_eat_circle.queue_redraw()


## Eat progress 0..1 while eat is held, else -1: our pilot's, or the host's (network client).
func _eat_value() -> float:
	if pilot != null:
		return pilot.eat_progress if pilot.eating else -1.0
	return remote_eat if is_net_client() else -1.0


## Throw charge 0..1 while throw is held, else -1 (same, for the throw bar).
func _charge_value() -> float:
	if pilot != null:
		return pilot.charge if pilot.charging else -1.0
	return remote_charge if is_net_client() else -1.0


# --- Throw charge bar (above the health diamonds, while throw is held) ----------------

@export_group("Throw bar")
@export var throw_bar_color := Color(1.0, 0.6, 0.2)

func _build_throw_bar() -> void:
	_throw_bg.color = Color(0, 0, 0, 0.6)
	_throw_bg.size = energy_bar_size + Vector2(2, 2)
	_throw_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_throw_bg.visible = false
	_throw_fill.position = Vector2(1, 1)
	_throw_fill.size = energy_bar_size
	_throw_fill.color = throw_bar_color
	_throw_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_throw_bg.add_child(_throw_fill)
	_layer.add_child(_throw_bg)


## Throw charge: a bar just above the health diamonds (or the energy bar), while charging.
func _update_throw_bar() -> void:
	var c := _charge_value()
	if c < 0.0 or not _bar_bg.visible:
		_throw_bg.visible = false
		return
	_throw_fill.size.x = energy_bar_size.x * clampf(c, 0.0, 1.0)
	var top := _hp.position.y if _hp.visible else _bar_bg.position.y
	_throw_bg.position = Vector2(_bar_bg.position.x, top - _throw_bg.size.y - 3.0).round()
	_throw_bg.visible = true


func _draw_eat_circle() -> void:
	var c := _eat_circle.size * 0.5
	var r := eat_circle_radius
	_eat_circle.draw_circle(c, r, Color(0, 0, 0, 0.55))           # background

	# Pie filling clockwise from the top
	var p := clampf(_eat_smooth, 0.0, 1.0)
	if p > 0.0:
		var pts := PackedVector2Array([c])
		var segments := maxi(2, ceili(32.0 * p))
		for s in segments + 1:
			var a := -PI * 0.5 + TAU * p * s / segments
			pts.append(c + Vector2(cos(a), sin(a)) * r)
		_eat_circle.draw_colored_polygon(pts, eat_circle_color)

	_eat_circle.draw_arc(c, r, 0.0, TAU, 32, Color(1, 1, 1, 0.8), 1.5, true)  # outline


# --- Talk prompt (above the NPC you can talk to) -----------------------------------

func _build_talk_prompt() -> void:
	_talk_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_talk_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_talk_label.add_theme_font_size_override("font_size", talk_prompt_font_size)
	_talk_label.add_theme_color_override("font_color", Color(1, 1, 1, 0.95))
	_talk_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	_talk_label.add_theme_constant_override("outline_size", 4)
	_talk_label.visible = false
	_layer.add_child(_talk_label)


func _update_talk_prompt() -> void:
	var sp = target_species
	var i := target_index
	var cam := get_viewport().get_camera_3d()
	# (a client's mirror NPC has no NpcData: the host only targets NPCs you can talk to)
	if not show_talk_prompt or not has_control() or cam == null or _dialogue_open() \
			or not (sp is ALIFE_NPC) or i < 0 or i >= sp.entity_count \
			or (pilot != null and (i >= sp.npc_data.size() or sp.npc_data[i] == null)) \
			or _control_actions() & PlayerInput.ACTION == 0:
		_talk_label.visible = false
		return

	_talk_label.text = talk_prompt_text % _key("Action", "Action")
	# Just above the NPC's head, at its copy near the view, on the planet
	var q: Vector2 = (sp.renderer3D.multimesh.mesh as QuadMesh).size
	var center := camera.get_wrap_center()
	var foot := WorldWrap.agent_view(alifemanager.visual_position(sp, i), center)
	var above: Vector3 = foot + Vector3(0.0, q.y * sp.current_size[i] + 0.3, 0.0)
	if cam.is_position_behind(above):
		_talk_label.visible = false
		return
	var s := _talk_label.get_combined_minimum_size()
	_talk_label.size = s
	_talk_label.position = cam.unproject_position(above) - Vector2(s.x * 0.5, s.y)
	_talk_label.visible = true


# --- Death screen (middle of the screen) -------------------------------------------

func _build_death_screen() -> void:
	_death_box.add_theme_constant_override("separation", 14)
	_death_box.alignment = BoxContainer.ALIGNMENT_CENTER
	_death_box.visible = false
	_layer.add_child(_death_box)

	var title := Label.new()
	title.name = "Title"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 40)
	title.add_theme_color_override("font_color", Color(1.0, 0.3, 0.3))
	title.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	title.add_theme_constant_override("outline_size", 8)
	_death_box.add_child(title)

	var btn := Button.new()
	btn.text = "Respawn"
	btn.custom_minimum_size = Vector2(160, 40)
	btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	btn.focus_mode = Control.FOCUS_NONE           # never steals Space / Enter
	btn.pressed.connect(respawn)
	_death_box.add_child(btn)


func _show_death(species_name: String) -> void:
	_dead_species = species_name
	if show_death_screen:
		(_death_box.get_node("Title") as Label).text = death_text
		_death_box.visible = true
		_death_box.reset_size()
		_death_box.set_anchors_and_offsets_preset(Control.PRESET_CENTER, Control.PRESET_MODE_MINSIZE)
		_death_box.grow_horizontal = Control.GROW_DIRECTION_BOTH
		_death_box.grow_vertical = Control.GROW_DIRECTION_BOTH
	_set_free_camera_help(true)


func _hide_death() -> void:
	_death_box.visible = false
	_set_free_camera_help(false)


func is_dead() -> bool:
	return _death_box.visible


## Respawn button: a new agent of the same species, where the camera looks
## (fly there first to choose the spot). Network client: the host spawns it.
func respawn() -> void:
	_hide_death()
	if is_net_client():
		Network.say_hello()                      # the host gives us a new agent
		return
	spawn_and_control(_dead_species)


## The FlyCamera's key guide (bottom right): on while dead, back as it was after.
func _set_free_camera_help(on: bool) -> void:
	if camera == null or not show_free_camera_help:
		return
	if on:
		if _saved_overlay < 0:
			_saved_overlay = 1 if camera.show_overlay else 0
		camera.show_overlay = true
		camera._overlay.visible = true
		camera._update_overlay()
	elif _saved_overlay >= 0:
		camera.show_overlay = _saved_overlay == 1
		camera._overlay.visible = camera.show_overlay
		_saved_overlay = -1


# --- Status line (top center) ------------------------------------------------------

func _build_status() -> void:
	_status.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE, 12)
	_status.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_status.add_theme_font_size_override("font_size", 13)
	_status.add_theme_color_override("font_color", Color(1, 1, 1, 0.9))
	_status.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.7))
	_status.add_theme_constant_override("shadow_offset_x", 1)
	_status.add_theme_constant_override("shadow_offset_y", 1)
	_status.visible = false
	_layer.add_child(_status)


func _update_status() -> void:
	if not is_controlling() or held_species != null:   # holding something: nothing on top
		_status.visible = false
		return
	var lines := PackedStringArray()
	if held_species != null and SettingsPanel.debug_mode:   # debug only
		lines.append("Carrying %s #%d   ·   %s  drop   ·   hold %s  eat   ·   %s  throw" % [
				held_species.species_name, held_index,
				_key("Drop"), _key("eat"), _key("throw")])
	# (near a machine: nothing here, the machine has its own label above it)
	_status.text = "\n".join(lines)
	_status.reset_size()                         # shrinks when lines go away
	_status.visible = not lines.is_empty()


## The simulation is built: species, offsets and contact grid exist (pilots need them).
func _world_ready() -> bool:
	if alifemanager == null or alifemanager.codex == null or alifemanager.species_array.is_empty():
		return false
	if pilots == null:
		pilots = PilotSystem.ensure(alifemanager)
	return pilots._world_ready() and pilots.is_inside_tree()


func _on_button_pressed() -> void:
	spawn_and_control(spawn_species,WorldWrap.size/2)



@export_group("Spawn")
@export var spawn_species := "CATRONAUTE"      # species_name of what spawn_and_control makes
@export var spawn_as_adult := true             # starts at its max life cycle
@export var spawn_zoom := 6.0                  # camera distance to the spawned agent (0 = keep)

## Spawns an agent of species `sname` (default: spawn_species) and takes control of it.
## at: where (its height is kept, then put on the floor there: deck, platform, ground).
## at = Vector3.INF: where the camera looks, on the ground.
## Called before the world is ready (e.g. from _ready): it waits, and spawns once it is.
## Returns its index, -1 if it failed or was postponed.
func spawn_and_control(sname := "", at := Vector3.INF) -> int:
	if is_net_client():
		return -1                                # the host spawns the players' agents
	if not _world_ready():
		# Too early (simulation not built yet): try again next frame
		get_tree().process_frame.connect(spawn_and_control.bind(sname, at), CONNECT_ONE_SHOT)
		return -1
	if alifemanager.tick_running():
		# Pipelined tick running: spawn right after it (arrays are busy now)
		alifemanager.when_free(spawn_and_control.bind(sname, at))
		return -1
	if sname == "":
		sname = spawn_species
	var sp = alifemanager.codex.species.get(sname)
	if sp == null:
		push_warning("spawn_and_control: no species named %s" % sname)
		return -1

	if at == Vector3.INF:
		at = camera.get_wrap_center()                # the point the camera looks at
		at.y = ground_y
	at = alifemanager.keep_in_world(at)
	# On the floor there (the species' height grid: deck, platform...), else as given
	var fl: float = sp.floor_under(at + Vector3(0.0, 1.0, 0.0))
	if not is_nan(fl):
		at.y = fl

	# Build_New_Life doesn't return the index: it's the next free slot
	var i: int = sp.free_indices[sp.free_indices.size() - 1] if sp.free_indices.size() > 0 \
			else sp.entity_count
	var before: int = sp.active_entity_count
	sp.Build_New_Life(at, sp.seed_energy)
	if sp.active_entity_count == before:
		push_warning("spawn_and_control: world is full (maxLife)")
		return -1

	if spawn_as_adult:
		sp.current_life_state[i] = sp.max_life_cycle
		sp.current_energy_array[i] = sp.max_energy * 0.8
	if "floor_y" in sp and i < sp.floor_y.size():
		sp.floor_y[i] = at.y                     # walkers (cat): start on this floor, not ground_y
	SceneMemory.apply_player(sp, i, _local_peer())   # its stats from the last scene (travel)

	take_control(sp, i)
	if spawn_zoom > 0.0:
		camera.follow_distance = clampf(spawn_zoom,
				camera.follow_min_distance, camera.follow_max_distance)
	return i
