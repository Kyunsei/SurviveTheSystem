extends ALIFE
class_name ALIFE_SPIKYFLOWER
## Spiky flower (inspired by the glowberry). 6 life cycles (sprite columns 0..5):
##   0 -> 3   grows on sunlight (faster than the glowberry, slower than grass), then WAITS
##   3        mature: waits for pollen. Another species coming close (pollinators, e.g. a
##            bugsheep or a cat) pollinates it -> 4
##   4        pollinated: after seed_delay (simulated seconds) -> 5
##   5        seeding: collects energy, makes a new flower around it (seed_cost), then once
##            it has regrow_energy more, goes back to 2 and grows to 3 again
## Spikes: from spike_min_stage, the spike_victims species (cat, bugsheep) within spike_radius
## lose spike_damage health every spike_interval seconds (armour counts), flash, may die.

const STAGE_MATURE := 3                      # waits for pollen
const STAGE_POLLINATED := 4
const STAGE_SEEDING := 5
const STAGE_REGROW := 2                      # back to this after seeding

## Where it may grow: its species' height grid (given by NavWorld), null = flat ground.
var height_grid: HeightGrid = null

#POLLINATION (set in _init)
var pollinators: Array[String] = []          # species that pollinate it (empty: any that moves)
var pollen_radius := 1.5                     # how close a pollinator must come
var pollen_check_every := 4                  # each flower checks once every N ticks (cost)
var seed_delay := 25.0                       # simulated seconds from pollinated (4) to seeding (5)
var seed_cost := 30.0                        # energy to make a new flower
var regrow_energy := 100.0                   # energy needed after seeding to go back to 2
var regrow_cost := 80.0                      # energy to grow from 2 back to 3 (ready again)

#SPIKES (set in _init)
var spike_victims: Array[String] = ["CATRONAUTE", "BUGSHEEP"]
var spike_radius := 1.2                      # world units around a flower
var spike_damage := 4.0                      # health per hit
var spike_interval := 0.5                    # real seconds between two hits on the SAME victim
var spike_push := 0.8                        # pushed this far away from the flower at each hit
var spike_min_stage := 0                     # 0: every life cycle pricks (raise to spare seedlings)

# Per flower
var stage_time := PackedFloat32Array()       # simulated seconds in the current stage
var seeded := PackedByteArray()              # 1: seeding (5) made its new flower, 2: regrowing after it

var _tick := 0                               # main thread: for pollen_check_every
var _spike_tick := false                     # this tick looks for victims (set on the main thread)
var _victim_ids := PackedInt32Array()        # victims' species ids (main thread, before the tick)
var _spikes_per_chunk: Array = []            # per chunk: [species id, index, flower, ...] touching
var _spike_ready := {}                       # Vector2i(species id, index) -> time it can be hit again


func _init() -> void:
	moves = false
	positions_static = true                  # never moves: field cells are cached
	species_name = "SPIKYFLOWER"
	hframes = 6                              # one column per life cycle
	vframes = 1
	sprite = preload("uid://datdfbetqxxvt")  #preload("res://Alife/Plant/spikyflower/spiky_grass_3.png")
	colour = Color(0.533, 0.464, 0.187, 1.0)

	#PHOTO
	photosynthesis_on = true
	photo_range = 1
	photo_layer_y = 0

	#LIFECYCLE/DUP
	duplication_range = 3                    # new flowers this far around
	init_size = 1.5
	sprite_scale = 2.0
	growth_rate = 0.0
	seed_energy = 5
	seed_biomass = 20
	max_energy = 200
	max_life_cycle = 5
	# Energy to reach the next stage (0 -> 1 -> 2 -> 3); the rest is driven by pollen
	growth_cost = [15, 25, 40, 0, 0, 0]      # (glowberry: 100, 100, 100, 1000)

	# Scent of the flowers waiting for pollen (stage 3 only): pollinators (the jelly bee) follow it
	add_field("ready", FieldSource.COUNT, 0.3, 0.97, true, STAGE_MATURE, STAGE_MATURE)


func _init_alife_par():
	super()
	stage_time = []
	seeded = []


func Build_New_Life(pos: Vector3, e: float = seed_energy, lc := 0, col := Color(0.159, 0.555, 0.215, 1.0)):
	var i: int = free_indices[free_indices.size() - 1] if free_indices.size() > 0 else entity_count
	var before := active_entity_count
	super(pos, e, lc, col)
	if active_entity_count == before:
		return
	if i >= stage_time.size():
		stage_time.resize(i + 1)
		seeded.resize(i + 1)
	stage_time[i] = 0.0
	seeded[i] = 0


