extends ALIFE
class_name ALIFE_BUGSHEEP
## Bugsheep: grazing flock animal, driven by a small finite state machine.
##
## States (stored in current_action, also read by the shader):
##   IDLE     fed (above hunger_threshold): roams slowly with the flock, wandering about
##            (a direction that drifts), staying in the grass; alone, it follows the sheep
##            scent (juvenile + adult fields) to find the others. A fed adult with enough
##            energy looks for a partner instead (see REPRODUCTION)
##   HUNGRY   below hunger_threshold: goes to the grass (food scent), grazes on contact,
##            and keeps eating until full_threshold, then back to IDLE
##   AVOID    a predator is close: flees, until it is well away
##
## Transitions, checked every step (first match wins):
##   predator closer than avoid_radius                          -> AVOID
##   already AVOID, predator still within avoid_radius*calm_ratio -> AVOID (no flickering)
##   energy < hunger_threshold                                  -> HUNGRY
##   already HUNGRY, energy < full_threshold                    -> HUNGRY (eats until full)
##   otherwise                                                  -> IDLE
##
## Every state keeps separation (no merging) and flocks, with its own flock weight.
## Eggs (life cycle 0) and corpses don't run the machine. The player-controlled agent
## doesn't either: the player decides (its action stays IDLE).
##
## Neighbours, by life cycle:
##   eggs                 only push other eggs apart (no flocking, no walking)
##   juveniles / adults   ignore eggs: separate and flock between themselves only

enum action { IDLE, HUNGRY, AVOID }   # = current_action values (same numbers as before)


#FOOD (set in _init): one entry per food
#   species    species_name ("" = species index 0, the grass)
#   fields     its fields to smell and count ([] = its whole density field)
#   max_stage  only its agents up to this life cycle stage (-1 = any)
#   dead_max_stage  its corpses are eaten too, up to this stage (-1 = never, default)
#   priority   0 = favourite (default), higher = only when no better food is around
#              (its scent also pulls weaker: low_priority_scent per level)
# Food on the ground is eaten; carried food (state 2) is followed but not eaten.
var foods: Array[Dictionary] = []
var eat_distance := 1.0              # eats food closer than this
var low_priority_scent := 0.3        # scent pull of a food, per priority level (1, 0.3, 0.09...)

#STATE MACHINE (set in _init)
var hunger_threshold := 1500.0       # IDLE -> HUNGRY below this energy
var full_threshold := 2800.0         # HUNGRY -> IDLE above this energy
var calm_ratio := 1.5                # AVOID ends once predators are beyond avoid_radius * this
var flock_weight_idle := 1.0         # alignment + cohesion strength, per state
var flock_weight_hungry := 0.3       # hungry: food first, loose flock
var w_friend := 1.0                  # IDLE and alone: how strongly it follows the sheep scent
var flock_weight_avoid := 1.0        # fleeing: stick together (selfish herd)

#AVOID (set in _init)
var avoid_species: Array[String] = []    # species to flee, e.g. ["SPIDERCRAB"]
var avoid_radius := 8.0              # starts fleeing when one is closer than this
var w_avoid := 4.0                   # how strongly it flees (fleeing beats seeking / flocking)
var avoid_scent := 0.0               # > 0: also flees their scent field from further away

#SPIKES (set in _init): keeps away from spiky plants, unless fleeing a predator
var spiky_species: Array[String] = []   # e.g. ["SPIKYFLOWER"]
var spike_avoid_radius := 2.5        # steers away from one closer than this
var w_spike := 3.0                   # how strongly (IDLE / HUNGRY)
var w_spike_fleeing := 0.0           # while fleeing (AVOID): 0 = runs straight through

#LIFE CYCLE FIELDS (created in _init): living sheep at each stage, per field cell
# Read them with field_now(id)[c] (this frame) or field_diffused(id)[c] (lasting scent),
# from here or from any other species: sheep.field_id("adult")
var egg_field := -1                  # life state 0
var juvenile_field := -1             # life state 1
var adult_field := -1                # life state 2

#MOVE (set in _init)
var egg_push_speed := 1.0            # max speed of eggs pushed apart by other eggs
var idle_nudge := 0.5                # random push when standing still (0 = none)
var ground_animal := true            # walks on the ground: no vertical movement (AI-driven)
var gravity := 20.0                  # falling off a ledge (units / s²)

#SOUNDS (played on the main thread, see Build_and_remove_pendings)
#   "hurt"   lost at least hurt_min_drop health since the last tick (spikes, attacks...)
#   "alert"  starts fleeing (enters AVOID). SoundManager plays one per min_repeat for
#            the whole species, so a flock taking fright doesn't make 20 sounds at once
var hurt_min_drop := 1.0             # smaller losses (slow starving) make no sound
var last_health := PackedFloat32Array()
var _alerts_per_chunk: Array = []    # per chunk: sheep that started fleeing this tick

#ROAMING (IDLE): slow wandering together, in the grass, not straight lines
var roam_speed := 2.5                # speed while roaming (max_speed is for fleeing / seeking)
var wander_jitter := 1.5             # how fast the wandering direction drifts (radians / s)
var w_wander := 0.6                  # how strongly it follows its wandering direction
var graze_min_food := 3.0            # less food than this in its field cell: heads to the grass
var w_stay_grass := 1.0              # how strongly it heads back to the grass
var wander_angle := PackedFloat32Array()   # each sheep's wandering direction (radians)

