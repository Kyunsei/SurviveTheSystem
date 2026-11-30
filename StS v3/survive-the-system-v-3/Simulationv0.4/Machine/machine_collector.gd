class_name Collector
extends Machine
## Biomass collector (mission machine), on the new carry / machine system.
##
## Near it (ring on the ground), with the Action key:
##   carrying a vacuum: its tank is emptied into the collector (you keep the vacuum)
##   carrying an agent (grass, berry, sheep...): it's consumed, its biomass collected
##   carrying another item (ALIFE_ITEM, e.g. a seed bag): refused
## Collected = biomass x factor.
## Thresholds are STAGES stacked on top of each other: with [50, 200, 1000, 2000] the
## rewards come at 50, 250, 1250 and 3250 collected. The last one is the mission goal
## (max_biomass = their sum, computed), and the fill of InsideMesh is measured against it.
## Each stage reached drops its credits as MONEY coins scattered around the collector:
## players pick them up (pick-up key) into their own wallet. The last stage
## completes the mission: it can speed the simulation up for a while (time warp), then a
## bigger mission starts (every stage x next_max_mult).
##
## Scene: same children as before (all optional):
##   sign/signlabel            Label3D  "Next reward at ..."
##   collected_amount_Label3D  Label3D  "Biomass collected x / max"
##   InsideMesh                MeshInstance3D  fills up with the biomass
##
## InsideMesh: place it in the editor AS IT SHOULD LOOK WHEN FULL (size, scale, position).
## Its bounds are measured at start; it then grows from its bottom up to that full shape.
## Works whatever the mesh's origin (centered or at the bottom) and editor scale.
## Keep it unrotated (or under an unrotated parent): it grows along its local Y.
##
## Online: the host collects and drops the coins; the clients get the amounts, the tank
## and the signs (_net_collector) and their own win screen (_net_win).

signal threshold_reached(index: int, reward: int)
signal mission_completed(max_biomass: float)
signal win_screen_closed

@export var factor := 0.001                     # collected = biomass x factor
@export var thresholds: Array[float] = [100.0, 500.0, 5000.0, 50000.0, 100000.0]   # stage sizes, stacked
@export var rewards: Array[int] = [10, 50, 500, 5000, 10000]   # credits per stage (same order)
@export var final_reward := 60                 # extra, on top of the last stage's reward
@export_group("Coins")
## Species of the coins (ALIFE_MONEY).
@export var money_species := "MONEY"
## Each reward is split into coins worth at most this (the last one: the rest).
## 0 = no limit: always coin_count coins.
@export var max_coin_value := 100
## At least this many coins per reward (small rewards are shared out too).
@export var coin_count := 6
## Never more coins than this per reward (huge rewards: coins worth more than the max then).
@export var max_coins := 200
## Scattered in a disc this wide around the collector (world units); it grows with the
## number of coins, so they never pile up.
@export var coin_radius := 3.0
@export var coin_spread := 1.0
## Dropped from this high above the collector's base: they fall onto the floor.
@export var coin_height := 1.5
## Optional: empty = found in the scene.
@export var alifemanager: AlifeManager
@export_group("After the mission")
@export var next_max_mult := 1.5               # next mission: every stage x this
@export var sim_manager: SimulationManager     # optional: time warp after the mission
@export var warp_speed := 600.0
@export var warp_seconds := 5.0                # real seconds of warp (0 = no warp)
@export_group("Win screen")
@export var show_win_screen := true            # false: next mission starts on its own
@export var win_title := "Mission complete!"
@export_group("Inside mesh")
## false: fill = collected / goal (early stages look tiny when stages grow fast).
## true: each stage fills an equal share of the tank (4 stages -> 25%, 50%, 75%, 100%).
@export var fill_by_stage := false

var biomass_collected := 0.0
var max_biomass := 0.0                         # goal: sum of the stages (computed)
var collecting := true
var _next := 0                                 # next threshold index
var mission := 1                               # mission number (1, 2, 3...)
var _credits_this_mission := 0                 # shown on the win screen

var _win_layer: CanvasLayer = null
var _win_prev_mouse := Input.MOUSE_MODE_VISIBLE

