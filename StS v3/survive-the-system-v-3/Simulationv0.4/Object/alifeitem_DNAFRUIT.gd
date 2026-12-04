extends ALIFE
class_name ALIFE_DNA_FRUIT
## DNA fruit: an item that gives one DNA boost (DnaBoosts) to whoever eats it.
## Bought at the shop once its DNA is discovered (DnaMachine): the shop's catalog key is
## "DNA_FRUIT:<boost id>" (the shop adds them itself: Shop.sell_dna_fruits).
## Eaten twice (or a boost you already have): "Boost already acquired".
## Add it to the codex like the other species.

## Which boost each fruit gives (DnaBoosts ids).
var boost := PackedInt32Array()


func _init() -> void:
	species_name = "DNA_FRUIT"
	photosynthesis_on = false
	init_size = 1.0                  # carry class 1: any cat can pick it up
	sprite = preload("res://assets/assets kyun/mango1.png")   # <- your sprite here
	colour = Color(0.6, 1.0, 0.6, 1.0)
	seed_energy = 0.0
	seed_biomass = 10.0


func _init_alife_par():
	super()
	boost = []


func Build_New_Life(pos: Vector3, e: float = seed_energy, lc := 0, col := Color(0.6, 1.0, 0.6, 1.0)):
	var i: int = free_indices[free_indices.size() - 1] if free_indices.size() > 0 else entity_count
	var before := active_entity_count
	super(pos, e, lc, col)
	if active_entity_count == before:
		return
	if i >= boost.size():
		boost.resize(i + 1)
	boost[i] = DnaBoosts.NONE


## The shop sets the boost after buying ("DNA_FRUIT:3" -> 3), and its colour.
func set_amount(j: int, v: float) -> void:
	if j >= boost.size():
		boost.resize(j + 1)
	boost[j] = int(v)
	set_agent_color(j, DnaBoosts.COLORS.get(boost[j], colour))


## Eater (species sp, agent i) eats fruit j: its boost, and a message on its player's screen.
func on_eaten(j: int, sp, i: int) -> void:
	var id: int = boost[j] if j < boost.size() else DnaBoosts.NONE
	var msg := DnaBoosts.give(sp, i, id)
	var peer := 0
	if "pilot_id" in sp and i < sp.pilot_id.size() and sp.pilot_id[i] >= 0:
		var pl = sp.get_pilot(i)
		if pl != null:
			peer = pl.peer_id
	if peer != 0:
		Network.toast(peer, msg)                   # only a player gets a message
	print("%s #%d ate a DNA fruit: %s" % [sp.species_name, i, msg])


func can_be_eaten(_j: int) -> bool:
	return true


## Items don't live: nothing to simulate.
func run_chunk_simulation(start: int, end: int, local_id: int, delta: float, dt: float, sim_speed: float) -> void:
	spawn_per_chunk[local_id] = PackedInt32Array()
	remove_per_chunk[local_id] = PackedInt32Array()
