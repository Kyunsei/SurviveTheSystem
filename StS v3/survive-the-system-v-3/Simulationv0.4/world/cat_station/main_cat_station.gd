extends SimulationManager
@export var start_pos :Node3D
## Where the cats appear when coming back to this scene (a Node3D inside the ship).
## Empty: start_pos.
@export var return_pos :Node3D


func init():
	world.init()
	alifemanager.init()
	running = true
	total_time = 0

	var bar := DeliveryBar.new()              # biomass delivered, top of the screen
	bar.goal = 200000.0
	add_child(bar)
	
	if Network.is_client():
		DrawSimulation()
		is_ready = true
		simulation_ready.emit()
		return                                # the host's world, and the host spawns us

	# Visited before: as it was left. Else: empty, ready at once.
	var scene := get_tree().current_scene
	var returning := SceneMemory.has_world(scene.scene_file_path)
	if returning:
		alifemanager.restore_state(SceneMemory.worlds[scene.scene_file_path])
	else:
		alifemanager.world_generated = true   # nothing to generate: players may join
		alifemanager.generation_finished.emit()
	DrawSimulation()                          # after the restore: sized for every agent
	is_ready = true
	simulation_ready.emit()
	# However the scene closes: kept for next time
	scene.tree_exiting.connect(SceneMemory.save_scene.bind(scene), CONNECT_ONE_SHOT)

	var at := start_pos
	if returning and return_pos != null:
		at = return_pos
	playercontrol.spawn_and_control("CATRONAUTE", at.global_position)
