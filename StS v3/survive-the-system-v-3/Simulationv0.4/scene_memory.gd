class_name SceneMemory
## What survives a scene change (static: kept while the game runs, never saved to disk).
##   worlds     per scene (its file path): the whole agent state of that scene, saved when
##              you leave it, restored when you come back (instead of a new world)
##   players    per player (network peer, 1 = host / solo): its character's stats; they go
##              with the player to the next scene (credits already do: Wallet)
##   collector  the collector's mission state: goes with the ship to the next scene
## Saved by Network.change_scene (host / solo), just before the scene changes.
##
## ON DISK (user://save.dat): written at every scene change and when the game closes
## (Network catches the close), read when the game starts (Network._ready). Kept: the
## worlds, the host's character stats, its credits and bank, the collector, the last scene.
##   SceneMemory.continue_path()   the scene to go back to (a menu's Continue button)
##   SceneMemory.reset(tree)       new game: everything forgotten; the current scene is
##                                 reloaded (a new world is generated)

static var worlds := {}                       # scene path -> AlifeManager.save_state()
static var players := {}                      # peer -> {species, energy, health, ...}
static var collector := {}                    # Collector.save_state()
static var _saved_root := 0                   # instance id of the scene already saved (once)
static var last_scene := ""                   # the scene the game was in (Continue)
## What the ship carries to the next scene (LaunchButton): [{species, index, local, values}]
static var cargo: Array = []
## Biomass delivered so far (every cash out adds to it): the DeliveryBar.
static var delivered := 0.0
## Spawners in ONCE mode that already spawned in their world ("scene::node path" -> true).
static var spawned_once := {}
## DNA discovered (DnaMachine): boost id -> true. Shared by every player, saved.
static var dna := {}
## Biomass each planet had when its world was made (PlanetBiomassBar): scene path -> amount.
static var planet_start := {}
## Biomass left on each planet, players not counted (PlanetBiomassBar): scene path -> amount.
static var planet_left := {}
## The victory screen was shown (EndScreen: only once per game).
static var victory_shown := false
static var cargo_from := ""                   # the scene it was taken from (left out of its save)

## The save file of the game being played: one per mode, they never touch each other.
const SAVE_FILES := {"play": "user://save.dat", "survival": "user://save_survival.dat"}
static var slot := "play"
static func save_path() -> String:
	return SAVE_FILES.get(slot, "user://save.dat")
const SAVE_VERSION := 1


## Host / solo, right before leaving the current scene: saves its world, the players'
## characters and the collector.
static func before_leave(tree: SceneTree, next_scene := "") -> void:
	if tree.current_scene != null:
		save_scene(tree.current_scene)
	if next_scene != "":
		last_scene = next_scene                   # Continue goes where we're going
	print("SceneMemory: leaving for %s with %d cargo agents" % [next_scene, cargo.size()])
	write_disk()


