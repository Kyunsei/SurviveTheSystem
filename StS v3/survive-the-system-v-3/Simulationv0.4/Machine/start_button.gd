extends Machine
## Travel machine: Action near it loads next_scene (through Network when online, so
## everyone goes together). No energy, never runs.
## Follows the view like every machine (inside a ship with follow_view: same setting).

@export var next_scene: PackedScene
## Shown above it while you stand next to it. %s = the Action key.
@export var prompt_text := "Press %s to travel"

var _leaving := false                        # already changing scene: ignore more presses
var _highlighted := false


func _ready() -> void:
	_inherit_follow_view()                   # inside the ship: its follow_view setting
	add_to_group("machines")
	_build_ring()
	_build_label()
	_update_label()


# --- Called by the player controller ------------------------------------------------

## Action key near it: off to the next scene.
func interact(_agent_species, _agent_index: int, _held_species, _held_index: int) -> bool:
	if next_scene == null or _leaving:
		return false
	_leaving = true
	var net := get_node_or_null("/root/Network")
	if net != null:
		net.change_scene(next_scene.resource_path)
	else:
		get_tree().change_scene_to_packed.call_deferred(next_scene)
	return false                             # never takes the carried item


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


## Controller's status line when the player stands next to it.
func status_text() -> String:
	return "%s   ·   to %s" % [machine_name, _destination()]


## Controller's status line: what the Action key does here.
func use_label(_carrying: bool) -> String:
	return "travel"


func _update_label() -> void:
	if _label == null:
		return
	_label.text = machine_name
	if _highlighted:
		_label.text += "\n" + prompt_text % _key("Action")


## The next scene's file name, e.g. "level_2".
func _destination() -> String:
	return next_scene.resource_path.get_file().get_basename() if next_scene != null else "?"


func _key(action: String) -> String:
	if not InputMap.has_action(action):
		return action
	var e := ConfigurationSettings.get_event(action, ConfigurationSettings.Slot.KEYBOARD_MOUSE)
	if e == null:
		e = ConfigurationSettings.get_event(action, ConfigurationSettings.Slot.CONTROLLER)
	return ConfigurationSettings.event_to_text(e)


# --- Running: nothing (no energy), only follows the view ----------------------------

func _process(_delta: float) -> void:
	if follow_view:
		_follow_view()
