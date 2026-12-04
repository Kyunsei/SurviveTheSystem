class_name ReplayRecorder
extends Node
## Records the planet while you play, then replays it in 3D: every agent of every species,
## drawn by the game's own renderer (same sprites, colours, sizes, life stages, actions).
##
## Recording (host / solo): every record_every seconds, each species' rendering data
## (position, colour, height, state, size, life: what the renderer draws) is copied (one
## native copy, no loop) and compressed on a worker thread: no hitch on the main thread.
## Species that don't move (plants) are only recorded every static_every frames.
## Replay: start_replay() (or the replay key): the simulation stops, the recorded frames
## are played back at `fps` frames per second, seen from a free camera above the planet.
##   Space pause   Left / Right slower / faster   Up / Down step (paused)   Esc / key: end
##   WASD / arrows-less: move the camera   mouse wheel: zoom
## Ending it puts everything back (the live world is drawn again, the simulation resumes).
## Kept between scenes: going to the hub and back, the recording goes on where it stopped
## (per scene, in memory while the game runs; Reset save forgets it).
## Put it in the planet scene. alifemanager / sim_manager: found by themselves if empty.

@export var alifemanager: AlifeManager
@export var sim_manager: SimulationManager
@export var recording := true
@export var record_every := 2.0               # seconds of play between two frames
@export var max_frames := 3600                # oldest frames dropped past this (0 = no limit)
## Plants (species that never move): recorded once every this many frames (they change slowly).
@export var static_every := 5
@export var fps := 15.0                       # replay: frames shown per second
@export var replay_key := KEY_F7              # starts / ends the replay (0 = only from code)
@export var camera_height_ratio := 0.6        # start height above the planet, x world width
@export var pan_speed := 1.0                  # camera move speed, x height per second
## Camera tilt below the horizon (degrees): 90 = straight down, 45 = looking down at 45°.
@export_range(10.0, 90.0) var camera_pitch := 45.0
## No fog during the replay (the scene's Environment fog and volumetric fog), back after.
@export var disable_fog := true

## Frames: Array of [time (s), Array per species of compressed PackedByteArray, counts].
var frames: Array = []

## Every scene's recording (scene path -> {frames, time}): survives scene changes.
static var _store := {}


## Set by play_anywhere: the scene to replay once it's loaded.
static var _replay_on_load := ""


## Plays the recording from any scene: here if this scene has one, else the recorded
## planet is loaded and its replay starts as soon as its world is ready.
## Returns false if nothing was recorded.
static func play_anywhere(tree: SceneTree) -> bool:
	var best := ""
	var most := 0
	for path in _store:
		var n: int = _store[path]["frames"].size()
		if n > most:
			most = n
			best = path
	if best == "":
		return false
	var here := tree.current_scene
	if here != null and here.scene_file_path == best:
		for r in tree.get_nodes_in_group("replay_recorders"):
			r.start_replay()
			return true
	_replay_on_load = best
	var net := tree.root.get_node_or_null("Network")
	if net != null:
		net.change_scene(best)
	else:
		tree.change_scene_to_file(best)
	return true


## Forgets every recording (new game).
static func clear_all() -> void:
	_store.clear()
var replaying := false

var _t := 0.0
var _play_t := 0.0
var _frame := 0
var _paused := false
var _rman = null                              # AlifeRendererManager
var _was_running := true
var _was_interp := false
var _planet_r := 0.0
var _old_cam: Camera3D = null
var _cam := Camera3D.new()
var _hud := CanvasLayer.new()
var _hud_label := Label.new()
var _speed := 1.0
var _pc = null                                # PlayerController: its planet view, off meanwhile
var _pc_planet := true
var _env: Environment = null
var _fog_was := false
var _vfog_was := false
var _play_time := 0.0                         # seconds of play recorded