# InsideMesh "full" shape, measured at start
var _inside_scale := Vector3.ONE               # scale as placed in the editor (= full)
var _inside_aabb_y := 0.0                      # mesh's local bottom (aabb.position.y)
var _inside_bottom := 0.0                      # bottom of the mesh, in parent space
var _inside_pos := Vector3.ZERO                # its position as placed in the editor

@onready var _sign: Label3D = get_node_or_null("sign/signlabel")
@onready var _amount: Label3D = get_node_or_null("collected_amount_Label3D")
@onready var _inside: MeshInstance3D = get_node_or_null("InsideMesh")


func _ready() -> void:
	if machine_name == "Machine":
		machine_name = "Collector"
	_measure_inside()                          # before super(), in case it moves things
	super()
	_label.visible = false                     # the scene has its own labels
	_compute_goal()
	if not SceneMemory.collector.is_empty() and not _net_client():
		load_state(SceneMemory.collector)       # came from another scene: same mission
	_update_texts()


## Its mission state, to carry it to the next scene (SceneMemory).
func save_state() -> Dictionary:
	return {"collected": biomass_collected, "thresholds": thresholds.duplicate(),
			"next": _next, "collecting": collecting, "mission": mission,
			"credits": _credits_this_mission}


func load_state(d: Dictionary) -> void:
	biomass_collected = d["collected"]
	thresholds.assign(d["thresholds"])
	_next = d["next"]
	collecting = d["collecting"]
	mission = d["mission"]
	_credits_this_mission = d["credits"]
	_compute_goal()


## Records InsideMesh's full shape (as placed in the editor).
func _measure_inside() -> void:
	if _inside == null:
		return
	_inside_scale = _inside.scale
	_inside_pos = _inside.position
	var box := _inside.get_aabb()              # local bounds of the mesh
	_inside_aabb_y = box.position.y
	_inside_bottom = _inside.position.y + box.position.y * _inside_scale.y


## Where each stage ends (stacked), and the goal = the last one. _stage_end(-1) == 0.
func _stage_end(k: int) -> float:
	var total := 0.0
	for n in mini(k + 1, thresholds.size()):
		total += thresholds[n]
	return total


func _compute_goal() -> void:
	max_biomass = _stage_end(thresholds.size() - 1)


# --- Machine overrides -------------------------------------------------------------

func interact(_agent_species, _agent_index: int, held_species, held_index: int) -> bool:
	if not collecting:
		print("COLLECTOR: full, waiting for the next mission")
		return false
	if held_species == null:
		return false                           # nothing to give (no start / stop)

	# Vacuum: empty its tank, keep the vacuum
	if held_species.has_method("empty_tank"):
		_collect(held_species.empty_tank(held_index), "vacuum tank")
		return false

	# Other items (tools) aren't biomass
	if held_species is ALIFE_ITEM:
		print("COLLECTOR: you try to give an item")
		return false

	# An agent: consumed, with its parts (a tree's hanging fruits...)
	var b: float = held_species.biomass_with_parts(held_index)
	var n: int = held_species.remove_with_parts(held_index)
	_collect(b, held_species.species_name + (" + %d parts" % (n - 1) if n > 1 else ""))
	return true


func start() -> void:
	pass                                       # never "runs"


func status_text() -> String:
	return "%s   ·   %d / %d biomass" % [machine_name, roundi(biomass_collected), roundi(max_biomass)]


## Controller's status line: what the Action key does here.
func use_label(_carrying: bool) -> String:
	return "give"


# --- Collecting ----------------------------------------------------------------------

func _collect(biomass: float, what: String) -> void:
	var gained := biomass * factor
	biomass_collected += gained
	print("COLLECTOR: +%.2f from %s  ->  %d / %d" % [gained, what,
			roundi(biomass_collected), roundi(max_biomass)])
	_check_thresholds()
	_update_texts()


func _check_thresholds() -> void:
	while _next < thresholds.size() and biomass_collected >= _stage_end(_next):
		var reward: int = rewards[_next] if _next < rewards.size() else 0
		_pay(reward)
		threshold_reached.emit(_next, reward)
		_next += 1
	if collecting and _next >= thresholds.size():
		collecting = false
		_pay(final_reward)
		print("COLLECTOR: mission complete!")
		mission_completed.emit(max_biomass)
		_after_mission()