func run_chunk_simulation(start: int, end: int, local_id: int, delta: float, dt: float, sim_speed: float) -> void:
	var local_pending_spawn_id := PackedInt32Array()
	var local_pending_remove_id := PackedInt32Array()
	if alifemanager.global_species_offset.size() < alifemanager.species_array.size() + 1:
		spawn_per_chunk[local_id] = local_pending_spawn_id
		remove_per_chunk[local_id] = local_pending_remove_id
		return                                 # no grid yet (first tick)

	# Read-only this tick: local copies are safe (arrays others write: through the member)
	var active := active_alife_array
	var sun_id := current_sungrid_id
	var sun_stamp := world.SUN_stamp
	var sun_grid := world.SUN_GRID
	var sun_W: int = world.SUN_GRID_W
	var costs := growth_cost

	var step := dt * sim_speed
	var photo_rate := 1.0
	var opt := float(photo_optimal_value)
	var inv_2w2: float = 1.0 / (2.0 * photo_optimal_width * photo_optimal_width)
	var decay := 0.1 * step
	var upkeep := 0.3 * step
	var e_max := float(max_energy) * sim_speed

	# Who can pollinate: the listed species, else every other species that moves
	var pol_ids := PackedInt32Array()
	for sp in alifemanager.species_array:
		if sp == self:
			continue
		if (pollinators.is_empty() and sp.moves) or sp.species_name in pollinators:
			pol_ids.append(sp.species_id)
	var r2 := pollen_radius * pollen_radius
	var check := maxi(pollen_check_every, 1)

	# Spikes: this tick, grown flowers look for the nearest victim of each species
	var spiking := _spike_tick
	var victims := _victim_ids
	var offs: PackedInt32Array = alifemanager.global_species_offset
	var s2 := spike_radius * spike_radius
	var pricked := PackedInt32Array()

	for i in range(start, end):
		if active[i] != 1:
			continue                               # free slot (or carried / flying)
		if alive_array[i] == 0:
			var b: float = current_biomass[i] - decay
			current_biomass[i] = b
			if b < 0.0:
				local_pending_remove_id.append(i)
			continue

		var e: float = current_energy_array[i]

		#--------EAT: photosynthesis (as the glowberry)
		if e < e_max:
			var sc := sun_id[i]
			var up := sc + sun_W                   # needs a layer above
			var x: float = sun_grid[up] / maxf(sun_stamp[up] + 1.0, photo_rate) - opt
			e += photo_rate * exp(-x * x * inv_2w2) / maxf(sun_stamp[sc], photo_rate) * step

		var life := current_life_state[i]
		#--------Stages
		if life < STAGE_MATURE:
			# Growing: pays each stage's cost
			var cost: float = costs[life]
			if life == STAGE_REGROW and seeded[i] == 2:
				cost = regrow_cost               # regrowing after seeding: slower than the first time
			if e >= cost * 1.2:
				e -= cost
				current_size[i] += growth_rate
				current_biomass[i] += cost / 10.0
				current_life_state[i] = life + 1
				stage_time[i] = 0.0
				if life + 1 == STAGE_MATURE:
					seeded[i] = 0
		elif life == STAGE_MATURE:
			# Waiting for pollen: a pollinator close by (checked once every few ticks)
			if (i + _tick) % check == 0 and _pollinated(position_array[i], pol_ids, r2):
				current_life_state[i] = STAGE_POLLINATED
				stage_time[i] = 0.0
		elif life == STAGE_POLLINATED:
			stage_time[i] += step
			if stage_time[i] >= seed_delay:
				current_life_state[i] = STAGE_SEEDING
				stage_time[i] = 0.0
				seeded[i] = 0
		elif life == STAGE_SEEDING:
			if seeded[i] == 0:
				if e >= seed_cost * 1.2:
					e -= seed_cost
					local_pending_spawn_id.append(i)   # a new flower around (Build_and_remove_pendings)
					seeded[i] = 1
			elif e >= regrow_energy:
				e -= regrow_energy * 0.5
				current_life_state[i] = STAGE_REGROW    # back to growing, toward mature again
				seeded[i] = 2                          # 2: regrowing (costs regrow_cost)
				stage_time[i] = 0.0

		#--------Spikes: the nearest victim of each species close enough (grid valid here)
		if spiking and current_life_state[i] >= spike_min_stage:
			var p := position_array[i]
			for vid in victims:
				var f: Vector4 = find_nearest(p, -1, vid, 1)
				if f.w >= 0.0 and Vector3(f.x, f.y, f.z).length_squared() <= s2:
					pricked.append(vid)
					pricked.append(int(f.w) - offs[vid])
					pricked.append(i)                  # the flower: the victim is pushed away from it

		#--------maintain cost, starving (energy 0 costs health), death
		e -= upkeep
		e = starve(i, e, step)
		current_energy_array[i] = e

	spawn_per_chunk[local_id] = local_pending_spawn_id
	remove_per_chunk[local_id] = local_pending_remove_id
	if local_id < _spikes_per_chunk.size():
		_spikes_per_chunk[local_id] = pricked


