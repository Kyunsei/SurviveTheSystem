class_name DnaMachine
extends Machine
## DNA machine: bring it an agent (Action while carrying it). It's consumed, and its DNA is
## read: the boost of its species (DnaBoosts.SOURCES) is discovered for EVERY player (saved:
## SceneMemory.dna). Then its DNA fruit can be bought at the shop.
##   nothing in that species' DNA     "Nothing found"            (consumed anyway)
##   already discovered               "DNA already discovered"   (consumed anyway)
##   a cat that ate DNA fruits        every boost it has is discovered too
## Its label shows "DNA x / n".
## Empty hands: opens its screen, a grid of every DNA: "?" until discovered, then the
## species' picture (the last frame of its sprite).
## Make a scene: a Node3D with this script and a mesh child, like any machine.

@export var message_time := 3.0
@export_group("Screen")
@export var grid_columns := 3                 # 8 DNA: 3 columns = 3 rows
@export var icon_size := 64                   # pixels
@export var close_distance_margin := 0.5      # closes when you walk away

var _menu := CanvasLayer.new()
var _panel := PanelContainer.new()
var _grid := GridContainer.new()
var _count_label := Label.new()
var _shown_sig := ""                          # what the grid shows (rebuilt when DNA changes)
var _customer_sp = null
var _customer_i := -1
var _remote_menu := false
var _player = null


func _ready() -> void:
	if machine_name == "Machine":
		machine_name = "DNA machine"
	super()
	_build_menu()


func interact(agent_species, agent_index: int, held_species, held_index: int) -> bool:
	if _net_client():
		return false
	var peer := _peer_of(agent_species, agent_index)
	if held_species == null:
		# Empty hands: its screen, on the screen of whoever pressed
		if peer != multiplayer.get_unique_id():
			_remote_open.rpc_id(peer)
		elif _menu.visible:
			close_menu()
		else:
			open_menu(agent_species, agent_index)
		return false
	if held_species is ALIFE_ITEM or held_species.has_method("empty_tank"):
		Network.toast(peer, "Nothing found")            # tools have no DNA (not consumed)
		return false

	# What its DNA holds: its species' boost, and (a cat) the boosts it ate
	var found := []
	var own := DnaBoosts.source_of(held_species.species_name)
	if own != DnaBoosts.NONE:
		found.append(own)
	for id in DnaBoosts.ALL:
		if DnaBoosts.has(held_species, held_index, id) and not (id in found):
			found.append(id)

	# Consumed in any case (with its parts: a tree's fruits...)
	var sname: String = held_species.species_name
	held_species.remove_with_parts(held_index)

	var new := []
	for id in found:
		if not DnaBoosts.is_unlocked(id):
			SceneMemory.dna[id] = true
			new.append(id)
	if found.is_empty():
		_say("Nothing found", peer)
	elif new.is_empty():
		_say("DNA already discovered", peer)
	else:
		var names := PackedStringArray()
		for id in new:
			names.append(DnaBoosts.fruit_name(id))   # not what it does: that's for when eaten
		Network.sync_dna()
		_say("DNA discovered: %s in the shop  (%d / %d)" % [", ".join(names),
				DnaBoosts.unlocked_count(), DnaBoosts.ALL.size()], 0)   # everyone: for all
	_update_label()
	return true


func _say(text: String, peer: int) -> void:
	Network.toast(peer, text)


func feed(_sp, _j: int) -> bool:
	return false


func start() -> void:
	pass


func status_text() -> String:
	return "%s   ·   DNA %d / %d" % [machine_name, DnaBoosts.unlocked_count(), DnaBoosts.ALL.size()]


func use_label(carrying: bool) -> String:
	return "analyse" if carrying else "open"


func _process(delta: float) -> void:
	super(delta)
	_update_label()                               # the count follows (clients: synced)
	if not _menu.visible:
		return
	_refresh()
	# Walked away, died, released: closes
	var pc = _find_player()
	if _remote_menu:
		if pc == null or not pc.is_controlling():
			close_menu()
			return
		_customer_sp = pc.controlled_species
		_customer_i = pc.controlled_index
	var sp = _customer_sp
	var i := _customer_i
	if sp == null or i < 0 or i >= sp.entity_count or sp.active_alife_array[i] == 0:
		close_menu()
		return
	var p: Vector3 = sp.position_array[i]
	if WorldWrap.nearest_image(global_position, p).distance_to(p) > interact_range + close_distance_margin:
		close_menu()
	elif pc != null and pc.camera != null and pc.camera.is_mouse_look():
		pc.camera.set_mouse_look(false)            # the cursor stays free while it's open


# --- Screen: the grid of DNA ----------------------------------------------------------------

## Client: the host says we pressed Action here with empty hands.
@rpc("authority", "call_remote", "reliable")
func _remote_open() -> void:
	var pc = _find_player()
	if pc == null or not pc.is_controlling():
		return
	if _menu.visible:
		close_menu()
		return
	_remote_menu = true
	open_menu(pc.controlled_species, pc.controlled_index)


func open_menu(sp, i: int) -> void:
	_customer_sp = sp
	_customer_i = i
	_shown_sig = ""
	_refresh()
	_menu.visible = true


