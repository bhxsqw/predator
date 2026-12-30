extends Button
## One menu row. The focus wash, leading edge and chevron move together.
var caption: String
var weight := 0.0
var current := false
var tween: Tween
var regular: Font
var bold: Font
var wash: GradientTexture1D

func setup(title: String, normal_font: Font, strong_font: Font) -> void:
	caption = title
	regular = normal_font
	bold = strong_font
	name = title
	custom_minimum_size = Vector2(340, 64)
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	for style in ["focus", "normal", "pressed", "hover", "hover_pressed"]:
		add_theme_stylebox_override(style, StyleBoxEmpty.new())
	wash = GradientTexture1D.new()
	wash.gradient = Gradient.new()
	wash.gradient.offsets = PackedFloat32Array([0.0, 0.53, 0.80, 1.0])
	wash.gradient.colors = PackedColorArray([Color("e6f7ff"), Color("afd9ef"), Color("8dbacf83"), Color("83bedd00")])
	button_down.connect(queue_redraw)
	button_up.connect(queue_redraw)

func highlight(selected: bool, snap := false) -> void:
	current = selected
	if tween and tween.is_valid():
		tween.kill()
	if snap:
		_paint(float(selected))
	else:
		tween = create_tween().set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
		tween.tween_method(_paint, weight, float(selected), 0.14 if selected else 0.10)

func _paint(t: float) -> void:
	weight = t
	queue_redraw()

func _draw() -> void:
	var down := is_pressed()
	var y := 2.0 if down else 0.0
	var mid := size.y * 0.5 + y
	var width := size.x * (0.8 + 0.2 * weight)
	if weight > 0:
		var area := Rect2(2, y + 1, width, size.y - 2)
		for i in 6:
			draw_rect(Rect2(area.position - Vector2(6 + i, 0), Vector2(5 + i, area.size.y)), Color(0.47, 0.83, 1, 0.035 * weight))
		draw_texture_rect(wash, area, false, Color(0.78, 0.87, 0.92, weight) if down else Color(1, 1, 1, weight))
		draw_rect(Rect2(-5, y + 1, 2.5, size.y - 2), Color(Color("c9ecff"), weight))
		draw_line(Vector2(2, y + 1), Vector2(width * 0.73, y + 1), Color(1, 1, 1, weight * 0.66))
		draw_line(Vector2(2, y + size.y - 2), Vector2(width * 0.66, y + size.y - 2), Color(0.2, 0.4, 0.55, weight * 0.75))
		var end := Vector2(width - 36, mid)
		draw_polyline(PackedVector2Array([end + Vector2(-5,-6), end + Vector2(1,0), end + Vector2(-5,6)]), Color(Color("e2f8ff"), weight), 2.3, true)
	var pt := Vector2(12 + 10 * weight, mid)
	var diamond := PackedVector2Array([pt + Vector2(-4, 0), pt + Vector2(0, -4), pt + Vector2(4, 0), pt + Vector2(0, 4)])
	draw_colored_polygon(diamond, Color("516877").lerp(Color("15384e"), weight))
	var f := bold if current else regular
	var baseline := mid + (f.get_ascent(22) - f.get_descent(22)) * 0.5
	draw_string(f, Vector2(38 + 6 * weight, roundf(baseline)), caption, HORIZONTAL_ALIGNMENT_LEFT, -1, 22, Color("b2c4d3").lerp(Color("0c2131"), weight))
