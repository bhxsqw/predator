extends Node
## LAN Host-Client Multiplayer Manager (Godot 4 ENetMultiplayerPeer).
## Single-player runs with no peer; LAN Host runs authoritative rules/RL/hits and broadcasts 30 Hz snapshots.

signal peer_spawn_requested(peer_id: int, team: String, archetype: String)
signal snapshot_received(robots_data: Array, match_data: Dictionary)
signal connected_to_host()
signal connection_failed_signal()

const DEFAULT_PORT := 19826
const Snapshot = preload("res://scripts/snapshot_codec.gd")
var sync_accum: float = 0.0
var is_lan_active: bool = false

func _ready() -> void:
	MatchRules.econ_notice.connect(_relay_notice)
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)

func host_lan(port: int = DEFAULT_PORT) -> int:
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_server(port, 16)
	if err != OK:
		return err
	multiplayer.multiplayer_peer = peer
	is_lan_active = true
	return OK

func join_lan(ip: String, port: int = DEFAULT_PORT) -> int:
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

func _on_connected_to_server() -> void:
	emit_signal("connected_to_host")

func _on_connection_failed() -> void:
	shutdown()
	emit_signal("connection_failed_signal")

func _on_peer_disconnected(peer_id: int) -> void:
	if not MatchRules.is_authority():
		return
	for rid in MatchRules.robots.keys():
		var r: Node = MatchRules.robots[rid]
		if is_instance_valid(r) and r.peer_owner_id == peer_id:
			MatchRules.unregister_robot(rid)
			r.queue_free()

func _physics_process(delta: float) -> void:
	if not is_lan_active or not multiplayer.has_multiplayer_peer():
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
			var use_fort := MatchRules.is_at_own_active_fortress(r) and MatchRules.get_fortress_reserve_remaining(r.team) >= 1.0
			if int(r.ammo) <= 0 and not use_fort:
				return
			var heat_cost := 0.0 if (r.archetype == "tunnel_sentry" and r.stance == "enh_attack") else 10.0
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
	if multiplayer.is_server():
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