#REPRODUCTION: two compatible adults (opposite sex, both fed and with enough energy) meet
# and lay `litter` eggs together; the eggs' energy (seed_energy each) is paid half by each
var breed_energy := 2000.0           # each parent needs at least this
var litter := 3                      # eggs per mating
var mate_sight := 15.0               # looks for a partner this far
var mate_distance := 1.5             # close enough to mate
var w_mate := 1.5                    # how strongly it goes to its partner
var max_population := 20             # no more eggs once there are this many sheep (0 = no limit)...
var cap_while_alive := "SPIDERCRAB"   # ...only while this species has living agents ("" = always)
var max_sheep_per_cell := 2.0        # not in a crowded field cell...
var min_grass_per_cell := 30.0       # ...and only where there is grass
var sex := PackedInt32Array()        # 0 / 1, at birth: partners must differ
var _mates_per_chunk: Array = []     # per chunk: pairs [a, b] that meet this tick

#WALKABLE AREA (given by NavWorld; null = flat ground at ground_y, no walls)
var height_grid: HeightGrid = null
var floor_y := PackedFloat32Array()  # height of the floor under each sheep



func _init() -> void:
	photosynthesis_on = false
	init_size = 4.0
	species_name = "BUGSHEEP"
	sprite =preload("res://Alife/animal/Herbivor/Sheep/SHEEP-Sheet.png")
	hframes = 3
	vframes=2
	colour = Color(0.772, 0.772, 0.772, 1.0)

	max_energy = 2500
	max_speed = 10.

	#LIFECYCLE/DUP
	duplication_range = 2
	seed_energy = 600
	seed_biomass = 60 #
	max_life_cycle = 2
	growth_cost = [1000,1000,1000] #Should be size of max_life+1
	growth_rate = 0.5

	#Food
	foods = [
		{"species": "", "fields": [], "max_stage": -1},                       # grass
		{"species": "tree", "fields": ["fruit", "sapling"], "max_stage": 1,   # fruits + saplings
				"dead_max_stage": 0},                                         # + dead fruits
		{"species": "CLOVERMOSS", "fields": [], "max_stage": -1, "priority": 1},   # moss: if nothing better
	]
	eat_distance = 1.0

	#State machine
	# full_threshold must stay above the duplication energy (1.5 * seed_energy * 3 = 2700),
	# or sheep stop eating before they can reproduce
	hunger_threshold = 1500.0
	full_threshold = 2800.0
	calm_ratio = 1.5
	flock_weight_idle = 1.0
	flock_weight_hungry = 0.3
	w_friend = 1.0
	flock_weight_avoid = 1.0

	#Avoid
	avoid_species = ["SPIDERCRAB","CATRONAUTE"]
	avoid_radius = 8.0
	w_avoid = 4.0
	avoid_scent = 0.0            # try 0.5 to make them keep away from crab areas

	#Spikes: walk around the spiky flowers, but run through them to escape a predator
	spiky_species = ["SPIKYFLOWER"]
	spike_avoid_radius = 2.5     # a bit more than the flower's spike_radius (1.2)
	w_spike = 3.0
	w_spike_fleeing = 0.0

	#Flock par
	#contact par
	view_radius = 5.0	 #must be <= the contact grid cell size (only 3x3 cells are searched)
	separation_radius = 3.0

	w_separation = 2.0 #dont merge
	w_alignment =0.5 #follow other
	w_cohesion = 0.5# stay in group
	w_seek = 1.0# seek food
	max_force = 2.0 #how much power has steer

	idle_nudge = 0.5

	#CONTROL (when a player plays a sheep): walks, runs, small hop, eats, carries nothing big
	uses_pilots = true
	control_speed = 4.0
	sprint_multiplier = 1.8
	can_jump = true
	jump_height = 2.0
	control_actions = PlayerInput.SPRINT | PlayerInput.JUMP | PlayerInput.ACTION \
			| PlayerInput.PICK_UP | PlayerInput.DROP | PlayerInput.EAT

	#Life cycle fields: one per stage, living sheep only
	egg_field = add_field("egg", FieldSource.COUNT, -1.0, -1.0, true, 0, 0)
	juvenile_field = add_field("juvenile", FieldSource.COUNT, -1.0, -1.0, true, 1, 1)
	adult_field = add_field("adult", FieldSource.COUNT, -1.0, -1.0, true, 2)     # 2 and above

	#Sounds: placeholders (the cat's hurt sounds), put the sheep's own here
	sounds = {
		"hurt": [preload("uid://bws3k63a2qecr"), preload("uid://dd3jxf641av1k")],
		"alert": [preload("uid://bws3k63a2qecr"), preload("uid://dd3jxf641av1k")]
	}
	sound_volumes = {"hurt": -6}
	hurt_min_drop = 1.0


func _init_alife_par():
	super()
	floor_y = []
	last_health = []
	wander_angle = []
	sex = []


