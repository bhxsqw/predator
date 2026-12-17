extends RefCounted
## One independently decodable frame per tick. No previous frame is required.
const MAX_FRAME_BYTES := 65536
const MODE := FileAccess.COMPRESSION_ZSTD

static func encode(robots: Array, match_data: Dictionary) -> PackedByteArray:
	var raw := var_to_bytes([robots,match_data])
	if raw.size() > MAX_FRAME_BYTES:
		push_error("Arena snapshot exceeds the supported room size.")
		return PackedByteArray()
	var frame := PackedByteArray()
	frame.resize(4)
	frame.encode_u32(0,raw.size())
	frame.append_array(raw.compress(MODE))
	return frame

static func decode(frame: PackedByteArray) -> Array:
	if frame.size() <= 4 or frame.size() > MAX_FRAME_BYTES:
		return []
	var size := frame.decode_u32(0)
	if size <= 0 or size > MAX_FRAME_BYTES:
		return []
	var raw := frame.slice(4).decompress(size,MODE)
	if raw.size() != size:
		return []
	var snapshot = bytes_to_var(raw)
	if not snapshot is Array or snapshot.size() != 2 or not snapshot[0] is Array or not snapshot[1] is Dictionary:
		return []
	return snapshot
