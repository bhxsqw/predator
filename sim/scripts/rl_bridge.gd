extends Node
## Unified 1 Hz TCP RL Decision Bridge connecting ALL Host AI vehicles to:
##   - Sentry   (`tunnel_sentry`)                    -> `v8.0` Sentry Pointer+Heat ONNX
##   - Infantry (`leg_infantry` / `tunnel_infantry`) -> `v8.1` Infantry Coop ONNX (0x0301 synergy with Sentry!)
## Graceful fallback to tactical playbooks only when the Python RL bridge is disabled/offline.

@export var bridge_host: String = "127.0.0.1"
@export var bridge_port: int = 19827
@export var enabled: bool = true
@export var decision_interval_s: float = 0.85 # Snappy tactical response in 3D sim without micro-jitter
@export var min_event_interval_s: float = 0.30 # Fast event-triggered reaction to ambushes/low-HP/kills

var peer: StreamPeerTCP = StreamPeerTCP.new()
var connected: bool = false
var step_accum: float = 0.0
var urgent_pending: bool = false
var reconnect_accum: float = 0.0
var connect_wait_accum: float = 0.0
var decisions_received: int = 0
var infantry_decisions_received: int = 0
var rx_buf: String = ""
var patrol_cursor: Dictionary = {}
var team_xp_rate_ema: Dictionary = {"red": 0.0, "blue": 0.0}
var _prev_robot_snap: Dictionary = {}
var _prev_radar_contacts: Dictionary = {"red": 0, "blue": 0}
var _prev_iw_fresh: Dictionary = {"red": false, "blue": false}

const TACTICAL_MODES := ["auto", "balanced", "blitz", "fortress"]
const TACTICAL_MODE_CN := {
	"auto": "自动联盟",
	"balanced": "均衡全能",
	"blitz": "激进速攻",
	"fortress": "铁壁控区",
}
var team_tactical_mode: Dictionary = {"red": "auto", "blue": "auto"}
var team_active_style: Dictionary = {"red": "balanced", "blue": "balanced"}

func set_team_tactical_mode(team: String, mode: String, notify: bool = true) -> String:
	var m := mode.to_lower()
	if not TACTICAL_MODES.has(m):
		m = "auto"
	team_tactical_mode[team] = m
	if m != "auto":
		team_active_style[team] = m
	urgent_pending = true
	step_accum = decision_interval_s
	if notify:
		var side_cn := "红方" if team == "red" else "蓝方"
		var mode_cn: String = str(TACTICAL_MODE_CN.get(m, m))
		MatchRules.econ_notice.emit("", "%s战术切换 → %s [%s]" % [side_cn, mode_cn, m.to_upper()], true)
	return m

func cycle_team_tactical_mode(team: String) -> String:
	var cur: String = str(team_tactical_mode.get(team, "auto"))
	var idx := TACTICAL_MODES.find(cur)
	var nxt: String = TACTICAL_MODES[(idx + 1) % TACTICAL_MODES.size()]
	return set_team_tactical_mode(team, nxt, true)

const SENTRY_FALLBACK_RED := ["R_CENTRAL_BUFF", "B_CENTRAL_BUFF", "B_PILLAR_SOUTH", "R_FORTRESS"]
const SENTRY_FALLBACK_BLUE := ["B_CENTRAL_BUFF", "R_CENTRAL_BUFF", "R_PILLAR_NORTH", "B_FORTRESS"]
const TUNNEL_INFANTRY_RED := ["R_TUNNEL_SOUTH", "R_TUNNEL_AMBUSH", "R_CENTRAL_BUFF", "B_OUTPOST_SNIPE_W", "R_OUTPOST"]
const TUNNEL_INFANTRY_BLUE := ["B_TUNNEL_NORTH", "B_TUNNEL_AMBUSH", "B_CENTRAL_BUFF", "R_OUTPOST_SNIPE_E", "B_OUTPOST"]
const LEG_INFANTRY_RED := ["R_FORTRESS", "R_CENTRAL_RAMP", "R_CENTRAL_BUFF", "B_OUTPOST", "B_FORTRESS"]
const LEG_INFANTRY_BLUE := ["B_FORTRESS", "B_CENTRAL_RAMP", "B_CENTRAL_BUFF", "R_OUTPOST", "R_FORTRESS"]

