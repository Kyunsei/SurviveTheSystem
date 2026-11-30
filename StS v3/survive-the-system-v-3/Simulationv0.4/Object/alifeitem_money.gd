extends ALIFE_ITEM
class_name ALIFE_MONEY
## Money on the ground: dropped where a played character died, holding all its credits.
## Picking it up (pick_up key) adds its amount to the wallet of whoever picks it up
## (PlayerController does it on the host), and it disappears.
## Add it to ALIFE_CODEX's species list, and "MONEY" to NavWorld's species_names (floor).

var amount := PackedFloat32Array()             # credits held by each coin


func _init() -> void:
	super()
	species_name = "MONEY"
	sprite =preload("uid://elg0p52jee1r") #preload("res://.../coin.png")    # TODO: your coin sprite
	colour = Color(1.0, 0.85, 0.25, 1.0)
	init_size = 1
	sprite_scale = 4
	edible = false
	usable = false
	sounds = {}                                # e.g. {"pickup": preload("res://sfx/coins.ogg")}


func _init_alife_par():
	super()
	amount = []


func Build_New_Life(pos: Vector3, e: float = seed_energy, lc := 0, col := Color(1, 1, 1, 1)):
	var i: int = free_indices[free_indices.size() - 1] if free_indices.size() > 0 else entity_count
	var before := active_entity_count
	super(pos, e, lc, col)
	if active_entity_count == before:
		return
	if i >= amount.size():
		amount.resize(i + 1)
	amount[i] = 0.0


## Credits in coin i (the PlayerController reads it on pick up).
func collect_amount(i: int) -> float:
	return amount[i] if i < amount.size() else 0.0


## A sum split into coins worth at most max_value each (the last one: the rest, never an
## empty coin). max_value <= 0: one coin with everything.
static func split(total: float, max_value: float) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	if max_value <= 0.0:
		out.append(total)
		return out
	var left := total
	while left > 0.0001:
		var v := minf(max_value, left)
		out.append(v)
		left -= v
	return out


## Drops `total` as coins (at most max_value each) scattered in a disc around center, each
## on the floor there. Main thread, species arrays free (AlifeManager.when_free).
## Returns the new coins' indices.
func drop_coins(center: Vector3, total: float, max_value: float, radius := 1.0) -> Array[int]:
	var made: Array[int] = []
	var values := split(total, max_value)
	var n := values.size()
	var disc := radius * maxf(1.0, sqrt(n / 6.0)) if n > 1 else 0.0   # wider for many coins
	var start := randf() * TAU
	for k in n:
		# Golden-angle spiral: the disc evenly filled, a bit random
		var a := start + k * 2.39996 + randf_range(-0.2, 0.2)
		var r := disc * sqrt((k + 0.5) / n)
		var at: Vector3 = alifemanager.keep_in_world(center + Vector3(cos(a) * r, 0.0, sin(a) * r))
		var fl := floor_under(at + Vector3.UP)
		if not is_nan(fl):
			at.y = fl
		var j: int = free_indices[free_indices.size() - 1] if free_indices.size() > 0 else entity_count
		var before := active_entity_count
		Build_New_Life(at, seed_energy)
		if active_entity_count == before:
			push_warning("MONEY: world full, %d credits lost" % roundi(total - _sum(values, k)))
			break
		set_amount(j, values[k])
		made.append(j)
	return made


static func _sum(values: PackedFloat32Array, upto: int) -> float:
	var s := 0.0
	for k in upto:
		s += values[k]
	return s


func set_amount(i: int, value: float) -> void:
	if i >= amount.size():
		amount.resize(i + 1)
	amount[i] = value
