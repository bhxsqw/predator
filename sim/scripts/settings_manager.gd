extends Node
## Visual Settings Persistence + Automatic Background Process Manager for RL Sentry & Local Auto-Aim Bridges.

signal settings_changed()

const CONFIG_PATH := "user://settings.cfg"
var persist_changes := true

var enable_rl_bridge: bool = true
var enable_auto_aim: bool = true
var rl_hit_rate: float = 0.42
var mouse_sensitivity: float = 0.0030
var default_fpv: bool = true
var leg_sounds := true
var fullscreen: bool = false
var auto_darts: bool = false
var rl_python_bin: String = ""
var aim_python_bin: String = ""
var aim_script_path: String = ""

var rl_pid: int = -1
var aim_pid: int = -1
var last_aim_enemy: String = "blue"

func _ready() -> void:
	_detect_defaults()
	load_settings()

func _detect_defaults() -> void:
	var project_dir := ProjectSettings.globalize_path("res://").rstrip("/")
	var repo_dir := project_dir.get_base_dir()
	var python_candidates := PackedStringArray([
		project_dir + "/.venv/bin/python",
		project_dir + "/.venv/Scripts/python.exe",
		repo_dir + "/core/.venv/bin/python",
		repo_dir + "/core/.venv/Scripts/python.exe",
		repo_dir + "/sentry-rl-decision/.venv/bin/python",
		repo_dir + "/sentry-rl-decision/.venv/Scripts/python.exe",
	])
	# Prefer a project-local interpreter so the RL bridge uses the dependencies installed for this checkout.
	for candidate in python_candidates:
		if FileAccess.file_exists(candidate):
			rl_python_bin = candidate
			break
	if rl_python_bin == "":
		rl_python_bin = "python3"
		if OS.get_name() == "Windows":
			rl_python_bin = "python"
	var sim_venv := project_dir + "/.venv/bin/python"
	if not FileAccess.file_exists(sim_venv):
		sim_venv = project_dir + "/.venv/Scripts/python.exe"
	aim_python_bin = sim_venv if FileAccess.file_exists(sim_venv) else rl_python_bin
	aim_script_path = project_dir + "/bridges/szu_autoaim_bridge.py"

func load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(CONFIG_PATH) != OK:
		return
	enable_rl_bridge = bool(cfg.get_value("bridges", "enable_rl_bridge", enable_rl_bridge))
	enable_auto_aim = bool(cfg.get_value("bridges", "enable_auto_aim", enable_auto_aim))
	rl_hit_rate = float(cfg.get_value("gameplay", "rl_hit_rate", rl_hit_rate))
	mouse_sensitivity = float(cfg.get_value("gameplay", "mouse_sensitivity", mouse_sensitivity))
	default_fpv = bool(cfg.get_value("gameplay", "default_fpv", default_fpv))
	leg_sounds = bool(cfg.get_value("gameplay", "leg_sounds", leg_sounds))
	fullscreen = bool(cfg.get_value("gameplay", "fullscreen", fullscreen))
	auto_darts = bool(cfg.get_value("gameplay", "auto_darts", auto_darts))
	apply_window_mode()
	var saved_aim := str(cfg.get_value("paths", "aim_script_path", ""))
	if saved_aim != "" and FileAccess.file_exists(saved_aim):
		aim_script_path = saved_aim

func save_settings() -> void:
	if not persist_changes or DisplayServer.get_name() == "headless":
		return # Tests may exercise real window shortcuts without writing player preferences.
	var cfg := ConfigFile.new()
	cfg.set_value("bridges", "enable_rl_bridge", enable_rl_bridge)
	cfg.set_value("bridges", "enable_auto_aim", enable_auto_aim)
	cfg.set_value("gameplay", "rl_hit_rate", rl_hit_rate)
	cfg.set_value("gameplay", "mouse_sensitivity", mouse_sensitivity)
	cfg.set_value("gameplay", "default_fpv", default_fpv)
	cfg.set_value("gameplay", "leg_sounds", leg_sounds)
	cfg.set_value("gameplay", "fullscreen", fullscreen)
	cfg.set_value("gameplay", "auto_darts", auto_darts)
	cfg.set_value("paths", "aim_script_path", aim_script_path)
	cfg.save(CONFIG_PATH)
	apply_window_mode()
	emit_signal("settings_changed")

func apply_window_mode() -> void:
	if DisplayServer.get_name() == "headless":
		return
	var target_mode := DisplayServer.WINDOW_MODE_FULLSCREEN if fullscreen else DisplayServer.WINDOW_MODE_WINDOWED
	if DisplayServer.window_get_mode() != target_mode:
		DisplayServer.window_set_mode(target_mode)

func is_fullscreen() -> bool:
	if DisplayServer.get_name() == "headless":
		return fullscreen
	var mode := DisplayServer.window_get_mode()
	return fullscreen or mode == DisplayServer.WINDOW_MODE_FULLSCREEN or mode == DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN

func set_fullscreen(enabled: bool) -> void:
	fullscreen = enabled
	apply_window_mode()
	save_settings()

func toggle_fullscreen() -> void:
	set_fullscreen(not is_fullscreen())

func sync_background_bridges(enemy_color: String = "blue", allow_rl_host: bool = true) -> void:
	var project_dir := ProjectSettings.globalize_path("res://").rstrip("/")

	# 1. Manage RL Sentry Python Bridge
	if enable_rl_bridge and allow_rl_host:
		if rl_pid <= 0 or not OS.is_process_running(rl_pid):
			var rl_script := project_dir + "/bridges/rl_sentry_bridge.py"
			if FileAccess.file_exists(rl_script):
				rl_pid = OS.create_process(rl_python_bin, [rl_script], false)
	else:
		stop_rl_bridge()

	# 2. Manage Local Auto-Aim (SZU ONNX + Optimized PnP + 11D EKF)
	if enable_auto_aim:
		if aim_pid > 0 and last_aim_enemy != enemy_color:
			stop_aim_bridge()
		if aim_pid <= 0 or not OS.is_process_running(aim_pid):
			if FileAccess.file_exists(aim_script_path):
				last_aim_enemy = enemy_color
				aim_pid = OS.create_process(aim_python_bin, [aim_script_path, "--enemy", enemy_color], false)
	else:
		stop_aim_bridge()

func stop_rl_bridge() -> void:
	if rl_pid > 0:
		if OS.is_process_running(rl_pid):
			OS.kill(rl_pid)
		rl_pid = -1

func stop_aim_bridge() -> void:
	if aim_pid > 0:
		if OS.is_process_running(aim_pid):
			OS.kill(aim_pid)
		aim_pid = -1

func stop_all_bridges() -> void:
	stop_rl_bridge()
	stop_aim_bridge()

func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST or what == NOTIFICATION_PREDELETE:
		stop_all_bridges()

func _exit_tree() -> void:
	stop_all_bridges()