## Same as every species, then the floor under the new sheep (where it was spawned).
func Build_New_Life(pos: Vector3, e: float = seed_energy, lc := 0, col := Color(0.159, 0.555, 0.215, 1.0)):
	var i: int = free_indices[free_indices.size() - 1] if free_indices.size() > 0 else entity_count
	var before := active_entity_count
	super(pos, e, lc, col)
	if active_entity_count == before:
		return                               # world full (maxLife): nothing spawned
	if i >= floor_y.size():
		floor_y.append(pos.y)
	else:
		floor_y[i] = pos.y
	if i >= last_health.size():
		last_health.resize(i + 1)
	last_health[i] = current_health[i]
	if i >= wander_angle.size():
		wander_angle.resize(i + 1)
	wander_angle[i] = randf() * TAU
	if i >= sex.size():
		sex.resize(i + 1)
	sex[i] = randi() % 2


## The state machine: next state from the current one, energy and closest predator.
func _next_state(state: int, energy: float, threat_d: float) -> int:
	if threat_d < avoid_radius:
		return action.AVOID
	if state == action.AVOID and threat_d < avoid_radius * calm_ratio:
		return action.AVOID
	if energy < hunger_threshold:
		return action.HUNGRY
	if state == action.HUNGRY and energy < full_threshold:
		return action.HUNGRY
	return action.IDLE


