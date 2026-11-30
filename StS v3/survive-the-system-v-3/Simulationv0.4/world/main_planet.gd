extends SimulationManager

## One simulation tick per frame. Limit the frame rate in
## Project Settings > Application > Run > Max FPS (e.g. 60), so a fast PC doesn't
## run the simulation faster.
##
## Start of the scene:
##   host / solo  this scene was visited before: its world is restored (SceneMemory),
##                else a new one is generated. A loading screen shows the progress.
##                The player spawns once it's done (joining players too: NetSession).
##   client       the host's world is used: "Waiting for the host" until our agent shows up.

@export var player_spawn : Node3D
@export var show_loading_screen := true

var _loading: LoadingScreen = null


func init():
	world.init()
	alifemanager.init()
	running = true

	if show_loading_screen:
		_loading = LoadingScreen.new()
		add_child(_loading)
		alifemanager.generation_progress.connect(_loading.set_progress)

	# Client: no world of our own (the host sends it); wait for our agent
	if Network.is_client():
		DrawSimulation()
		is_ready = true
		simulation_ready.emit()
		if _loading != null:
			_loading.set_waiting("Waiting for the host...")
			playercontrol.control_started.connect(func(_sp, _i): _done_loading(), CONNECT_ONE_SHOT)
		return

	# Host / solo: a world we already visited comes back, else a new one.
	# (Started before is_ready: generation waits for ticks, which need the simulation running.)
	var path := get_tree().current_scene.scene_file_path
	DrawSimulation()
	if SceneMemory.has_world(path):
		alifemanager.restore_state(SceneMemory.worlds[path])
	else:
		alifemanager.init_default_species(world, alifemanager)   # runs over many frames
	total_time = 0
	is_ready = true
	simulation_ready.emit()
	if not alifemanager.world_generated:
		await alifemanager.generation_finished

	# The world is ready: our player
	var pos := player_spawn.global_position if player_spawn != null else Vector3.INF
	playercontrol.spawn_and_control("CATRONAUTE", pos)
	_done_loading()


func _done_loading() -> void:
	if _loading != null:
		_loading.finish()
		_loading = null
