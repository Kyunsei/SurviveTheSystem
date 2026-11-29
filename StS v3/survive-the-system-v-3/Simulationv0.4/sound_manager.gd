extends Node
## SoundManager (autoload, name it exactly "SoundManager"): every game sound goes through here.
##
## SOUNDS ARE DATA ON THE SPECIES. In a species' _init (or ALIFE base: `var sounds := {}`):
##   sounds = {"eat": preload("res://sfx/crunch.wav"),
##             "step": [preload("res://sfx/step1.wav"), preload("res://sfx/step2.wav")]}
##   sound_volumes = {"step": -8}          # optional: dB for this species only
## An Array = one picked at random each time. Lookup: the first species given that has the
## event (e.g. the item, then the one using it), else default_sounds, else silence.
##
## EVENTS played automatically:
##   Actions (PilotSystem, every player):  pickup, drop, throw, land_item, attack, hurt,
##                                         dash, eat, death
##   Movement (every player):              step, jump, land
##   Items:  use        Shop:  buy
##   Dialogue: dialogue_open, dialogue_next (each new line), dialogue_close
##             (looked up on the NPC's species; an NpcData with a `voice` AudioStream uses it
##             for dialogue_next)
##   Object noise: a species / item with `noise` (AudioStream) plays it in a loop while
##             is_noisy(i) is true: the nearest ones around the view, up to noise_voices.
## Anything else: SoundManager.play(event, species, position) / play_2d(event, species).
##
## NETWORK: the host plays every action, and sends it to the clients (share_sounds), so
## everyone hears everyone. Your own agent's sounds are 2D (no panning); others are 3D,
## placed like the sprites (the copy nearest the view, on the little planet).
##
## Make a scene (sound_manager.tscn) with this script to set the exports, and autoload the
## scene. Add an "SFX" bus in the Audio tab (else Master is used).

## Sounds when no species has the event: event -> AudioStream, or Array of them.
@export var default_sounds := {}
## Volume per event, in dB (negative = quieter), for every species: e.g. {"step": -10}.
## -6 dB is about half as loud. Events not listed: 0.
@export var event_volumes := {}
@export var sfx_bus := "SFX"
@export var voices_3d := 24                  # sounds in the world at once
@export var voices_2d := 8                   # your own sounds / UI at once
## Farther than this from the view's center (world units, across the world's edges): silent.
@export var hearing_radius := 40.0
## 3D loudness falloff: bigger = heard louder from farther (AudioStreamPlayer3D.unit_size).
@export var unit_size := 8.0
@export var pitch_jitter := 0.08             # ± random pitch, so repeats don't sound robotic
@export var volume_jitter_db := 1.5
## The same event of the same species isn't replayed faster than this (seconds).
@export var min_repeat := 0.05

@export_group("Movement")
@export var footsteps := true
@export var step_distance := 1.2             # world units per footstep (x the agent's size)
@export var step_volume_db := -6.0
## Landing sound only after a drop at least this high (x the agent's size): small steps,
## deck edges and bumps make no sound. Louder the higher the fall (full at 4x this).
@export var land_min_drop := 0.6

@export_group("Network")
## Host: every sound made by the game is also sent to the clients (they hear each other).
@export var share_sounds := true

@export_group("Dialogue")
@export var dialogue_sounds := true
@export var dialogue_volume_db := -4.0

@export_group("Object noise")
@export var noise_voices := 8                # noisy objects heard at once (the nearest)
@export var noise_refresh := 0.25            # seconds between two searches for the nearest

enum Prio { AMBIENT, WORLD, OWN }            # who may take a voice from whom

var _p3: Array[AudioStreamPlayer3D] = []
var _p2: Array[AudioStreamPlayer] = []
var _meta := {}                              # player -> [prio, start time]
var _last := {}                              # "event:species" -> time last played
var _controller: PlayerController = null
var _pilots: PilotSystem = null

var _walk := {}                              # host / solo: pilot id -> movement state
var _own := {}                               # network client: our agent's movement state

var _dlg_open := false
var _dlg_text := ""

var _noise: Array[AudioStreamPlayer3D] = []
var _noise_on: Array = []                    # per noise player: [species, index] or null
var _noise_t := 0.0


