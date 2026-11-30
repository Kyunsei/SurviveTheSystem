class_name SceneMemory
## What survives a scene change (static: kept while the game runs, never saved to disk).
##   worlds     per scene (its file path): the whole agent state of that scene, saved when
##              you leave it, restored when you come back (instead of a new world)
##   players    per player (network peer, 1 = host / solo): its character's stats; they go
##              with the player to the next scene (credits already do: Wallet)
##   collector  the collector's mission state: goes with the ship to the next scene
## Saved by Network.change_scene (host / solo), just before the scene changes.

static var worlds := {}                       # scene path -> AlifeManager.save_state()
static var players := {}                      # peer -> {species, energy, health, ...}
static var collector := {}                    # Collector.save_state()
static var _saved_root := 0                   # instance id of the scene already saved (once)


## Host / solo, right before leaving the current scene: saves its world, the players'
## characters and the collector.
static func before_leave(tree: SceneTree) -> void:
	if tree.current_scene != null:
		save_scene(tree.current_scene)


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
				players[pl.peer_id] = {
					"species": sp.species_name,
					"energy": sp.current_energy_array[i],
					"health": sp.current_health[i],
					"max_health": sp.current_max_health[i],
					"life": sp.current_life_state[i],
					"size": sp.current_size[i],
					"biomass": sp.current_biomass[i],
				}
				skip.append([sp.species_name, i])
		_saved_root = root.get_instance_id()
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
	sp.current_energy_array[i] = s["energy"]
	sp.current_max_health[i] = s["max_health"]
	sp.current_health[i] = s["health"]
	sp.current_life_state[i] = s["life"]
	sp.current_size[i] = s["size"]
	sp.current_biomass[i] = s["biomass"]


## First node of class `cls` (class_name) under n.
static func _find(n: Node, cls: String) -> Node:
	if n.get_script() != null and n.get_script().get_global_name() == cls:
		return n
	for ch in n.get_children():
		var f := _find(ch, cls)
		if f != null:
			return f
	return null
