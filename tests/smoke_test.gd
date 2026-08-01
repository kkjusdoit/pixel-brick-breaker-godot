extends SceneTree


func _init() -> void:
	var packed_scene: PackedScene = load("res://main.tscn")
	var game = packed_scene.instantiate()
	root.add_child(game)
	await process_frame
	var initial_bricks: int = game.remaining_bricks
	game.launch_ready_ball()
	# Autoplay long enough to exercise wall, brick, paddle, trail and multi-ball code.
	for _tick in range(120 * 24):
		var target_x: float = game.paddle_target_x
		var lowest_y := -1.0
		for ball in game.balls:
			if ball.velocity.y > 0.0 and ball.position.y > lowest_y:
				lowest_y = ball.position.y
				target_x = ball.position.x
		game.paddle_x = target_x
		game.paddle_target_x = target_x
		game.physics_tick(1.0 / 120.0)
		if game.state != game.GameState.PLAYING:
			break
	assert(game.remaining_bricks < initial_bricks, "The ball should destroy at least one brick")
	assert(game.balls.size() <= game.BALL_CAP, "Ball cap must never be exceeded")
	# Force one orange pickup to verify paddle-triggered splitting deterministically.
	var before_special: int = game.balls.size()
	var special = game.spawn_ball(
		Vector2(game.paddle_x, game.PADDLE_Y - 30.0),
		Vector2(0.0, game.current_ball_speed()),
		game.BallKind.ORANGE_X2
	)
	for _tick in range(30):
		game.move_ball(special, 1.0 / 120.0)
		if special.kind == game.BallKind.NORMAL:
			break
	assert(special.kind == game.BallKind.NORMAL, "Orange ball should trigger on paddle")
	assert(game.balls.size() >= before_special + 2, "Orange pickup should add a normal ball")
	print("SMOKE_TEST_PASS bricks=%d/%d balls=%d state=%d" % [game.remaining_bricks, initial_bricks, game.balls.size(), game.state])
	quit()