## Saves scene `root` (its world, the players' characters, the collector). Also called when
## the scene closes by any route (game_simulation.gd), so a scene is generated only once:
## every later load restores it. Clients never save (the host's world isn't theirs).
static func save_scene(root: Node) -> void:
	if root == null or root.scene_file_path == "":
		return
	if _saved_root == root.get_instance_id():
		return                                    # saved already (travel, then the close)
	if root.is_inside_tree() and root.multiplayer.has_multiplayer_peer() \
			and not root.multiplayer.is_server():
		return
	var am := _find(root, "AlifeManager") as AlifeManager
	if am != null and not am.species_array.is_empty() and am.world_generated:
		if am.tick_running():
			# Only let the worker threads finish (no end-of-tick work here: we may be inside
			# the simulation's own frame, and the scene is going away anyway)
			am.wait_simulation()
		var skip := []                            # the players' characters: they travel
		var ps = am.get_node_or_null("Pilots")
		if ps != null:
			for pl in ps.pilots:
				if pl == null or pl.species == null or pl.index >= pl.species.entity_count:
					continue
				var sp = pl.species
				var i: int = pl.index
				if sp.active_alife_array[i] == 0 or sp.alive_array[i] == 0:
					continue                      # dead: nothing to carry over
				# Everything about it (energy, health, size... and the species' own arrays:
				# carrying_power from a power fruit, upgrades...), not its place or links
				players[pl.peer_id] = {"species": sp.species_name, "values": agent_values(sp, i)}
				skip.append([sp.species_name, i])
				# What it holds (a vacuum, a tool...): travels in its hands
				if "holding" in sp and i < sp.holding.size() and sp.holding[i] != -1:
					var h: Array = am.split_cid(sp.holding[i])
					var isp = h[0]
					var j: int = h[1]
					if j < isp.entity_count and isp.active_alife_array[j] != 0:
						players[pl.peer_id]["held"] = {"species": isp.species_name,
								"values": agent_values(isp, j)}
						skip.append([isp.species_name, j])
		if cargo_from == root.scene_file_path:
			for c in cargo:                       # loaded in the ship: gone from this world
				skip.append([c["species"], c["index"]])
			cargo_from = ""
		_saved_root = root.get_instance_id()
		last_scene = root.scene_file_path
		worlds[root.scene_file_path] = am.save_state(skip)
		am.halt()                                 # no tick after the save: the world stays as saved
		print("SceneMemory: saved %s (%d players)" % [root.scene_file_path, skip.size()])
	var c := _find(root, "Collector")
	if c != null and c.has_method("save_state"):
		collector = c.save_state()


static func has_world(path: String) -> bool:
	return worlds.has(path)


## A player's character just spawned in the new scene: its stats from the last one
## (once: a later respawn after dying starts fresh).
static func apply_player(sp, i: int, peer: int) -> void:
	var s = players.get(peer)
	if s == null or s["species"] != sp.species_name:
		return
	players.erase(peer)
	if s.has("held"):
		var held: Dictionary = s["held"]
		(func(): _give_held(sp, i, held)).call_deferred()   # once the character is fully made
	if s.has("values"):
		apply_values(sp, i, s["values"])
		return
	# (older saves: the few values kept then)
	sp.current_energy_array[i] = s["energy"]
	sp.current_max_health[i] = s["max_health"]
	sp.current_health[i] = s["health"]
	sp.current_life_state[i] = s["life"]
	sp.current_size[i] = s["size"]
	sp.current_biomass[i] = s["biomass"]


## The item a player held when it left the last scene: made again, in its hands.
static func _give_held(sp, i: int, held: Dictionary) -> void:
	var am = sp.alifemanager
	if am == null or i >= sp.entity_count or sp.active_alife_array[i] == 0:
		return
	if am.tick_running():
		am.when_free(func(): _give_held(sp, i, held))
		return
	var isp = am.codex.species.get(held["species"])
	if isp == null:
		return
	var j: int = isp.free_indices[isp.free_indices.size() - 1] if isp.free_indices.size() > 0 \
			else isp.entity_count
	var before: int = isp.active_entity_count
	isp.Build_New_Life(sp.position_array[i], isp.seed_energy)
	if isp.active_entity_count == before:
		return                                    # world full
	apply_values(isp, j, held["values"])
	if not am.pick_up(sp, i, isp, j):
		print("SceneMemory: the held %s couldn't go back in the hands: dropped" % held["species"])


## Per-agent arrays NOT carried over: its place, links to other agents, scratch, and arrays
## that only have the same length by chance.
const _AGENT_SKIP := ["position_array", "active_alife_array", "holding", "held_by", "pilot_id",
		"current_grid_id", "current_sungrid_id", "floor_y", "parent_id", "color_packed",
		"current_velocity", "new_velocity", "last_health",
		"free_indices", "growth_cost", "food_sp_id", "danger_sp_id", "friend_sp_id",
		# links to other agents / clocks of the scene it left: meaningless in the next one
		"hunt_target", "charge_end", "hunt_timer", "hunt_dir", "last_action"]