func run_chunk_simulation( start: int, end: int,local_id:int, delta: float,dt:float, sim_speed:float) -> void:
	if alifemanager.global_position_array.size()<1:
		return #NEED At least one update before somme function

	var local_pending_spawn_id : PackedInt32Array
	var local_pending_remove_id: PackedInt32Array
	var alerts := PackedInt32Array()          # sheep that start fleeing (sound on the main thread)
	var mates := PackedInt32Array()           # pairs that meet (eggs laid on the main thread)
	var mate_rings := ceili(mate_sight / maxf(alifemanager.cell_size.x, 0.001))
	var step := dt                            # fixed simulated time per tick (speed = more ticks)

	#MAP
	var field_cell_size := alifemanager.field_cell_size
	var world_size: Vector3 = world.size
	var wrap_x: bool = world.border_type_x == world.Border.WRAP
	var wrap_y: bool = world.border_type_y == world.Border.WRAP
	var wrap_z: bool = world.border_type_z == world.Border.WRAP
	var H := FIELD_H
	var W := FIELD_W
	var D := FIELD_D

	#contact grid
	var grid_cell_size := alifemanager.cell_size
	var C_H := alifemanager.GRID_H
	var C_W := alifemanager.GRID_W
	var C_D := alifemanager.GRID_D
	var nx := C_W if (wrap_x and C_W < 3) else 3
	var ny := C_H if (wrap_y and C_H < 3) else 3
	var nz := C_D if (wrap_z and C_D < 3) else 3
	var global_sorted_pos: PackedVector3Array = alifemanager.sorted_pos
	var cell_start: PackedInt32Array = alifemanager.cell_start
	var cell_items: PackedInt32Array = alifemanager.cell_items
	#GLOBAL ID
	var offs: PackedInt32Array = alifemanager.global_species_offset
	var my_end := offs[species_id + 1]
	var base := offs[species_id]

	#FOOD: the food species that exist in this world (missing names are skipped)
	var food_sps: Array[ALIFE] = []
	var food_fids: Array[PackedInt32Array] = []   # per food: the fields to smell / count
	var food_max := PackedInt32Array()            # per food: max life stage eaten
	var food_dead_max := PackedInt32Array()       # per food: max life stage of eaten corpses
	var food_prio := PackedInt32Array()           # per food: 0 = favourite, higher = less
	for f in foods:
		var fs: ALIFE = alifemanager.species_array[0] if f["species"] == "" \
				else _species_named(f["species"])
		if fs == null:
			continue
		var ids := PackedInt32Array()
		for fname in f["fields"]:
			var fid := fs.field_id(fname)
			if fid >= 0:
				ids.append(fid)
		if ids.is_empty():
			ids.append(fs.field_id(FIELD_DENSITY))
		food_sps.append(fs)
		food_fids.append(ids)
		food_max.append(f["max_stage"])
		food_dead_max.append(f.get("dead_max_stage", -1))
		food_prio.append(f.get("priority", 0))

	#AVOID: the species that exist in this world
	var threats: Array[ALIFE] = []
	for name in avoid_species:
		var s: ALIFE = alifemanager.codex.species.get(name)
		if s != null:
			threats.append(s)
	var calm_radius := avoid_radius * calm_ratio   # sensing reaches the end of AVOID too

	#SPIKES: the spiky species that exist in this world
	var spikies: Array[ALIFE] = []
	for name in spiky_species:
		var s: ALIFE = alifemanager.codex.species.get(name)
		if s != null:
			spikies.append(s)
	var spike_r := spike_avoid_radius
	var spike_rings := ceili(spike_r / maxf(grid_cell_size.x, 0.001))
	var avoid_rings := ceili(calm_radius / maxf(grid_cell_size.x, 0.001)) + 1

	#Flock
	var view_r2 := view_radius*view_radius
	var sep_r2 := separation_radius*separation_radius


	for i in range(start, end):
		if active_alife_array[i] != 1:           # pool, held, thrown...: not in the world
			continue
		if alive_array[i] == 0:
			var b = current_biomass[i]
			b -= 0.1 * step * sim_speed
			current_biomass[i] = b
			if b < 0:
				local_pending_remove_id.append(i)
			continue


		var lifecycle := current_life_state[i]
		var g_cost:=  growth_cost[lifecycle]
		var _energy:= current_energy_array[i]
		var is_egg := lifecycle == 0
		var pl: Pilot = get_pilot(i) if pilot_id[i] >= 0 else null   # null = the AI
		var is_player := pl != null

		var p := position_array[i]
		var v:Vector3= current_velocity[i]
		var global_i := i + base


	#--------NEIGHBOURS (contact grid), filtered by life cycle:
	#   eggs see only eggs (separation only), juveniles / adults see only each other
		var n := 0                          # neighbours counted for alignment / cohesion (capped)
		var sum_d := Vector3.ZERO      # cohesion: sum of offsets
		var sum_v := Vector3.ZERO      # alignment: sum of velocities
		var sep := Vector3.ZERO        # separation: every close agent (not capped)
		var g_cx := mini(int(p.x / grid_cell_size.x), C_W - 1)
		var g_cy := mini(int(p.y / grid_cell_size.y), C_H - 1)
		var g_cz := mini(int(p.z / grid_cell_size.z), C_D - 1)

		for dz in range(-1, -1 + nz):
			var z := g_cz + dz
			var sz := 0.0
			if z < 0:
				if not wrap_z: continue
				z += C_D; sz = -world_size.z
			elif z >= C_D:
				if not wrap_z: continue
				z -= C_D; sz = world_size.z

			for dy in range(-1, -1 + ny):
				var y := g_cy + dy
				var sy := 0.0
				if y < 0:
					if not wrap_y: continue
					y += C_H; sy = -world_size.y
				elif y >= C_H:
					if not wrap_y: continue
					y -= C_H; sy = world_size.y

				for dx in range(-1, -1 + nx):
					var x := g_cx + dx
					var sx := 0.0
					if x < 0:
						if not wrap_x: continue
						x += C_W; sx = -world_size.x
					elif x >= C_W:
						if not wrap_x: continue
						x -= C_W; sx = world_size.x

					var cell := x + C_W * (y + C_H * z)
					var shift_p := Vector3(sx, sy, sz) - p   # one shift per cell
					var span := alifemanager.cell_span(cell, base, my_end)   # own species only
					for k in range(span.x, span.y):
						var other: int = cell_items[k]
						if other < base or other >= my_end or other == global_i:   # same species only
							continue
						if active_alife_array[other - base] != 1:
							continue                 # carried / thrown sheep: no flocking with them
						var other_is_egg := current_life_state[other - base] == 0
						if other_is_egg != is_egg:
							continue                 # eggs and the others ignore each other
						var d: Vector3 = global_sorted_pos[k] + shift_p
						var dist2 := d.length_squared()
						if dist2 > view_r2:
							continue

						# Separation: every close agent, never capped
						if dist2 < sep_r2:
							if dist2 < 1e-8:
								# exactly on top of each other: push in a direction based on the ids
								var a := float(global_i * 7 + other * 13)
								sep += Vector3(sin(a), 0.0, cos(a))
							else:
								sep -= d / dist2

						# Alignment / cohesion: juveniles and adults only, capped
						if not is_egg and n < max_neighbors:
							n += 1
							sum_d += d
							sum_v += current_velocity[other - base]


	#EGG TIME---------
		if is_egg:
			_energy -= 2 * step * sim_speed
			if _energy < 0:
				current_life_state[i]+=1
				_energy = seed_energy
			current_energy_array[i] = _energy

			# Eggs don't walk: they're only pushed apart by other eggs
			var egg_v := (sep * w_separation).limit_length(egg_push_speed)
			if ground_animal:
				egg_v.y = 0.0
			if is_player:
				egg_v = control_velocity(pl, i, p, _floor_of(i), step)
			_ground_move(i, p, egg_v, step, world_size, wrap_x, wrap_y, wrap_z, pl)
			continue

		# Field cell (scent grid)
		var cx := mini(int(p.x / field_cell_size.x), W - 1)
		var cy := mini(int(p.y / field_cell_size.y), H - 1)
		var cz := mini(int(p.z / field_cell_size.z), D - 1)
		var c := cx + W * (cy + H * cz)
		var steer := Vector3.ZERO   # seek + alignment + cohesion (capped by max_force)
		var urgent := Vector3.ZERO  # separation + fleeing: always wins over the rest

		# Food in my field cell this frame (all foods)
		var food_here := 0.0
		for k in food_sps.size():
			for fid in food_fids[k]:
				food_here += food_sps[k].field_now(fid)[c]


	#--------SENSE: closest predator (any listed species)
		var threat_d := INF
		var flee_dir := Vector3.ZERO           # away from the closest predator, on the ground
		for s in threats:
			var found := find_nearest(p, global_i, s.species_id, avoid_rings)
			if int(found.w) >= 0:
				var away := -Vector3(found.x, 0.0, found.z)
				var d := away.length()
				if d < threat_d and d > 1e-4:
					threat_d = d
					flee_dir = away / d
			# From further away: keep out of their scent (background, any state)
			if avoid_scent > 0.0:
				var g := scent_gradient(s.FIELD_c_diffused, c)
				if g.length_squared() > 1e-6:
					steer -= g.normalized() * max_speed * avoid_scent


	#--------DECIDE: state machine
		var state: int = action.IDLE
		if not is_player:
			state = _next_state(current_action[i], _energy, threat_d)
			if state == action.AVOID and current_action[i] != action.AVOID:
				alerts.append(i)                 # just took fright
		current_action[i] = state


	#--------ACT: what each state does
		var flock_w := flock_weight_idle
		var mating := false
		match state:
			action.AVOID:
				# Flee: harder the closer the predator, still a little until calm again
				var panic := clampf(1.0 - threat_d / calm_radius, 0.2, 1.0)
				urgent += (flee_dir * max_speed - v) * w_avoid * panic
				flock_w = flock_weight_avoid

			action.HUNGRY:
				# Go to the grass and eat until full (the hysteresis above)
				flock_w = flock_weight_hungry
				if food_here < 1.0:
					# No food in this field cell: follow the scents (each food counts the same)
					var g := Vector3.ZERO
					for k in food_sps.size():
						var gk := Vector3.ZERO
						for fid in food_fids[k]:
							gk += food_sps[k].field_gradient(fid, c)
						if gk.length_squared() > 1e-6:
							g += gk.normalized() * pow(low_priority_scent, food_prio[k])   # moss pulls less
					if g.length_squared() > 1e-6:
						steer += (g.normalized() * max_speed - v) * w_seek
				else:
					# Closest food of the best priority found around (moss only if nothing better)
					var best_d2 := INF
					var best_sp: ALIFE = null
					var best_local := -1
					var best_delta := Vector3.ZERO
					var best_prio := 1 << 30
					for k in food_sps.size():
						if food_prio[k] > best_prio:
							continue                  # a better kind is already found
						var found := _nearest_food(p, global_i, food_sps[k], food_max[k],
								food_dead_max[k], 4)
						var id := int(found.w)
						if id < 0:
							continue
						var _delta := Vector3(found.x, found.y, found.z)
						if food_prio[k] < best_prio or _delta.length_squared() < best_d2:
							best_prio = food_prio[k]
							best_d2 = _delta.length_squared()
							best_sp = food_sps[k]
							best_local = id - offs[food_sps[k].species_id]
							best_delta = _delta
					if best_sp != null:
						var dist := sqrt(best_d2)
						if dist < eat_distance:
							if best_sp.active_alife_array[best_local] == 1:   # on the ground only
								best_sp.alive_array[best_local] = 0
								_energy += best_sp.current_biomass[best_local]
								best_sp.current_biomass[best_local] = 0
						elif dist > 0.0:
							steer += (best_delta / dist * max_speed - v) * w_seek

			action.IDLE:
				flock_w = flock_weight_idle
				# Fed adult with energy to spare: looks for a compatible partner
				if not is_player and lifecycle == max_life_cycle and _energy >= breed_energy \
						and i < sex.size() and FIELD_count[c] < max_sheep_per_cell + 1.0 \
						and food_here > min_grass_per_cell:
					var m := _nearest_mate(p, global_i, sex[i], mate_rings)
					var mj := int(m.w)
					if mj >= 0:
						mating = true
						var to := Vector3(m.x, 0.0, m.z)
						var dist := to.length()
						if dist < mate_distance:
							if global_i < mj:             # one of the two records the pair
								mates.append(i)
								mates.append(mj - base)
						elif dist > 1e-4:
							steer += (to / dist * max_speed - v) * w_mate
				if not mating:
					# Roam: a wandering direction that drifts, slow, with the flock
					var ang: float = wander_angle[i] if i < wander_angle.size() else 0.0
					ang += randf_range(-wander_jitter, wander_jitter) * step * sim_speed
					if i < wander_angle.size():
						wander_angle[i] = ang
					steer += (Vector3(cos(ang), 0.0, sin(ang)) * roam_speed - v) * w_wander
					# Out of the grass: back towards it (food scent)
					if food_here < graze_min_food:
						var gg := Vector3.ZERO
						for k in food_sps.size():
							for fid in food_fids[k]:
								gg += food_sps[k].field_gradient(fid, c)
						if gg.length_squared() > 1e-6:
							steer += (gg.normalized() * roam_speed - v) * w_stay_grass
					if n == 0:
						# Alone: follow the scent of the other sheep (juveniles + adults) to the flock
						var fg := field_gradient(juvenile_field, c) + field_gradient(adult_field, c)
						if fg.length_squared() > 1e-6:
							steer += (fg.normalized() * max_speed - v) * w_friend


	#--------SPIKES: push away from the closest spiky plant (weaker / none while fleeing)
		var spike_w := w_spike_fleeing if state == action.AVOID else w_spike
		if spike_w > 0.0 and not is_player:
			for s in spikies:
				var found := find_nearest(p, -1, s.species_id, spike_rings)
				var k := int(found.w) - offs[s.species_id]
				if found.w < 0.0 or k < 0 or k >= s.entity_count or s.alive_array[k] == 0:
					continue
				if "spike_min_stage" in s and s.current_life_state[k] < s.spike_min_stage:
					continue                      # too young to prick: no need to avoid it
				var away := -Vector3(found.x, 0.0, found.z)
				var d := away.length()
				if d < spike_r and d > 1e-4:
					# Harder the closer it is: 0 at the edge, full right at the flower
					urgent += (away / d) * max_speed * (1.0 - d / spike_r) * spike_w

	#--------FLOCK (juveniles / adults, from the neighbours above)
		urgent += sep * w_separation
		if n > 0:
			steer += (sum_v / n - v) * w_alignment * flock_w
			steer += (sum_d / n) * w_cohesion * flock_w


	#--------APPLY STEERING, once
		# Normal forces are capped; separation and fleeing come on top (they must win)
		steer = steer.limit_length(max_force) + urgent
		steer = steer.limit_length(max_force * (3.0 if state == action.AVOID else 2.0))
		var new_v := v + steer #* delta
		new_v = new_v.limit_length(max_speed)
		if state == action.IDLE and not mating and n > 0:
			new_v = new_v.limit_length(roam_speed)   # roaming with the flock: slow
		if idle_nudge > 0.0 and new_v.length_squared() < 1e-6:
			new_v = Vector3(randf_range(-1, 1), 0.0, randf_range(-1, 1)) * idle_nudge   # small nudge

		# Ground animals never steer up or down (flocking / scent can have a vertical part)
		if ground_animal:
			new_v.y = 0.0

		if is_player:
			new_v = control_velocity(pl, i, p, _floor_of(i), delta)   # the keys decide

	#--------Growth
		if _energy >= g_cost*1.2 and lifecycle < max_life_cycle:
			current_size[i] += growth_rate
			current_biomass[i] += g_cost/10
			current_life_state[i] +=1
			_energy -= g_cost

	#--------maintain cost
		_energy += -1 * step * sim_speed

	#--------DEATH
		if _energy < 0 or current_health[i] <0 :
			alive_array[i] = 0

	#--------Reproduction: pairs that met (above) lay their eggs on the main thread

		#update Value
		current_energy_array[i] = _energy

	#--------MOVE (velocity is per second: dt only here)
		_ground_move(i, p, new_v, delta, world_size, wrap_x, wrap_y, wrap_z, pl)

	spawn_per_chunk[local_id] = local_pending_spawn_id
	remove_per_chunk[local_id] = local_pending_remove_id
	if local_id < _alerts_per_chunk.size():
		_alerts_per_chunk[local_id] = alerts
	if local_id < _mates_per_chunk.size():
		_mates_per_chunk[local_id] = mates


