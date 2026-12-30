extends Node
## LAN Host-Client Multiplayer Manager (Godot 4 ENetMultiplayerPeer).
## Supports pre-match LAN Waiting Room (Red/Blue 6 seats + Referee + Spectator)
## and authoritative 30 Hz match snapshots + Referee RPC controls.

signal peer_spawn_requested(peer_id: int, team: String, archetype: String)
signal snapshot_received(robots_data: Array, match_data: Dictionary)
signal connected_to_host()
signal connection_failed_signal()
signal server_disconnected_signal()
signal room_state_updated(members: Dictionary, config: Dictionary, in_progress: bool)
signal room_match_started(assignments: Dictionary, config: Dictionary)
signal room_returned_to_lobby()

const DEFAULT_PORT := 19826
const Snapshot = preload("res://scripts/snapshot_codec.gd")
const Roster = preload("res://scripts/match_roster.gd")
const VEHICLE_ROLES := Roster.SEATS

var sync_accum: float = 0.0
var is_lan_active: bool = false
var room_active: bool = false
var match_in_progress: bool = false
var room_members: Dictionary = {} # peer_id (int) -> {"name": String, "team": String, "role": String}
var room_config: Dictionary = {
	"dart_mode": "referee", # "referee" | "auto" | "off"
	"radar_mode": "referee", # "referee" | "auto" | "off"
	"fill_ai": true,
}

func _ready() -> void:
	MatchRules.econ_notice.connect(_relay_notice)
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.server_disconnected.connect(_on_server_disconnected)

func host_lan(port: int = DEFAULT_PORT) -> int:
	shutdown()
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_server(port, 16)
	if err != OK:
		return err
	multiplayer.multiplayer_peer = peer
	is_lan_active = true
	return OK

func host_open_room(initial_team: String = "red", initial_role: String = "leg_infantry", port: int = DEFAULT_PORT) -> int:
	var err := host_lan(port)
	if err != OK:
		return err
	room_active = true
	match_in_progress = false
	room_config = {
		"dart_mode": "referee",
		"radar_mode": "referee",
		"fill_ai": true,
	}
	var team := initial_team
	var role := initial_role
	if role == "referee":
		team = "referee"
	elif role == "ob":
		team = "ob"
	elif team not in Roster.TEAMS or not Roster.enabled(room_config, team, role):
		team = "red"
		role = "leg_infantry"
	room_members = {
		1: {"name": "房主 #1", "team": team, "role": role},
	}
	_broadcast_room_state()
	return OK

func join_lan(ip: String, port: int = DEFAULT_PORT) -> int:
	shutdown()
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_client(ip, port)
	if err != OK:
		return err
	multiplayer.multiplayer_peer = peer
	is_lan_active = true
	return OK

func shutdown() -> void:
	if multiplayer.has_multiplayer_peer():
		multiplayer.multiplayer_peer.close()
		multiplayer.multiplayer_peer = null
	is_lan_active = false
	room_active = false
	match_in_progress = false
	room_members.clear()

func my_peer_id() -> int:
	if is_lan_active and multiplayer.has_multiplayer_peer():
		return multiplayer.get_unique_id()
	return 1

func local_member() -> Dictionary:
	return room_members.get(my_peer_id(), {})

func is_host() -> bool:
	return not is_lan_active or (multiplayer.has_multiplayer_peer() and multiplayer.is_server())

func is_local_referee() -> bool:
	if not is_lan_active:
		return false
	return str(local_member().get("role", "")) == "referee"

func is_seat_taken(team: String, role: String, ignore_peer := -1) -> int:
	if not role in VEHICLE_ROLES:
		return 0
	for pid in room_members:
		if int(pid) == ignore_peer:
			continue
		var m: Dictionary = room_members[pid]
		if str(m.get("team", "")) == team and str(m.get("role", "")) == role:
			return int(pid)
	return 0

func _pick_free_seat(preferred_team: String = "blue") -> Dictionary:
	var teams := [preferred_team, "red" if preferred_team == "blue" else "blue"]
	for t in teams:
		for r in VEHICLE_ROLES:
			if Roster.enabled(room_config, t, r) and is_seat_taken(t, r) == 0:
				return {"team": t, "role": r}
	return {"team": "ob", "role": "ob"}

