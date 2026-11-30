extends ALIFE
class_name ALIFE_JELLYBEE
## Jelly bee: a flying pollinator. It doesn't grow (one life cycle).
##   - floats fly_height above the floor (bobbing), on the height grid if NavWorld gives one
##   - follows the "ready" scent of the spiky flowers waiting for pollen (stage 3, see
##     ALIFE_SPIKYFLOWER), else wanders
##   - next to a ready flower: eats some of it (bite biomass moves from the flower to the bee,
##     and gives it energy) and pollinates it (the flower goes to 4)
##   - rests (full_time) after a meal, then looks again; lays a new bee with enough energy
## Spikes don't hurt it (not in the flower's spike_victims).

## Where it may fly over: its species' height grid (given by NavWorld), null = flat ground.
var height_grid: HeightGrid = null

#FLIGHT (set in _init)
var fly_height := 2.5                        # above the floor
var bob_height := 0.4                        # up and down while floating
var bob_speed := 2.0                         # bobs per second (x 2 pi)
var lift := 4.0                              # how fast it gets back to its height
var cruise_speed := 4.0                      # flying speed (world units / s)
var turn_rate := 3.0                         # how fast it changes direction
var wander_turn := 1.5                       # random turning while wandering

#FOOD (set in _init)
var flower_species := "SPIKYFLOWER"
var ready_field := "ready"                   # the flower's scent of ready flowers
var see_rings := 2                           # contact cells searched for a flower
var eat_radius := 1.2                        # how close it must be to eat
var bite := 5.0                              # biomass taken from the flower
var energy_per_biomass := 4.0                # energy gained per biomass eaten
var full_time := 6.0                         # simulated seconds resting after a meal
var upkeep := 0.5                            # energy lost per simulated second
var breed_energy := 120.0                    # lays a new bee at this energy (0: never)

#TINT: each bee gets a random colour (hue at random, these saturation / brightness ranges)
var tint_saturation := Vector2(0.3, 0.8)
var tint_value := Vector2(0.85, 1.0)

# Per bee
var full := PackedFloat32Array()             # time left resting after a meal
var _eats_per_chunk: Array = []              # per chunk: [bee, flower, ...] meals found


func _init() -> void:
	moves = true
	species_name = "JELLYBEE"
	sprite = preload("uid://cnpb7vqhqwrrw")#preload("res://Alife/animal/jellybee/jellybee.png")   # your sprite here
	hframes = 2
	vframes = 2
	colour = Color(0.95, 0.75, 0.25, 1.0)
	init_size = 1.0
	photosynthesis_on = false

	#LIFECYCLE: no growth
	max_life_cycle = 0
	growth_cost = [0]
	growth_rate = 0.0
	duplication_range = 2
	seed_energy = 50
	seed_biomass = 5
	max_energy = 200
	max_speed = 8.0
	max_force = 6.0

	spawn_on_floor = false                   # it flies: born where its parent is


func _init_alife_par():
	super()
	full = []


func Build_New_Life(pos: Vector3, e: float = seed_energy, lc := 0, col := Color(0.159, 0.555, 0.215, 1.0)):
	var i: int = free_indices[free_indices.size() - 1] if free_indices.size() > 0 else entity_count
	var before := active_entity_count
	super(pos, e, lc, col)
	if active_entity_count == before:
		return
	if i >= full.size():
		full.resize(i + 1)
	full[i] = 0.0
	# Random tint (multiplies the sprite's colours in the shader)
	var tint := Color.from_hsv(randf(), randf_range(tint_saturation.x, tint_saturation.y),
			randf_range(tint_value.x, tint_value.y))
	current_color[i] = tint
	set_agent_color(i, tint)


## Bees can't be picked up.
func can_be_carried(_i: int) -> bool:
	return false