func _ready() -> void:
	var bus := sfx_bus if AudioServer.get_bus_index(sfx_bus) >= 0 else "Master"
	for k in voices_3d:
		_p3.append(_new_3d(bus))
	for k in voices_2d:
		var p := AudioStreamPlayer.new()
		p.bus = bus
		add_child(p)
		_p2.append(p)
	for k in noise_voices:
		_noise.append(_new_3d(bus))
		_noise_on.append(null)
	get_tree().node_added.connect(_on_node_added)
	_scan.call_deferred(get_tree().root)        # nodes already there (first scene)


func _new_3d(bus: String) -> AudioStreamPlayer3D:
	var p := AudioStreamPlayer3D.new()
	p.bus = bus
	p.unit_size = unit_size
	p.max_distance = 0.0                         # no hard cut: hearing_radius decides
	add_child(p)
	return p


func _process(delta: float) -> void:
	_update_pilot_movement()
	_update_client_steps()
	_update_dialogue()
	_update_noise(delta)


# --- Finding what to listen to ----------------------------------------------------------

func _scan(n: Node) -> void:
	_on_node_added(n)
	for c in n.get_children():
		_scan(c)


func _on_node_added(n: Node) -> void:
	if n.has_meta("_sound_hooked"):
		return
	if n is PilotSystem:
		n.set_meta("_sound_hooked", true)
		_pilots = n
		_connect_pilots(n)
	elif n is PlayerController:
		n.set_meta("_sound_hooked", true)
		_controller = n
	elif n is Shop:
		n.set_meta("_sound_hooked", true)
		n.bought.connect(func(_s, _price): play_2d("buy"))


func _connect_pilots(ps: PilotSystem) -> void:
	ps.picked_up.connect(func(pl, isp, _j): _pilot("pickup", [isp, pl.species], pl))
	ps.dropped.connect(func(pl, isp, _j): _pilot("drop", [isp, pl.species], pl))
	ps.thrown.connect(_on_thrown.bind(ps))
	ps.item_landed.connect(func(isp, _j, pos): play("land_item", [isp], pos))
	ps.attacked.connect(_on_attacked)
	ps.dashed.connect(func(pl): _pilot("dash", [pl.species], pl))
	ps.ate.connect(func(pl, fsp, _j): _pilot("eat", [fsp, pl.species], pl))
	ps.pilot_removed.connect(_on_pilot_removed)


## Louder the harder it's thrown.
func _on_thrown(pl, isp, _j: int, speed: float, ps: PilotSystem) -> void:
	var loud := clampf(speed / maxf(ps.throw_max_speed, 0.01), 0.3, 1.0)
	_pilot("throw", [isp, pl.species], pl, linear_to_db(loud))


func _on_attacked(pl, hits: Array) -> void:
	_pilot("attack", [pl.species], pl)
	for k in mini(hits.size(), 3):               # a few "hurt", not one per agent in the box
		var h: Array = hits[k]
		play("hurt", [h[0]], h[0].position_array[h[1]])


## A played agent is gone: a death sound if it died (released with C: nothing).
func _on_pilot_removed(pl) -> void:
	var sp = pl.species
	var i: int = pl.index
	if sp == null or i < 0 or i >= sp.entity_count:
		return
	if sp.alive_array[i] == 0 or sp.active_alife_array[i] == 0:
		play("death", [sp], sp.position_array[i], 0.0, Prio.OWN)


func _pilot(event: String, species: Array, pl, volume_db := 0.0) -> void:
	play_agent(event, species, pl.species, pl.index, volume_db)


# --- Public ---------------------------------------------------------------------------

## A sound made by agent i of sp: 2D for the player who plays it, 3D for everyone else.
## net: the host also sends it to the clients.
func play_agent(event: String, species, sp, i: int, volume_db := 0.0, net := true) -> void:
	var pl = null
	if "pilot_id" in sp and i < sp.pilot_id.size() and sp.pilot_id[i] >= 0:
		pl = sp.get_pilot(i)
	var pos: Vector3 = sp.alifemanager.visual_position(sp, i)
	if pl != null and pl.poll.is_valid():        # polled here = played on this machine
		play_2d(event, species, volume_db)
	else:
		_play_here(event, species, pos, volume_db, Prio.WORLD)
	if net:
		_send(event, species, pos, volume_db, pl.peer_id if pl != null else 0, Prio.WORLD)


## A sound in the world at pos (simulation position). species: one species, an Array of
## them (the first with this event wins), or null (default_sounds only).
func play(event: String, species, pos: Vector3, volume_db := 0.0, prio := Prio.WORLD,
		net := true) -> void:
	_play_here(event, species, pos, volume_db, prio)
	if net:
		_send(event, species, pos, volume_db, 0, prio)


