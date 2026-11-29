class_name ViewFollower
extends Node3D
## Any object (a ship, a building...) drawn where the view shows it: the copy near the view
## (wrap view), bent onto the little planet and leaning with it. Same as Machine.
##
## The node itself never moves (its position stays the real one, for the game logic):
## only its visual children are moved. Children that follow the view themselves (a Machine
## or another ViewFollower inside it) are left alone: they move their own visuals.
## Put this script on the ship's root (or extend it: `extends ViewFollower`).

## Off: drawn at its real place (no wrap copy, no planet bend).
@export var follow_view := true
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
@export var bend_agents := true
## Agents up to this high above the zone's top still count as on it (standing on its roof).
@export var bend_agents_above := 3.0

var _base_xf := {}                           # visual child -> its transform in the scene
var _view_ready := false
var _aabb := AABB()                          # its flat zone (own space): the anchor is found in it
var _zone_debug: MeshInstance3D = null       # show_flat_zone
## Logic -> drawn transform of this frame (followers inside it use the same one).
var view_xf := Transform3D.IDENTITY


func _ready() -> void:
	var parent := get_parent()
	if parent != null and "follow_view" in parent:
		follow_view = parent.follow_view         # inside another follower: same setting


func _process(_delta: float) -> void:
	if follow_view:
		follow_the_view()


## Moves the visual children to where this node is drawn: one rigid piece, exact at its
## point nearest the view's center (you inside it: unbent where you stand). Call it every
## frame (here in _process, or from your own _process if you override it).
func follow_the_view() -> void:
	if not _view_ready:
		_view_ready = true
		_aabb = ViewBend.flat_zone(self, flat_zone_size, flat_zone_center, flat_zone_margin,
			[])
		for c in get_children():
			if c is Node3D and not ("follow_view" in c):
				_base_xf[c] = c.transform
	var parent := get_parent()
	if parent != null and "view_xf" in parent and parent.follow_view:
		view_xf = parent.view_xf                  # inside another follower: its placement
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