## A reward: coins scattered around the collector (host / solo: they're agents).
func _pay(credits: int) -> void:
	if credits <= 0:
		return
	_credits_this_mission += credits
	var am := _am()
	if am == null:
		push_warning("Collector: no AlifeManager: %d credits lost" % credits)
		return
	am.when_free(_drop_coins.bind(am, credits))   # arrays may be busy (a tick)


func _drop_coins(am: AlifeManager, credits: int) -> void:
	var msp = am.codex.species.get(money_species)
	if msp == null or not msp.has_method("set_amount"):
		push_warning("Collector: no money species %s (add ALIFE_MONEY to the codex)" % money_species)
		return
	var values := _coin_values(credits)
	var n := values.size()
	# A disc of coins, evenly filled (golden-angle spiral), wider when there are many
	var disc := coin_radius * maxf(1.0, sqrt(n / 6.0))
	var start := randf() * TAU
	for k in n:
		var a := start + k * 2.39996 + randf_range(-0.2, 0.2)
		var r := disc * sqrt((k + 0.5) / n) + randf_range(-coin_spread, coin_spread) * 0.3
		r = maxf(r, coin_radius * 0.5)                 # not inside the collector itself
		var at := global_position + Vector3(cos(a) * r, coin_height, sin(a) * r)
		var j: int = msp.free_indices[msp.free_indices.size() - 1] if msp.free_indices.size() > 0 \
				else msp.entity_count
		var before: int = msp.active_entity_count
		msp.Build_New_Life(am.keep_in_world(at), msp.seed_energy)
		if msp.active_entity_count == before:
			push_warning("Collector: world full, coins lost")
			return
		msp.set_amount(j, values[k])
	print("COLLECTOR: %d credits dropped as %d coins" % [credits, n])


