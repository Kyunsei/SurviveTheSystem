extends Node
## AUTOLOAD "Network" (Project Settings > Globals > Autoload: net/network.gd, name Network).
## No class_name: the autoload name is the global (like DialogueBox).
##
## Connection only, with Godot's own ENet peer: host / join / leave, the player list,
## and the messages (RPCs). What the game does with them is in NetSession, the node in your
## game scene (it registers itself here). RPCs live on this autoload because it has the
## same path (/root/Network) on every machine, which Godot's RPCs need.
##
## Host = peer 1 = the authority: it runs the simulation. Clients send their inputs.

signal hosted                                 # we are now the host
signal joined                                 # connected to a host (handshake done)
signal join_failed(reason: String)
signal left                                   # disconnected (or stopped hosting)
signal player_joined(peer_id: int, player_name: String)
signal player_left(peer_id: int)

const DEFAULT_PORT := 7777
const MAX_CLIENTS := 8
const CHANNELS := 2                           # 0: reliable messages + inputs, 1: snapshots
const PROTOCOL := 9                           # bump when messages change: old clients are refused

## peer_id -> {"name": String, "slot": int (pilot slot on the host, -1 = none)}
var players := {}
var player_name := "Player"
var session = null                            # NetSession of the current scene (or null)
var _pending: Array[int] = []                 # host: players waiting for our scene to be ready


func _ready() -> void:
	SceneMemory.load_disk()                   # the save of the last game (before any scene)
	multiplayer.peer_connected.connect(_on_peer_connected)
	# _pending is cleared in leave()
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)


## The game window is closing: save the current scene and write the save file.
func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		SceneMemory.save_and_write(get_tree())


# --- Status --------------------------------------------------------------------------------

func is_online() -> bool:
	return multiplayer.has_multiplayer_peer() \
			and not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer)


func is_host() -> bool:
	return is_online() and multiplayer.is_server()


func is_client() -> bool:
	return is_online() and not multiplayer.is_server()


func my_id() -> int:
	return multiplayer.get_unique_id()


# --- Host / join / leave ---------------------------------------------------------------------

func host(port := DEFAULT_PORT) -> Error:
	leave()
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_server(port, MAX_CLIENTS, CHANNELS)
	if err != OK:
		push_warning("Network: can't host on port %d (%s)" % [port, error_string(err)])
		return err
	multiplayer.multiplayer_peer = peer
	players = {1: {"name": player_name, "slot": -1}}
	print("Network: hosting on port %d" % port)
	hosted.emit()
	return OK


func join(address: String, port := DEFAULT_PORT) -> Error:
	leave()
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_client(address, port, CHANNELS)
	if err != OK:
		join_failed.emit("can't connect (%s)" % error_string(err))
		return err
	multiplayer.multiplayer_peer = peer
	print("Network: connecting to %s:%d..." % [address, port])
	return OK


func leave() -> void:
	if not is_online():
		return
	multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	players.clear()
	_pending.clear()
	left.emit()


# --- Connection events ---------------------------------------------------------------------

func _on_peer_connected(id: int) -> void:
	if is_host():
		print("Network: peer %d connected, waiting for its hello" % id)


func _on_peer_disconnected(id: int) -> void:
	_pending.erase(id)
	if not players.has(id):
		return
	players.erase(id)
	print("Network: peer %d left" % id)
	if is_host() and session != null:
		session.host_player_left(id)
	player_left.emit(id)


func _on_connected() -> void:
	# Connected at the ENet level: introduce ourselves, the host answers with _welcome
	_hello.rpc_id(1, PROTOCOL, player_name, _current_scene())


func _on_connection_failed() -> void:
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	join_failed.emit("no answer from the host")


func _on_server_disconnected() -> void:
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	players.clear()
	print("Network: the host left")
	left.emit()


# --- Messages (RPCs) ---------------------------------------------------------------------------
# Client -> host