func _ready() -> void:
	if not MatchRules.hit_event.is_connected(_on_hit_event):
		MatchRules.hit_event.connect(_on_hit_event)
	if enabled:
		_try_connect()

func _on_hit_event(_target_id: String, attacker_id: String, damage: float, target_type: String) -> void:
	## 100% legal RMUC 2027 Table 5-14 own-team hit/XP momentum tracking (no enemy HP leak!).
	var a_team := "red" if attacker_id.begins_with("red") else ("blue" if attacker_id.begins_with("blue") else "")
	if a_team == "":
		return
	var xp_gain := damage * (4.0 if target_type == "robot" else (2.0 if target_type == "outpost" else 0.5))
	team_xp_rate_ema[a_team] = float(team_xp_rate_ema.get(a_team, 0.0)) + xp_gain / 60.0

func _try_connect() -> void:
	peer = StreamPeerTCP.new()
	peer.connect_to_host(bridge_host, bridge_port)
	connected = false
	connect_wait_accum = 0.0

func _physics_process(delta: float) -> void:
	if not MatchRules.is_authority() or not MatchRules.match_running:
		return
	var xp_decay := exp(-delta / 60.0)
	team_xp_rate_ema["red"] = float(team_xp_rate_ema["red"]) * xp_decay
	team_xp_rate_ema["blue"] = float(team_xp_rate_ema["blue"]) * xp_decay

	if enabled:
		peer.poll()
		var st := peer.get_status()
		if st == StreamPeerTCP.STATUS_CONNECTED:
			connect_wait_accum = 0.0
			if not connected:
				connected = true
				step_accum = decision_interval_s # Immediately request first v8.2 decisions upon connect!
			_read_incoming()
		elif st == StreamPeerTCP.STATUS_CONNECTING:
			connect_wait_accum += delta
			if connect_wait_accum >= 2.0:
				_try_connect()
		elif st == StreamPeerTCP.STATUS_ERROR or st == StreamPeerTCP.STATUS_NONE:
			connected = false
			reconnect_accum += delta
			if reconnect_accum >= 1.0:
				reconnect_accum = 0.0
				_try_connect()
	else:
		connected = false

	if _check_urgent_tactical_events():
		urgent_pending = true

	# Instant legal-zone auto-rearm for RL AI Infantry + emergency low-HP defense reflex for RL AI Sentry!
	for r_ai in MatchRules.get_all_robots():
		if is_instance_valid(r_ai) and r_ai.control_mode == "rl_ai" and r_ai.is_alive:
			if r_ai.archetype != "tunnel_sentry":
				if int(r_ai.ammo) <= 12 and MatchRules.is_at_legal_ammo_exchange_zone(r_ai):
					var tg_now := float(MatchRules.team_state[r_ai.team]["gold"])
					if tg_now >= 80.0 and int(MatchRules.team_state[r_ai.team].get("ammo_17mm_bought", 0)) <= 990:
						MatchRules.try_buy_ammo(r_ai, 140 if tg_now >= 380.0 else 100)
			elif r_ai.tunnel_fold_state == "normal" and r_ai.stance_cd <= 0.0:
				# Reflexive survival guard: never sit in +25% vulnerable mobile/attack when taking heavy fire at low HP!
				var under_fire: bool = (float(r_ai.recent_dmg_taken_2s) >= 30.0) or (not r_ai._ai_visible_enemies.is_empty() and float(r_ai._ai_closest_enemy_dist) <= 4.8)
				if under_fire and r_ai.hp <= 155.0 and r_ai.stance in ["mobile", "enh_mobile", "attack"]:
					if float(r_ai.enh_budgets.get("enh_defense", 0.0)) >= 2.0 and r_ai.hp <= 120.0:
						r_ai.try_switch_stance("enh_defense")
					else:
						r_ai.try_switch_stance("defense")

	step_accum += delta
	if step_accum >= decision_interval_s or (urgent_pending and step_accum >= min_event_interval_s):
		step_accum = 0.0
		urgent_pending = false
		_tick_all_ai_robots()
		_snapshot_tactical_state()