func _broadcast_room_state() -> void:
	emit_signal("room_state_updated", room_members.duplicate(true), room_config.duplicate(true), match_in_progress)
	if is_lan_active and multiplayer.has_multiplayer_peer() and multiplayer.is_server() and not multiplayer.get_peers().is_empty():
		rpc("client_room_state", room_members, room_config, match_in_progress)

func request_select_seat(team: String, role: String) -> void:
	if not is_lan_active or not room_active:
		return
	if multiplayer.is_server():
		_apply_seat_selection(1, team, role)
	else:
		rpc_id(1, "server_select_seat", team, role)

func request_chassis(team: String, seat: String, chassis: String) -> void:
	if not is_lan_active or not room_active or match_in_progress:
		return
	if team not in Roster.TEAMS or seat not in Roster.SEATS or chassis not in GameConfig.CHASSIS:
		return
	if multiplayer.is_server():
		request_update_room_config({Roster.chassis_key(team, seat): chassis})
	else:
		rpc_id(1, "server_select_chassis", team, seat, chassis)

func request_update_room_config(cfg: Dictionary) -> void:
	if not is_lan_active or not room_active or match_in_progress or not multiplayer.is_server():
		return
	for side in Roster.TEAMS:
		var hero_key: String = side + "_hero"
		if cfg.has(hero_key) and is_seat_taken(side, "hero") == 0:
			room_config[hero_key] = bool(cfg[hero_key])
		for seat in Roster.SEATS:
			var key := Roster.chassis_key(side, seat)
			if cfg.get(key) in GameConfig.CHASSIS:
				room_config[key] = cfg[key]
	if cfg.has("dart_mode") and str(cfg["dart_mode"]) in ["referee", "auto", "off"]:
		room_config["dart_mode"] = str(cfg["dart_mode"])
	if cfg.has("radar_mode") and str(cfg["radar_mode"]) in ["referee", "auto", "off"]:
		room_config["radar_mode"] = str(cfg["radar_mode"])
	if cfg.has("fill_ai"):
		room_config["fill_ai"] = bool(cfg["fill_ai"])
	_broadcast_room_state()

func host_start_room_match() -> void:
	if not is_lan_active or not room_active or match_in_progress or not multiplayer.is_server():
		return
	match_in_progress = true
	emit_signal("room_match_started", room_members.duplicate(true), room_config.duplicate(true))
	if not multiplayer.get_peers().is_empty():
		rpc("client_match_started", room_members, room_config)

func host_return_room() -> void:
	if not is_lan_active or not multiplayer.is_server():
		return
	match_in_progress = false
	room_active = true
	if not multiplayer.get_peers().is_empty():
		rpc("client_return_to_room")
	emit_signal("room_returned_to_lobby")
	_broadcast_room_state()

func send_referee_command(cmd: String, payload: Dictionary = {}) -> void:
	if not is_lan_active or multiplayer.is_server():
		MatchRules.execute_referee_command(cmd, payload)
	else:
		rpc_id(1, "server_referee_command", cmd, payload)

func _apply_seat_selection(peer_id: int, team: String, role: String) -> void:
	if not room_members.has(peer_id) or match_in_progress:
		return
	if role == "referee":
		room_members[peer_id]["team"] = "referee"
		room_members[peer_id]["role"] = "referee"
		_broadcast_room_state()
		return
	if role == "ob":
		room_members[peer_id]["team"] = "ob"
		room_members[peer_id]["role"] = "ob"
		_broadcast_room_state()
		return
	if team not in Roster.TEAMS or not Roster.enabled(room_config, team, role):
		return
	if is_seat_taken(team, role, peer_id) != 0:
		return
	room_members[peer_id]["team"] = team
	room_members[peer_id]["role"] = role
	_broadcast_room_state()

func _on_connected_to_server() -> void:
	room_active = true
	match_in_progress = false
	rpc_id(1, "server_join_room", "玩家")
	emit_signal("connected_to_host")

func _on_connection_failed() -> void:
	shutdown()
	emit_signal("connection_failed_signal")

func _on_server_disconnected() -> void:
	shutdown()
	emit_signal("server_disconnected_signal")

func _on_peer_disconnected(peer_id: int) -> void:
	if not MatchRules.is_authority():
		return
	var had_member := room_members.erase(peer_id)
	for rid in MatchRules.robots.keys():
		var r: Node = MatchRules.robots[rid]
		if is_instance_valid(r) and r.peer_owner_id == peer_id:
			if bool(room_config.get("fill_ai", true)) and match_in_progress:
				# Hand the disconnected player's robot back to AI instead of deleting a 3v3 slot.
				r.peer_owner_id = 1
				r.control_mode = "rl_ai"
			else:
				MatchRules.unregister_robot(rid)
				r.queue_free()
	if had_member and room_active:
		_broadcast_room_state()

