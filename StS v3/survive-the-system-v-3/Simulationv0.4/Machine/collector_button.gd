extends Machine
class_name LiftButton
## Button that moves ANOTHER node (a press, a platform, a machine...) down and up.
##   Action near the button:
##     target up (or rising)   -> it drops: falls with gravity until its bottom reaches the
##                                floor under it (the height grid), then crushes what is under
##                                its flat area (crush_damage, armour counts)
##     target down (or falling) -> it rises slowly to up_point
## The host (or solo) moves it and does the damage; clients get its position.
## Follows the view like every machine (inside a ship with follow_view: same setting).

enum State { UP, FALLING, DOWN, RISING }

## What moves (any Node3D: a machine, a platform...).
@export var target: Node3D
## Where it rises to (top position). Empty: where target is at start.
@export var up_point: Node3D
## The walkable area (its height grid gives the floor it falls to). Empty: ground y = 0.
@export var nav_world: NavWorld
## Optional: empty = found in the scene.
@export var alifemanager: AlifeManager

@export_group("Movement")
@export var start_down := false              # true: target starts at the bottom (on the floor)
@export var fall_gravity := 25.0             # units / s²
@export var max_fall_speed := 40.0
@export var up_speed := 1.0                  # rising speed (units / s): slow
@export_group("Crush")
@export var crush_damage := 1000.0
## The crushing area, in target's own space. Size zero: target's flat zone (a Machine's
## flat_zone_size), else the box of its meshes.
@export var crush_size := Vector3.ZERO
@export var crush_center := Vector3.ZERO
@export_group("Moving floor")
## The target is solid for the walkers while it moves: they stand on its top, ride it up
## and down, and its sides block them (HeightGrid moving boxes). Its box: the crush area.
## Leave the target OUT of the navigation mesh bake, or its old place stays solid too.
@export var dynamic_floor := true
## On the ground (down), the target is placed on its own: the planet's curve and tilt, like
## the ground under it. Up / moving: it rides the ship again (Machine.ride_enabled).
@export var free_when_down := true
## Its box, in target's own space. Size zero: the crush area. Make it just the deck (its
## top where you stand) if the whole machine is taller than that.
@export var floor_size := Vector3.ZERO
@export var floor_center := Vector3.ZERO
## Walk straight onto its top from up to this much higher than a normal step (no jump
## needed). 0: only jumps get you on when it's higher than a step.
@export var floor_step_up := 1.5
## Its REAL shape instead of a box: a second NavWorld (assign_to_species off,
## ground_everywhere off, its own grid_file) whose NavigationRegion3D's geometry is only this
## object (its meshes as children). Its floors, ramps and walls then move with it.
## Bake it with the object where it starts in the scene. Empty: the box above.
@export var floor_nav: NavWorld
@export_group("Text")
## Shown above the button while you stand next to it. %s = the Action key.
@export var prompt_text := "Press %s"

var state := State.UP
var _vel := 0.0
var _top := Vector3.ZERO                     # where it rises to
var _zone := AABB()                          # crushing area (target's space)
var _highlighted := false
var _start := Vector3.ZERO                   # target's position when its shape was baked


func _ready() -> void:
	if machine_name == "Machine":
		machine_name = "Lift"
	_inherit_follow_view()
	if ride_on != null:
		process_priority = ride_on.process_priority + 1   # after the ship it rides on
	add_to_group("machines")
	_build_ring()
	_build_label()
	if target != null:
		_start = target.global_position
		_top = up_point.global_position if up_point != null else target.global_position
		_zone = _crush_zone()
		if start_down:
			state = State.FALLING             # drops to its floor at once (no crush at start)
			_vel = max_fall_speed
	_update_label()
	_publish_floor.call_deferred()            # once the height grids exist
	if floor_nav != null:
		floor_nav.built.connect(func(_g): _publish_floor(), CONNECT_ONE_SHOT)


# --- Called by the player controller ------------------------------------------------

## Action near the button: drop, or raise.
func interact(_agent_species, _agent_index: int, _held_species, _held_index: int) -> bool:
	if target == null:
		return false
	if state == State.UP or state == State.RISING:
		state = State.FALLING
		_vel = 0.0
	else:
		state = State.RISING
	_update_ride()
	_update_label()
	return false                              # never takes the carried item


