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

var _base_xf := {}                           # visual child -> its transform in the scene
var _view_ready := false
var _aabb := AABB()                          # its box (own space): the anchor is found in it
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
		_aabb = ViewBend.local_aabb(self)
		for c in get_children():
			if c is Node3D and not ("follow_view" in c):
				_base_xf[c] = c.transform
	var parent := get_parent()
	if parent != null and "view_xf" in parent and parent.follow_view:
		view_xf = parent.view_xf                  # inside another follower: its placement
	else:
		view_xf = ViewBend.view_transform(self, _aabb, follow_tilt)
	var xf := global_transform
	var local := xf.affine_inverse() * view_xf * xf
	for c in _base_xf:
		if is_instance_valid(c):
			c.transform = local * _base_xf[c]
