class_name NetworkMachine
extends Machine
## A "machine" that opens the multiplayer lobby (NetSession) in the middle of the screen.
## Use key (through the PilotSystem) or Action key, while it is the outlined machine.
## Its label shows "Press <use> or <Action>" while you stand next to it.
## Close the lobby with its Close button, Esc or F2.

## Optional: empty = found in the scene.
@export var net_session: NetSession
## Optional: empty = found in the scene. Needed for the Action key.
@export var player: PlayerController
@export var prompt_text := "Press %s or %s"


func _ready() -> void:
	add_to_group("machines")
	_build_ring()
	_build_label()
	running = false
	_update_label()
	# Remember where the visuals sit, so they can follow the planet curve / wrap view
	for c in get_children():
		if c is Node3D:
			_base_pos[c] = c.position
	if net_session == null:
		net_session = _find(get_tree().root, func(n): return n is NetSession)
	if player == null:
		player = _find(get_tree().root, func(n): return n is PlayerController)


# --- Called by the player controller ------------------------------------------------

## Use key near the machine: open the lobby (never takes the carried item).
func interact(_agent_species, _agent_index: int, _held_species, _held_index: int) -> bool:
	_open_lobby()
	return false


## Carrying something and pressing use: open the lobby too, keep the item.
func feed(_sp, _j: int) -> bool:
	_open_lobby()
	return false


func start() -> void:
	_open_lobby()


func stop() -> void:
	_open_lobby()


## Action key: the PilotSystem only sends it to agents, so the machine listens itself.
## _input (not _unhandled_input): the controller would consume the key first.
func _input(event: InputEvent) -> void:
	if player != null and player.target_machine == self \
			and InputMap.has_action("Action") and event.is_action_pressed("Action"):
		_open_lobby()
		get_viewport().set_input_as_handled()


func _open_lobby() -> void:
	if net_session == null:
		push_warning("NetworkMachine: no NetSession in the scene")
		return
	net_session.open_lobby_centered()          # does nothing if already open


func set_highlight(on: bool) -> void:
	_ring.visible = on
	_highlighted = on
	_update_label()


## Text shown in the controller's status line when the player stands next to it.
func status_text() -> String:
	return machine_name


## Controller's status line: what the use key does here.
func use_label(_carrying: bool) -> String:
	return "multiplayer"


# --- Label above the machine -------------------------------------------------------

var _highlighted := false


func _update_label() -> void:
	if _label == null:
		return
	if _highlighted:
		_label.text = "%s\n%s" % [machine_name,
				prompt_text % [_key("use", "use"), _key("Action", "Action")]]
	else:
		_label.text = machine_name


# --- Running: nothing (no energy) ------------------------------------------------------

func _process(_delta: float) -> void:
	if follow_view:
		_follow_view()


func _key(action: String, fallback := "") -> String:
	if not InputMap.has_action(action):
		return fallback
	var e := ConfigurationSettings.get_event(action, ConfigurationSettings.Slot.KEYBOARD_MOUSE)
	if e == null:
		e = ConfigurationSettings.get_event(action, ConfigurationSettings.Slot.CONTROLLER)
	return ConfigurationSettings.event_to_text(e)


func _find(node: Node, test: Callable) -> Node:
	if test.call(node):
		return node
	for c in node.get_children():
		var found := _find(c, test)
		if found != null:
			return found
	return null
