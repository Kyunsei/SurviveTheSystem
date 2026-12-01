extends Control


# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	pass # Replace with function body.


# Called every frame. 'delta' is the elapsed time since the previous frame.
func _process(delta: float) -> void:
	pass


func _on_challenges_pressed() -> void:
	pass # Replace with function body.


func _on_survival_pressed() -> void:
	get_tree().change_scene_to_file("res://Simulationv0.4/world/survival/main_survival.tscn")


func _on_incremental_pressed() -> void:
	var path := SceneMemory.continue_path()
	if path == "":
		path = "res://Simulationv0.4/world/cat_station/main_cat_station.tscn"   # new game
	Network.change_scene(path)

func _on_return_pressed() -> void:
	get_tree().change_scene_to_file("res://Menus/Network/client_menu.tscn")



func _on_creative_pressed() -> void:
	get_tree().change_scene_to_file("res://Simulationv0.4/world/Creative/new_simulation_manager.tscn")