## Spawns / removes, then the sounds of this tick (main thread: SoundManager is a node).
func Build_and_remove_pendings():
	super()
	# Took fright
	for list in _alerts_per_chunk:
		if list is PackedInt32Array:
			for i in list:
				if i < entity_count and alive_array[i] != 0:
					SoundManager.play("alert", [self], position_array[i])
	_alerts_per_chunk.resize(spawn_per_chunk.size())
	_alerts_per_chunk.fill(null)
	_lay_eggs()
	# Sheep from an older save (no sex / wandering direction yet): given one now
	if sex.size() < entity_count:
		var from := sex.size()
		sex.resize(entity_count)
		for i in range(from, entity_count):
			sex[i] = randi() % 2
	if wander_angle.size() < entity_count:
		var from := wander_angle.size()
		wander_angle.resize(entity_count)
		for i in range(from, entity_count):
			wander_angle[i] = randf() * TAU
	# Hurt: health lost since the last tick (any cause)
	if last_health.size() < entity_count:
		last_health.resize(entity_count)
	for i in entity_count:
		var h := current_health[i]
		if active_alife_array[i] == AlifeManager.ACTIVE and alive_array[i] != 0 \
				and last_health[i] - h >= hurt_min_drop:
			SoundManager.play("hurt", [self], position_array[i])
		last_health[i] = h