func _check_urgent_tactical_events() -> bool:
	## Trigger rapid re-decision on major legal combat/intel changes:
	## kill/death/respawn, >=35 HP burst damage or dropping <45% HP, waypoint arrival, or new Radar/Info Wave contacts!
	for tk in ["red", "blue"]:
		var ts: Dictionary = MatchRules.team_state.get(tk, {})
		var c_cnt: int = (ts.get("radar_own_half_contacts", []) as Array).size()
		if c_cnt > int(_prev_radar_contacts.get(tk, 0)):
			return true
		var iwf: bool = bool(ts.get("info_wave_fresh", false))
		if iwf and not bool(_prev_iw_fresh.get(tk, false)):
			return true
	for r in MatchRules.get_all_robots():
		if not is_instance_valid(r):
			continue
		var prev: Dictionary = _prev_robot_snap.get(r.robot_id, {})
		if prev.is_empty():
			continue
		if bool(prev.get("alive", true)) != r.is_alive or bool(prev.get("weakened", false)) != r.weakened:
			return true
		if r.control_mode == "rl_ai" and r.is_alive:
			var prev_hp: float = float(prev.get("hp", r.hp))
			if prev_hp - r.hp >= 35.0:
				return true
			if prev_hp >= r.max_hp * 0.45 and r.hp < r.max_hp * 0.45:
				return true
			var tgt_pos: Vector3 = r.rl_spatial_target_pos if r.rl_has_spatial_target else GameConfig.get_node_godot_pos_by_idx(r.rl_target_node_idx)
			var dist_now := Vector2(tgt_pos.x - r.global_position.x, tgt_pos.z - r.global_position.z).length()
			if float(prev.get("dist", 0.0)) > 0.90 and dist_now <= 0.65:
				return true
	return false

func _snapshot_tactical_state() -> void:
	for tk in ["red", "blue"]:
		var ts: Dictionary = MatchRules.team_state.get(tk, {})
		_prev_radar_contacts[tk] = (ts.get("radar_own_half_contacts", []) as Array).size()
		_prev_iw_fresh[tk] = bool(ts.get("info_wave_fresh", false))
	for r in MatchRules.get_all_robots():
		if not is_instance_valid(r):
			continue
		var tgt_pos: Vector3 = r.rl_spatial_target_pos if r.rl_has_spatial_target else GameConfig.get_node_godot_pos_by_idx(r.rl_target_node_idx)
		var dist_now := Vector2(tgt_pos.x - r.global_position.x, tgt_pos.z - r.global_position.z).length()
		_prev_robot_snap[r.robot_id] = {
			"alive": r.is_alive,
			"weakened": r.weakened,
			"hp": r.hp,
			"dist": dist_now,
		}

func _robot_slot(r: Node) -> String:
	if r.archetype == "tunnel_sentry":
		return "sentry"
	elif r.archetype == "leg_infantry":
		return "infantry_1"
	return "infantry_2"

func _slot_order(r: Node) -> int:
	if r.archetype == "tunnel_sentry":
		return 0
	elif r.archetype == "leg_infantry":
		return 1
	return 2

func _tick_all_ai_robots() -> void:
	# Order strictly Sentry -> Leg Infantry -> Tunnel Infantry per team so 0x0301 live targets cascade cleanly!
	var ordered: Array = []
	for r in MatchRules.get_all_robots():
		if is_instance_valid(r) and r.control_mode == "rl_ai":
			ordered.append(r)
	ordered.sort_custom(func(a: Node, b: Node) -> bool:
		if a.team != b.team:
			return a.team < b.team
		return _slot_order(a) < _slot_order(b)
	)
	for r in ordered:
		if r.is_alive:
			# Official RMUC 2027 (Option A): Infantry buys 17mm ammo with shared team gold ONLY at legal exchange zones!
			if r.archetype != "tunnel_sentry" and MatchRules.is_at_legal_ammo_exchange_zone(r):
				var team_gold := float(MatchRules.team_state[r.team]["gold"])
				var rich_gold := team_gold >= 380.0
				var thresh := 140 if rich_gold else 80
				if r.ammo < thresh and team_gold >= 80.0:
					var want := 140 if (r.ammo <= 12 or rich_gold) else 100
					MatchRules.try_buy_ammo(r, want)
		else:
			# Dead AI robot only needs RL decision after 2.5s death pause & if team can afford instant buyback
			if float(r.dead_elapsed) < 2.5 or float(MatchRules.team_state[r.team]["gold"]) < float(MatchRules.get_buyback_cost(r)):
				continue
		if enabled and connected:
			var payload := _build_state_payload(r)
			var err := peer.put_data((JSON.stringify(payload) + "\n").to_utf8_buffer())
			if err != OK:
				connected = false
				if r.is_alive:
					_apply_offline_fallback(r)
		elif r.is_alive:
			_apply_offline_fallback(r)

