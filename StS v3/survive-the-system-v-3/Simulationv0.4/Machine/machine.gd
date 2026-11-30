class_name Machine
extends Node3D
## Base machine: stores energy, consumes it while running, refuelled by the player.
##
## In control mode, near a machine (it gets a ring on the ground):
##   Left click / R while carrying an agent: feed it to the machine (biomass -> energy)
##   Left click / R with empty hands:        start / stop the machine
##
## Make a scene per machine type: a Node3D with this script (or a script that extends
## Machine), and its mesh as a child. Put what it produces in _work().
## Machines find each other through the "machines" group: no manager needed.

signal energy_changed(energy: float, max_energy: float)
signal started
signal stopped
signal fed(species, index: int, energy_gained: float)

## Drawn where the view shows it: the copy near the view (wrap) on the little planet.
## Inside another node with follow_view (a ship, another machine): takes its value.
@export var follow_view := true
## The ship (or platform) it stands in, when it isn't the machine's parent: the machine is
## then placed exactly like the ship (no tilt of its own, no planet bend of its own), and
## takes its follow_view. Its parent following the view (a ship) works without this.
@export var ride_on: Node3D
## Off: placed on its own (planet curve and tilt) even inside / under the ship, e.g. a
## collector lowered onto the ground by a LiftButton (which switches it).
@export var ride_enabled := true
## On the little planet, also lean like the ground under it (else only moved).
@export var follow_tilt := true
## How much it leans with the little planet: 1 = like the ground, 0.5 = half, 0 = upright.
@export_range(0.0, 2.0, 0.05) var tilt_scale := 1.0

@export_group("Flat zone")
## Where it's drawn flat and exact while you're on / in it (outside: its nearest point to you
## is placed exactly, the rest follows rigidly). In its own axes. Size 0 = automatic: the box
## around its meshes. (Inside a ship, machines use the ship's zone.)
@export var flat_zone_size := Vector3.ZERO
@export var flat_zone_center := Vector3.ZERO
## Grow (+) or shrink (-) the zone on each side, per axis (x, y, z), in its own units.
@export var flat_zone_margin := Vector3.ZERO
## Outside the zone (above, under, beside it), the exact point is: its point nearest you
## (Nearest point), or the middle of the zone (Zone center). Inside: always where you are.
@export_enum("Nearest point", "Zone center") var outside_anchor := 0
## Zone center: how far from the zone's edge (its own units) it takes to go from "nearest
## point" to "center" (0 = at once: a jump when you leave the zone).
@export var anchor_transition := 2.0
## In game: draw the zone (yellow box) to tune it.
@export var show_flat_zone := false
## Agents (items, NPCs, players) inside the zone are drawn glued to it (same placement and
## tilt) instead of bent by the planet. Needs the Shader Globals bend_zones / bend_zone_count.
@export var bend_agents := false
## Agents up to this high above the zone's top still count as on it (standing on its roof).
@export var bend_agents_above := 3.0
@export var machine_name := "Machine"
@export var energy := 0.0
@export var max_energy := 100.0
@export var consumption := 2.0               # energy per second while running
@export var energy_per_biomass := 1.0        # energy gained per unit of biomass fed to it
@export var start_running := false
## How close (from the machine's center) the player must be to use it.
## Set it per machine: bigger machines need a bigger range. The ring shows this zone.
@export var interact_range := 2.0
@export var label_height := 2.0              # where the status text floats
## Online: the host sends energy / on-off to the clients when they change, at most this
## often (seconds), and at least once a second (players who just joined).
@export var net_sync_interval := 0.2

var running := false

# Network (host side): what the clients last got
var _net_energy := NAN
var _net_running := false
var _net_t := 0.0
var _net_full := 0.0

var _ring := MeshInstance3D.new()
var _label := Label3D.new()
var _base_pos := {}                          # (kept for older scripts that fill it)
var _base_xf := {}                           # visual child -> its transform in the scene
var _view_ready := false
var _aabb := AABB()                          # its flat zone (own space): the anchor is found in it
var _zone_debug: MeshInstance3D = null       # show_flat_zone
## Logic -> drawn transform of this frame (children inside it use the same one).
var view_xf := Transform3D.IDENTITY


