extends "res://scripts/main.gd"
## Start this scene twice on one machine, first with -- --host, then -- --guest.
## Verifies room state, a live snapshot from the server, and reseating after a match.
const PORT := 19843
var failures := 0

func _capture_mouse_deferred() -> void:
	pass

func expect(ok: bool, caption: String) -> void:
	if not ok:
		failures += 1
		push_error(caption)

func wait_until(predicate: Callable, caption: String) -> bool:
	var deadline := Time.get_ticks_msec() + 13000
	while not predicate.call():
		if Time.get_ticks_msec() >= deadline:
			expect(false, caption)
			return false
		await get_tree().process_frame
	return true

func _ready() -> void:
	AppSettings.enable_rl_bridge = false
	AppSettings.enable_auto_aim = false
	# Both peers run on one computer. Give the unused local camera listener
	# an ephemeral port so the two clients can share a loopback interface.
	child_entered_tree.connect(_test_port)
	super()
	child_entered_tree.disconnect(_test_port)
	set_process_input(false)
	menu.navigate(menu.LAN)
	if OS.get_cmdline_user_args().has("--host"):
		await _server()
	elif OS.get_cmdline_user_args().has("--guest"):
		await _guest()
	else:
		expect(false, "Run with -- --host or -- --guest")
	NetworkManager.shutdown()
	print("LAN loopback ", OS.get_cmdline_user_args(), " failures=", failures)
	get_tree().quit(1 if failures else 0)

func _test_port(child: Node) -> void:
	if child.name == "AimBridge":
		child.listen_port = 0

func _server() -> void:
	var err := NetworkManager.host_open_room("red", "leg_infantry", PORT)
	if err != OK:
		expect(false, "Opening test port")
		return
	menu.show_room(true)
	menu.board._chassis_tabs.pick.buttons[1].pressed.emit()
	menu.board.edit_lineup(true)
	menu.board._slots["blue:hero"].pressed.emit()
	menu.board.edit_lineup(false)
	print("Waiting for guest")
	if not await wait_until(func(): return NetworkManager.is_seat_taken("blue", "hero") != 0, "Guest selecting hero"):
		return
	expect(menu.board._slots["blue:hero"].disabled, "Occupied hero is locked")
	menu.board.launch()
	expect(MatchRules.robots.size() == 7, "Wrong roster size")
	expect(controlled_robot.archetype == "three_tunnel", "Wrong host chassis")
	expect(MatchRules.robots.blue_hero.control_mode == "remote", "Hero owner")
	await get_tree().create_timer(1.25).timeout
	_on_return_to_room()
	if not await wait_until(func(): return NetworkManager.is_seat_taken("blue", "tunnel_sentry") != 0, "Guest reseating"):
		return
	await wait_until(func(): return NetworkManager.room_members.size() == 1, "Guest disconnect")
	expect(not menu.board._slots["blue:hero"].disabled, "Vacated hero remains locked")

func _guest() -> void:
	ip_edit.text = "127.0.0.1"
	if NetworkManager.join_lan(ip_edit.text, PORT) != OK:
		expect(false, "Starting guest")
		return
	if not await wait_until(func(): return not NetworkManager.local_member().is_empty(), "Guest joining room"):
		return
	expect(menu.page == menu.ROOM and menu.board._side == "blue", "Wrong team preview")
	expect(menu.board._start.disabled and menu.board._cards[0].selected, "Guest start or selection")
	menu.board.choose_team("red")
	expect(menu.board._cards[0].disabled, "Host seat should be locked")
	menu.board.choose_team("blue")
	menu.board.choose(3)
	if not await wait_until(func(): return is_instance_valid(controlled_robot), "Receiving match snapshot"):
		return
	expect(controlled_robot == MatchRules.robots.get("blue_hero"), "Guest control")
	expect(controlled_robot.archetype == "hero" and MatchRules.robots.size() == 7, "Hero and AI roster")
	expect(MatchRules.robots.red_leg_1.archetype == "three_tunnel", "Replicated host chassis")
	if not await wait_until(func(): return lobby_layer.visible, "Return to room"):
		return
	expect(menu.board._cards[3].selected and MatchRules.robots.is_empty(), "Stale match after return")
	menu.board.choose(2)
	await wait_until(func(): return NetworkManager.local_member().get("role") == "tunnel_sentry", "Guest switch to sentry")
	menu.back()
	expect(menu.page == menu.LAN, "Leaving room")