func _ready() -> void:
	add_to_group("replay_recorders")
	process_mode = Node.PROCESS_MODE_ALWAYS
	_hud.layer = 120
	_hud.visible = false
	add_child(_hud)
	_hud_label.position = Vector2(16, 16)
	_hud_label.add_theme_font_size_override("font_size", 16)
	_hud_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	_hud_label.add_theme_constant_override("outline_size", 5)
	_hud.add_child(_hud_label)
	_cam.far = 20000.0
	add_child(_cam)
	# This scene's recording so far (came back from another scene): continues it
	var path := _scene_path()
	if _store.has(path):
		frames = _store[path]["frames"]
		_play_time = _store[path]["time"]
	else:
		_store[path] = {"frames": frames, "time": 0.0}


func _scene_path() -> String:
	var sc := get_tree().current_scene
	return sc.scene_file_path if sc != null else str(get_path())


func _process(delta: float) -> void:
	if replaying:
		_replay_step(delta)
		return
	# Came here to replay (play_anywhere): starts once the world is ready
	if _replay_on_load != "" and _replay_on_load == _scene_path():
		if alifemanager == null:
			alifemanager = _find(get_tree().root, "AlifeManager")
		if alifemanager != null and alifemanager.world_generated:
			_replay_on_load = ""
			start_replay()
			return
	if not recording or not _host():
		return
	if alifemanager == null:
		alifemanager = _find(get_tree().root, "AlifeManager")
	if alifemanager == null or not alifemanager.world_generated:
		return
	_play_time += delta
	_t -= delta
	if _t <= 0.0:
		_t = record_every
		alifemanager.when_free(_record)           # arrays free: no tick, no render write


# --- Recording ---------------------------------------------------------------------------

## One frame: a raw copy of every species' rendering data (main thread, native copies:
## fast), compressed on a worker thread, then added to the frames.
## Count -1 = not recorded this time (a plant): the previous frame's is shown.
var _frame_no := 0
var _busy := false

func _record() -> void:
	if _busy:
		return                                    # the last one is still being compressed
	var raws := []
	var counts := PackedInt32Array()
	for sp in alifemanager.species_array:
		var still: bool = "moves" in sp and not sp.moves
		if sp.rend_data == null or (still and _frame_no % maxi(static_every, 1) != 0 \
				and not frames.is_empty()):
			raws.append(PackedByteArray())
			counts.append(-1)
			continue
		var d: PackedFloat32Array = sp.rend_data.data
		var n := mini(d.size() / 4, sp.entity_count)
		raws.append(d.slice(0, n * 4).to_byte_array())   # own copy (native)
		counts.append(n)
	_frame_no += 1
	_busy = true
	var t := _play_time
	WorkerThreadPool.add_task(_compress.bind(raws, counts, t))


## Worker thread: compresses, then hands the frame to the main thread.
func _compress(raws: Array, counts: PackedInt32Array, t: float) -> void:
	var out := []
	for b in raws:
		out.append((b as PackedByteArray).compress(FileAccess.COMPRESSION_ZSTD) if b.size() > 0 else b)
	_add_frame.call_deferred(t, out, counts)


func _add_frame(t: float, out: Array, counts: PackedInt32Array) -> void:
	_busy = false
	frames.append([t, out, counts])
	if max_frames > 0 and frames.size() > max_frames:
		frames.pop_front()
	_store[_scene_path()] = {"frames": frames, "time": _play_time}


## Memory used by the frames (bytes).
func memory_used() -> int:
	var total := 0
	for f in frames:
		for b in f[1]:
			total += b.size()
	return total


# --- Replay ------------------------------------------------------------------------------