func _ready() -> void:
	_inherit_follow_view()
	if ride_on != null:
		process_priority = ride_on.process_priority + 1   # after the ship: its placement of THIS frame
	add_to_group("machines")
	_build_ring()
	_build_label()
	running = start_running and energy > 0.0
	_update_label()
	# Remember where the visuals sit, so they can follow the planet curve / wrap view
	for c in get_children():
		if c is Node3D:
			_base_pos[c] = c.position


# --- Called by the player controller ------------------------------------------------

## Left click / R near the machine. Returns true if the carried item was used.
func interact(agent_species, agent_index: int, held_species, held_index: int) -> bool:
	if held_species != null and held_species.has_method("empty_tank"):
		var biomass: float = held_species.empty_tank(held_index)
		print("Machine got %.1f biomass from the vacuum" % biomass)
		var gained := minf(biomass * energy_per_biomass, max_energy - energy)
		energy += gained
		_update_label()

		# ... use it: fuel, credits, progress ...
		return false                     # the vacuum stays in your hands, empty
	# ... your existing behaviour for other items ...
	if held_species != null:
		return feed(held_species, held_index)
	if running:
		stop()
	else:
		start()
	return false


## Turn a carried agent into energy. Refused when the machine is full.
func feed(sp, j: int) -> bool:
	if energy >= max_energy:
		return false
	var gained := minf(sp.current_biomass[j] * energy_per_biomass, max_energy - energy)
	energy += gained
	sp.Remove_Life(j)                         # the item is consumed
	fed.emit(sp, j, gained)
	energy_changed.emit(energy, max_energy)
	_update_label()
	return true


func start() -> void:
	if running or energy <= 0.0:
		return
	running = true
	started.emit()
	_update_label()


func stop() -> void:
	if not running:
		return
	running = false
	stopped.emit()
	_update_label()


func set_highlight(on: bool) -> void:
	_ring.visible = on


## Text shown in the controller's status line when the player stands next to it.
func status_text() -> String:
	return "%s   ·   Energy %d / %d   ·   %s" % [
			machine_name, roundi(energy), roundi(max_energy), "ON" if running else "OFF"]


# --- Running -----------------------------------------------------------------------

func _process(delta: float) -> void:
	if follow_view:
		_follow_view()
	_net_sync(delta)
	if _net_client():
		return                                # the host runs it: we only show its state
	if not running:
		return
	var used := minf(consumption * delta, energy)
	energy -= used
	_work(delta)
	energy_changed.emit(energy, max_energy)
	if energy <= 0.0:
		energy = 0.0
		stop()                                # out of energy
	_update_label()


# --- Network: the host owns the machines, the clients show their state --------------

func _net_online() -> bool:
	return multiplayer.has_multiplayer_peer() \
			and not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer)


func _net_client() -> bool:
	return _net_online() and not multiplayer.is_server()


## Host: energy / on-off to the clients when they change (and once a second anyway).
func _net_sync(delta: float) -> void:
	if not _net_online() or not multiplayer.is_server() or multiplayer.get_peers().is_empty():
		return
	_net_t -= delta
	_net_full -= delta
	var switched := running != _net_running
	var changed := switched or is_nan(_net_energy) or absf(energy - _net_energy) > 0.01
	if (changed and (switched or _net_t <= 0.0)) or _net_full <= 0.0:
		_net_t = net_sync_interval
		_net_full = 1.0
		_net_energy = energy
		_net_running = running
		_net_state.rpc(energy, running)


## Client: the machine's state, from the host.
@rpc("authority", "call_remote", "unreliable_ordered")
func _net_state(e: float, r: bool) -> void:
	var switched := r != running
	energy = e
	running = r
	if switched:
		(started if r else stopped).emit()
	energy_changed.emit(energy, max_energy)
	_update_label()


## Override in a script that extends Machine: what the machine does while running.
## Called every frame while it has energy.
func _work(_delta: float) -> void:
	pass


