extends RefCounted
## 3 and 4 share the client's infantry artwork. Their chassis and numbers differ.

const ROLES := ["leg_infantry", "tunnel_infantry", "tunnel_sentry"]
const NUMBERS := {"leg_infantry": 3, "tunnel_infantry": 4, "tunnel_sentry": 7}
enum Placement { LOBBY, ROSTER, STATUS }
static var _textures := {}

static func portrait(team: String, role: String, placement := Placement.LOBBY) -> Texture2D:
	var sprite := "validate_guard"
	if role != "tunnel_sentry":
		sprite = ["validate_infantry", "teammate_avatar_soldier_ul", "statusbar_avatar_infantry"][placement]
	var path := "res://assets/operator/%s_%s.png" % [team, sprite]
	if not _textures.has(path):
		if ResourceLoader.exists(path):
			_textures[path] = load(path)
		else:
			# A checkout launched before its first editor import still has the PNGs.
			var image := Image.load_from_file(path)
			image.generate_mipmaps()
			_textures[path] = ImageTexture.create_from_image(image)
	return _textures[path]