## Agent i of sp, as a Dictionary: array name -> its value (every per-agent packed array of
## the species, its own ones too: carrying_power, a vacuum's tank...).
static func agent_values(sp, i: int) -> Dictionary:
	var out := {}
	for pr in sp.get_property_list():
		if pr.usage & PROPERTY_USAGE_SCRIPT_VARIABLE == 0:
			continue
		var n: String = pr.name
		if n in _AGENT_SKIP or n.begins_with("_") or n.begins_with("FIELD") \
				or n.begins_with("pending") or n == "SCENT":
			continue
		var v = sp.get(n)
		if (v is PackedFloat32Array or v is PackedFloat64Array or v is PackedInt32Array \
				or v is PackedColorArray or v is PackedVector3Array or v is PackedByteArray) \
				and v.size() == sp.entity_count and i < v.size():
			out[n] = v[i]
	return out


## Puts agent_values back on agent i of sp (arrays it doesn't have are skipped).
static func apply_values(sp, i: int, vals: Dictionary) -> void:
	for n in vals:
		if not (n in sp):
			continue
		var arr = sp.get(n)
		if arr == null or not (arr is PackedFloat32Array or arr is PackedFloat64Array \
				or arr is PackedInt32Array or arr is PackedColorArray \
				or arr is PackedVector3Array or arr is PackedByteArray):
			continue
		if i >= arr.size():
			arr.resize(i + 1)                     # a species array filled lazily
		arr[i] = vals[n]
		sp.set(n, arr)


# --- On disk -----------------------------------------------------------------------------