## A sound with no position: your own agent, UI, shop... (never sent to others)
func play_2d(event: String, species = null, volume_db := 0.0, prio := Prio.OWN) -> void:
	var stream := _stream(event, species)
	if stream == null or _too_soon(event, species):
		return
	play_stream_2d(stream, volume_db + _volume(event, species), prio)


## A given sound with no position (e.g. an NPC's voice).
func play_stream_2d(stream: AudioStream, volume_db := 0.0, prio := Prio.OWN) -> void:
	var p := _voice(_p2, prio) as AudioStreamPlayer
	if p != null and stream != null:
		_start(p, stream, volume_db, prio)


func _play_here(event: String, species, pos: Vector3, volume_db: float, prio: int) -> void:
	var center := _center()
	if center == Vector3.INF:
		return
	var near := WorldWrap.nearest_image(pos, center)
	if Vector2(near.x - center.x, near.z - center.z).length() > hearing_radius:
		return                                   # too far: not even looked up
	var stream := _stream(event, species)
	if stream == null or _too_soon(event, species):
		return
	var p := _voice(_p3, prio) as AudioStreamPlayer3D
	if p == null:
		return                                   # every voice busy with something more important
	p.global_position = WorldWrap.curve(near, center)   # where the sprite is drawn
	_start(p, stream, volume_db + _volume(event, species), prio)


# --- Network: the host shares its sounds -----------------------------------------------

func _online() -> bool:
	return multiplayer.has_multiplayer_peer() \
			and not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer)


func _send(event: String, species, pos: Vector3, volume_db: float, owner: int, prio: int) -> void:
	if not share_sounds or not _online() or not multiplayer.is_server() \
			or multiplayer.get_peers().is_empty():
		return
	var names := PackedStringArray()
	for sp in (species if species is Array else [species]):
		names.append(sp.species_name if sp != null else "")
	_net_sound.rpc(event, names, pos, volume_db, owner, prio)


## Client: a sound the host made. Ours: 2D (our steps are already made here).
@rpc("authority", "call_remote", "unreliable")
func _net_sound(event: String, names: PackedStringArray, pos: Vector3, volume_db: float,
		owner: int, prio: int) -> void:
	var species := []
	var am := _am()
	for n in names:
		species.append(am.codex.species.get(n) if am != null and n != "" else null)
	if owner == multiplayer.get_unique_id():
		# Ours: steps are made here; jump / land too while we predict our movement
		if event == "step" or (event in ["jump", "land"] and _prediction() != null):
			return
		play_2d(event, species, volume_db)
	else:
		_play_here(event, species, pos, volume_db, prio)


# --- Movement: footsteps, jump, landing ---------------------------------------------------

## Solo / host: every played agent (yours 2D, the others 3D and sent to the clients).
func _update_pilot_movement() -> void:
	if _pilots == null or not is_instance_valid(_pilots) or (_online() and not multiplayer.is_server()):
		_walk.clear()
		return
	var seen := {}
	for pl in _pilots.pilots:
		if pl == null:
			continue
		seen[pl.id] = true
		var st: Dictionary = _walk.get(pl.id, {})
		if st.get("sp") != pl.species or st.get("i") != pl.index:
			st = _fresh(pl.species, pl.index)
			_walk[pl.id] = st
		_track(st, pl.vy, pl.air_time <= 0.0, true, true)
	for k in _walk.keys():
		if not seen.has(k):
			_walk.erase(k)


## Network client: no pilot here, only our agent's mirror. Its movement prediction
## (NetSession) simulates jumps and falls like the host: in the air no steps, and our own
## jump / land sounds are made here at once (the host's copies of them are skipped).
## Without prediction: in the air when it moves up or down fast; no jump / land sounds.
func _update_client_steps() -> void:
	var c := _controller
	if not _online() or multiplayer.is_server() or c == null or not is_instance_valid(c) \
			or not c.is_controlling():
		_own.clear()
		return
	var sp = c.controlled_species
	var i: int = c.controlled_index
	if _own.get("sp") != sp or _own.get("i") != i:
		_own = _fresh(sp, i)
	var pred = _prediction()
	if pred != null:
		_track(_own, pred.vy, pred.air_time <= 0.0, true, false)
		return
	# No prediction: guess "in the air" from how fast the drawn agent goes up / down
	var y: float = sp.alifemanager.visual_position(sp, i).y
	var t := Time.get_ticks_msec() / 1000.0
	var vy := 0.0
	if _own.has("y") and t > _own["t"]:
		vy = (y - _own["y"]) / (t - _own["t"])
	_own["y"] = y
	_own["t"] = t
	_track(_own, vy, absf(vy) < 1.5, false, false)


