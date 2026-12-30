extends RefCounted
## Shared styles and controls for the lobby, room board and settings.
const INK := Color("0b1420")
const INNER_BG := Color("0d1927")
const PAPER := Color("f0f7fc")
const MUTED := Color("a4b8c9")
const DIM := Color("819bb3")
const LINE := Color("2d4153")
const LINE_HI := Color("46607a")
const ICE := Color("bbe8fa")
const CLIENT_OK_EDGE := Color("68b6dc")
const TEAM_RED := Color("ff736b")
const TEAM_BLUE := Color("63baff")
const ENABLED := Color("72dbb7")

const Portraits = preload("res://scripts/robot_portraits.gd")
const ICONS := {
	"pilot": "M12 2v5m0 10v5M2 12h5m10 0h5M20 12a8 8 0 1 1-16 0 8 8 0 1 1 16 0M11 12h2",
	"watch": "M2 12Q12-2 22 12 12 26 2 12z M15.5 12a3.5 3.5 0 1 1-7 0 3.5 3.5 0 1 1 7 0",
	"ref": "M12 3l8 4v5c0 5-3.5 8.5-8 10-4.5-1.5-8-5-8-10V7l8-4z M9 12l2 2 4-4",
	"screen": "M3 4h18v13H3z M12 17v3 M8 20h8",
	"lan": "M9 3h6v5H9z M12 8v4 M5 16v-4h14v4 M2 16h6v5H2z M16 16h6v5h-6z",
	"full": "M4 9V4h5 M15 4h5v5 M20 15v5h-5 M9 20H4v-5",
	"settings": "M3 6h4 M11 6h10 M3 12h10 M17 12h4 M3 18h5 M12 18h9 M11 6a2 2 0 1 1-4 0 2 2 0 1 1 4 0 M17 12a2 2 0 1 1-4 0 2 2 0 1 1 4 0 M12 18a2 2 0 1 1-4 0 2 2 0 1 1 4 0",
	"arrow": "M4 12h15 M13 6l6 6-6 6",
	"cube": "M3 7l9-5 9 5v10l-9 5-9-5z M3 7l9 5 9-5 M12 12v10",
	"plan": "M3 5h18v14H3z M12 5v14 M3 9h4v6H3 M21 9h-4v6h4",
	"close": "M5 5l14 14 M19 5L5 19",
}

var _icons := {}
var _regular := SystemFont.new()
var _bold := SystemFont.new()
var _display := SystemFont.new()
var _mono := SystemFont.new()

func _init() -> void:
	var cjk_stack := PackedStringArray(["MiSans Medium", "HarmonyOS Sans SC", "Microsoft YaHei UI", "Microsoft YaHei", "PingFang SC", "Noto Sans CJK SC", "WenQuanYi Micro Hei"])
	_regular.font_names = cjk_stack
	_regular.font_weight = 500
	_regular.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
	_regular.hinting = TextServer.HINTING_LIGHT
	_bold.font_names = PackedStringArray(["MiSans Heavy", "HarmonyOS Sans SC", "Microsoft YaHei UI", "PingFang SC", "Noto Sans CJK SC"])
	_bold.font_weight = 700
	_bold.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
	_bold.hinting = TextServer.HINTING_LIGHT
	_display.font_names = PackedStringArray(["Bahnschrift", "Segoe UI", "Arial"])
	_display.font_weight = 700
	_display.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
	_display.hinting = TextServer.HINTING_LIGHT
	_display.fallbacks = [_bold]
	_mono.font_names = PackedStringArray(["Consolas", "JetBrains Mono", "DejaVu Sans Mono"])
	_mono.font_weight = 600
	_mono.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO

func _icon(path: String, px := 16) -> Texture2D:
	var key := path + str(px)
	if not _icons.has(key):
		var source := '<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 24 24"><path fill="none" stroke="white" stroke-linecap="square" stroke-linejoin="miter" stroke-width="1.8" d="%s"/></svg>' % [px, px, ICONS.get(path, path)]
		var image := Image.new()
		image.load_svg_from_string(source)
		_icons[key] = ImageTexture.create_from_image(image)
	return _icons[key]

func _box(bg: Color, border := Color.TRANSPARENT, radius := 2, pad_x := 0, pad_y := 0) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.set_corner_radius_all(radius)
	s.border_color = border
	s.set_border_width_all(1 if border.a > 0.0 else 0)
	s.content_margin_left = pad_x
	s.content_margin_right = pad_x
	s.content_margin_top = pad_y
	s.content_margin_bottom = pad_y
	return s