## Writes everything to save_path() (host / solo). Compressed; objects (resources...) are
## left out: only plain data is saved.
static func write_disk() -> void:
	if not persistent:
		return                                    # creative: never saved
	var d := {
		"version": SAVE_VERSION,
		"worlds": worlds,
		"player": players.get(1, {}),         # the host's character (clients: new ids each time)
		"credits": Wallet.get_credits(1),
		"bank": Wallet.get_bank(1),
		"collector": collector,
		"last_scene": last_scene,
		"cargo": cargo,
		"delivered": delivered,
		"spawned_once": spawned_once,
		"dna": dna,
		"planet_start": planet_start,
		"planet_left": planet_left,
		"victory_shown": victory_shown,
	}
	var f := FileAccess.open_compressed(save_path(), FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		push_warning("SceneMemory: can't write %s (%s)" % [save_path(), error_string(FileAccess.get_open_error())])
		return
	f.store_var(_plain(d), false)
	f.close()
	print("SceneMemory: saved to disk (%d worlds)" % worlds.size())


## Reads save_path(), if there is one (at game start).
static func load_disk() -> void:
	if not FileAccess.file_exists(save_path()):
		return
	var f := FileAccess.open_compressed(save_path(), FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		push_warning("SceneMemory: can't read %s" % save_path())
		return
	var d = f.get_var(false)
	f.close()
	if not (d is Dictionary) or d.get("version", 0) != SAVE_VERSION:
		push_warning("SceneMemory: %s is from another version: ignored" % save_path())
		return
	worlds = d.get("worlds", {})
	players = {}
	if not (d.get("player", {}) as Dictionary).is_empty():
		players[1] = d["player"]
	collector = d.get("collector", {})
	last_scene = d.get("last_scene", "")
	cargo = d.get("cargo", [])
	delivered = d.get("delivered", 0.0)
	spawned_once = d.get("spawned_once", {})
	dna = d.get("dna", {})
	planet_start = d.get("planet_start", {})
	planet_left = d.get("planet_left", {})
	victory_shown = d.get("victory_shown", false)
	Wallet.set_credits(1, d.get("credits", Wallet.starting_credits))
	Wallet.set_bank(1, d.get("bank", 0.0))
	print("SceneMemory: loaded from disk (%d worlds, last scene %s)" % [worlds.size(), last_scene])


## Saves the current scene and writes the disk (the game is closing). Host / solo only.
static func save_and_write(tree: SceneTree) -> void:
	if _is_client(tree):
		return
	if tree.current_scene != null:
		save_scene(tree.current_scene)            # (sets last_scene if it has a world)
	write_disk()


## The scene to continue in (the last one played), or "" if there's no save.
static func continue_path() -> String:
	return last_scene if last_scene != "" and ResourceLoader.exists(last_scene) else ""


## New game: every world, the character stats, the credits, the collector and the save
## file are forgotten. If the current scene has a world, it's reloaded (generated anew),
## for everyone online. Host / solo only (a menu button, a debug key...).
static func reset(tree: SceneTree, reload := true) -> void:
	if _is_client(tree):
		return
	clear_memory()
	if persistent and FileAccess.file_exists(save_path()):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(save_path()))
	print("SceneMemory: reset")
	var root := tree.current_scene
	if not reload or root == null or root.scene_file_path == "" \
			or _find(root, "AlifeManager") == null:
		return
	_saved_root = root.get_instance_id()          # its closing must not save it again
	var net := tree.root.get_node_or_null("Network")
	if net != null:
		net.change_scene(root.scene_file_path)    # everyone reloads it
	else:
		tree.reload_current_scene.call_deferred()


## Everything kept in memory forgotten (not the save file).
static func clear_memory() -> void:
	worlds.clear()
	players.clear()
	collector = {}
	last_scene = ""
	cargo.clear()
	delivered = 0.0
	spawned_once.clear()
	dna.clear()
	planet_start.clear()
	planet_left.clear()
	victory_shown = false
	ReplayRecorder.clear_all()
	Wallet._by_peer.clear()
	Wallet._bank_by_peer.clear()
	_saved_root = 0


# --- Game modes (main menu) ---------------------------------------------------------------
## Play and Survival: two separate games, each with its own save file (SAVE_FILES).
## Creative: never saved (neither save is touched).

static var persistent := true                 # false = creative: write_disk does nothing
static var creative := false                  # (readable by the game: free items, no death...)


## "Play": the Play game where it was left, or a new one at new_scene if it has no save.
static func play_continue(tree: SceneTree, new_scene: String) -> void:
	_open_slot(tree, "play", new_scene)


## "Survival": the Survival game where it was left, or a new one at new_scene.
static func play_survival(tree: SceneTree, new_scene: String) -> void:
	_open_slot(tree, "survival", new_scene)


## A NEW game in that slot ("play" / "survival"): its save is erased, the other one kept.
static func play_new(tree: SceneTree, which: String, new_scene: String) -> void:
	creative = false
	persistent = true
	slot = which
	reset(tree, false)                            # erases THIS slot's file only
	_go(tree, new_scene)


## "Creative": a fresh world that is never saved.
static func play_creative(tree: SceneTree, scene: String) -> void:
	creative = true
	persistent = false
	clear_memory()
	_go(tree, scene)


static func _open_slot(tree: SceneTree, which: String, new_scene: String) -> void:
	creative = false
	persistent = true
	slot = which
	clear_memory()
	load_disk()                                   # this slot's save, as it is on disk
	var path := continue_path()
	_go(tree, path if path != "" else new_scene)


static func _go(tree: SceneTree, path: String) -> void:
	var net := tree.root.get_node_or_null("Network")
	if net != null:
		net.change_scene(path)
	else:
		tree.change_scene_to_file(path)


static func _is_client(tree: SceneTree) -> bool:
	var mp := tree.root.multiplayer
	return mp.has_multiplayer_peer() and not (mp.multiplayer_peer is OfflineMultiplayerPeer) \
			and not mp.is_server()


## A copy with only plain data (no objects: they can't be written without code inside).
static func _plain(v):
	if v is Object:
		return null
	if v is Dictionary:
		var d := {}
		for k in v:
			if not (k is Object):
				d[k] = _plain(v[k])
		return d
	if v is Array:
		for x in v:
			if x is Object:                       # an array of resources (e.g. NpcData): skip
				return []
		return v
	return v


## First node of class `cls` (class_name) under n.
static func _find(n: Node, cls: String) -> Node:
	if n.get_script() != null and n.get_script().get_global_name() == cls:
		return n
	for ch in n.get_children():
		var f := _find(ch, cls)
		if f != null:
			return f
	return null