func _apply_offline_fallback(r: Node) -> void:
	r.rl_has_spatial_target = false
	if r.weakened:
		var sup_id := "R_SUPPLY" if r.team == "red" else "B_SUPPLY"
		if GameConfig.node_by_id.has(sup_id):
			r.rl_target_node_idx = int(GameConfig.node_by_id[sup_id]["idx"])
			r.rl_target_node_name = sup_id
		r.rl_fire_intent = "interact"
		return
	if r.archetype == "tunnel_sentry":
		if r.ammo < 20 and float(r.sentry_free_ammo_bank) >= 60.0:
			var sup_id_s := "R_SUPPLY" if r.team == "red" else "B_SUPPLY"
			if GameConfig.node_by_id.has(sup_id_s):
				r.rl_target_node_idx = int(GameConfig.node_by_id[sup_id_s]["idx"])
				r.rl_target_node_name = sup_id_s
			r.try_switch_stance("mobile")
			return
		_apply_fallback_patrol(r, SENTRY_FALLBACK_RED if r.team == "red" else SENTRY_FALLBACK_BLUE)
	else:
		if r.hp < r.max_hp * 0.35 or r.ammo < 20:
			var sup_id := "R_SUPPLY" if r.team == "red" else "B_SUPPLY"
			if GameConfig.node_by_id.has(sup_id):
				r.rl_target_node_idx = int(GameConfig.node_by_id[sup_id]["idx"])
				r.rl_target_node_name = sup_id
			r.rl_fire_intent = "combat"
			return
		var route: Array
		if r.archetype == "tunnel_infantry":
			route = TUNNEL_INFANTRY_RED if r.team == "red" else TUNNEL_INFANTRY_BLUE
		else:
			route = LEG_INFANTRY_RED if r.team == "red" else LEG_INFANTRY_BLUE
		_apply_fallback_patrol(r, route)
		r.rl_fire_intent = "siege"

func _compute_self_visual_sightings(robot: Node) -> Array:
	## 100% strict single-robot onboard optical camera 3D LOS (<=9.5m spotting, ZERO Radar, ZERO teammate visual sharing!).
	var spotted: Array = []
	if not is_instance_valid(robot) or not robot.is_alive:
		return spotted
	var space: PhysicsDirectSpaceState3D = robot.get_world_3d().direct_space_state
	if space == null:
		return spotted
	var my_eye: Vector3 = robot.global_position + Vector3(0.0, 0.28, 0.0)
	for e in MatchRules.get_all_robots():
		if not is_instance_valid(e) or not e.is_alive or e.team == robot.team:
			continue
		var e_eye: Vector3 = e.global_position + Vector3(0.0, 0.24, 0.0)
		if my_eye.distance_to(e_eye) > 9.5:
			continue
		var q := PhysicsRayQueryParameters3D.create(my_eye, e_eye, 1)
		q.collide_with_areas = false
		if space.intersect_ray(q).is_empty():
			var erm := GameConfig.godot_to_rm(e.global_position)
			spotted.append({
				"id": e.robot_id,
				"archetype": e.archetype,
				"x": erm.x,
				"y": erm.y,
				"z": erm.z,
				"vx": e.velocity.x,
				"vy": -e.velocity.z,
				"is_spinning": e.spin_top_enabled,
				"spin_down": e.leg_spin_down_timer > 0.0,
				"hp_frac": clampf(e.hp / maxf(1.0, e.max_hp), 0.0, 1.0),
			})
	return spotted

