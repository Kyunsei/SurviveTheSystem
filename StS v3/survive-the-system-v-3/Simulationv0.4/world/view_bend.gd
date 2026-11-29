class_name ViewBend
extends RefCounted
## How a RIGID object (ship, platform, machine) is drawn on the wrapped little planet.
## Agents are bent exactly by their shader around the view's center; a rigid object can't
## be bent, so it is placed as one piece, exact at its point NEAREST the view's center,
## searched in its FLAT ZONE (a box in its own space):
##   - you're inside / on the zone: that point is where you stand, so it's drawn unbent
##     right there and your agent stands exactly on it
##   - outside: placed and leaning like the planet's surface under the zone's nearest point
## Used by Machine and ViewFollower (view_xf: logic position -> drawn position).


## The object's box in its own space, from its own meshes. Not counted: the nodes in
## `exclude`, floating text (Label3D), and anything that follows the view by itself (a
## machine on the ship: its mesh, interaction ring and label) with everything under it.
## Call it before anything is moved.
static func local_aabb(node: Node3D, exclude: Array = []) -> AABB:
	var inv := node.global_transform.affine_inverse()
	var box := AABB()
	var first := true
	for vi in node.find_children("*", "VisualInstance3D", true, false):
		if vi is Label3D:
			continue
		var skip := false
		for e in exclude:
			if e != null and (vi == e or (e as Node).is_ancestor_of(vi)):
				skip = true
				break
		# Inside a nested follower (a machine...): it places itself, not part of this shape
		var n: Node = vi
		while not skip and n != null and n != node:
			if n != vi and "follow_view" in n:
				skip = true
			n = n.get_parent()
		if skip:
			continue
		var v := vi as VisualInstance3D
		var b: AABB = (inv * v.global_transform) * v.get_aabb()
		box = b if first else box.merge(b)
		first = false
	return box


## The flat zone: given by hand (size not zero), else the meshes' box; then grown (+) or
## shrunk (-) by margin on each side.
static func flat_zone(node: Node3D, size: Vector3, center: Vector3, margin: Vector3,
		exclude: Array = []) -> AABB:
	var box := AABB(center - size * 0.5, size) if size != Vector3.ZERO \
			else local_aabb(node, exclude)
	box.position -= margin
	box.size = (box.size + margin * 2.0).max(Vector3.ZERO)
	return box


## Logic -> drawn transform for this rigid object (world space). Identity in a flat,
## non-wrapped view. tilt_scale: how much it leans with the planet (1 = exactly, 0 = never).
## outside_center: outside the zone, the zone's center is the exact point (else its point
## nearest the view), reached over `transition` (own units) from the zone's edge: no jump.
static func view_transform(node: Node3D, zone: AABB, tilt: bool, tilt_scale := 1.0,
		outside_center := false, transition := 2.0) -> Transform3D:
	var center := view_center(node)
	if center == Vector3.INF:
		return Transform3D.IDENTITY
	var xf := node.global_transform
	# The zone's point nearest the view's center (in the object's own space)
	var lc := xf.affine_inverse() * WorldWrap.nearest_image(center, xf.origin)
	var la := Vector3(clampf(lc.x, zone.position.x, zone.end.x),
			clampf(lc.y, zone.position.y, zone.end.y),
			clampf(lc.z, zone.position.z, zone.end.z))
	if outside_center:
		# Outside (above, under, beside): toward the zone's center, smoothly from its edge
		var out := lc.distance_to(la)            # 0 inside the zone
		var t := 1.0 if transition <= 0.0 else smoothstep(0.0, transition, out)
		if out > 0.0:
			la = la.lerp(zone.get_center(), t)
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
			b = Basis(Vector3.UP.cross(d / dist), dist / WorldWrap.planet_radius * tilt_scale)
	# x -> drawn + b * (x + shift - near): exact at the anchor, rigid everywhere else
	return Transform3D(b, drawn - b * near) * Transform3D(Basis(), shift)