func close_menu() -> void:
	var was := _menu.visible
	_menu.visible = false
	_remote_menu = false
	_customer_sp = null
	_customer_i = -1
	if was:
		var pc = _find_player()
		if pc != null:
			if pc.picker != null:
				pc.picker._update_mouse_look()
			elif pc.camera != null:
				pc.camera.set_mouse_look(pc.wants_mouse_look())


## Rebuilds the grid when the discovered DNA changed.
func _refresh() -> void:
	_count_label.text = "DNA discovered: %d / %d" % [DnaBoosts.unlocked_count(), DnaBoosts.ALL.size()]
	var sig := str(SceneMemory.dna.keys())
	if sig == _shown_sig:
		return
	_shown_sig = sig
	for c in _grid.get_children():
		c.queue_free()
	for id in DnaBoosts.ALL:
		_grid.add_child(_make_slot(id))


func _make_slot(id: int) -> Control:
	var box := VBoxContainer.new()
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override("separation", 2)
	var frame := PanelContainer.new()
	var st := StyleBoxFlat.new()
	st.bg_color = Color(0.05, 0.1, 0.08, 0.9)
	st.border_color = Color(0.5, 1.0, 0.6) if DnaBoosts.is_unlocked(id) else Color(0.3, 0.35, 0.3)
	st.set_border_width_all(2)
	st.set_corner_radius_all(6)
	frame.add_theme_stylebox_override("panel", st)
	frame.custom_minimum_size = Vector2(icon_size, icon_size) + Vector2(8, 8)
	box.add_child(frame)
	var tex := _species_icon(id) if DnaBoosts.is_unlocked(id) else null
	if tex != null:
		var img := TextureRect.new()
		img.texture = tex
		img.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		img.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		img.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		img.custom_minimum_size = Vector2(icon_size, icon_size)
		frame.add_child(img)
	else:
		var q := Label.new()
		q.text = "?" if not DnaBoosts.is_unlocked(id) else "✓"
		q.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		q.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		q.add_theme_font_size_override("font_size", int(icon_size * 0.6))
		q.add_theme_color_override("font_color", Color(0.6, 0.7, 0.6))
		frame.add_child(q)
	return box


## The picture of the species whose DNA gives boost `id`: the last frame of its sprite
## (sheet: hframes x vframes; its last frame is usually the grown-up one).
func _species_icon(id: int) -> Texture2D:
	var am = _am()
	if am == null or am.codex == null:
		return null
	var sname := ""
	for k in DnaBoosts.SOURCES:
		if DnaBoosts.SOURCES[k] == id:
			sname = k
			break
	var sp = am.codex.species.get(sname)
	if sp == null:
		for k in am.codex.species:                  # (names in another case: "Tree")
			if String(k).to_upper() == sname:
				sp = am.codex.species[k]
				break
	if sp == null or sp.sprite == null:
		return null
	var tex: Texture2D = sp.sprite
	var hf: int = maxi(sp.hframes, 1)
	var vf: int = maxi(sp.vframes, 1)
	if hf == 1 and vf == 1:
		return tex
	var w := tex.get_width() / float(hf)
	var h := tex.get_height() / float(vf)
	var last := hf * vf - 1
	var a := AtlasTexture.new()
	a.atlas = tex
	a.region = Rect2(Vector2((last % hf) * w, (last / hf) * h), Vector2(w, h))
	return a


func _build_menu() -> void:
	_menu.layer = 95
	_menu.visible = false
	add_child(_menu)
	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_menu.add_child(center)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.03, 0.07, 0.05, 0.92)
	style.border_color = Color(0.5, 1.0, 0.6)
	style.set_border_width_all(2)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(14)
	_panel.add_theme_stylebox_override("panel", style)
	_panel.add_to_group("blocks_player_input")
	center.add_child(_panel)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 10)
	_panel.add_child(col)
	var title := Label.new()
	title.text = machine_name
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 18)
	title.add_theme_color_override("font_color", Color(0.5, 1.0, 0.6))
	col.add_child(title)
	_count_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_count_label.add_theme_font_size_override("font_size", 13)
	col.add_child(_count_label)
	_grid.columns = maxi(grid_columns, 1)
	_grid.add_theme_constant_override("h_separation", 10)
	_grid.add_theme_constant_override("v_separation", 8)
	col.add_child(_grid)
	var close := Button.new()
	close.text = "Close"
	close.focus_mode = Control.FOCUS_NONE
	close.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	close.pressed.connect(close_menu)
	col.add_child(close)


func _find_player():
	if _player == null or not is_instance_valid(_player):
		_player = _find_class(get_tree().root, "PlayerController")
	return _player


func _am():
	return _find_class(get_tree().root, "AlifeManager")


func _find_class(node: Node, cls: String) -> Node:
	if node.get_script() != null and node.get_script().get_global_name() == cls:
		return node
	for c in node.get_children():
		var f := _find_class(c, cls)
		if f != null:
			return f
	return null


func _update_label() -> void:
	if _label == null:
		return
	_label.text = "%s\nDNA %d / %d" % [machine_name, DnaBoosts.unlocked_count(), DnaBoosts.ALL.size()]
	_label.modulate = Color(0.5, 1.0, 0.6)


## Who plays agent i of sp (1 = solo / host).
func _peer_of(sp, i: int) -> int:
	if sp != null and "pilot_id" in sp and i < sp.pilot_id.size() and sp.pilot_id[i] >= 0:
		var pl = sp.get_pilot(i)
		if pl != null:
			return pl.peer_id
	return multiplayer.get_unique_id()
