class_name DeliveryBar
extends CanvasLayer
## Progress bar at the top of the screen: biomass delivered so far (every cash out adds
## to it: SceneMemory.delivered, saved with the game) towards `goal`, "1234 / 10000".
## Goal reached: the bar stays full and only the amount is written.
## Add it from code (e.g. the sim manager: add_child(DeliveryBar.new())), or as a node.

@export var goal := 10000.0
## The goal of the bar on screen, readable from anywhere (EndScreen): DeliveryBar.goal_value
static var goal_value := 10000.0
@export var title := "Biomass delivered"
@export var bar_size := Vector2(320, 14)
@export var top := 10.0                       # pixels from the top of the screen
@export var fill_color := Color(0.45, 0.9, 0.4)
@export var back_color := Color(0, 0, 0, 0.55)
@export var font_size := 14

var _box := VBoxContainer.new()
var _label := Label.new()
var _back := ColorRect.new()
var _fill := ColorRect.new()
var _shown := -1.0


func _ready() -> void:
	goal_value = goal
	layer = 80                                 # under the HUD's menus and popups
	_box.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE)
	_box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_box.offset_top = top
	_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box.add_theme_constant_override("separation", 2)
	add_child(_box)

	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.add_theme_font_size_override("font_size", font_size)
	_label.add_theme_color_override("font_color", Color(1, 1, 1, 0.95))
	_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	_label.add_theme_constant_override("outline_size", 4)
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box.add_child(_label)

	_back.color = back_color
	_back.custom_minimum_size = bar_size
	_back.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box.add_child(_back)
	_fill.color = fill_color
	_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_back.add_child(_fill)


func _process(_delta: float) -> void:
	var v := SceneMemory.delivered
	if v == _shown:
		return
	_shown = v
	if v >= goal:
		_label.text = "%s: %d" % [title, roundi(v)]          # goal reached: just the amount
		_fill.size = bar_size
	else:
		_label.text = "%s: %d / %d" % [title, roundi(v), roundi(goal)]
		_fill.size = Vector2(bar_size.x * clampf(v / maxf(goal, 0.001), 0.0, 1.0), bar_size.y)
