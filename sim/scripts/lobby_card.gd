extends Button
## One direct pick. The small cards in the lineup editor use the same
## silhouette, with a state instead of a second button on top of the art.
const Roster = preload("res://scripts/match_roster.gd")
static var _portraits := {}
var index := 0
var selected := false
var compact := false
var _image: Texture2D
var _tint: Color
var _name_font: Font
var _number_font: Font
var _label := ""
var _status := ""
var _inactive := false
var _hover := 0.0
var _anim: Tween
var _wash := GradientTexture2D.new()

func setup(i: int, title_font: Font, number_font: Font, small := false) -> void:
	index = i
	compact = small
	_name_font = title_font
	_number_font = number_font
	name = "Slot%d" % Roster.NUMBERS[index]
	size_flags_horizontal = SIZE_EXPAND_FILL
	custom_minimum_size = Vector2(106, 103 if small else 149)
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	for style in ["normal", "hover", "focus", "pressed", "disabled"]:
		add_theme_stylebox_override(style, StyleBoxEmpty.new())
	_wash.gradient = Gradient.new()
	_wash.fill_from = Vector2(0.3,0)
	_wash.fill_to = Vector2(0.72,1)
	mouse_entered.connect(_lift.bind(true))
	mouse_exited.connect(_lift.bind(false))
	focus_entered.connect(queue_redraw)
	focus_exited.connect(queue_redraw)
	button_down.connect(queue_redraw)
	button_up.connect(queue_redraw)

func show_slot(side: String, chassis: String, title: String, status: String, chosen: bool, inactive: bool, locked: bool, tint: Color) -> void:
	_label = title
	_status = status
	_tint = tint
	selected = chosen
	_inactive = inactive
	disabled = locked
	mouse_default_cursor_shape = CURSOR_ARROW if locked else CURSOR_POINTING_HAND
	var key := side + str(Roster.NUMBERS[index])
	if index == 0 and chassis != "leg":
		key += "w"
	elif index != 0 and chassis == "leg":
		key += "leg"
	if not _portraits.has(key):
		var path := "res://assets/lobby/" + key + ".webp"
		if ResourceLoader.exists(path):
			_portraits[key] = load(path)
		else:
			var img := Image.load_from_file(path)
			img.generate_mipmaps()
			_portraits[key] = ImageTexture.create_from_image(img)
	_image = _portraits[key]
	_wash.gradient.colors = PackedColorArray([
		Color("152738").lerp(tint, 0.45 if chosen else 0.075),
		Color("0c1927").lerp(tint, 0.14 if chosen else 0.0)])
	queue_redraw()

func _lift(on: bool) -> void:
	if _anim and _anim.is_valid():
		_anim.kill()
	_anim = create_tween().set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	_anim.tween_method(func(x: float):
		_hover = x
		queue_redraw(), _hover, 1.0 if on and not disabled else 0.0, 0.14)

func _draw() -> void:
	if not _image:
		return
	var hover := 0.0 if disabled else _hover
	var dy := (2.0 if is_pressed() else -4.0 * hover) - (3 if selected else 0)
	draw_set_transform(Vector2(0, dy))
	var w := size.x
	var h := size.y
	var cut := 11.0
	var edge := PackedVector2Array([Vector2.ZERO, Vector2(w-cut,0), Vector2(w,cut),
		Vector2(w,h), Vector2(0,h), Vector2.ZERO])
	var uv := PackedVector2Array([Vector2.ZERO, Vector2(1-cut/w,0), Vector2(1,cut/h),
		Vector2.ONE, Vector2(0,1)])
	draw_colored_polygon(edge.slice(0,5), Color.WHITE, uv, _wash)
	var bright := selected or has_focus() or hover > 0.01
	var color := _tint.lightened(0.35) if selected else (Color("a3c7e2") if bright else Color("31495d"))
	draw_polyline(edge, color, 2.0 if selected else 1.0, true)
	var strip := 32 if compact else 38
	var top := h - strip
	var scale_up := 1.0 + 0.035 * hover
	var height := top * scale_up
	var extent := Vector2(height * 7.0 / 6.0, height)
	var origin := Vector2(w*0.5, top*0.5) - extent * 0.5
	var shade := 0.40 if _inactive else (1.0 if bright else 0.9)
	draw_texture_rect(_image, Rect2(origin, extent), false, Color(shade,shade,shade,1))
	var bg := Color("e5f3fa") if selected else Color("0f1f2dea")
	draw_rect(Rect2(0, top, w, strip), bg)
	var fg := Color("091926") if selected else Color("d9e7f4")
	if not selected and _inactive:
		fg = Color("89a2b9")
	var code := "%02d" % Roster.NUMBERS[index]
	var baseline := h - strip * 0.5 + (5 if compact else 6)
	draw_string(_number_font, Vector2(12, baseline + 1), code, HORIZONTAL_ALIGNMENT_LEFT, -1,
		18 if compact else 21, Color("193247") if selected else _tint)
	draw_string(_name_font, Vector2(42, baseline), _label, HORIZONTAL_ALIGNMENT_CENTER, w-50, 14 if compact else 16, fg)
	if selected:
		draw_rect(Rect2(0,h-3,w,3), _tint)
		draw_colored_polygon(PackedVector2Array([Vector2.ZERO, Vector2(34,0), Vector2(0,34)]), _tint)
		draw_polyline(PackedVector2Array([Vector2(5,10),Vector2(9,14),Vector2(18,5)]), Color("081421"),2.5,true)
	elif _status != "":
		var length := minf(w - 6, _name_font.get_string_size(_status, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x + 14)
		draw_rect(Rect2(1,1,length,21), Color("09141ee6"))
		draw_string(_name_font, Vector2(8,16), _status, HORIZONTAL_ALIGNMENT_LEFT, length-10, 12, Color("d2e2f2"))
