extends Control
## RMUC uses a 1920 × 1080 canvas. All sprite positions denote their centre.
const CLIENT_SIZE := Vector2(1920, 1080)
const CENTER := CLIENT_SIZE * 0.5
const Regions = preload("res://assets/operator/client_regions.gd")
const SHEET := "res://assets/operator/client_hud.png"
const WHITE := Color("f5f8f9")
const GOLD := Color("ffdb69")
const ALERT := Color("ff5347")
const ICE := Color("caf8f3")
const SHADE := Color("00000088")
const RED := Color("ef3b30")
const BLUE := Color("1fa4f5")

@onready var hud: CanvasLayer = get_parent()
@onready var regular: Font = hud.regular
@onready var bold: Font = hud.bold
var digits := FontVariation.new()
var sheet: Texture2D

func _ready() -> void:
	var number_face := SystemFont.new()
	number_face.font_names = hud.num_bold.font_names
	number_face.font_weight = 550
	number_face.fallbacks = [bold]
	digits.base_font = number_face
	digits.variation_transform = Transform2D().scaled(Vector2(1.14, 1))
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	if ResourceLoader.exists(SHEET):
		sheet = load(SHEET)
	else:
		# The launcher also supports a checkout before the first editor import.
		var image := Image.load_from_file(SHEET)
		image.generate_mipmaps()
		sheet = ImageTexture.create_from_image(image)

func client_rect() -> Rect2:
	var extent := CLIENT_SIZE * minf(size.x / CLIENT_SIZE.x, size.y / CLIENT_SIZE.y)
	return Rect2((size - extent) * 0.5, extent)

func canvas_origin(offset := Vector2.ZERO, angle := 0.0) -> void:
	var frame := client_rect()
	var zoom := frame.size / CLIENT_SIZE
	draw_set_transform(frame.position + offset * zoom, angle, zoom)

func begin_canvas() -> void:
	var frame := client_rect()
	if frame.position.y > 0.5:
		draw_rect(Rect2(0, 0, size.x, frame.position.y), Color.BLACK)
		draw_rect(Rect2(0, frame.end.y, size.x, frame.position.y), Color.BLACK)
	if frame.position.x > 0.5:
		draw_rect(Rect2(0, 0, frame.position.x, size.y), Color.BLACK)
		draw_rect(Rect2(frame.end.x, 0, frame.position.x, size.y), Color.BLACK)
	canvas_origin()
	art("deep_background", 960, 540, 1920, 1080)

func art(key: String, x: float, y: float, w: float, h: float, tint := Color.WHITE) -> void:
	var src: Rect2 = Regions.REGIONS[key]
	draw_texture_rect_region(sheet, Rect2(x - absf(w) * 0.5, y - h * 0.5, w, h), src, tint)

# Clip both rectangles so partial health retains the original bevel and glow.
func meter(key: String, x: float, y: float, w: float, h: float, fraction: float,
		from_right := false, tint := Color.WHITE) -> void:
	var fill := clampf(fraction, 0.0, 1.0)
	if fill <= 0.0:
		return
	var src: Rect2 = Regions.REGIONS[key]
	var dst := Rect2(x - w * 0.5, y - h * 0.5, w, h)
	if from_right:
		src.position.x += src.size.x * (1.0 - fill)
		dst.position.x += w * (1.0 - fill)
	src.size.x *= fill
	dst.size.x *= fill
	draw_texture_rect_region(sheet, dst, src, tint)

# Screen Y points down. Sweep from twelve towards nine without flipping the art.
func heat_sector(key: String, fraction: float) -> void:
	if fraction <= 0.001:
		return
	if fraction >= 0.999:
		art(key, CENTER.x, CENTER.y, 256, 256)
		return
	var points := PackedVector2Array([Vector2.ZERO, Vector2.UP])
	for corner in [Vector2(-1, -1), Vector2(-1, 1), Vector2(1, 1), Vector2(1, -1)]:
		if (points.size() - 2) * 0.25 + 0.125 >= fraction:
			break
		points.append(corner)
	var end := Vector2.UP.rotated(-TAU * fraction)
	points.append(end / maxf(absf(end.x), absf(end.y)))
	var src: Rect2 = Regions.REGIONS[key]
	var uv := PackedVector2Array()
	for i in points.size():
		uv.append((src.get_center() + points[i] * src.size * 0.5) / sheet.get_size())
		points[i] = CENTER + points[i] * 128.0
	draw_polygon(points, PackedColorArray([Color.WHITE]), uv, sheet)

func label(x: float, y: float, text: String, px: int, color := WHITE, font: Font = null,
		width := 440.0, alignment := HORIZONTAL_ALIGNMENT_CENTER) -> void:
	var face := font if font else regular
	var baseline := (face.get_ascent(px) - face.get_descent(px)) * 0.5
	var at := Vector2(x - width * 0.5, y + baseline)
	draw_string(face, at + Vector2(0, 1), text, alignment, width, px, SHADE)
	draw_string(face, at, text, alignment, width, px, color)
