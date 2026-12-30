extends Node
## R stand-high mode, automatic 200 mm step pull-up, and low-pose jump recovery.

var failures := 0
func check(ok: bool, label: String) -> void:
 if not ok:
  failures += 1
  push_error(label)

func _ready() -> void:
 call_deferred("_run")

func _run() -> void:
 AppSettings.enable_rl_bridge = false
 AppSettings.enable_auto_aim = false
 var main = load("res://scenes/main.tscn").instantiate()
 get_tree().root.add_child(main)
 await get_tree().process_frame
 await get_tree().process_frame
 main._on_start_singleplayer()
 await get_tree().physics_frame
 await get_tree().physics_frame
 var r = MatchRules.robots["red_leg_1"]
 for other in MatchRules.get_all_robots():
  if other != r:
   other.set_physics_process(false)
   other.collision_layer = 0
   other.collision_mask = 0
 r.control_mode = "player"
 r.block_player_input(false)
 r.gimbal_yaw = -PI * 0.5
 r._sync_gimbal_rotation()
 r.position = GameConfig.rm_to_godot(8.70, 7.40, 0.0)
 r.velocity = Vector3.ZERO
 await get_tree().physics_frame
 check(r.is_on_floor(), "leg not on floor before stand")
 r.toggle_stand()
 for i in 45:
  await get_tree().physics_frame
 check(r.stand_high and r.stand_lift > 0.95, "R did not reach stand-high")
 r.toggle_stand()
 for i in 35:
  await get_tree().physics_frame
 check(not r.stand_high and r.stand_lift < 0.05, "Second R did not return to low pose")
 r.toggle_stand()
 for i in 35:
  await get_tree().physics_frame
 check(r.stand_high and r.stand_lift > 0.95, "R did not stand again")
 var box: BoxShape3D = r.get_node("ChassisCollider").shape
 check(box.size.y > 0.52, "stand-high collider did not rise")
 var w = InputEventKey.new()
 w.keycode = KEY_W
 w.pressed = true
 Input.parse_input_event(w)
 Input.flush_buffered_events()
 var saw_step := false
 var climbed := false
 var command: float = r.gimbal_pitch
 var nose_down := false
 var sight_down := 0.0
 var sight_up := 0.0
 for i in 180:
  await get_tree().physics_frame
  var sight: float = r.gimbal_pitch_node.rotation.x - command
  if not saw_step and not r.climbing_step() and r._legs.loading_step:
   sight_down = minf(sight_down, sight)
   nose_down = nose_down or r._chassis_visual_physics_rotation.x <= deg_to_rad(-5.5)
  if r.climbing_step():
   if not saw_step:
    check(nose_down and sight_down < deg_to_rad(-2.0), "Pull-up started before nose dipped into the step")
   saw_step = true
   sight_up = maxf(sight_up, sight)
  if saw_step and not r.climbing_step() and not r.stand_high and r.stand_lift < 0.05 and r.position.x > 9.15:
   climbed = true
   break
 w.pressed = false
 Input.parse_input_event(w)
 Input.flush_buffered_events()
 check(saw_step, "forward contact did not trigger leg retraction")
 check(climbed, "stand-high leg car did not pull onto the 200mm step")
 check(r.position.x > 9.15 and r.position.y > 0.12, "car did not reach raised deck")
 check(sight_up > deg_to_rad(2.0), "Sight did not rebound after loading the step")
 r.toggle_stand()
 for i in 35:
  await get_tree().physics_frame
 check(r.stand_lift > 0.95, "R did not stand again on deck")
 check(r.gimbal_pitch == command and absf(r.gimbal_pitch_node.rotation.x - command) < deg_to_rad(0.25), "Climb changed mouse pitch")
 var high_y: float = r.gimbal_pitch_node.global_position.y
 var jump := InputEventKey.new()
 jump.keycode = KEY_SPACE
 jump.pressed = true
 Input.parse_input_event(jump)
 Input.flush_buffered_events()
 var dip := 0.0
 var took_off := false
 for i in 100:
  await get_tree().physics_frame
  if i == 0:
   jump.pressed = false
   Input.parse_input_event(jump)
   Input.flush_buffered_events()
  if not r.is_on_floor():
   took_off = true
  elif not took_off:
   dip = maxf(dip, high_y - r.gimbal_pitch_node.global_position.y)
 check(took_off and r.is_on_floor(), "High-stance jump never completed")
 check(dip > 0.08 and dip < 0.115, "stand-high jump did not preload the linkage")
 check(r.stand_lift == 0.0 and r.leg_lift == 0.0 and not r.stand_high, "jump did not return to low stop")
 print("Step sight %.2f to %.2f degrees, jump preload %.3f m" % [rad_to_deg(sight_down), rad_to_deg(sight_up), dip])
 print("Stand checks: failures=%d pos=%s lift=%.3f stand=%.3f" % [failures, r.position, r.leg_lift, r.stand_lift])
 get_tree().quit(1 if failures else 0)