## Pairs that met this tick: each parent pays half the eggs' energy, `litter` eggs are laid
## between them. A sheep mates once per tick; both must still be able to.
func _lay_eggs() -> void:
	var used := {}
	var capped := max_population > 0 and _cap_active()
	for list in _mates_per_chunk:
		if not (list is PackedInt32Array):
			continue
		for k in range(0, list.size() - 1, 2):
			var a: int = list[k]
			var b: int = list[k + 1]
			if used.has(a) or used.has(b) or not _can_mate(a) or not _can_mate(b):
				continue
			if capped and active_entity_count + litter > max_population:
				break
			used[a] = true
			used[b] = true
			var cost := seed_energy * litter * 0.5    # each parent: half of the eggs' energy
			current_energy_array[a] -= cost
			current_energy_array[b] -= cost
			var pa := position_array[a]
			var d := position_array[b] - pa
			if world.border_type_x == world.Border.WRAP: d.x -= world.size.x * roundf(d.x / world.size.x)
			if world.border_type_z == world.Border.WRAP: d.z -= world.size.z * roundf(d.z / world.size.z)
			var mid := alifemanager.keep_in_world(pa + d * 0.5)
			for e in litter:
				var at := on_floor(pick_random_position(Vector3(duplication_range, 0, duplication_range), mid))
				if at.x == INF:
					at = mid
				Build_New_Life(at, seed_energy, 0, current_color[a])
	_mates_per_chunk.resize(spawn_per_chunk.size())
	_mates_per_chunk.fill(null)


## The population limit applies: cap_while_alive is "" or still has living agents.
func _cap_active() -> bool:
	if cap_while_alive == "":
		return true
	var csp = alifemanager.codex.species.get(cap_while_alive)
	if csp == null:
		return false                              # not in this world: no limit
	for j in csp.entity_count:
		if csp.active_alife_array[j] != 0 and csp.alive_array[j] != 0:
			return true
	return false


