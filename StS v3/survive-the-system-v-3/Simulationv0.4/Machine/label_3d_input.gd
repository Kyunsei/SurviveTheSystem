class_name KeyHintLabel
extends Label3D
## A Label3D that shows the CURRENT key of Input Map actions (updates after a remap).
##
## Write action names in braces, they become the bound key:
##   template = "Press {Action} to talk"        ->  "Press E to talk"
##   template = "{use} use   ·   {jump} jump"   ->  "R use   ·   Space jump"
##
## hint_lines: one line per action, "action = what it does", e.g.
##   jump = jump        ->  "Space  jump"
##   throw = hold to throw
## With only_available, a line is hidden when the agent you control can't do that
## action (its species' control_actions). When you control nothing, all are shown.
##
## show_distance > 0: only visible when your agent (or the camera) is that close.

@export_multiline var template := "Press {Action} to interact"
@export var hint_lines: PackedStringArray = []
## Hide the hint_lines your current agent can't do.
@export var only_available := true
## 0 = always visible. Else: only within this distance of your agent / the camera.
@export var show_distance := 0.0
## Seconds between two updates of the text (keys rarely change).
@export var refresh_time := 0.25
## Optional: empty = found in the scene.
@export var player: PlayerController

var _timer := 0.0
var _token := RegEx.new()


func _ready() -> void:
	_token.compile("\\{([A-Za-z0-9_]+)\\}")
	if player == null:
		player = _find(get_tree().root, func(n): return n is PlayerController)
	_refresh()


func _process(delta: float) -> void:
	_timer -= delta
	if _timer > 0.0:
		return
	_timer = refresh_time
	_refresh()


func _refresh() -> void:
	if show_distance > 0.0 and not _near():
		visible = false
		return
	var lines := PackedStringArray()
	if template != "":
		lines.append(_fill(template))
	for h in hint_lines:
		var parts := h.split("=", true, 1)
		var action := parts[0].strip_edges()
		var what := parts[1].strip_edges() if parts.size() > 1 else action
		if action == "" or (only_available and not _available(action)):
			continue
		lines.append("%s  %s" % [_key(action), _fill(what)])
	text = "\n".join(lines)
	visible = text != ""


## "{action}" -> the key bound to it (unknown action names stay as they are).
func _fill(s: String) -> String:
	var out := s
	for m in _token.search_all(s):
		var action := m.get_string(1)
		if InputMap.has_action(action):
			out = out.replace(m.get_string(), _key(action))
	return out


## Can the agent we control do this action? (Actions that aren't agent actions: yes.)
func _available(action: String) -> bool:
	if not InputMap.has_action(action):
		return false
	if player == null or not player.has_control():
		return true
	for b in PlayerInput.ACTIONS:
		if PlayerInput.ACTIONS[b] == action:
			return player._control_actions() & b != 0
	return true                                # views, release... always possible


## Our agent (or the camera, when we control nothing) is within show_distance.
func _near() -> bool:
	var from: Vector3
	if player != null and player.is_controlling() and player.alifemanager != null:
		from = player.alifemanager.visual_position(player.controlled_species, player.controlled_index)
	else:
		var cam := get_viewport().get_camera_3d()
		if cam == null:
			return false
		from = cam.global_position
	var here := WorldWrap.nearest_image(global_position, from)   # across the world's border
	var d := here - from
	d.y = 0.0
	return d.length() <= show_distance


func _key(action: String) -> String:
	if not InputMap.has_action(action):
		return action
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
