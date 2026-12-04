extends Control
## End screen: shown after a cash out (every CashOutButton of the scene is connected by
## itself), or by calling call_screen().
##   victory    biomass delivered (DeliveryBar) reached its goal      (once per game)
##   game over  goal not reached, and the planet has no biomass left (players not counted)
##   otherwise  nothing is shown
## Replay: plays the planet's recording (ReplayRecorder), from any scene (it loads the
## planet if needed). Continue: hides the screen.
## Online: the host decides and shows it to everyone.

@export var gameover_screen : Control
@export var victory_screen : Control
## The planet counts as empty below this much biomass (a few specks never quite go).
@export var empty_below := 1.0

var _prev_mouse := Input.MOUSE_MODE_VISIBLE


func _ready() -> void:
	hide()
	# Every cash-out button of the scene: checked after each cash out
	_connect_buttons.call_deferred()


func _connect_buttons() -> void:
	for m in get_tree().get_nodes_in_group("machines"):
		if m is CashOutButton and not m.cashed_out.is_connected(_on_cashed_out):
			m.cashed_out.connect(_on_cashed_out)


func _on_cashed_out(_amount: float) -> void:
	call_screen()


## Checks the ending and shows the right screen (nothing if the game goes on).
## Host / solo decides; the clients get the same screen.
func call_screen() -> void:
	if _is_client():
		return
	var kind := choose_ending()
	if kind == "":
		return
	if kind == "victory":
		SceneMemory.victory_shown = true
	if multiplayer.has_multiplayer_peer() and not multiplayer.get_peers().is_empty():
		_net_show.rpc(kind)
	_show(kind)


## "victory", "gameover" or "" (the game goes on).
func choose_ending() -> String:
	if SceneMemory.delivered >= DeliveryBar.goal_value:
		return "" if SceneMemory.victory_shown else "victory"
	if _planet_empty():
		return "gameover"
	return ""


## Every planet that was played has (almost) no biomass left, players not counted.
func _planet_empty() -> bool:
	if SceneMemory.planet_left.is_empty():
		return false                             # no planet counted yet
	for path in SceneMemory.planet_left:
		if SceneMemory.planet_left[path] >= empty_below:
			return false
	return true


@rpc("authority", "call_remote", "reliable")
func _net_show(kind: String) -> void:
	_show(kind)


func _show(kind: String) -> void:
	if victory_screen != null:
		victory_screen.visible = kind == "victory"
	if gameover_screen != null:
		gameover_screen.visible = kind == "gameover"
	_prev_mouse = Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	var cam = _player_camera()
	if cam != null and cam.has_method("set_mouse_look"):
		cam.set_mouse_look(false)
	show()


func _on_replay_pressed() -> void:
	hide()
	if not ReplayRecorder.play_anywhere(get_tree()):
		print("EndScreen: nothing recorded to replay")


func _on_continue_pressed() -> void:
	hide()
	var pc := _player()
	if pc != null and pc.camera != null:
		pc.camera.set_mouse_look(pc.wants_mouse_look())
	else:
		Input.mouse_mode = _prev_mouse


func _is_client() -> bool:
	return multiplayer.has_multiplayer_peer() \
			and not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer) \
			and not multiplayer.is_server()


func _player() -> PlayerController:
	return _find_pc(get_tree().root)


func _player_camera():
	var pc := _player()
	return pc.camera if pc != null else null


func _find_pc(node: Node) -> PlayerController:
	if node is PlayerController:
		return node
	for c in node.get_children():
		var f := _find_pc(c)
		if f != null:
			return f
	return null
