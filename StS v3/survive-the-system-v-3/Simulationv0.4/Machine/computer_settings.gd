class_name SettingsMachine
extends Machine
## A "machine" that opens the settings window (SettingsPanel) when used.
## Use key (through the PilotSystem) or Action key, while it is the outlined machine.
## Its label shows "Press <use> or <Action>" while you stand next to it.

## Optional: empty = found in the scene.
@export var settings_panel: SettingsPanel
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
	if settings_panel == null:
		settings_panel = _find(get_tree().root, func(n): return n is SettingsPanel)
	if player == null:
		player = _find(get_tree().root, func(n): return n is PlayerController)


# --- Called by the player controller ------------------------------------------------

## Use key near the machine: open the settings (never takes the carried item).
func interact(_agent_species, _agent_index: int, _held_species, _held_index: int) -> bool:
	_open_settings()
	return false


## Carrying something and pressing use: open the settings too, keep the item.
func feed(_sp, _j: int) -> bool:
	_open_settings()
	return false


func start() -> void:
	_open_settings()


func stop() -> void:
	_open_settings()


## Action key: the PilotSystem only sends it to agents, so the machine listens itself.
## _input (not _unhandled_input): the controller would consume the key first.
func _input(event: InputEvent) -> void:
	if player != null and player.target_machine == self \
			and InputMap.has_action("Action") and event.is_action_pressed("Action"):
		_open_settings()
		get_viewport().set_input_as_handled()


func _open_settings() -> void:
	if settings_panel == null:
		push_warning("SettingsMachine: no SettingsPanel in the scene")
		return
	settings_panel.open_panel()                # does nothing if already open


func set_highlight(on: bool) -> void:
	_ring.visible = on
	_highlighted = on
	_update_label()


## Text shown in the controller's status line when the player stands next to it.
func status_text() -> String:
	return machine_name


## Controller's status line: what the use key does here.
func use_label(_carrying: bool) -> String:
	return "settings"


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