func run_chunk_simulation(start: int, end: int, local_id: int, delta: float, dt: float, sim_speed: float) -> void:
	var local_pending_spawn_id := PackedInt32Array()
	var local_pending_remove_id := PackedInt32Array()
	var meals := PackedInt32Array()
	var am := alifemanager
	if am.global_species_offset.size() < am.species_array.size() + 1:
		spawn_per_chunk[local_id] = local_pending_spawn_id
		remove_per_chunk[local_id] = local_pending_remove_id
		return                                 # no grid yet (first tick)

	var step := dt * sim_speed
	var world_size: Vector3 = world.size
	var wrap_x: bool = world.border_type_x == world.Border.WRAP
	var wrap_y: bool = world.border_type_y == world.Border.WRAP
	var wrap_z: bool = world.border_type_z == world.Border.WRAP
	var now := Time.get_ticks_msec() / 1000.0

	# The flowers: their species, their scent of ready ones
	var fsp = am.codex.species.get(flower_species)
	var fsid: int = fsp.species_id if fsp != null else -1
	var fid: int = fsp.field_id(ready_field) if fsp != null else -1
	var flo: int = am.global_species_offset[fsid] if fsid >= 0 else 0
	var e2 := eat_radius * eat_radius

	for i in range(start, end):
		if active_alife_array[i] != 1:
			continue
		if alive_array[i] == 0:
			# Dead: falls, fades, then freed
			var dp := position_array[i]
			var dfl := floor_under(dp)
			if is_nan(dfl): dfl = ground_y
			position_array[i] = Vector3(dp.x, maxf(dp.y - 3.0 * delta, dfl), dp.z)
			current_biomass[i] -= 0.2 * step
			if current_biomass[i] < 0.0:
				local_pending_remove_id.append(i)
			continue

		var p := position_array[i]
		var v := current_velocity[i]
		var e: float = current_energy_array[i]

		#--------LOOK FOR A READY FLOWER
		var dir := Vector3.ZERO                  # where it wants to fly (flat)
		if full[i] > 0.0:
			full[i] -= step                      # resting after a meal: just wanders
		elif fsid >= 0:
			var f: Vector4 = find_nearest(p, -1, fsid, see_rings)
			var k := int(f.w) - flo
			if f.w >= 0.0 and k >= 0 and k < fsp.entity_count \
					and fsp.alive_array[k] != 0 \
					and fsp.current_life_state[k] == ALIFE_SPIKYFLOWER.STAGE_MATURE:
				var to := Vector3(f.x, 0.0, f.z)  # flat distance: it flies above the flower
				if to.length_squared() <= e2:
					meals.append(i)
					meals.append(k)               # eaten on the main thread
				else:
					dir = to.normalized()
			elif fid >= 0:
				var g: Vector3 = fsp.field_gradient(fid, field_cell(p))
				g.y = 0.0
				if g.length_squared() > 1e-6:
					dir = g.normalized()          # follows the scent of ready flowers

		#--------VELOCITY: toward the flower / scent, else wanders
		var flat := Vector3(v.x, 0.0, v.z)
		if dir == Vector3.ZERO:
			var h := flat.normalized() if flat.length_squared() > 1e-6 \
					else Vector3(randf_range(-1, 1), 0.0, randf_range(-1, 1)).normalized()
			dir = h.rotated(Vector3.UP, randf_range(-wander_turn, wander_turn) * delta)
		var want := dir * cruise_speed
		flat = flat.lerp(want, minf(turn_rate * delta, 1.0))   # turns smoothly toward it

		# Floating: a spring back to fly_height above the floor, with a bob
		var fl := floor_under(p)
		if is_nan(fl): fl = ground_y
		var target_y := fl + fly_height + sin(now * bob_speed * TAU + float(i)) * bob_height
		var vy := (target_y - p.y) * lift
		var new_v := Vector3(flat.x, vy, flat.z).limit_length(max_speed)

		#--------ENERGY: upkeep, starving, laying a new bee
		e -= upkeep * step
		e = starve(i, e, step)
		if breed_energy > 0.0 and e >= breed_energy:
			e -= seed_energy
			local_pending_spawn_id.append(i)
		current_energy_array[i] = minf(e, max_energy)

		#--------MOVE (borders: wrap, or bounce)
		var q := p + new_v * delta
		if wrap_x: q.x = fposmod(q.x, world_size.x)
		elif q.x < 0.0 or q.x > world_size.x: q.x = clampf(q.x, 0.0, world_size.x); new_v.x = -new_v.x
		if wrap_y: q.y = fposmod(q.y, world_size.y)
		elif q.y < 0.0 or q.y > world_size.y: q.y = clampf(q.y, 0.0, world_size.y); new_v.y = 0.0
		if wrap_z: q.z = fposmod(q.z, world_size.z)
		elif q.z < 0.0 or q.z > world_size.z: q.z = clampf(q.z, 0.0, world_size.z); new_v.z = -new_v.z
		position_array[i] = q
		new_velocity[i] = new_v
		current_velocity[i] = new_v

	spawn_per_chunk[local_id] = local_pending_spawn_id
	remove_per_chunk[local_id] = local_pending_remove_id
	if local_id < _eats_per_chunk.size():
		_eats_per_chunk[local_id] = meals


## Spawns / removes, then the meals found this tick (main thread: it changes the flowers).
func Build_and_remove_pendings():
	super()
	var fsp = alifemanager.codex.species.get(flower_species)
	if fsp != null:
		for list in _eats_per_chunk:
			if not (list is PackedInt32Array):
				continue
			for n in range(0, list.size() - 1, 2):
				_eat(list[n], fsp, list[n + 1])
	_eats_per_chunk.resize(spawn_per_chunk.size())
	_eats_per_chunk.fill(null)


## Bee i eats some of flower k and pollinates it (if it's still waiting for pollen).
func _eat(i: int, fsp, k: int) -> void:
	if i >= entity_count or alive_array[i] == 0 or full[i] > 0.0:
		return
	if k < 0 or k >= fsp.entity_count or fsp.alive_array[k] == 0 \
			or fsp.current_life_state[k] != ALIFE_SPIKYFLOWER.STAGE_MATURE:
		return                                 # another bee got there first
	var taken := minf(bite, maxf(fsp.current_biomass[k] - 1.0, 0.0))
	fsp.current_biomass[k] -= taken
	current_biomass[i] += taken
	current_energy_array[i] = minf(current_energy_array[i] + taken * energy_per_biomass, max_energy)
	fsp.current_life_state[k] = ALIFE_SPIKYFLOWER.STAGE_POLLINATED   # pollinated
	fsp.stage_time[k] = 0.0
	full[i] = full_time