## Debug: a yellow wireframe box (unit cube 0..1), drawn on top of everything.
static func make_zone_debug(parent: Node) -> MeshInstance3D:
	var c := [
		Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(1, 0, 1), Vector3(0, 0, 1),
		Vector3(0, 1, 0), Vector3(1, 1, 0), Vector3(1, 1, 1), Vector3(0, 1, 1),
	]
	var edges := [0, 1, 1, 2, 2, 3, 3, 0, 4, 5, 5, 6, 6, 7, 7, 4, 0, 4, 1, 5, 2, 6, 3, 7]
	var im := ImmediateMesh.new()
	im.surface_begin(Mesh.PRIMITIVE_LINES)
	for e in edges:
		im.surface_add_vertex(c[e])
	im.surface_end()
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(1.0, 0.9, 0.2)
	mat.no_depth_test = true
	var mi := MeshInstance3D.new()
	mi.mesh = im
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.top_level = true                          # placed in world space
	parent.add_child(mi, false, Node.INTERNAL_MODE_BACK)
	return mi


## Debug box over the zone, where it's drawn this frame.
static func place_zone_debug(mi: MeshInstance3D, node: Node3D, zone: AABB, view_xf: Transform3D) -> void:
	mi.global_transform = view_xf * node.global_transform \
			* Transform3D(Basis.from_scale(zone.size.max(Vector3.ONE * 0.01)), zone.position)


## Where the view is centered (the followed agent, or the camera); INF without a camera.
static func view_center(node: Node) -> Vector3:
	var cam := node.get_viewport().get_camera_3d()
	if cam == null:
		return Vector3.INF
	return cam.get_wrap_center() if cam.has_method("get_wrap_center") else cam.global_position


# --- Agents on platforms (shaders) ---------------------------------------------------------
# Each platform publishes its zone every frame (publish_zone); just before the frame is
# drawn they're all uploaded to the Shader Globals bend_zones / bend_zone_count, read by the
# agent shaders' curve(): an agent inside a zone is drawn with that platform's placement.

const MAX_ZONES := 16

static var _uploader: _ZoneUploader = null
static var _warned := false


class _ZoneUploader:
	var img := Image.create(8, MAX_ZONES, false, Image.FORMAT_RGBAF)
	var tex: ImageTexture
	var zones: Array = []                    # this frame: [world->zone, min, max, world->drawn]

	func _init() -> void:
		tex = ImageTexture.create_from_image(img)
		RenderingServer.global_shader_parameter_set("bend_zones", tex)
		RenderingServer.global_shader_parameter_set("bend_zone_count", 0)
		RenderingServer.frame_pre_draw.connect(upload)

	func upload() -> void:
		var n := mini(zones.size(), MAX_ZONES)
		for z in n:
			var zd: Array = zones[z]
			_rows(z, 0, zd[0])
			var lo: Vector3 = zd[1]
			var hi: Vector3 = zd[2]
			img.set_pixel(3, z, Color(lo.x, lo.y, lo.z, 0.0))
			img.set_pixel(4, z, Color(hi.x, hi.y, hi.z, 0.0))
			_rows(z, 5, zd[3])
		if n > 0:
			tex.update(img)
		RenderingServer.global_shader_parameter_set("bend_zone_count", n)
		zones.clear()                         # platforms publish again next frame

	## An affine transform as 3 rows: (basis row, origin) per texel.
	func _rows(z: int, t: int, m: Transform3D) -> void:
		for r in 3:
			img.set_pixel(t + r, z, Color(m.basis.x[r], m.basis.y[r], m.basis.z[r], m.origin[r]))


## A platform (ViewFollower / Machine) says where its zone is and how it's drawn this frame.
## zone: its flat zone (own space); view_xf: its logic -> drawn transform; above: extra
## height over the zone where agents still count as on it (standing on its top).
static func publish_zone(node: Node3D, zone: AABB, view_xf: Transform3D, above: float) -> void:
	if _uploader == null:
		# Shader Globals live in the Project Settings as shader_globals/<name>
		if not ProjectSettings.has_setting("shader_globals/bend_zones") \
				or not ProjectSettings.has_setting("shader_globals/bend_zone_count"):
			if not _warned:
				_warned = true
				push_warning("ViewBend: add the Shader Globals bend_zones (sampler2D) and bend_zone_count (int) in the Project Settings: agents won't follow platforms until then")
			return
		_uploader = _ZoneUploader.new()
	var c := view_center(node)
	if c == Vector3.INF:
		return
	# The shaders work with positions near the view (wrap copy): same copy as the platform's
	var xf := node.global_transform
	var to_logic := Transform3D(Basis(), xf.origin - WorldWrap.nearest_image(xf.origin, c))
	var hi := zone.end + Vector3(0.0, above, 0.0)
	_uploader.zones.append([xf.affine_inverse() * to_logic, zone.position, hi, view_xf * to_logic])