# --- Visuals -----------------------------------------------------------------------

## Move the visible children (not the node itself, whose position is the machine's
## real place for the game logic) to where the machine is DRAWN: the wrap copy near the
## view, on the little planet, as one rigid piece exact at its point nearest the view's
## center (see ViewBend). Does nothing in a flat, non-wrapped view.
## Inside a parent that follows the view (the ship): uses the PARENT's placement, so it
## stays exactly where it belongs on it. Children that follow the view themselves are left
## alone: they keep their real place and move their own visuals.
func _follow_view() -> void:
	if not _view_ready:
		_setup_view()
	var parent := _carrier()
	if parent != null:
		view_xf = parent.view_xf                  # placed like the ship it's on: no tilt of its own
	else:
		view_xf = ViewBend.view_transform(self, _aabb, follow_tilt, tilt_scale,
				outside_anchor == 1, anchor_transition)
		if bend_agents:
			ViewBend.publish_zone(self, _aabb, view_xf, bend_agents_above)
	var xf := global_transform
	var local := xf.affine_inverse() * view_xf * xf
	for c in _base_xf:
		if is_instance_valid(c):
			c.transform = local * _base_xf[c]
	_draw_flat_zone()


func _draw_flat_zone() -> void:
	if not show_flat_zone:
		if _zone_debug != null:
			_zone_debug.visible = false
		return
	# Live tuning (Remote Inspector while playing): a zone given by hand is read again
	# every frame. (The automatic one is measured once, before anything is moved.)
	if flat_zone_size != Vector3.ZERO:
		_aabb = ViewBend.flat_zone(self, flat_zone_size, flat_zone_center, flat_zone_margin)
	if _zone_debug == null:
		_zone_debug = ViewBend.make_zone_debug(self)
	_zone_debug.visible = true
	ViewBend.place_zone_debug(_zone_debug, self, _aabb, view_xf)


## Once: which children are visuals (moved with it), their place in the scene, its box.
func _setup_view() -> void:
	_view_ready = true
	_inherit_follow_view()
	_aabb = ViewBend.flat_zone(self, flat_zone_size, flat_zone_center, flat_zone_margin,
			[_ring, _label])
	_base_xf.clear()
	for c in get_children():
		if c is Node3D and not ("follow_view" in c):   # a nested machine moves itself
			_base_xf[c] = c.transform


## Inside a node that has follow_view (a ship, another machine): same setting as it.
func _inherit_follow_view() -> void:
	var parent: Node = ride_on if ride_on != null else get_parent()
	if parent != null and "follow_view" in parent:
		follow_view = parent.follow_view


## The ship it rides on: ride_on, else its parent, if that one follows the view (has a
## placement this frame). null: the machine places itself.
func _carrier() -> Node3D:
	if not ride_enabled:
		return null
	var c: Node = ride_on if ride_on != null else get_parent()
	if c is Node3D and "view_xf" in c and "follow_view" in c and c.follow_view:
		return c
	return null


func _build_ring() -> void:
	# The ring marks the interaction zone on the ground
	var torus := TorusMesh.new()
	torus.inner_radius = interact_range * 0.95
	torus.outer_radius = interact_range
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(1.0, 0.85, 0.3)
	torus.material = mat
	_ring.mesh = torus
	_ring.scale = Vector3(1.0, 0.05, 1.0)    # flat on the ground
	_ring.position.y = 0.03
	_ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_ring.visible = false
	add_child(_ring)


func _build_label() -> void:
	_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_label.position.y = label_height
	_label.font_size = 48
	_label.pixel_size = 0.005
	_label.outline_size = 8
	_label.no_depth_test = true                # readable through grass
	add_child(_label)


func _update_label() -> void:
	var ratio := energy / max_energy if max_energy > 0.0 else 0.0
	_label.text = "%s\n%d / %d  %s" % [machine_name, roundi(energy), roundi(max_energy),
			"ON" if running else "OFF"]
	_label.modulate = Color.RED.lerp(Color.GREEN, ratio)