@rpc("any_peer", "call_remote", "reliable")
func _hello(protocol: int, pname: String, scene := "") -> void:
	if not is_host():
		return
	var id := multiplayer.get_remote_sender_id()
	if protocol != PROTOCOL:
		_refused.rpc_id(id, "different game version (host %d, you %d)" % [PROTOCOL, protocol])
		return
	# Not in our scene: it goes there first, and says hello again once it's loaded
	var ours := _current_scene()
	if ours != "" and scene != ours:
		print("Network: peer %d is in %s, sent to %s" % [id, scene, ours])
		_change_scene.rpc_id(id, ours)
		return
	var is_new := not players.has(id)
	players[id] = {"name": pname.left(24), "slot": -1}
	if is_new:
		player_joined.emit(id, players[id]["name"])
	if not _pending.has(id):
		_pending.append(id)                   # welcomed once our scene is ready (accept_pending)


## Host: the DNA discovered to every client.
func sync_dna() -> void:
	if is_host():
		for peer in players.keys():
			if peer != 1:
				_dna.rpc_id(peer, SceneMemory.dna)


@rpc("authority", "call_remote", "reliable")
func _dna(d: Dictionary) -> void:
	SceneMemory.dna = d


## Host: player `peer`'s DNA boosts (its client predicts its moves with them).
func send_boosts(peer: int, mask: int) -> void:
	if peer == multiplayer.get_unique_id() or not is_host():
		return
	if players.has(peer):
		_boosts.rpc_id(peer, mask)


@rpc("authority", "call_remote", "reliable")
func _boosts(mask: int) -> void:
	if session != null:
		session.own_boosts = mask


## A short message in the middle of player `peer`'s screen (0 = everyone). Host / solo.
func toast(peer: int, text: String) -> void:
	print("TOAST: %s" % text)
	var me := multiplayer.get_unique_id()
	if is_host():
		if peer == 0:
			_toast.rpc(text)
		elif peer != me:
			_toast.rpc_id(peer, text)
			return
	_show_toast(text)


@rpc("authority", "call_remote", "reliable")
func _toast(text: String) -> void:
	_show_toast(text)


## Toasts (DNA, boosts...): their height on the screen (0 = top, 0.5 = middle) and size.
var toast_height := 0.32
var toast_font_size := 14
var _toast_layer: CanvasLayer = null
var _toast_label: Label = null
var _toast_tween: Tween = null

func _show_toast(text: String) -> void:
	if _toast_layer == null:
		_toast_layer = CanvasLayer.new()
		_toast_layer.layer = 115
		add_child(_toast_layer)
		# A line across the screen at toast_height (0 = top, 0.5 = middle): above the
		# player (who is in the middle), the message centered on it
		var center := CenterContainer.new()
		center.anchor_left = 0.0
		center.anchor_right = 1.0
		center.anchor_top = toast_height
		center.anchor_bottom = toast_height
		center.grow_vertical = Control.GROW_DIRECTION_BOTH
		center.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_toast_layer.add_child(center)
		var panel := PanelContainer.new()
		var style := StyleBoxFlat.new()
		style.bg_color = Color(0.05, 0.08, 0.1, 0.8)
		style.border_color = Color(0.5, 1.0, 0.6)
		style.set_border_width_all(1)
		style.set_corner_radius_all(6)
		style.content_margin_left = 10
		style.content_margin_right = 10
		style.content_margin_top = 4
		style.content_margin_bottom = 4
		panel.add_theme_stylebox_override("panel", style)
		panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
		center.add_child(panel)
		_toast_label = Label.new()
		_toast_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_toast_label.add_theme_font_size_override("font_size", toast_font_size)
		_toast_label.add_theme_color_override("font_color", Color(0.85, 1.0, 0.85))
		panel.add_child(_toast_label)
	_toast_label.text = text
	_toast_layer.visible = true
	var panel: Control = _toast_label.get_parent()
	panel.modulate.a = 1.0
	if _toast_tween != null:
		_toast_tween.kill()
	_toast_tween = create_tween()
	_toast_tween.tween_interval(2.5)
	_toast_tween.tween_property(panel, "modulate:a", 0.0, 0.5)
	_toast_tween.tween_callback(func(): _toast_layer.visible = false)


## Host: the total delivered (DeliveryBar) to every client.
func sync_delivered() -> void:
	if is_host():
		for peer in players.keys():
			if peer != 1:
				_delivered.rpc_id(peer, SceneMemory.delivered)


