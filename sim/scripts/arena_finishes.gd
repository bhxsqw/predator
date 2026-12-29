extends RefCounted
## Physical finishes for the exported mechanical parts. Do not replace the
## team LEDs, glyphs or animated blade materials that the match controls.
const COAT := {
	"CAD_333333": "graphite", "CAD_191919": "black", "CAD_141A1C": "black",
	"CAD_6B6B6B": "housing", "CAD_AFB7BE": "alloy", "CAD_AAB4C3": "alloy",
	"CAD_7E8994": "brushed", "CAD_C1C9D2": "alloy", "CAD_545B64": "brushed"
}
# sRGB diffuse colour, metallic fraction and roughness
const PALETTE := {
	"graphite": ["393d43", 0.21, 0.51],
	"black": ["22252a", 0.16, 0.58],
	"housing": ["4b5057", 0.28, 0.49],
	"alloy": ["959a9f", 0.78, 0.40],
	"brushed": ["646a72", 0.60, 0.48],
}
static var _materials := {}

static func apply(model: Node) -> void:
	for part: MeshInstance3D in model.find_children("*", "MeshInstance3D", true, false):
		for i in part.mesh.get_surface_count():
			var source := part.mesh.surface_get_material(i)
			if source == null or not COAT.has(source.resource_name):
				continue
			var key: String = COAT[source.resource_name]
			if not _materials.has(key):
				var spec: Array = PALETTE[key]
				var mat := StandardMaterial3D.new()
				mat.cull_mode = BaseMaterial3D.CULL_DISABLED
				mat.albedo_color = Color(spec[0])
				mat.metallic = spec[1]
				mat.roughness = spec[2]
				_materials[key] = mat
			part.set_surface_override_material(i, _materials[key])