## A reward split into coins: worth max_coin_value each, the last one the rest (at least
## coin_count coins, at most max_coins: then they're shared equally, above the max).
func _coin_values(credits: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var n := maxi(coin_count, 1)
	if max_coin_value > 0:
		n = maxi(n, ceili(float(credits) / max_coin_value))
	n = mini(n, maxi(max_coins, 1))
	if max_coin_value > 0 and n * max_coin_value >= credits and n == ceili(float(credits) / max_coin_value):
		var left := float(credits)
		for k in n:
			var v := minf(float(max_coin_value), left)
			out.append(v)
			left -= v
		return out
	# Small rewards (more coins than needed), or capped: equal shares
	for k in n:
		out.append(float(credits) / n)
	return out


func _am() -> AlifeManager:
	if alifemanager == null:
		alifemanager = _find_am(get_tree().root)
	return alifemanager


func _find_am(node: Node) -> AlifeManager:
	if node is AlifeManager:
		return node
	for c in node.get_children():
		var found := _find_am(c)
		if found != null:
			return found
	return null


## Mission done: optional time warp, then a bigger mission.
func _after_mission() -> void:
	_update_texts()                              # tank full
	if show_win_screen:
		if _net_online() and multiplayer.is_server() and not multiplayer.get_peers().is_empty():
			_net_win.rpc(mission, max_biomass, _credits_this_mission)   # each client's screen
		show_win()
		await win_screen_closed                  # waits for Continue
	if sim_manager != null and warp_seconds > 0.0:
		var old: float = sim_manager.simulation_speed
		sim_manager.simulation_speed = warp_speed
		await get_tree().create_timer(warp_seconds).timeout
		sim_manager.simulation_speed = old
	biomass_collected = 0.0
	for k in thresholds.size():
		thresholds[k] *= next_max_mult           # every stage bigger
	_compute_goal()
	_next = 0
	mission += 1
	_credits_this_mission = 0
	collecting = true
	_update_texts()


# --- Visuals --------------------------------------------------------------------------

## How full the tank is, 0..1.
func _fill() -> float:
	if not collecting or _next >= thresholds.size():
		return 1.0
	if not fill_by_stage:
		return clampf(biomass_collected / maxf(max_biomass, 0.001), 0.0, 1.0)
	# Equal share per stage: whole stages done + progress in the current one
	var start := _stage_end(_next - 1)
	var t := (biomass_collected - start) / maxf(thresholds[_next], 0.001)
	return clampf((_next + clampf(t, 0.0, 1.0)) / thresholds.size(), 0.0, 1.0)


func _update_texts() -> void:
	if _amount:
		if not collecting:
			_amount.text = "%d biomass reached, congratulations!!!" % roundi(max_biomass)
		else:
			_amount.text = "Biomass collected %d / %d" % [roundi(biomass_collected), roundi(max_biomass)]
	if _sign:
		if not collecting:
			_sign.text = "You completed your mission!"
		else:
			_sign.text = "Next reward at %d Biomass" % roundi(_stage_end(_next))
	if _inside:
		# Scale relative to the editor's (full) scale; never 0: a zero scale breaks the mesh.
		# Keep the bottom where it was in the editor, whatever the mesh's origin.
		var sy := _inside_scale.y * maxf(_fill(), 0.001)
		var xf := Transform3D(Basis.from_scale(Vector3(_inside_scale.x, sy, _inside_scale.z)),
				Vector3(_inside_pos.x, _inside_bottom - _inside_aabb_y * sy, _inside_pos.z))
		if _base_xf.has(_inside):
			_base_xf[_inside] = xf                 # following the view: placed from this
		else:
			_inside.transform = xf
	_send_state()


func _update_label() -> void:
	pass                                       # base label hidden: texts above instead


# --- Win screen ----------------------------------------------------------------------

## Shows the win screen (mission number, biomass, credits). Continue closes it and
## emits win_screen_closed. Built in code: no scene needed.
func show_win() -> void:
	if _win_layer != null:
		return                                     # already shown
	_win_layer = CanvasLayer.new()
	_win_layer.layer = 100                         # above the HUD
	_win_layer.process_mode = Node.PROCESS_MODE_ALWAYS
	get_tree().root.add_child(_win_layer)

	# Dark background over the whole screen (also blocks clicks to the game)
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	_win_layer.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	_win_layer.add_child(center)

	var panel := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.1, 0.14, 0.95)
	style.border_color = Color(1.0, 0.85, 0.4)
	style.set_border_width_all(2)
	style.set_corner_radius_all(10)
	style.set_content_margin_all(28)
	panel.add_theme_stylebox_override("panel", style)
	center.add_child(panel)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 14)
	panel.add_child(box)

	var title := Label.new()
	title.text = win_title
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 36)
	title.add_theme_color_override("font_color", Color(1.0, 0.85, 0.4))
	box.add_child(title)

	var stats := Label.new()
	stats.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	stats.add_theme_font_size_override("font_size", 18)
	stats.text = "Mission %d\nBiomass collected: %d\nCredits dropped around the collector: %d\n\nNext mission: %d biomass" % [
			mission, roundi(max_biomass), _credits_this_mission,
			roundi(max_biomass * next_max_mult)]
	box.add_child(stats)

	var button := Button.new()
	button.text = "Continue"
	button.custom_minimum_size = Vector2(160, 40)
	button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	button.pressed.connect(close_win)
	box.add_child(button)

	# The cursor may be captured (camera / first person views): give it back
	_win_prev_mouse = Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	button.grab_focus.call_deferred()             # Enter / Space also continues


# --- Network: the host collects, the clients show it ---------------------------------------

## Host: the collector's state to the clients (amounts, stage, tank, signs).
func _send_state() -> void:
	if _net_online() and multiplayer.is_server() and not multiplayer.get_peers().is_empty():
		_net_collector.rpc(biomass_collected, thresholds, _next, collecting, mission)


@rpc("authority", "call_remote", "reliable")
func _net_collector(collected: float, stages: Array, next: int, is_collecting: bool, m: int) -> void:
	biomass_collected = collected
	thresholds.assign(stages)
	_compute_goal()
	_next = next
	collecting = is_collecting
	mission = m
	_update_texts()


## Client: the mission is complete: our own win screen (Continue only closes it here).
@rpc("authority", "call_remote", "reliable")
func _net_win(m: int, goal: float, credits: int) -> void:
	mission = m
	max_biomass = goal
	_credits_this_mission = credits
	show_win()


## Closes the win screen (Continue button, or call it from code).
func close_win() -> void:
	if _win_layer == null:
		return
	_win_layer.queue_free()
	_win_layer = null
	Input.mouse_mode = _win_prev_mouse
	win_screen_closed.emit()