func _build_state_payload(robot: Node) -> Dictionary:
	var robots_list := []
	for r in MatchRules.get_all_robots():
		if not is_instance_valid(r):
			continue
		var rm := GameConfig.godot_to_rm(r.global_position)
		robots_list.append({
			"id": r.robot_id,
			"team": r.team,
			"archetype": r.archetype,
			"alive": r.is_alive,
			"weakened": r.weakened,
			"hp": r.hp,
			"max_hp": r.max_hp,
			"heat": r.heat,
			"ammo": r.ammo,
			"level": r.level,
			"xp": r.xp,
			"respawn_timer": r.respawn_timer,
			"buyback_count": r.buyback_count,
			"time_since_combat": r.time_since_combat,
			"crossing_def_timer": r.crossing_def_timer,
			"crossing_buff_count": r.active_crossing_types.size(),
			"tunnel_cooling_timer": r.tunnel_cooling_timer,
			"stance": r.stance,
			"stance_cd": r.stance_cd,
			"x": rm.x,
			"y": rm.y,
			"z": rm.z,
			"vx": r.velocity.x,
			"vy": -r.velocity.z,
			"is_spinning": r.spin_top_enabled,
			"spin_down_timer": r.leg_spin_down_timer,
			"recent_dmg_taken_2s": r.recent_dmg_taken_2s,
			"node_idx": GameConfig.nearest_node_idx(r.global_position, r.team),
			"target_node_idx": r.rl_target_node_idx,
			"is_moving": Vector2(r.velocity.x, r.velocity.z).length() > 0.15,
		})
	var s_rm := GameConfig.godot_to_rm(robot.global_position)
	return {
		"robot_id": robot.robot_id,
		"team": robot.team,
		"archetype": robot.archetype,
		"slot": _robot_slot(robot),
		"tactical_mode": str(team_tactical_mode.get(robot.team, "auto")),
		"elapsed_s": MatchRules.elapsed_s,
		"self": {
			"x": s_rm.x,
			"y": s_rm.y,
			"z": s_rm.z,
			"vx": robot.velocity.x,
			"vy": -robot.velocity.z,
			"is_spinning": robot.spin_top_enabled,
			"spin_down_timer": robot.leg_spin_down_timer,
			"recent_dmg_taken_2s": robot.recent_dmg_taken_2s,
			"node_idx": GameConfig.nearest_node_idx(robot.global_position, robot.team),
			"alive": robot.is_alive,
			"weakened": robot.weakened,
			"hp": robot.hp,
			"max_hp": robot.max_hp,
			"heat": robot.heat,
			"heat_limit": robot.heat_limit,
			"ammo": robot.ammo,
			"sentry_free_ammo_bank": robot.sentry_free_ammo_bank,
			"level": robot.level,
			"xp": robot.xp,
			"invuln_timer": robot.invuln_timer,
			"remote_heal_cd": robot.remote_heal_cd,
			"remote_heal_uses": robot.remote_heal_uses,
			"respawn_timer": robot.respawn_timer,
			"buyback_count": robot.buyback_count,
			"time_since_combat": robot.time_since_combat,
			"crossing_def_timer": robot.crossing_def_timer,
			"crossing_buff_count": robot.active_crossing_types.size(),
			"tunnel_cooling_timer": robot.tunnel_cooling_timer,
			"stance": robot.stance,
			"stance_cd": robot.stance_cd,
			"enh_budgets": robot.enh_budgets,
		},
		"visual_contacts": _compute_self_visual_sightings(robot),
		"own_xp_rate_60s": float(team_xp_rate_ema.get(robot.team, 0.0)),
		"match": MatchRules.serialize_match_state(),
		"robots": robots_list,
	}

func _read_incoming() -> void:
	var avail := peer.get_available_bytes()
	if avail <= 0:
		return
	rx_buf += peer.get_utf8_string(avail)
	while rx_buf.contains("\n"):
		var idx := rx_buf.find("\n")
		var line := rx_buf.substr(0, idx).strip_edges()
		rx_buf = rx_buf.substr(idx + 1)
		if line == "":
			continue
		var parsed = JSON.parse_string(line)
		if typeof(parsed) == TYPE_DICTIONARY:
			_apply_rl_action(parsed)