## Client: our agent's predicted pilot (NetSession), or null when it doesn't predict.
func _prediction():
	var net := get_node_or_null("/root/Network")
	var sess = net.session if net != null and "session" in net else null
	if sess == null or not ("_pred" in sess) or not sess._pred_on:
		return null
	return sess._pred


func _fresh(sp, i: int) -> Dictionary:
	return {"sp": sp, "i": i, "pos": Vector3.INF, "walked": 0.0, "vy": 0.0,
			"grounded": true, "top": -INF}


## vertical: vy / grounded are known (a pilot). net: the sounds may be sent to the clients.
func _track(st: Dictionary, vy: float, grounded: bool, vertical: bool, net: bool) -> void:
	var sp = st["sp"]
	var i: int = st["i"]
	if i >= sp.entity_count or sp.active_alife_array[i] != AlifeManager.ACTIVE:
		st["pos"] = Vector3.INF                  # carried / thrown / gone: no steps
		return
	if vertical:
		if vy > 0.0 and st["vy"] <= 0.0 and st["grounded"]:
			play_agent("jump", [sp], sp, i, 0.0, net)
		var y: float = sp.position_array[i].y
		if not grounded:
			st["top"] = maxf(st["top"], y)       # highest point of this time in the air
		elif not st["grounded"]:
			# Landed: how far it dropped from the highest point (a jump counts from its top)
			var drop: float = st["top"] - y
			var min_drop := land_min_drop * maxf(sp.current_size[i], 0.3)
			if drop >= min_drop:
				var loud := clampf(drop / (min_drop * 4.0), 0.3, 1.0)
				play_agent("land", [sp], sp, i, linear_to_db(loud), net)
			st["top"] = -INF
		st["vy"] = vy
		st["grounded"] = grounded

	# Footsteps: by the distance walked where it's drawn (works at any tick rate)
	var pos: Vector3 = sp.alifemanager.visual_position(sp, i)
	var prev: Vector3 = st["pos"]
	st["pos"] = pos
	if prev == Vector3.INF:
		return
	var d := WorldWrap.nearest_image(pos, prev) - prev
	if not footsteps or not grounded or d.length() > 5.0:   # in the air, or teleported
		return
	st["walked"] += Vector2(d.x, d.z).length()
	var stride := step_distance * maxf(sp.current_size[i], 0.3)
	if st["walked"] >= stride:
		st["walked"] = fmod(st["walked"], stride)
		if net:
			play_agent("step", [sp], sp, i, step_volume_db)
		else:
			play_2d("step", [sp], step_volume_db)


# --- Dialogue ------------------------------------------------------------------------------

## Watches the DialogueBox: opened, a new line shown, closed.
func _update_dialogue() -> void:
	var box := get_node_or_null("/root/DialogueBox")
	var open: bool = dialogue_sounds and box != null and box.is_open
	if open and not _dlg_open:
		_dlg_text = ""                           # the first line counts as a new line too
		_dialogue("dialogue_open", false)
	if open:
		var t := _box_text(box)
		# A new line: different text that doesn't just continue the last one (typewriter)
		if t != "" and (_dlg_text == "" or not t.begins_with(_dlg_text)):
			_dialogue("dialogue_next", true)
		_dlg_text = t
	elif _dlg_open:
		_dialogue("dialogue_close", false)
	_dlg_open = open


func _box_text(n: Node) -> String:
	var t := ""
	if (n is Label or n is RichTextLabel) and n.is_visible_in_tree():
		t = n.text
	for c in n.get_children():
		t += _box_text(c)
	return t


## The NPC's own voice (NpcData.voice, for new lines), else its species' sound; with the
## NpcData's voice_pitch and voice_volume_db.
func _dialogue(event: String, voice: bool) -> void:
	var npc := _talking_npc()                    # [species, NpcData] or [null, null]
	var data = npc[1]
	var stream: AudioStream = null
	if voice and data != null and "voice" in data and data.voice != null:
		stream = data.voice
	else:
		stream = _stream(event, [npc[0]])
		if stream == null or _too_soon(event, [npc[0]]):
			return
	var vol := dialogue_volume_db + _volume(event, [npc[0]])
	var pitch := 1.0
	if data != null:
		if "voice_volume_db" in data:
			vol += data.voice_volume_db
		if "voice_pitch" in data:
			pitch = data.voice_pitch
	var p := _voice(_p2, Prio.OWN) as AudioStreamPlayer
	if p != null:
		_start(p, stream, vol, Prio.OWN, pitch)


