class_name ViewBend
extends RefCounted
## How a RIGID object (ship, machine, building) is drawn on the wrapped little planet.
## Agents are bent exactly by their shader around the view's center; a rigid object can't
## be bent, so it is placed as one piece, exact at its point NEAREST the view's center:
##   - you're inside / on it: that point is where you stand, so it's drawn unbent right
##     there and your agent stands exactly on its floor
##   - far away: placed and leaning like the planet's surface under its nearest point
## Used by Machine and ViewFollower (view_xf: logic position -> drawn position).


## The object's box in its own space, from every VisualInstance3D under it.
## Call it before anything is moved (its children at their place in the scene).
static func local_aabb(node: Node3D) -> AABB:
	var inv := node.global_transform.affine_inverse()
	var box := AABB()
	var first := true
	for vi in node.find_children("*", "VisualInstance3D", true, false):
		var b: AABB = (inv * (vi as VisualInstance3D).global_transform) * (vi as VisualInstance3D).get_aabb()
		box = b if first else box.merge(b)
		first = false
	return box


## Logic -> drawn transform for this rigid object (world space). Identity in a flat,
## non-wrapped view.
static func view_transform(node: Node3D, aabb: AABB, tilt: bool) -> Transform3D:
	var cam := node.get_viewport().get_camera_3d()
	if cam == null:
		return Transform3D.IDENTITY
	var center: Vector3 = cam.get_wrap_center() if cam.has_method("get_wrap_center") \
			else cam.global_position
	var xf := node.global_transform
	# The object's point nearest the view's center (in its box, in its own space)
	var lc := xf.affine_inverse() * WorldWrap.nearest_image(center, xf.origin)
	var la := Vector3(clampf(lc.x, aabb.position.x, aabb.end.x),
			clampf(lc.y, aabb.position.y, aabb.end.y),
			clampf(lc.z, aabb.position.z, aabb.end.z))
	var anchor := xf * la
	# Its copy near the view (wrap), and where that point is drawn on the planet
	var near := WorldWrap.nearest_image(anchor, center)
	var shift := near - anchor
	var drawn := WorldWrap.curve(near, center)
	var b := Basis()
	if tilt and WorldWrap.planet_radius > 0.0:
		var d := Vector3(near.x - center.x, 0.0, near.z - center.z)
		var dist := d.length()
		if dist > 1e-5:
			b = Basis(Vector3.UP.cross(d / dist), dist / WorldWrap.planet_radius)
	# x -> drawn + b * (x + shift - near): exact at the anchor, rigid everywhere else
	return Transform3D(b, drawn - b * near) * Transform3D(Basis(), shift)