func _can_mate(j: int) -> bool:
	return j >= 0 and j < entity_count and active_alife_array[j] == 1 and alive_array[j] != 0 \
			and current_life_state[j] == max_life_cycle and current_energy_array[j] >= breed_energy * 0.9


## Closest compatible partner around p (own species): an adult of the other sex, alive, on
## the ground, fed (energy >= breed_energy), not a player. Ring search on the contact grid.
## Returns Vector4(dx, dy, dz, global_id), id = -1 if none.
func _nearest_mate(p: Vector3, me: int, my_sex: int, max_rings: int) -> Vector4:
	var am := alifemanager
	var W: int = am.GRID_W
	var H: int = am.GRID_H
	var D: int = am.GRID_D
	var cs: Vector3 = am.cell_size
	var cell_items: PackedInt32Array = am.cell_items
	var sorted_pos: PackedVector3Array = am.sorted_pos
	var offs: PackedInt32Array = am.global_species_offset
	var lo := offs[species_id]
	var hi := offs[species_id + 1]
	var ws: Vector3 = world.size
	var wx: bool = world.border_type_x == world.Border.WRAP
	var wz: bool = world.border_type_z == world.Border.WRAP
	var cx := clampi(int(p.x / cs.x), 0, W - 1)
	var cz := clampi(int(p.z / cs.z), 0, D - 1)
	var lim_x := mini(max_rings, (W - 1) / 2) if wx else max_rings
	var lim_z := mini(max_rings, (D - 1) / 2) if wz else max_rings
	var cmin := minf(cs.x, cs.z)
	var sight2 := mate_sight * mate_sight
	var best := -1
	var best_d2 := INF
	var best_d := Vector3.ZERO
	for r in max_rings + 1:
		if best >= 0 and best_d2 <= pow((r - 1) * cmin, 2):
			break
		for dz in range(-mini(r, lim_z), mini(r, lim_z) + 1):
			var z := cz + dz
			if not wz and (z < 0 or z >= D): continue
			var zw := posmod(z, D)
			for dx in range(-mini(r, lim_x), mini(r, lim_x) + 1):
				if maxi(absi(dx), absi(dz)) != r:
					continue
				var x := cx + dx
				if not wx and (x < 0 or x >= W): continue
				var xw := posmod(x, W)
				for y in H:
					var span := am.cell_span(xw + W * (y + H * zw), lo, hi)
					for k in range(span.x, span.y):
						var j: int = cell_items[k]
						if j < lo or j >= hi or j == me:
							continue
						var l := j - lo
						if active_alife_array[l] != 1 or alive_array[l] == 0 \
								or current_life_state[l] != max_life_cycle \
								or l >= sex.size() or sex[l] == my_sex \
								or current_energy_array[l] < breed_energy \
								or pilot_id[l] >= 0:
							continue
						var d: Vector3 = sorted_pos[k] - p
						if wx: d.x -= ws.x * roundf(d.x / ws.x)
						if wz: d.z -= ws.z * roundf(d.z / ws.z)
						var d2 := d.length_squared()
						if d2 < best_d2 and d2 <= sight2:
							best_d2 = d2
							best = j
							best_d = d
	return Vector4(best_d.x, best_d.y, best_d.z, float(best))


## A species of this world by its species_name, or null.
func _species_named(sname: String) -> ALIFE:
	for sp in alifemanager.species_array:
		if sp.species_name == sname:
			return sp
	return null