func start_replay() -> void:
	if replaying or frames.is_empty():
		if frames.is_empty():
			print("Replay: nothing recorded yet")
		return
	if alifemanager == null:
		alifemanager = _find(get_tree().root, "AlifeManager")
	if sim_manager == null:
		sim_manager = _find(get_tree().root, "SimulationManager")
	_rman = _find(get_tree().root, "AlifeRendererManager")
	if _rman == null:
		push_warning("Replay: no AlifeRendererManager found")
		return
	alifemanager.wait_simulation()
	replaying = true
	_paused = false
	_speed = 1.0
	_frame = 0
	_play_t = 0.0
	# The live world stops and isn't drawn meanwhile
	if sim_manager != null:
		_was_running = sim_manager.running
		sim_manager.running = false
	_was_interp = _rman.interpolate
	_rman.interpolate = false
	# Flat world, seen from above: the player's planet view off (it would bend it back)
	_pc = _find(get_tree().root, "PlayerController")
	if _pc != null:
		_pc_planet = _pc.planet_view
		_pc.planet_view = false
		_pc._planet_sent = NAN                    # sends the flat world now
		_pc._update_planet()
	WorldWrap.visual = false                      # no wrapped copies around the view
	for sp in alifemanager.species_array:
		if sp.renderer3D != null:
			sp.renderer3D.set_wrap_view(false)
	_planet_r = WorldWrap.planet_radius
	WorldWrap.planet_radius = 0.0
	RenderingServer.global_shader_parameter_set("planet_radius", 0.0)
	_old_cam = get_viewport().get_camera_3d()
	if disable_fog:
		_env = _environment()
		if _env != null:
			_fog_was = _env.fog_enabled
			_vfog_was = _env.volumetric_fog_enabled
			_env.fog_enabled = false
			_env.volumetric_fog_enabled = false
	var ws: Vector3 = alifemanager.world.size
	# Above the middle, pulled back south so the middle is in the centre of the view
	var h := ws.x * camera_height_ratio
	var pitch := deg_to_rad(camera_pitch)
	var back := h / tan(pitch) if camera_pitch < 89.9 else 0.0
	_cam.global_position = Vector3(ws.x * 0.5, h, ws.z * 0.5 + back)
	_cam.rotation = Vector3(-pitch, 0.0, 0.0)
	_cam.current = true
	_hud.visible = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_show(0)
	print("Replay: %d frames (%.1f MB)" % [frames.size(), memory_used() / 1048576.0])


func stop_replay() -> void:
	if not replaying:
		return
	replaying = false
	_hud.visible = false
	_rman.interpolate = _was_interp
	_rman.run_visualisation()                     # the live world drawn again
	WorldWrap.planet_radius = _planet_r
	RenderingServer.global_shader_parameter_set("planet_radius", _planet_r)
	if _pc != null and is_instance_valid(_pc):
		_pc.planet_view = _pc_planet              # the player's view as it was
		_pc._planet_sent = NAN
		_pc._wrap_sent = -1
		_pc._update_planet()
		_pc._update_wrap_view()
	if _env != null:
		_env.fog_enabled = _fog_was
		_env.volumetric_fog_enabled = _vfog_was
		_env = null
	if is_instance_valid(_old_cam):
		_old_cam.current = true
	if sim_manager != null:
		sim_manager.running = _was_running


func _replay_step(delta: float) -> void:
	_move_camera(delta)
	if not _paused:
		_play_t += delta * fps * _speed
		var f := int(_play_t)
		if f >= frames.size():
			f = frames.size() - 1
			_paused = true                        # the end: stays on the last frame
		if f != _frame:
			_show(f)
	var t: float = frames[_frame][0]
	_hud_label.text = "REPLAY   %02d:%02d / %02d:%02d   x%s%s\nSpace pause   Left/Right speed   Up/Down step   WASD move   wheel zoom   Esc end" % [
			int(t) / 60, int(t) % 60, int(frames[-1][0]) / 60, int(frames[-1][0]) % 60,
			str(snappedf(_speed, 0.01)), "   (paused)" if _paused else ""]