func feed(_sp, _j: int) -> bool:
	return false


func start() -> void:
	pass


func stop() -> void:
	pass


func set_highlight(on: bool) -> void:
	_ring.visible = on
	_highlighted = on
	_update_label()


func status_text() -> String:
	return "%s   ·   %s" % [machine_name, ["up", "falling", "down", "rising"][state]]


func use_label(_carrying: bool) -> String:
	return "drop" if state == State.UP or state == State.RISING else "raise"


func _update_label() -> void:
	if _label == null:
		return
	_label.text = "%s  (%s)" % [machine_name, ["up", "falling", "down", "rising"][state]]
	if _highlighted:
		_label.text += "\n" + prompt_text % _key("Action") + " to " + use_label(false)


func _key(action: String) -> String:
	if not InputMap.has_action(action):
		return action
	var e := ConfigurationSettings.get_event(action, ConfigurationSettings.Slot.KEYBOARD_MOUSE)
	if e == null:
		e = ConfigurationSettings.get_event(action, ConfigurationSettings.Slot.CONTROLLER)
	return ConfigurationSettings.event_to_text(e)


# --- Moving (host / solo) -------------------------------------------------------------

func _process(delta: float) -> void:
	if follow_view:
		_follow_view()
	if target == null or _net_client():
		return                                # clients: the host sends where it is
	match state:
		State.FALLING:
			_vel = minf(_vel + fall_gravity * delta, max_fall_speed)
			var p := target.global_position
			p.y -= _vel * delta
			var fl := _floor_below(p)
			var bottom := _bottom_y(p)
			if bottom <= fl:
				p.y += fl - bottom                # bottom exactly on the floor
				target.global_position = p
				var first_landing := not start_down or _vel < max_fall_speed
				state = State.DOWN
				_vel = 0.0
				_update_ride()
				if first_landing:
					_crush()
				start_down = false
				_update_label()
			else:
				target.global_position = p
			_send_pos()
			_publish_floor()
		State.RISING:
			var p := target.global_position.move_toward(_top, up_speed * delta)
			target.global_position = p
			if p.is_equal_approx(_top):
				state = State.UP
				_update_label()
			_send_pos()
			_publish_floor()


## Down: the target leaves the ship's placement (planet curve), else it rides the ship.
func _update_ride() -> void:
	if free_when_down and target != null and "ride_enabled" in target:
		target.ride_enabled = state != State.DOWN


## The target's box (its crush area, in the world) to every height grid the walkers use,
## between ticks (the species read them on their threads).
func _publish_floor() -> void:
	if not dynamic_floor or target == null:
		return
	if floor_nav != null:
		if floor_nav.grid == null:
			return                                # not built yet: sent once it is (see _ready)
		var off := target.global_position - _start
		var am0 := _am()
		if am0 != null:
			am0.when_free(_set_shape.bind(off, am0))
		else:
			_set_shape(off, null)
		return
	var local := _zone if floor_size == Vector3.ZERO \
			else AABB(floor_center - floor_size * 0.5, floor_size)
	var box: AABB = target.global_transform * local   # world, axis aligned
	var am := _am()
	if am != null:
		am.when_free(_set_floor.bind(box, am))
	else:
		_set_floor(box, null)


func _set_shape(off: Vector3, am) -> void:
	for g in _grids(am):
		if g != floor_nav.grid:
			g.set_sub_grid(get_instance_id(), floor_nav.grid, off)


func _set_floor(box: AABB, am) -> void:
	for g in _grids(am):
		g.set_mover(get_instance_id(), box, floor_step_up)


## Every distinct height grid in use: NavWorld's, the generic walk grid, each species' own.
func _grids(am) -> Array:
	var out := []
	if nav_world != null and nav_world.grid != null:
		out.append(nav_world.grid)
	if floor_nav != null and floor_nav.grid != null:
		out.erase(floor_nav.grid)                 # its own shape is never added to itself
	if am != null:
		if am.walk_grid != null and not out.has(am.walk_grid):
			out.append(am.walk_grid)
		for sp in am.species_array:
			var g = sp.get("height_grid")
			if g != null and not out.has(g):
				out.append(g)
	return out