func _physics_process(delta: float) -> void:
	if not is_lan_active or not multiplayer.has_multiplayer_peer():
		return
	if not match_in_progress and not MatchRules.match_running:
		return
	sync_accum += delta
	if sync_accum < 1.0 / 30.0:
		return
	sync_accum = 0.0

	if multiplayer.is_server() and not multiplayer.get_peers().is_empty():
		var robots_data := []
		for r in MatchRules.get_all_robots():
			if is_instance_valid(r):
				robots_data.append(r.serialize_state())
		var m_data := MatchRules.serialize_match_state(true)
		var frame := Snapshot.encode(robots_data, m_data)
		if not frame.is_empty():
			rpc("client_sync_snapshot", frame)

@rpc("any_peer", "reliable")
func server_join_room(player_name: String) -> void:
	if not multiplayer.is_server():
		return
	var sender := multiplayer.get_remote_sender_id()
	var host_team := str(room_members.get(1, {}).get("team", "red"))
	var pref := "blue" if host_team == "red" else "red"
	var seat := {"team": "ob", "role": "ob"} if match_in_progress else _pick_free_seat(pref)
	var clean_name := player_name.strip_edges()
	if clean_name.is_empty():
		clean_name = "玩家"
	room_members[sender] = {
		"name": "%s #%d" % [clean_name, sender % 1000],
		"team": seat["team"],
		"role": seat["role"],
	}
	_broadcast_room_state()
	if match_in_progress:
		rpc_id(sender, "client_match_started", room_members, room_config)

@rpc("any_peer", "reliable")
func server_select_seat(team: String, role: String) -> void:
	if not multiplayer.is_server():
		return
	var sender := multiplayer.get_remote_sender_id()
	_apply_seat_selection(sender, team, role)

@rpc("any_peer", "reliable")
func server_select_chassis(team: String, seat: String, chassis: String) -> void:
	if not multiplayer.is_server():
		return
	# Recheck ownership on arrival, including requests queued before a seat change.
	var member: Dictionary = room_members.get(multiplayer.get_remote_sender_id(), {})
	if member.get("team") == team and member.get("role") == seat:
		request_chassis(team, seat, chassis)

@rpc("authority", "reliable")
func client_room_state(members: Dictionary, cfg: Dictionary, in_progress: bool) -> void:
	if multiplayer.is_server():
		return
	room_active = true
	room_members = members.duplicate(true)
	room_config = cfg.duplicate(true)
	match_in_progress = in_progress
	emit_signal("room_state_updated", room_members.duplicate(true), room_config.duplicate(true), match_in_progress)

@rpc("authority", "reliable")
func client_match_started(assignments: Dictionary, cfg: Dictionary) -> void:
	if multiplayer.is_server():
		return
	room_members = assignments.duplicate(true)
	room_config = cfg.duplicate(true)
	match_in_progress = true
	emit_signal("room_match_started", room_members.duplicate(true), room_config.duplicate(true))

@rpc("authority", "reliable")
func client_return_to_room() -> void:
	if multiplayer.is_server():
		return
	match_in_progress = false
	room_active = true
	emit_signal("room_returned_to_lobby")

@rpc("any_peer", "reliable")
func server_referee_command(cmd: String, payload: Dictionary) -> void:
	if not multiplayer.is_server():
		return
	var sender := multiplayer.get_remote_sender_id()
	var is_ref := sender == 1 or str(room_members.get(sender, {}).get("role", "")) == "referee"
	if not is_ref:
		return
	MatchRules.execute_referee_command(cmd, payload)

@rpc("any_peer", "reliable")
func server_request_spawn(team: String, archetype: String) -> void:
	if not multiplayer.is_server():
		return
	var sender := multiplayer.get_remote_sender_id()
	emit_signal("peer_spawn_requested", sender, team, archetype)

@rpc("any_peer", "reliable")
func server_request_econ_action(robot_id: String, action: String, amount := 0) -> void:
	if not multiplayer.is_server():
		return
	if MatchRules.robots.has(robot_id) and is_instance_valid(MatchRules.robots[robot_id]):
		var r: Node = MatchRules.robots[robot_id]
		if r.peer_owner_id == multiplayer.get_remote_sender_id():
			MatchRules.operator_action(r, action, amount)

