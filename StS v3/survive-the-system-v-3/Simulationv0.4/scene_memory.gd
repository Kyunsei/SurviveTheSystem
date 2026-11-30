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


## Host / solo, right before leaving the current scene: saves its world, the players'
## characters and the collector.
static func before_leave(tree: SceneTree) -> void:
	var scene := tree.current_scene
	if scene == null:
		return
	var am := _find(scene, "AlifeManager") as AlifeManager
	if am != null and not am.species_array.is_empty():
		if am.tick_running():
			am.finish_tick()                      # arrays free (a tick may be running)
		var skip := []                            # the players' characters: they travel
		var ps := PilotSystem.ensure(am)
		for pl in ps.pilots:
			if pl == null or pl.species == null or pl.index >= pl.species.entity_count:
				continue
			var sp = pl.species
			var i: int = pl.index
			if sp.active_alife_array[i] == 0 or sp.alive_array[i] == 0:
				continue                          # dead: nothing to carry over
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
		worlds[scene.scene_file_path] = am.save_state(skip)
		print("SceneMemory: saved %s (%d players)" % [scene.scene_file_path, skip.size()])
	var c := _find(scene, "Collector")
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