@rpc("authority", "call_remote", "reliable")
func _delivered(v: float) -> void:
	SceneMemory.delivered = v


## Host, called by NetSession every frame once its world is ready: welcome the players
## who said hello (new ones, or everyone again after a scene change) and spawn their agents.
func accept_pending() -> void:
	if not is_host() or session == null:
		return
	for id in _pending:
		if not players.has(id):
			continue                          # left meanwhile
		_welcome.rpc_id(id, session.scene_path())
		_delivered.rpc_id(id, SceneMemory.delivered)   # the delivery bar
		_dna.rpc_id(id, SceneMemory.dna)         # DNA discovered (shop, machine)
		session.host_player_joined(id)        # spawns its agent, then calls assign()
	_pending.clear()


## Client: introduce ourselves (again) to the host, e.g. after a scene change.
func say_hello() -> void:
	if is_client():
		_hello.rpc_id(1, PROTOCOL, player_name, _current_scene())


func _current_scene() -> String:
	var s := get_tree().current_scene
	return s.scene_file_path if s != null else ""


# --- Scene change ---------------------------------------------------------------------------

## Changes the scene for EVERYONE (host only; offline: just here). Clients load it too, then
## say hello again, and the host spawns their agents in the new scene.
func change_scene(path: String) -> void:
	if is_client():
		return                                # only the host decides
	SceneMemory.before_leave(get_tree(), path)   # this world, the players' stats, the collector (+ disk)
	if is_host():
		_change_scene.rpc(path)
		for id in players:
			players[id]["slot"] = -1          # pilots don't survive the change
	get_tree().change_scene_to_file.call_deferred(path)


@rpc("authority", "call_remote", "reliable")
func _change_scene(path: String) -> void:
	print("Network: the host changes scene to %s" % path)
	get_tree().change_scene_to_file.call_deferred(path)


## Every frame from each client: its input packet (see NetSession.pack_input).
## Unreliable: a lost one is replaced by the next; presses are counted, so none is lost.
@rpc("any_peer", "call_remote", "unreliable_ordered")
func _net_input(bytes: PackedByteArray) -> void:
	if not is_host() or session == null:
		return
	var id := multiplayer.get_remote_sender_id()
	if players.has(id) and players[id]["slot"] >= 0:
		session.host_receive_input(id, players[id]["slot"], bytes)   # only into ITS pilot


# Host -> client

@rpc("authority", "call_remote", "reliable")
func _welcome(host_scene: String) -> void:
	print("Network: joined (host scene %s)" % host_scene)
	if session != null:
		session.client_joined(host_scene)
	joined.emit()


@rpc("authority", "call_remote", "reliable")
func _refused(reason: String) -> void:
	print("Network: refused: %s" % reason)
	join_failed.emit(reason)
	leave()


## The host gave us an agent: its pilot slot, species, index and the actions it has.
@rpc("authority", "call_remote", "reliable")
func _assigned(slot: int, species_name: String, index: int, actions: int) -> void:
	if session != null:
		session.client_assigned(slot, species_name, index, actions)


## The world around our agent (see NetSession.build_snapshot). Unreliable on its own channel
## (1): a lost snapshot is simply replaced by the next one, and it never delays inputs.
@rpc("authority", "call_remote", "unreliable_ordered", 1)
func _snapshot(bytes: PackedByteArray) -> void:
	if session != null:
		session.client_snapshot(bytes)


## Host -> one client: open a dialogue with NPC `index` of `species_name`.
## The host sends the conversation itself (name, the lines to show, voice settings), so
## every NPC shows its own text, wherever its NpcData lives (a .tres file or inside a scene).
## Portrait / voice: by file path when they are files (else none on the client).
@rpc("authority", "call_remote", "reliable")
func _open_dialogue(species_name: String, index: int, info: Dictionary) -> void:
	var box := get_node_or_null("/root/DialogueBox")
	if box == null:
		push_warning("Network: no DialogueBox autoload: can't show %s's dialogue" % info.get("name", "?"))
		_dialogue_closed.rpc_id(1, species_name, index)
		return
	var data := NpcData.new()
	data.display_name = info.get("name", "Stranger")
	data.first_lines = PackedStringArray(info.get("lines", []))
	data.repeat_lines = PackedStringArray()
	data.portrait = _load_path(info.get("portrait", "")) as Texture2D
	data.voice = _load_path(info.get("voice", "")) as AudioStream
	data.voice_pitch = info.get("pitch", 1.0)
	data.voice_volume_db = info.get("volume", 0.0)
	box.start(data, true, func(): _dialogue_closed.rpc_id(1, species_name, index))


