extends Machine
## Teleporter: Action near it sends your agent to the destination (on the floor there).
## No energy, never runs. Follows the view like every machine.
##
## Destination: tp_target (a Marker3D, e.g. inside the ship: its real place is used, not
## where it's drawn), else tp_pos (world position).

## Optional: a node where you arrive (better than tp_pos: move it in the editor).
@export var tp_target: Node3D
## Where you arrive when there's no tp_target (world position, the simulation's).
@export var tp_pos: Vector3
## Old behaviour: also set the species' ground_y to new_ground. Careful: ground_y belongs
## to the whole SPECIES (every agent of it, AI and other players), not to your agent.
@export var change_species_ground := false
@export var new_ground: float
## Optional: a node with a toggle() method, called on each teleport (e.g. a walk area).
@export var walkarea: Node3D
## Shown above it while you stand next to it. %s = the Action key.
@export var prompt_text := "Press %s to teleport"

var _highlighted := false


# --- Called by the player controller ------------------------------------------------

## Action key near it: your agent goes to the destination. Runs between two ticks
## (PilotSystem), so the species arrays are free to change.
func interact(agent_species, agent_index: int, _held_species, _held_index: int) -> bool:
	var sp = agent_species
	var i := agent_index
	var am: AlifeManager = sp.alifemanager
	var at := am.keep_in_world(_destination())

	# On the floor there (the agent's height grid: deck, platform, ground)
	var fl: float = sp.floor_under(at + Vector3(0.0, 1.0, 0.0))
	if not is_nan(fl):
		at.y = fl
	sp.position_array[i] = at
	if "floor_y" in sp and i < sp.floor_y.size():
		sp.floor_y[i] = at.y                     # walks from this floor now, not the old one
	sp.current_velocity[i] = Vector3.ZERO
	if "new_velocity" in sp and i < sp.new_velocity.size():
		sp.new_velocity[i] = Vector3.ZERO
	var pl = sp.get_pilot(i) if "pilot_id" in sp and sp.pilot_id[i] >= 0 else null
	if pl != null:
		pl.vy = 0.0                              # no fall / jump carried over
		pl.dash_left = 0.0
	if sp.has_method("mark_moved"):
		sp.mark_moved(i)

	if change_species_ground:
		sp.ground_y = new_ground
	if walkarea != null and walkarea.has_method("toggle"):
		walkarea.toggle()

	var snd := get_node_or_null("/root/SoundManager")
	if snd != null:
		snd.play_agent("teleport", [sp], sp, i)  # add "teleport" to a species' sounds
	return false                                 # never takes the carried item


## Where you arrive: tp_target's real place (not where it's drawn), else tp_pos.
func _destination() -> Vector3:
	if tp_target == null:
		return tp_pos
	var p := tp_target.get_parent()
	if p != null and "_base_xf" in p and p._base_xf.has(tp_target):
		return (p.global_transform * p._base_xf[tp_target]).origin   # moved by the view
	return tp_target.global_position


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
	return machine_name


## Controller's status line: what the Action key does here.
func use_label(_carrying: bool) -> String:
	return "teleport"


func _update_label() -> void:
	if _label == null:
		return
	_label.text = machine_name
	if _highlighted:
		_label.text += "\n" + prompt_text % _key("Action")
	_label.modulate = Color(0.6, 0.9, 1.0)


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