func _apply_rl_action(act: Dictionary) -> void:
	var rid: String = str(act.get("robot_id", ""))
	if not MatchRules.robots.has(rid):
		return
	var r: Node = MatchRules.robots[rid]
	if not is_instance_valid(r) or r.control_mode != "rl_ai":
		return
	decisions_received += 1
	if r.archetype != "tunnel_sentry":
		infantry_decisions_received += 1
	var ptag: String = str(act.get("policy_tag", "RL"))
	if act.has("tactical_style"):
		team_active_style[r.team] = str(act["tactical_style"])

	# Official RMUC 2027 Energy Mechanism teamwork: assign ONE healthy, ammo-ready Infantry to stand on the Rune Activation Pad!
	var rune_override := false
	if r.archetype != "tunnel_sentry" and r.is_alive and not r.weakened and int(r.ammo) >= 20 and r.hp >= r.max_hp * 0.55 and MatchRules.is_rune_window_open(r.team):
		var pref_id := ("red_tunnel_1" if r.team == "red" else "blue_tunnel_1")
		var pref_r: Node = MatchRules.robots.get(pref_id, null)
		var pref_ok: bool = is_instance_valid(pref_r) and pref_r.control_mode == "rl_ai" and pref_r.is_alive and not pref_r.weakened and int(pref_r.ammo) >= 20 and pref_r.hp >= pref_r.max_hp * 0.55
		var is_designated: bool = (r.robot_id == pref_id) or (not pref_ok)
		var close_fight: bool = (not r._ai_visible_enemies.is_empty() and r._ai_closest_enemy_dist <= 3.5)
		if is_designated and not close_fight:
			var pad_pos: Vector3 = MatchRules.get_rune_pad_godot_pos(r.team)
			r.rl_has_spatial_target = true
			r.rl_spatial_target_pos = pad_pos
			r.rl_target_node_idx = GameConfig.nearest_node_idx(pad_pos, r.team)
			r.rl_target_node_name = ptag + ":RUNE_PAD"
			rune_override = true

	if not rune_override:
		if act.has("target_rm_pos") and typeof(act["target_rm_pos"]) == TYPE_ARRAY and act["target_rm_pos"].size() >= 3:
			var rm_p: Array = act["target_rm_pos"]
			var godot_pos := GameConfig.rm_to_godot(float(rm_p[0]), float(rm_p[1]), float(rm_p[2]))
			r.rl_has_spatial_target = true
			r.rl_spatial_target_pos = godot_pos
			r.rl_target_node_idx = GameConfig.nearest_node_idx(godot_pos, r.team)
		else:
			r.rl_has_spatial_target = false
			if act.has("target_node_idx"):
				r.rl_target_node_idx = int(act["target_node_idx"])
		if act.has("target_node_id"):
			r.rl_target_node_name = ptag + ":" + str(act["target_node_id"])
	if act.has("stance") and r.archetype == "tunnel_sentry" and r.is_alive and r.tunnel_fold_state == "normal":
		r.try_switch_stance(str(act["stance"]))
	if act.has("fire_intent"):
		r.rl_fire_intent = str(act["fire_intent"])
	if act.has("econ_cmd"):
		var ec: String = str(act["econ_cmd"])
		if ec == "buyback" and not r.is_alive:
			MatchRules.try_buyback(r)
		elif ec == "remote_heal" and r.is_alive and r.hp < r.max_hp * 0.55:
			MatchRules.try_remote_heal(r)

func _apply_fallback_patrol(r: Node, list: Array) -> void:
	var cur := int(patrol_cursor.get(r.robot_id, -1))
	if cur < 0 or r.rl_target_node_idx < 0 or r.global_position.distance_to(GameConfig.get_node_godot_pos_by_idx(r.rl_target_node_idx)) < 1.25:
		cur = (cur + 1) % list.size()
		patrol_cursor[r.robot_id] = cur
		var nid: String = list[cur]
		if GameConfig.node_by_id.has(nid):
			r.rl_target_node_idx = int(GameConfig.node_by_id[nid]["idx"])
			r.rl_target_node_name = nid
	if r.archetype == "tunnel_sentry":
		# Never burn 5s stance_cd on slow attack/defense while moving out at match start or traveling out of combat!
		var tgt_p := GameConfig.get_node_godot_pos_by_idx(r.rl_target_node_idx)
		var dist_t := Vector2(tgt_p.x - r.global_position.x, tgt_p.z - r.global_position.z).length()
		var in_fight: bool = (not r._ai_visible_enemies.is_empty()) or (float(r.time_since_combat) < 2.2)
		if (not in_fight) or dist_t > 4.5 or MatchRules.elapsed_s < 5.0:
			r.try_switch_stance("mobile")
		elif r.hp < 180.0:
			r.try_switch_stance("defense")
		else:
			r.try_switch_stance("attack")
