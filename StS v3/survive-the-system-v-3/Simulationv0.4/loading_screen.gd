extends CanvasLayer
class_name LoadingScreen
## Full-screen loading screen, built in code: a title, a progress bar and what is being done.
##   var ls := LoadingScreen.new(); add_child(ls)
##   ls.set_progress(0.4, "Growing the grass")    # 0..1
##   ls.finish()                                   # fades out, then frees itself

@export var title := "Generating the world"
@export var background := Color(0.05, 0.06, 0.08, 1.0)
@export var bar_color := Color(0.45, 0.85, 0.5)
@export var fade_time := 0.6

var _bar := ProgressBar.new()
var _what := Label.new()
var _title := Label.new()
var _root := Control.new()
var _shown := 0.0                              # eased bar value


func _ready() -> void:
	layer = 120                                # above everything (HUD, menus, popups)
	process_mode = Node.PROCESS_MODE_ALWAYS
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_STOP   # nothing behind it is clicked
	add_child(_root)
	var bg := ColorRect.new()
	bg.color = background
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.add_child(bg)
	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.add_child(center)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 14)
	box.custom_minimum_size = Vector2(420, 0)
	center.add_child(box)

	_title.text = title
	_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_title.add_theme_font_size_override("font_size", 28)
	box.add_child(_title)

	_bar.min_value = 0.0
	_bar.max_value = 1.0
	_bar.step = 0.001
	_bar.show_percentage = true
	_bar.custom_minimum_size = Vector2(420, 22)
	var fill := StyleBoxFlat.new()
	fill.bg_color = bar_color
	fill.set_corner_radius_all(4)
	_bar.add_theme_stylebox_override("fill", fill)
	var back := StyleBoxFlat.new()
	back.bg_color = Color(1, 1, 1, 0.1)
	back.set_corner_radius_all(4)
	_bar.add_theme_stylebox_override("background", back)
	box.add_child(_bar)

	_what.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_what.add_theme_color_override("font_color", Color(1, 1, 1, 0.7))
	box.add_child(_what)


## f: 0..1 (the bar eases toward it). what: shown under the bar ("" = keep the last one).
func set_progress(f: float, what := "") -> void:
	_bar.set_meta("target", clampf(f, 0.0, 1.0))
	if what != "":
		_what.text = what


## Only text, no bar (e.g. "Waiting for the host...").
func set_waiting(what: String) -> void:
	_bar.visible = false
	_what.text = what


func _process(delta: float) -> void:
	var t: float = _bar.get_meta("target", 0.0)
	_shown = lerpf(_shown, t, clampf(delta * 6.0, 0.0, 1.0))
	_bar.value = _shown


## Done: fades out and frees itself.
func finish() -> void:
	set_progress(1.0)
	var tw := create_tween()
	tw.tween_property(_root, "modulate:a", 0.0, fade_time)
	tw.finished.connect(queue_free)