func _exit_tree() -> void:
	var am := alifemanager
	for g in _grids(am):
		g.set_mover(get_instance_id(), AABB())    # gone: no invisible box left behind
		g.set_sub_grid(get_instance_id(), null, Vector3.ZERO)


## Height of the floor under the target's bottom at p (height grid), ground_y 0 without one.
func _floor_below(p: Vector3) -> float:
	if nav_world == null:
		return 0.0
	var bottom := _bottom_y(p)
	var g: HeightGrid = nav_world.grid
	var h: float = g._static_floor_at(p.x, p.z, bottom + 0.05) if g != null \
			else nav_world.floor_at(p.x, p.z, bottom + 0.05)   # its own moving box: ignored
	return 0.0 if is_nan(h) else h


## World height of the target's bottom (its crushing area's floor) if it stood at p.
func _bottom_y(p: Vector3) -> float:
	var b := target.global_transform.basis
	return p.y + (b * Vector3(0.0, _zone.position.y, 0.0)).y


func _crush_zone() -> AABB:
	var size := crush_size
	var center := crush_center
	if size == Vector3.ZERO and "flat_zone_size" in target and target.flat_zone_size != Vector3.ZERO:
		size = target.flat_zone_size
		center = target.flat_zone_center
	return ViewBend.flat_zone(target, size, center, Vector3.ZERO)


# --- Crushing -------------------------------------------------------------------------

## Landed: every living agent under its flat area takes crush_damage (armour counts).
func _crush() -> void:
	var am := _am()
	if am == null:
		return
	am.when_free(_crush_now.bind(am))         # species arrays may be busy (a tick)


func _crush_now(am: AlifeManager) -> void:
	var inv := target.global_transform.affine_inverse()
	var tp := target.global_position
	var ws := WorldWrap.size
	var box := _zone.grow(0.3)
	var n := 0
	for sp in am.species_array:
		for j in sp.entity_count:
			if sp.active_alife_array[j] != AlifeManager.ACTIVE or sp.alive_array[j] == 0:
				continue
			var p: Vector3 = sp.position_array[j]
			var d := p - tp                       # shortest way through wrapped borders
			if WorldWrap.mask.x > 0.0: d.x -= ws.x * roundf(d.x / ws.x)
			if WorldWrap.mask.z > 0.0: d.z -= ws.z * roundf(d.z / ws.z)
			var loc := inv * (tp + d)
			if loc.x < box.position.x or loc.x > box.end.x \
					or loc.z < box.position.z or loc.z > box.end.z or loc.y > box.end.y:
				continue                          # not under it
			_hurt(sp, j)
			n += 1
	print("%s: crushed %d agents" % [machine_name, n])


func _hurt(sp, j: int) -> void:
	var taken := crush_damage
	if "damage_reduction" in sp:
		taken = maxf(crush_damage - sp.damage_reduction, 0.0)
	if taken <= 0.0:
		sp.shake(j)
		return
	var before: float = sp.current_health[j]
	sp.current_health[j] = maxf(before - taken, 0.0)
	DamageEffects.hit(sp, j, before - sp.current_health[j])
	SoundManager.play("hurt", [sp], sp.position_array[j])
	if sp.current_health[j] <= 0.0:
		sp.alive_array[j] = 0


func _am() -> AlifeManager:
	if alifemanager == null:
		alifemanager = _find_am(get_tree().root)
	return alifemanager


func _find_am(node: Node) -> AlifeManager:
	if node is AlifeManager:
		return node
	for c in node.get_children():
		var found := _find_am(c)
		if found != null:
			return found
	return null


# --- Network: the host moves it, clients follow ----------------------------------------

func _send_pos() -> void:
	if _net_online() and multiplayer.is_server() and not multiplayer.get_peers().is_empty():
		_net_lift.rpc(target.global_position, state)


@rpc("authority", "call_remote", "unreliable_ordered")
func _net_lift(p: Vector3, s: int) -> void:
	if target != null:
		target.global_position = p
		_publish_floor()                          # our own agent (prediction) stands on it too
	if s != state:
		state = s #as State
		_update_ride()
		_update_label()