func _label(parent: Node, txt: String, px: int, color := PAPER, font: Font = null) -> Label:
	var label := Label.new()
	label.text = txt
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_color_override("font_color", color)
	label.add_theme_font_size_override("font_size", px)
	if font:
		label.add_theme_font_override("font", font)
	parent.add_child(label)
	return label

func _row(parent: Node, gap := 8) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", gap)
	parent.add_child(row)
	return row

func _column(parent: Node, gap := 10) -> VBoxContainer:
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", gap)
	parent.add_child(col)
	return col

func _divider(parent: Node, color := LINE) -> ColorRect:
	var rule := ColorRect.new()
	rule.color = color
	rule.custom_minimum_size.y = 1
	rule.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(rule)
	return rule

func _space(parent: Node, height: int) -> Control:
	var gap := Control.new()
	gap.custom_minimum_size.y = height
	parent.add_child(gap)
	return gap

func _button(parent: Node, txt: String, icon_name := "", mode := "", height := 36) -> Button:
	var btn := Button.new()
	btn.text = txt
	btn.custom_minimum_size.y = height
	btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if icon_name != "":
		btn.icon = _icon(icon_name)
	_style_button(btn, mode)
	parent.add_child(btn)
	return btn

func _tab(parent: Node, group: ButtonGroup, txt: String, icon_name: String, mode := "seg", height := 32) -> Button:
	var btn := _button(parent, txt, icon_name, mode, height)
	btn.toggle_mode = true
	btn.button_group = group
	return btn

func _input_field(parent: Node) -> LineEdit:
	var line := LineEdit.new()
	line.custom_minimum_size.y = 38
	line.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.add_theme_stylebox_override("normal", _box(INNER_BG, LINE, 2, 12))
	line.add_theme_stylebox_override("focus", _box(Color("14181c"), CLIENT_OK_EDGE, 2, 12))
	line.add_theme_color_override("font_color", PAPER)
	line.add_theme_color_override("caret_color", ICE)
	line.add_theme_color_override("selection_color", Color("254852"))
	line.add_theme_font_override("font", _mono)
	line.add_theme_font_size_override("font_size", 14)
	parent.add_child(line)
	return line

func _option(parent: Node, names: Array) -> OptionButton:
	var opt := OptionButton.new()
	for item in names:
		opt.add_item(item)
	opt.custom_minimum_size.y = 34
	opt.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_style_button(opt, "")
	opt.add_theme_font_override("font", _bold)
	opt.add_theme_font_size_override("font_size", 13)
	var popup := opt.get_popup()
	popup.add_theme_stylebox_override("panel", _box(Color("16191c"), LINE_HI, 2, 8, 6))
	popup.add_theme_constant_override("v_separation", 10)
	popup.add_theme_font_override("font", _regular)
	popup.add_theme_font_size_override("font_size", 14)
	parent.add_child(opt)
	return opt

func _theme() -> Theme:
	var t := Theme.new()
	t.default_font = _regular
	t.default_font_size = 14
	return t

func _style_button(b: Button, mode: String) -> void:
	var primary := mode == "primary"
	var subtle := mode in ["subtle", "seg"]
	var normal := Color.TRANSPARENT if subtle else Color("192b3cbf")
	var fg := MUTED if subtle else PAPER
	var hover := Color("263f55")
	if primary:
		normal = Color("acdff4")
		hover = Color("d6f4ff")
		fg = INK
	var pad := 6 if subtle else 11
	var top := _box(normal, Color.TRANSPARENT if subtle else (ICE if primary else LINE), 2, pad)
	var over := _box(hover, ICE if primary else LINE_HI, 2, pad)
	var down := _box(Color("7cb1c8") if primary else Color("22445b"), ICE if primary else CLIENT_OK_EDGE, 2, pad)
	if primary:
		for style in [top, over]:
			style.shadow_color = Color("1d4056")
			style.shadow_size = 1
			style.shadow_offset = Vector2(0, 3)
		down.content_margin_top = 3
		down.content_margin_bottom = 0
	for item in [["normal", top], ["hover", over], ["pressed", down], ["hover_pressed", down],
			["disabled", _box(Color("11213199"), LINE, 2, pad)], ["focus", _box(Color.TRANSPARENT, Color(ICE, 0.75), 2)]]:
		b.add_theme_stylebox_override(item[0], item[1])
	for prefix in ["font_", "icon_"]:
		b.add_theme_color_override("font_color" if prefix == "font_" else "icon_normal_color", fg)
		b.add_theme_color_override(prefix + "hover_color", INK if primary else PAPER)
		b.add_theme_color_override(prefix + "pressed_color", INK if primary else ICE)
		b.add_theme_color_override(prefix + "hover_pressed_color", INK if primary else PAPER)
		b.add_theme_color_override(prefix + "disabled_color", DIM)
	b.add_theme_font_size_override("font_size", 18 if primary else 15)
	b.add_theme_font_override("font", _bold if primary or mode == "mode" else _regular)
	b.add_theme_constant_override("h_separation", 8)
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