## The NPC talking to us: from its conversations (solo / host), else from the DialogueBox
## itself (network client: the host sent it the NpcData).
func _talking_npc() -> Array:
	var am := _am()
	if am != null:
		for sp in am.species_array:
			if "_talks" in sp:
				for t in sp._talks:
					if t["peer"] == 0:
						return [sp, t["data"]]
	var box := get_node_or_null("/root/DialogueBox")
	if box != null:
		for prop in ["npc_data", "data", "_data", "current_data", "npc"]:
			if prop in box and box.get(prop) is NpcData:
				var sp = am.codex.species.get("NPC") if am != null else null
				return [sp, box.get(prop)]
	return [null, null]


# --- Object noise: looping sounds of the nearest noisy objects --------------------------------

func _update_noise(delta: float) -> void:
	var am := _am()
	var center := _center()
	if am == null or am.cell_start.is_empty() or center == Vector3.INF:
		_stop_noise()
		return
	_noise_t -= delta
	if _noise_t <= 0.0:
		_noise_t = noise_refresh
		_choose_noisy(am, center)
	# Every frame: each loop follows its object (on the ground or in someone's hands)
	for k in _noise.size():
		var a = _noise_on[k]
		if a == null:
			continue
		var sp = a[0]
		var j: int = a[1]
		var p := _noise[k]
		if j >= sp.entity_count or sp.active_alife_array[j] == 0:
			p.stop()
			_noise_on[k] = null
			continue
		var pos: Vector3 = am.visual_position(sp, j)
		p.global_position = WorldWrap.curve(WorldWrap.nearest_image(pos, center), center)
		if not p.playing:
			p.play()                             # loops even if the file isn't set to loop


## The nearest noisy objects in hearing range, from the contact grid (cheap: only the cells
## around the view, only the species that have a noise).
func _choose_noisy(am: AlifeManager, center: Vector3) -> void:
	var noisy: Array[int] = []
	for s in am.species_array.size():
		var sp = am.species_array[s]
		if "noise" in sp and sp.noise != null:
			noisy.append(s)
	if noisy.is_empty() or am.global_species_offset.size() < am.species_array.size() + 1:
		_stop_noise()
		return

	var W: int = am.GRID_W
	var H: int = am.GRID_H
	var D: int = am.GRID_D
	var cs: Vector3 = am.cell_size
	var ws := WorldWrap.size
	var wx := WorldWrap.mask.x > 0.0
	var wz := WorldWrap.mask.z > 0.0
	var offs: PackedInt32Array = am.global_species_offset
	var r2 := hearing_radius * hearing_radius
	var cx := clampi(int(center.x / cs.x), 0, W - 1)
	var cz := clampi(int(center.z / cs.z), 0, D - 1)
	var rx := ceili(hearing_radius / cs.x)
	var rz := ceili(hearing_radius / cs.z)
	if wx: rx = mini(rx, (W - 1) / 2)
	if wz: rz = mini(rz, (D - 1) / 2)

	var found: Array = []                        # [distance², species, index]
	for dz in range(-rz, rz + 1):
		var z := cz + dz
		if wz: z = posmod(z, D)
		elif z < 0 or z >= D: continue
		for dx in range(-rx, rx + 1):
			var x := cx + dx
			if wx: x = posmod(x, W)
			elif x < 0 or x >= W: continue
			for y in H:
				var cell := x + W * (y + H * z)
				if am.cell_start[cell] == am.cell_start[cell + 1]:
					continue
				for s in noisy:
					var span := am.cell_span(cell, offs[s], offs[s + 1])
					for k in range(span.x, span.y):
						var d: Vector3 = am.sorted_pos[k] - center
						if wx: d.x -= ws.x * roundf(d.x / ws.x)
						if wz: d.z -= ws.z * roundf(d.z / ws.z)
						var dd := d.x * d.x + d.z * d.z
						if dd > r2:
							continue
						var sp = am.species_array[s]
						var j: int = am.cell_items[k] - offs[s]
						if not _is_noisy(sp, j):
							continue
						found.append([dd, sp, j])
	found.sort_custom(func(a, b): return a[0] < b[0])

	# Keep the loops already on a chosen object (no restart), free the others, start new ones
	var want := {}
	for f in found.slice(0, _noise.size()):
		want["%d:%d" % [f[1].species_id, f[2]]] = f
	for k in _noise.size():
		var a = _noise_on[k]
		if a == null:
			continue
		var key := "%d:%d" % [a[0].species_id, a[1]]
		if want.has(key):
			want.erase(key)
		else:
			_noise[k].stop()
			_noise_on[k] = null
	for key in want:
		var f: Array = want[key]
		var k := _noise_on.find(null)
		if k < 0:
			break
		var sp = f[1]
		_noise_on[k] = [sp, f[2]]
		_noise[k].stream = sp.noise
		_noise[k].volume_db = sp.noise_volume_db if "noise_volume_db" in sp else 0.0
		_noise[k].pitch_scale = 1.0 + randf_range(-pitch_jitter, pitch_jitter)   # not all identical
		_noise[k].play(randf() * maxf(sp.noise.get_length() - 0.05, 0.0))        # not in sync