## Closest edible agent of food_sp around p, on the ground or carried:
##   living ones up to max_stage (-1 = any stage),
##   dead ones up to dead_max_stage (-1 = no corpses), if anything is left of them.
## Ring search on the contact grid (wrap-aware), stops early once nothing closer can
## exist. Returns Vector4(dx, dy, dz, global_id), id = -1 if none.
func _nearest_food(p: Vector3, me: int, food_sp: ALIFE, max_stage: int, dead_max_stage: int,
		max_rings: int) -> Vector4:
	var am := alifemanager
	var W: int = am.GRID_W
	var H: int = am.GRID_H
	var D: int = am.GRID_D
	var cs: Vector3 = am.cell_size
	var cell_start: PackedInt32Array = am.cell_start
	var cell_items: PackedInt32Array = am.cell_items
	var sorted_pos: PackedVector3Array = am.sorted_pos
	var offs: PackedInt32Array = am.global_species_offset
	var lo := offs[food_sp.species_id]
	var hi := offs[food_sp.species_id + 1]
	var alive := food_sp.alive_array
	var active := food_sp.active_alife_array
	var life := food_sp.current_life_state
	var biomass := food_sp.current_biomass
	var ws: Vector3 = world.size
	var wx: bool = world.border_type_x == world.Border.WRAP
	var wz: bool = world.border_type_z == world.Border.WRAP

	var cx := clampi(int(p.x / cs.x), 0, W - 1)
	var cz := clampi(int(p.z / cs.z), 0, D - 1)
	var lim_x := mini(max_rings, (W - 1) / 2) if wx else max_rings
	var lim_z := mini(max_rings, (D - 1) / 2) if wz else max_rings
	var cmin := minf(cs.x, cs.z)

	var best := -1
	var best_d2 := INF
	var best_d := Vector3.ZERO
	for r in max_rings + 1:
		if best >= 0 and best_d2 <= pow((r - 1) * cmin, 2):
			break
		for dz in range(-mini(r, lim_z), mini(r, lim_z) + 1):
			var z := cz + dz
			if not wz and (z < 0 or z >= D): continue
			var zw := posmod(z, D)
			for dx in range(-mini(r, lim_x), mini(r, lim_x) + 1):
				if maxi(absi(dx), absi(dz)) != r:
					continue                               # only this ring's shell
				var x := cx + dx
				if not wx and (x < 0 or x >= W): continue
				var xw := posmod(x, W)
				for y in H:
					var cell := xw + W * (y + H * zw)
					var span := am.cell_span(cell, lo, hi)   # this food species only
					for k in range(span.x, span.y):
						var j: int = cell_items[k]
						if j < lo or j >= hi or j == me:
							continue
						var local := j - lo
						var st := active[local]
						if st != 1 and st != AlifeManager.HELD:
							continue                       # not on the ground nor carried
						if alive[local] == 0:
							# corpse: only the allowed stages, and not already eaten
							if dead_max_stage < 0 or life[local] > dead_max_stage \
									or biomass[local] <= 0.0:
								continue
						elif max_stage >= 0 and life[local] > max_stage:
							continue                       # too grown (e.g. a tree)
						var d: Vector3 = sorted_pos[k] - p
						if wx: d.x -= ws.x * roundf(d.x / ws.x)
						if wz: d.z -= ws.z * roundf(d.z / ws.z)
						var d2 := d.length_squared()
						if d2 < best_d2:
							best_d2 = d2
							best = j
							best_d = d
	return Vector4(best_d.x, best_d.y, best_d.z, float(best))


# --- Walking on the height grid (same as cattle / catronaute) -----------------------------

## Moves agent i by velocity v for this step. Borders: wrap, or bounce off the world's walls.
## With a height grid (given by NavWorld): walks on the real floors, walls block (slides
## along them; the AI turns away when stuck), falls off ledges, head stops under things.
## Without one: stays on the flat ground (ground_y).
## pl = its pilot (player-controlled): then v.y is the jump / fall from control_velocity.
func _ground_move(i: int, p: Vector3, v: Vector3, delta: float, world_size: Vector3,
		wrap_x: bool, wrap_y: bool, wrap_z: bool, pl: Pilot) -> void:
	var hg := height_grid
	var in_area := hg != null and (not hg.player_only or pl != null) and i < floor_y.size()
	var fl: float = floor_y[i] if in_area else ground_y

	# Vertical: AI falls when above its floor; a pilot's v.y already has jump + gravity
	if pl == null:
		v.y = current_velocity[i].y
		if p.y > fl + 0.001:
			v.y = maxf(v.y - gravity * delta, -max_fall_speed)
		else:
			v.y = maxf(v.y, 0.0)

	var q := p + v * delta
	if wrap_x: q.x = fposmod(q.x, world_size.x)
	elif q.x < 0.0 or q.x > world_size.x: q.x = clampf(q.x, 0.0, world_size.x); v.x = -v.x
	if wrap_z: q.z = fposmod(q.z, world_size.z)
	elif q.z < 0.0 or q.z > world_size.z: q.z = clampf(q.z, 0.0, world_size.z); v.z = -v.z

	if in_area:
		var r := hg.move(p, q, fl)                 # (x, floor, z): walls, edges, slides
		if pl == null:
			var wanted := Vector2(q.x - p.x, q.z - p.z)
			var got := Vector2(r.x - p.x, r.z - p.z)
			if wanted.length_squared() > 1e-8 and got.length_squared() < wanted.length_squared() * 0.25:
				# Blocked (or mostly): turn away in a new random direction
				var a := randf() * TAU
				var spd := Vector2(v.x, v.z).length()
				v.x = cos(a) * spd
				v.z = sin(a) * spd
		q.x = r.x
		q.z = r.z
		fl = maxf(r.y, hg.solid_top_under(q.x, q.z, p.y))   # lands on solid tops too
		floor_y[i] = fl
		if q.y < fl:
			q.y = fl                               # on the floor (or stepped up onto it)
			v.y = maxf(v.y, 0.0)
		var ceil_y := hg.ceiling_at(q.x, q.z, maxf(fl, p.y))
		if q.y > ceil_y and ceil_y >= fl:
			q.y = maxf(ceil_y, fl)                 # head under something
			v.y = minf(v.y, 0.0)
			if pl != null:
				pl.vy = minf(pl.vy, 0.0)           # bumped the head: the jump ends
	else:
		if q.y < fl:
			q.y = fl                               # flat ground
			v.y = 0.0
		if wrap_y: q.y = fposmod(q.y, world_size.y)
		elif q.y > world_size.y:
			q.y = world_size.y
			v.y = 0.0

	position_array[i] = q
	new_velocity[i] = v
	current_velocity[i] = v                  # the VELOCITY, not the step's displacement


## The floor under agent i (last tick), or ground_y without a height grid.
func _floor_of(i: int) -> float:
	return floor_y[i] if height_grid != null and i < floor_y.size() else ground_y
