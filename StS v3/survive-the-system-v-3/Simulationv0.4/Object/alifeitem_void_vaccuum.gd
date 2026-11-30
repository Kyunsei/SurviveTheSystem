extends ALIFE_VACUUM
class_name ALIFE_VOID_VACUUM
## Mega vacuum: takes anything, grown trees included. Everything works as ALIFE_VACUUM:
## only the settings change here. Add it to the codex (and the shop) like the others.


func _init() -> void:
	super()
	species_name = "VOID_VACUUM"
	sprite = preload("res://assets/assets kyun/gold_vacuum1.png")   # TODO: its own sprite
	held_scene = preload("res://Simulationv0.4/Object/alifeitem_gold_vacuum.tscn")   # TODO: its own model
	colour = Color(0.8, 0.3, 0.3, 1.0)

	suck_range = 6.0
	suck_angle_deg = 50.0
	capacity = -1                    # endless tank
	suck_power = -1                  # any size: grown trees, sheep, crabs...
	only_carriable = false           # even what can't be picked up
	max_per_suck = 50                 # slower: a few big things at a time
	suck_interval = 0.3