## Is object j of sp making its noise? A network client doesn't have the object's state
## (e.g. the vacuum's is_on): the host's snapshot says which ones are (NetSession).
func _is_noisy(sp, j: int) -> bool:
	if not sp.has_method("is_noisy"):
		return true                              # always noisy
	if _online() and not multiplayer.is_server():
		return sp.has_meta("net_noisy") and (sp.get_meta("net_noisy") as Dictionary).has(j)
	return sp.is_noisy(j)


func _stop_noise() -> void:
	for k in _noise.size():
		if _noise_on[k] != null:
			_noise[k].stop()
			_noise_on[k] = null


# --- Voices ---------------------------------------------------------------------------

func _am() -> AlifeManager:
	if _controller != null and is_instance_valid(_controller) and _controller.alifemanager != null:
		return _controller.alifemanager
	if _pilots != null and is_instance_valid(_pilots):
		return _pilots.alifemanager
	return null


## Where the view is centered (the followed agent, or the camera); INF without a camera.
func _center() -> Vector3:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return Vector3.INF
	return cam.get_wrap_center() if cam.has_method("get_wrap_center") else cam.global_position


func _stream(event: String, species) -> AudioStream:
	var list: Array = species if species is Array else [species]
	for sp in list:
		if sp != null and "sounds" in sp:
			var s = sp.sounds.get(event)
			if s != null:
				return _pick(s)
	return _pick(default_sounds.get(event))


## Extra dB for this event: event_volumes (everyone), plus the species' own
## `sound_volumes` (optional), from the same species whose sound is played.
func _volume(event: String, species) -> float:
	var db := float(event_volumes.get(event, 0.0))
	var list: Array = species if species is Array else [species]
	for sp in list:
		if sp != null and "sounds" in sp and sp.sounds.has(event):
			if "sound_volumes" in sp:
				db += float(sp.sound_volumes.get(event, 0.0))
			break                                    # the species that gave the sound
	return db


func _pick(s) -> AudioStream:
	if s is Array:
		return s.pick_random() if not s.is_empty() else null
	return s as AudioStream


func _too_soon(event: String, species) -> bool:
	var first = species[0] if species is Array and not species.is_empty() else species
	if species is Array and species.is_empty():
		first = null
	var key := "%s:%s" % [event, first.species_name if first != null else ""]
	var now := Time.get_ticks_msec() / 1000.0
	if now - float(_last.get(key, -1.0)) < min_repeat:
		return true
	_last[key] = now
	return false


## A free voice, else the least important and oldest one (never a more important one).
func _voice(pool: Array, prio: int) -> Node:
	for p in pool:
		if not p.playing:
			return p
	var best: Node = null
	var best_key := INF
	for p in pool:
		var m: Array = _meta.get(p, [0, 0.0])
		if m[0] > prio:
			continue
		var key: float = m[0] * 1e7 + m[1]       # lower priority first, then the oldest
		if key < best_key:
			best_key = key
			best = p
	return best


func _start(p: Node, stream: AudioStream, volume_db: float, prio: int, pitch := 1.0) -> void:
	p.stream = stream
	p.volume_db = volume_db + randf_range(-volume_jitter_db, volume_jitter_db)
	p.pitch_scale = pitch * (1.0 + randf_range(-pitch_jitter, pitch_jitter))
	p.play()
	_meta[p] = [prio, Time.get_ticks_msec() / 1000.0]