## Draws frame f with the species' own renderers.
func _show(f: int) -> void:
	_frame = clampi(f, 0, frames.size() - 1)
	var species: Array = alifemanager.species_array
	for k in species.size():
		var sp = species[k]
		if sp.rend_data == null or sp.renderer3D == null:
			continue
		# Not recorded in this frame (a plant): the last frame that has it
		var g := _frame
		while g > 0 and (k >= frames[g][2].size() or frames[g][2][k] < 0):
			g -= 1
		var fg: Array = frames[g]
		var n: int = fg[2][k] if k < fg[2].size() else 0
		var d := PackedFloat32Array()
		if n > 0:
			d = (fg[1][k] as PackedByteArray).decompress(n * 16,
					FileAccess.COMPRESSION_ZSTD).to_float32_array()
		else:
			n = 0
		sp.rend_data.resize(n)
		sp.rend_data.data = d
		sp.rend_data.dirty = true
		sp.renderer3D.ensure_instances3D(n)
		sp.rend_data.upload()
		sp.renderer3D.set_count(n)


## The Environment in use: the current camera's own, else the scene's WorldEnvironment.
func _environment() -> Environment:
	var cam := get_viewport().get_camera_3d()
	if cam != null and cam.environment != null:
		return cam.environment
	var w := get_viewport().world_3d
	if w != null and w.environment != null:
		return w.environment
	var we := _find_we(get_tree().root)
	return we.environment if we != null else null


func _find_we(node: Node) -> WorldEnvironment:
	if node is WorldEnvironment:
		return node
	for c in node.get_children():
		var f := _find_we(c)
		if f != null:
			return f
	return null


func _move_camera(delta: float) -> void:
	var dir := Vector3.ZERO
	if Input.is_physical_key_pressed(KEY_W): dir.z -= 1.0
	if Input.is_physical_key_pressed(KEY_S): dir.z += 1.0
	if Input.is_physical_key_pressed(KEY_A): dir.x -= 1.0
	if Input.is_physical_key_pressed(KEY_D): dir.x += 1.0
	if dir != Vector3.ZERO:
		_cam.global_position += dir.normalized() * _cam.global_position.y * pan_speed * delta


func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if replay_key != 0 and event.physical_keycode == replay_key:
			if replaying:
				stop_replay()
			else:
				start_replay()
			get_viewport().set_input_as_handled()
			return
		if not replaying:
			return
		match event.physical_keycode:
			KEY_ESCAPE:
				stop_replay()
			KEY_SPACE:
				_paused = not _paused
				if not _paused and _frame >= frames.size() - 1:
					_play_t = 0.0                     # at the end: from the start again
			KEY_RIGHT:
				_speed = minf(_speed * 2.0, 32.0)
			KEY_LEFT:
				_speed = maxf(_speed * 0.5, 0.125)
			KEY_UP:
				_paused = true
				_play_t = _frame + 1
				_show(_frame + 1)
			KEY_DOWN:
				_paused = true
				_play_t = _frame - 1
				_show(_frame - 1)
		get_viewport().set_input_as_handled()
	elif replaying and event is InputEventMouseButton and event.pressed:
		# Zoom: along the view (the tilt stays the same)
		var fwd := -_cam.global_transform.basis.z
		var dist := _cam.global_position.y / maxf(-fwd.y, 0.05)
		if event.button_index == MOUSE_BUTTON_WHEEL_UP and _cam.global_position.y > 2.0:
			_cam.global_position += fwd * dist * 0.1
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_cam.global_position -= fwd * dist * 0.1
		get_viewport().set_input_as_handled()


func _host() -> bool:
	return not multiplayer.has_multiplayer_peer() \
			or multiplayer.multiplayer_peer is OfflineMultiplayerPeer or multiplayer.is_server()


func _find(node: Node, cls: String) -> Node:
	if node.get_script() != null and node.get_script().get_global_name() == cls:
		return node
	var s = node.get_script()
	while s != null:                              # subclasses too (e.g. the planet's sim manager)
		if s.get_global_name() == cls:
			return node
		s = s.get_base_script()
	for c in node.get_children():
		var f := _find(c, cls)
		if f != null:
			return f
	return null
