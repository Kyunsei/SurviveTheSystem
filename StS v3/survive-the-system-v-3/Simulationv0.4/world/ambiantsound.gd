class_name SpeciesAmbience
extends Node
## Species ambience: a constant base music, plus one looping music per species, its volume following how many of
## that species are alive. Full volume at its full count, fading to silence at 0; a species
## that comes back starts playing again.
##
## Add this node to a scene (e.g. next to the AlifeManager), set alifemanager, and fill
## `tracks`: species_name -> AudioStream (e.g. "BUGSHEEP" -> sheep_theme.ogg).
## Optional per species: `full_counts`: species_name -> living agents for full volume.
## Network client: the count is the agents around you (the ones the host sends).

@export var alifemanager: AlifeManager
## Always playing (the scene's base music, under the species tracks). Empty: none.
@export var base_track: AudioStream
@export var base_volume_db := -10.0
## species_name -> AudioStream (looped, even if the file isn't set to loop)
@export var tracks: Dictionary = {}
## species_name -> living agents for full volume (others: full_count)
@export var full_counts: Dictionary = {}
@export var full_count := 200
@export var volume_db := -6.0                 # at full count
@export var bus := "Music"                    # Master if there's no such bus
@export var fade_time := 2.0                  # seconds to reach a new volume
@export var count_every := 0.5                # seconds between two counts

var _tracks := {}                             # species_name -> {player, sp, level, target}
var _t := 0.0
var _base: AudioStreamPlayer = null


func _ready() -> void:
	var b := bus if AudioServer.get_bus_index(bus) >= 0 else "Master"
	if base_track != null:
		_base = AudioStreamPlayer.new()
		_base.bus = b
		_base.stream = base_track
		_base.volume_db = base_volume_db
		_base.finished.connect(_base.play)     # loop
		add_child(_base)
		_base.play()
	for sname in tracks:
		var stream: AudioStream = tracks[sname]
		if stream == null:
			continue
		var pl := AudioStreamPlayer.new()
		pl.bus = b
		pl.stream = stream
		pl.volume_db = -80.0
		pl.finished.connect(pl.play)           # loop
		add_child(pl)
		_tracks[sname] = {"player": pl, "sp": null, "level": 0.0, "target": 0.0}


func _process(delta: float) -> void:
	if alifemanager == null:
		return
	_t -= delta
	if _t <= 0.0:
		_t = count_every
		_count()
	# Smooth fade towards each target
	var k := 1.0 - exp(-delta * 3.0 / maxf(fade_time, 0.01))
	for a in _tracks.values():
		var pl: AudioStreamPlayer = a["player"]
		a["level"] = lerpf(a["level"], a["target"], k)
		var lv: float = a["level"]
		if lv < 0.001:
			if pl.playing and a["target"] == 0.0:
				pl.stop()                     # gone: silent
			continue
		if not pl.playing:
			pl.play()
		# sqrt: half the population still sounds clearly there
		pl.volume_db = volume_db + linear_to_db(sqrt(lv))


## Living agents per species -> target volume.
func _count() -> void:
	for sname in _tracks:
		var a: Dictionary = _tracks[sname]
		if a["sp"] == null:
			a["sp"] = alifemanager.codex.species.get(sname) if alifemanager.codex != null else null
		var sp = a["sp"]
		if sp == null:
			a["target"] = 0.0
			continue
		var full := float(full_counts.get(sname, full_count))
		a["target"] = clampf(_living(sp) / maxf(full, 1.0), 0.0, 1.0)


## Living agents of sp in the world (not the pool, not corpses).
func _living(sp) -> int:
	var n := 0
	var act: PackedInt32Array = sp.active_alife_array
	var alive = sp.alive_array
	for i in mini(sp.entity_count, act.size()):
		if act[i] != 0 and alive[i] != 0:
			n += 1
	return n
