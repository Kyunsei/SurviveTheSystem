extends ALIFE_VACUUM
class_name ALIFE_GOLD_VACUUM
## Gold vacuum: a bigger, longer, roomier vacuum. Everything works as ALIFE_VACUUM:
## only the settings change here.


func _init() -> void:
	super()
	species_name = "GOLD_VACUUM"
	sprite = preload("res://assets/assets kyun/gold_vacuum1.png")   # TODO: your vacuum sprite
	held_scene = preload("res://Simulationv0.4/Object/alifeitem_gold_vacuum.tscn")

	suck_range = 4.0
	suck_angle_deg = 60.0
	capacity = 500
	suck_power = 5                   # also saplings, still no grown trees / sheep
	max_per_suck = 50                 # slower: a few big things at a time