func _fixed(c: Control, width: float) -> void:
	c.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	c.custom_minimum_size.x = width

func _stretch(parent: Control) -> Control:
	var gap := Control.new()
	parent.add_child(gap)
	gap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return gap

func _spaced(font: Font, amount: int) -> FontVariation:
	var v := FontVariation.new()
	v.base_font = font
	v.spacing_glyph = amount
	return v

func _pill(parent: Node, txt: String) -> Label:
	var caption := _label(parent, txt, 14, Color("cddce7"), _display)
	caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	caption.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	caption.custom_minimum_size = Vector2(34, 23)
	var style := _box(Color("0c1620a8"), Color("627786"), 3, 7, 1)
	style.border_width_bottom = 2
	caption.add_theme_stylebox_override("normal", style)
	return caption

func _image(parent: Node, tex: Texture2D, extent: Vector2) -> TextureRect:
	var node := TextureRect.new()
	node.texture = tex
	node.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	node.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	node.custom_minimum_size = extent
	node.mouse_filter = Control.MOUSE_FILTER_IGNORE
	node.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	node.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	parent.add_child(node)
	return node

func _art(svg: String) -> Texture2D:
	var img := Image.new()
	img.load_svg_from_string(svg, 3.0)
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)

func _heading(parent: Node, caption: String, px := 36) -> Label:
	return _label(parent, caption, px, PAPER, _spaced(_bold, 2))

func _launch(parent: Node, txt: String) -> Button:
	var go := _button(parent, txt, "arrow", "primary", 61)
	go.icon = _icon("arrow", 23)
	go.icon_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	go.alignment = HORIZONTAL_ALIGNMENT_LEFT
	go.add_theme_font_size_override("font_size", 21)
	go.add_theme_font_override("font", _spaced(_bold, 3))
	for kind in ["normal", "hover", "pressed", "hover_pressed", "disabled"]:
		var bg := go.get_theme_stylebox(kind)
		bg.content_margin_left = 22
		bg.content_margin_right = 21
	return go

func _check(parent: Node, txt: String) -> CheckBox:
	var check := CheckBox.new()
	check.text = txt
	check.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	check.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	check.custom_minimum_size.y = 32
	check.add_theme_constant_override("h_separation", 9)
	check.add_theme_font_size_override("font_size", 14)
	check.add_theme_color_override("font_color", PAPER)
	check.add_theme_color_override("font_hover_color", PAPER)
	check.add_theme_color_override("font_pressed_color", PAPER)
	check.add_theme_icon_override("checked", _icon("M3 3h18v18H3z M7 12l3 3 7-7", 18))
	check.add_theme_icon_override("unchecked", _icon("M3 3h18v18H3z", 18))
	check.add_theme_color_override("icon_pressed_color", ICE)
	check.add_theme_color_override("icon_normal_color", DIM)
	check.add_theme_color_override("icon_hover_color", MUTED)
	parent.add_child(check)
	return check

func _slider(parent: Node, low: float, high: float, step: float) -> HSlider:
	var slider := HSlider.new()
	slider.min_value = low
	slider.max_value = high
	slider.step = step
	slider.custom_minimum_size.y = 20
	var track := _box(LINE, Color.TRANSPARENT, 1)
	track.content_margin_top = 4
	slider.add_theme_stylebox_override("slider", track)
	for state in ["grabber_area", "grabber_area_highlight"]:
		slider.add_theme_stylebox_override(state, _box(CLIENT_OK_EDGE, Color.TRANSPARENT, 1))
	parent.add_child(slider)
	return slider