## A resource by file path ("" or a resource inside a scene "...::...": null).
func _load_path(path: String) -> Resource:
	if path == "" or path.contains("::") or not ResourceLoader.exists(path):
		return null
	return load(path)


## What a client needs to show NPC data's conversation: name, the lines for this time
## (first meeting: first_lines, else repeat_lines when it has some), portrait and voice.
func _dialogue_info(data: NpcData, first: bool) -> Dictionary:
	var lines: PackedStringArray = data.first_lines \
			if (first or data.repeat_lines.is_empty()) else data.repeat_lines
	return {
		"name": data.display_name,
		"lines": Array(lines),
		"portrait": data.portrait.resource_path if data.portrait != null else "",
		"voice": data.voice.resource_path if data.voice != null else "",
		"pitch": data.voice_pitch,
		"volume": data.voice_volume_db,
	}


## Client -> host: the dialogue is closed, the NPC can walk again.
@rpc("any_peer", "call_remote", "reliable")
func _dialogue_closed(species_name: String, index: int) -> void:
	if not is_host() or session == null:
		return
	var sp = session.alifemanager.codex.species.get(species_name)
	if sp != null and sp.has_method("remote_dialogue_closed"):
		var peer := multiplayer.get_remote_sender_id()
		session.alifemanager.when_free(func(): sp.remote_dialogue_closed(index, peer))


## Host -> client: close the dialogue on screen (walked away, the NPC was carried off...).
@rpc("authority", "call_remote", "reliable")
func _close_dialogue() -> void:
	var box := get_node_or_null("/root/DialogueBox")
	if box != null and box.is_open:
		box.close()                           # its callback tells the host, which ignores it


# --- Called by NetSession ---------------------------------------------------------------------

## Host: tells a client which pilot is its own (slot -1 = none, e.g. it died).
func assign(peer_id: int, slot: int, species_name := "", index := -1, actions := 0) -> void:
	if players.has(peer_id):
		players[peer_id]["slot"] = slot
	if peer_id == my_id():
		return                                # the host's own player plays locally
	_assigned.rpc_id(peer_id, slot, species_name, index, actions)


## Host: an NPC talks to a remote player (called by ALIFE_NPC.Interact).
func open_remote_dialogue(peer_id: int, species_name: String, index: int, data: NpcData,
		first: bool) -> void:
	if is_host():
		_open_dialogue.rpc_id(peer_id, species_name, index, _dialogue_info(data, first))


## Host: ends the dialogue on a remote player's screen.
func close_remote_dialogue(peer_id: int) -> void:
	if is_host():
		_close_dialogue.rpc_id(peer_id)


## Host: a hit / shake effect on agent i of species s (host index), shown on every client
## (the effects are only visuals: the host already changed the health).
##   kind FX_SHAKE  the sprite shakes (blocked hit, interacted tree...)
##   kind FX_HIT    red flash + damage number (amount)
const FX_SHAKE := 0
const FX_HIT := 1

func send_fx(kind: int, s: int, i: int, amount := 0.0) -> void:
	if not is_host():
		return
	for peer in players.keys():
		if peer != 1:
			_fx.rpc_id(peer, kind, s, i, amount)


@rpc("authority", "call_remote", "unreliable_ordered", 2)
func _fx(kind: int, s: int, i: int, amount: float) -> void:
	if session != null:
		session.client_fx(kind, s, i, amount)


## Host: sends a snapshot to one client.
func send_snapshot(peer_id: int, bytes: PackedByteArray) -> void:
	if is_host() and peer_id != 1:
		_snapshot.rpc_id(peer_id, bytes)


## Client: sends one input packet to the host.
func send_input(bytes: PackedByteArray) -> void:
	if is_client():
		_net_input.rpc_id(1, bytes)