## A pollinator within the radius of p? (contact grid, read-only: safe in the chunk tick)
func _pollinated(p: Vector3, pol_ids: PackedInt32Array, r2: float) -> bool:
	for sid in pol_ids:
		var f: Vector4 = find_nearest(p, -1, sid, 1)
		if f.w >= 0.0 and Vector3(f.x, f.y, f.z).length_squared() <= r2:
			return true
	return false


## Only seedlings can be picked up; grown flowers stay planted.
func can_be_carried(i: int) -> bool:
	return true


# --- Spikes (main thread, between ticks) ------------------------------------------------

## Spawns / removes as every species, then the spikes: each victim close to a grown flower
## is pricked. Done here (main thread, arrays free): it changes other species' health.
func Build_and_remove_pendings():
	super()
	_tick += 1
	# 1) Every tick: each victim touching a flower is pricked, at most once per spike_interval
	#    (its own cooldown), and pushed away from that flower
	var now := Time.get_ticks_msec() / 1000.0
	if _spike_tick:
		var done := {}
		for list in _spikes_per_chunk:
			if not (list is PackedInt32Array):
				continue
			for n in range(0, list.size() - 2, 3):
				var key := Vector2i(list[n], list[n + 1])
				if done.has(key):
					continue                           # one flower per victim per tick
				done[key] = true
				var vsp = alifemanager.species_array[key.x] if key.x < alifemanager.species_array.size() else null
				var j := key.y
				if vsp == null or j < 0 or j >= vsp.entity_count:
					continue
				if vsp.active_alife_array[j] != AlifeManager.ACTIVE or vsp.alive_array[j] == 0:
					continue
				if now < _spike_ready.get(key, 0.0):
					continue                           # hit a moment ago
				_spike_ready[key] = now + spike_interval
				_prick(vsp, j, list[n + 2])
		if _spike_ready.size() > 512:              # forget old cooldowns
			for k in _spike_ready.keys():
				if _spike_ready[k] < now:
					_spike_ready.erase(k)
	# 2) The next tick looks for victims too (every tick, as long as there are some)
	_victim_ids = PackedInt32Array()
	if active_entity_count > 0:
		for name in spike_victims:
			var vsp = alifemanager.codex.species.get(name)
			if vsp != null and vsp.active_entity_count > 0:
				_victim_ids.append(vsp.species_id)
	_spike_tick = not _victim_ids.is_empty()
	# One slot per chunk, cleared (the chunks fill them in during the tick)
	_spikes_per_chunk.resize(spawn_per_chunk.size())
	_spikes_per_chunk.fill(null)


## One prick by flower k: pushed away from it (armour or not), health lost (armour counts),
## the hit flash and sound, death at 0.
func _prick(vsp, j: int, k: int) -> void:
	_push_away(vsp, j, k)
	var taken := spike_damage
	if "damage_reduction" in vsp:
		taken = maxf(spike_damage - vsp.damage_reduction, 0.0)
	if taken <= 0.0:
		vsp.shake(j)                           # armour: no damage, it just shakes
		return
	var before: float = vsp.current_health[j]
	vsp.current_health[j] = maxf(before - taken, 0.0)
	DamageEffects.hit(vsp, j, before - vsp.current_health[j])
	# The victim's "hurt" sound (the flower's own "hurt" if the victim has none); sent online
	SoundManager.play("hurt", [vsp, self], vsp.position_array[j])
	if vsp.current_health[j] <= 0.0:
		vsp.alive_array[j] = 0


## Victim j of vsp pushed spike_push away from flower k (on its height grid if it has one:
## walls stop the push).
func _push_away(vsp, j: int, k: int) -> void:
	if spike_push <= 0.0 or k < 0 or k >= entity_count:
		return
	var p: Vector3 = vsp.position_array[j]
	var d: Vector3 = p - position_array[k]
	var ws: Vector3 = world.size
	if world.border_type_x == world.Border.WRAP: d.x -= ws.x * roundf(d.x / ws.x)
	if world.border_type_z == world.Border.WRAP: d.z -= ws.z * roundf(d.z / ws.z)
	d.y = 0.0
	if d.length_squared() < 1e-6:
		d = Vector3(randf_range(-1, 1), 0.0, randf_range(-1, 1))   # right on it: any way out
	var q: Vector3 = p + d.normalized() * spike_push
	var hg = vsp.get("height_grid")
	if hg != null and "floor_y" in vsp and j < vsp.floor_y.size():
		var r: Vector3 = hg.move(p, q, vsp.floor_y[j])
		q = Vector3(r.x, maxf(p.y, r.y), r.z)
		vsp.floor_y[j] = r.y
	vsp.position_array[j] = alifemanager.keep_in_world(q)
	vsp.mark_moved(j)