func _relay_notice(robot_id: String, message: String, ok: bool) -> void:
	if not is_lan_active or not multiplayer.is_server():
		return
	if robot_id.is_empty():
		client_notice.rpc(robot_id, message, ok)
	else:
		var r: Node = MatchRules.robots.get(robot_id)
		if is_instance_valid(r) and r.peer_owner_id > 1 and r.peer_owner_id in multiplayer.get_peers():
			client_notice.rpc_id(r.peer_owner_id, robot_id, message, ok)

@rpc("authority", "reliable")
func client_notice(robot_id: String, message: String, ok: bool) -> void:
	MatchRules.econ_notice.emit(robot_id, message, ok)

@rpc("any_peer", "unreliable_ordered")
func server_push_player_transform(robot_id: String, pos: Vector3, cy: float, gy: float, gp: float, stance_str: String,
		spinning := false, leg_lift := 0.0, stand_lift := 0.0) -> void:
	if not multiplayer.is_server():
		return
	if MatchRules.robots.has(robot_id) and is_instance_valid(MatchRules.robots[robot_id]):
		var r: Node = MatchRules.robots[robot_id]
		if r.peer_owner_id == multiplayer.get_remote_sender_id() and r.is_alive:
			var can_drive: bool = r.penalty.chassis_s <= 0.0
			r.spin_top_enabled = can_drive and spinning and r.tunnel_fold_state == "normal"
			if can_drive:
				r.global_position = pos
				r.net_target_chassis_yaw = cy
			if r.cad_rig.leg:
				r.leg_lift = clampf(leg_lift, 0.0, 1.0) if can_drive and is_finite(leg_lift) else 0.0
				r.stand_lift = clampf(stand_lift, 0.0, r.leg_lift) if is_finite(stand_lift) else 0.0
			r.gimbal_yaw = gy
			r.gimbal_pitch = gp
			r.stance = stance_str

@rpc("any_peer", "reliable")
func server_request_fire(robot_id: String, spawn_pos: Vector3, vel: Vector3) -> void:
	if not multiplayer.is_server() or MatchRules.match_finished:
		return
	if MatchRules.robots.has(robot_id) and is_instance_valid(MatchRules.robots[robot_id]):
		var r: Node = MatchRules.robots[robot_id]
		if r.peer_owner_id == multiplayer.get_remote_sender_id():
			if not r.is_alive or r.weakened or r.buyback_gun_lock_timer > 0.0 or r.tunnel_fold_state != "normal":
				return
			var use_fort: bool = r.archetype != "hero" and MatchRules.is_at_own_active_fortress(r) and MatchRules.get_fortress_reserve_remaining(r.team) >= 1.0
			if int(r.ammo) <= 0 and not use_fort:
				return
			var heat_cost: float = r.shot_heat()
			if r.overheat_active or r.permanent_gun_lock or r.fire_cd > 0.000001:
				return
			if use_fort:
				MatchRules.consume_fortress_reserve_ammo(r.team, 1.0)
			else:
				r.ammo = maxi(0, int(r.ammo) - 1)
			r.add_shot_heat(heat_cost)
			r.fire_cd = float(r.spec.fire_interval)
			MatchRules.armor.record_shot(r.team)
			r.time_since_combat = 0.0
			if r.archetype != "tunnel_sentry" and r.has_method("grant_xp"):
				r.grant_xp(1.0)
			r.spawn_projectile(spawn_pos, vel, true)
			rpc("client_spawn_visual_projectile", robot_id, r.team, spawn_pos, vel)

@rpc("authority", "unreliable_ordered")
func client_sync_snapshot(frame: PackedByteArray) -> void:
	if multiplayer.is_server() or (room_active and not match_in_progress):
		return
	var snapshot := Snapshot.decode(frame)
	if snapshot.is_empty():
		return
	MatchRules.apply_network_match_state(snapshot[1])
	emit_signal("snapshot_received", snapshot[0], snapshot[1])

@rpc("authority", "unreliable")
func client_spawn_visual_projectile(robot_id: String, team: String, spawn_pos: Vector3, vel: Vector3) -> void:
	if multiplayer.is_server():
		return
	if MatchRules.robots.has(robot_id) and is_instance_valid(MatchRules.robots[robot_id]):
		var r: Node = MatchRules.robots[robot_id]
		if r.control_mode != "player":
			r.spawn_projectile(spawn_pos, vel, false)
