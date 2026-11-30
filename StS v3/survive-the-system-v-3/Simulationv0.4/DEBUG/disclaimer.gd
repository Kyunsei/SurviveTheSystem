extends ColorRect
## Screen shown to the local player at start (e.g. a tutorial), closed with its button.
## While it's open the mouse stays visible: the camera's mouse look is turned off (it would
## capture the mouse again), and every frame anything that grabbed it is undone.

## The player above this screen (found by itself: the first parent with a camera, e.g. the
## PlayerController), wherever the screen is put (inside a CanvasLayer or not). May be null.
var player: Node = null

## Scenes whose screen was already shown (static: kept across scene changes).
static var _shown := {}


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS       # works even if the game is paused
	player = _find_player()
	add_to_group("blocks_player_input")           # keys don't move the player while it has focus
	var path := get_tree().current_scene.scene_file_path if get_tree().current_scene else ""
	if is_multiplayer_authority() and not _shown.has(path):
		_shown[path] = true
		show()
		_free_cursor()
	else:
		hide()



func _process(_delta: float) -> void:
	# Open: nothing may capture the mouse
	if visible and Input.mouse_mode != Input.MOUSE_MODE_VISIBLE:
		_free_cursor()


func _on_button_pressed() -> void:
	if not is_multiplayer_authority():
		return
	hide()
	_restore_mouse()


## Visible cursor, and the camera stops turning with the mouse.
func _free_cursor() -> void:
	var cam := _camera()
	if cam != null and cam.has_method("set_mouse_look"):
		cam.set_mouse_look(false)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


## Back to what the current control mode wants (mouse look in modes 2 and 3).
func _restore_mouse() -> void:
	var cam := _camera()
	if cam != null and cam.has_method("set_mouse_look"):
		var look := true
		if player != null and player.has_method("wants_mouse_look"):
			look = player.wants_mouse_look()
		cam.set_mouse_look(look)
	else:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _camera() -> Node:
	if player != null and player.camera != null:
		return player.camera
	return get_viewport().get_camera_3d()


## First parent that has a `camera` (the PlayerController), or null.
func _find_player() -> Node:
	var n := get_parent()
	while n != null:
		if "camera" in n:
			return n
		n = n.get_parent()
	return null
