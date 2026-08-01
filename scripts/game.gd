extends Node2D

const VIEW_SIZE := Vector2(540.0, 960.0)
const HUD_HEIGHT := 82.0
const BRICK_TOP := 96.0
const BRICK_BOTTOM := 446.0
const BRICK_COLS := 44
const BRICK_ROWS := 28
const BRICK_GAP := 1.5
const SIDE_MARGIN := 6.0
const BALL_RADIUS := 6.0
const BALL_SPEED := 455.0
const BALL_CAP := 40
const PADDLE_Y := 858.0
const PADDLE_HEIGHT := 18.0
const PADDLE_WIDTH := 126.0
const ROUND_TIME := 150.0
const FIXED_STEP := 1.0 / 120.0

const BG := Color("0b1024")
const PANEL := Color("111a35")
const GREEN := Color("20d53a")
const GREEN_HIT := Color("78ff7c")
const WHITE := Color("f5f7ff")
const MUTED := Color("8590ad")
const ORANGE := Color("ff9c2a")
const BLUE := Color("278cff")
const RED := Color("ff496f")
const GOLD := Color("ffd55a")

enum GameState { READY, PLAYING, PAUSED, WIN, FAIL }
enum BallKind { NORMAL, ORANGE_X2, BLUE_X4 }

class BallData:
	extends RefCounted
	var position := Vector2.ZERO
	var velocity := Vector2.ZERO
	var kind := BallKind.NORMAL
	var trail: Array[Vector2] = []
	var trail_clock := 0.0
	var alive := true
	var paddle_lock := 0.0

class BurstData:
	extends RefCounted
	var position := Vector2.ZERO
	var color := Color.WHITE
	var life := 0.0
	var max_life := 0.35
	var size := 5.0

var state := GameState.READY
var state_before_pause := GameState.PLAYING
var balls: Array[BallData] = []
var bursts: Array[BurstData] = []
var bricks := PackedByteArray()
var brick_flash := PackedFloat32Array()
var remaining_bricks := 0
var time_left := ROUND_TIME
var score := 0
var combo := 0
var combo_clock := 0.0
var max_ball_count := 1
var paddle_x := VIEW_SIZE.x * 0.5
var paddle_target_x := VIEW_SIZE.x * 0.5
var aim_x := VIEW_SIZE.x * 0.67
var pointer_down := false
var accumulator := 0.0
var rng := RandomNumberGenerator.new()
var level_number := 1
var special_spawn_counter := 0
var message_text := ""
var message_life := 0.0

var cell_width: float:
	get: return (VIEW_SIZE.x - SIDE_MARGIN * 2.0) / float(BRICK_COLS)

var cell_height: float:
	get: return (BRICK_BOTTOM - BRICK_TOP) / float(BRICK_ROWS)


func _ready() -> void:
	rng.randomize()
	get_viewport().set_embedding_subwindows(false)
	start_level(1)
	queue_redraw()


func start_level(number: int) -> void:
	level_number = number
	state = GameState.READY
	time_left = maxf(90.0, ROUND_TIME - float(number - 1) * 4.0)
	score = 0
	combo = 0
	combo_clock = 0.0
	paddle_x = VIEW_SIZE.x * 0.5
	paddle_target_x = paddle_x
	aim_x = VIEW_SIZE.x * 0.68
	balls.clear()
	bursts.clear()
	special_spawn_counter = 0
	build_brick_map(number)
	spawn_ball(Vector2(paddle_x, PADDLE_Y - 22.0), Vector2.ZERO, BallKind.NORMAL)
	max_ball_count = 1
	show_message("拖动选择方向，松开发射", 2.4)
	queue_redraw()


func build_brick_map(number: int) -> void:
	bricks.resize(BRICK_COLS * BRICK_ROWS)
	brick_flash.resize(BRICK_COLS * BRICK_ROWS)
	remaining_bricks = 0
	for row in range(BRICK_ROWS):
		for col in range(BRICK_COLS):
			var filled := true
			# Pre-carved doorway motif from the reference video.
			if col >= 9 and col <= 11 and row >= 4:
				filled = false
			if col >= 33 and col <= 35 and row >= 4 and row <= 25:
				filled = false
			if row >= 4 and row <= 6 and col >= 11 and col <= 35:
				filled = false
			if row >= 25 and row <= 27 and col >= 29 and col <= 35:
				filled = false
			# Small arrow-like cutout near the upper-left.
			if row >= 2 and row <= 5 and col >= 4 and col <= 8:
				if abs(col - 6) + abs(row - 3) <= 3:
					filled = false
			# Later levels add a few slim channels without making the board sparse.
			if number > 1 and row > 8 and ((col + number * 3) % 17 == 0):
				if row < 20:
					filled = false
			var index := brick_index(col, row)
			bricks[index] = 1 if filled else 0
			brick_flash[index] = 0.0
			if filled:
				remaining_bricks += 1


func _process(delta: float) -> void:
	if state == GameState.PLAYING:
		time_left = maxf(0.0, time_left - delta)
		if time_left <= 0.0:
			finish_game(false, "时间到")
	if combo_clock > 0.0:
		combo_clock -= delta
		if combo_clock <= 0.0:
			combo = 0
	if message_life > 0.0:
		message_life -= delta
	for i in range(brick_flash.size()):
		if brick_flash[i] > 0.0:
			brick_flash[i] = maxf(0.0, brick_flash[i] - delta * 5.0)
	update_bursts(delta)
	update_paddle(delta)
	queue_redraw()


func _physics_process(delta: float) -> void:
	if state != GameState.PLAYING:
		return
	accumulator = minf(accumulator + delta, 0.1)
	while accumulator >= FIXED_STEP:
		physics_tick(FIXED_STEP)
		accumulator -= FIXED_STEP


func physics_tick(delta: float) -> void:
	for ball in balls:
		if not ball.alive:
			continue
		ball.paddle_lock = maxf(0.0, ball.paddle_lock - delta)
		ball.trail_clock += delta
		if ball.trail_clock >= 0.045:
			ball.trail_clock = 0.0
			ball.trail.push_front(ball.position)
			if ball.trail.size() > 13:
				ball.trail.pop_back()
		move_ball(ball, delta)
	balls = balls.filter(func(item: BallData) -> bool: return item.alive)
	max_ball_count = maxi(max_ball_count, balls.size())
	if balls.is_empty() and state == GameState.PLAYING:
		finish_game(false, "小球全部掉落")


func move_ball(ball: BallData, delta: float) -> void:
	var previous := ball.position
	ball.position += ball.velocity * delta
	if ball.position.x - BALL_RADIUS < 0.0:
		ball.position.x = BALL_RADIUS
		ball.velocity.x = absf(ball.velocity.x)
		spawn_burst(ball.position, ball_color(ball.kind), 2.5, 0.16)
	elif ball.position.x + BALL_RADIUS > VIEW_SIZE.x:
		ball.position.x = VIEW_SIZE.x - BALL_RADIUS
		ball.velocity.x = -absf(ball.velocity.x)
		spawn_burst(ball.position, ball_color(ball.kind), 2.5, 0.16)
	if ball.position.y - BALL_RADIUS < HUD_HEIGHT:
		ball.position.y = HUD_HEIGHT + BALL_RADIUS
		ball.velocity.y = absf(ball.velocity.y)
		spawn_burst(ball.position, ball_color(ball.kind), 2.5, 0.16)
	resolve_brick_collision(ball, previous)
	resolve_paddle_collision(ball, previous)
	if ball.position.y - BALL_RADIUS > VIEW_SIZE.y:
		ball.alive = false


func resolve_brick_collision(ball: BallData, previous: Vector2) -> void:
	if ball.position.y < BRICK_TOP - BALL_RADIUS or ball.position.y > BRICK_BOTTOM + BALL_RADIUS:
		return
	var col := clampi(int((ball.position.x - SIDE_MARGIN) / cell_width), 0, BRICK_COLS - 1)
	var row := clampi(int((ball.position.y - BRICK_TOP) / cell_height), 0, BRICK_ROWS - 1)
	var hit_col := -1
	var hit_row := -1
	for row_offset in range(-1, 2):
		for col_offset in range(-1, 2):
			var test_col := col + col_offset
			var test_row := row + row_offset
			if test_col < 0 or test_col >= BRICK_COLS or test_row < 0 or test_row >= BRICK_ROWS:
				continue
			if bricks[brick_index(test_col, test_row)] == 0:
				continue
			var rect := brick_rect(test_col, test_row).grow(BALL_RADIUS * 0.7)
			if rect.has_point(ball.position):
				hit_col = test_col
				hit_row = test_row
				break
		if hit_col >= 0:
			break
	if hit_col < 0:
		return
	var hit_rect := brick_rect(hit_col, hit_row)
	var was_outside_x := previous.x <= hit_rect.position.x or previous.x >= hit_rect.end.x
	var was_outside_y := previous.y <= hit_rect.position.y or previous.y >= hit_rect.end.y
	if was_outside_y and not was_outside_x:
		ball.velocity.y *= -1.0
	elif was_outside_x and not was_outside_y:
		ball.velocity.x *= -1.0
	else:
		var center_delta := ball.position - hit_rect.get_center()
		if absf(center_delta.x / hit_rect.size.x) > absf(center_delta.y / hit_rect.size.y):
			ball.velocity.x *= -1.0
		else:
			ball.velocity.y *= -1.0
	ball.position = previous
	destroy_brick_cluster(hit_col, hit_row, ball.kind)
	ensure_playable_velocity(ball)


func resolve_paddle_collision(ball: BallData, previous: Vector2) -> void:
	if ball.velocity.y <= 0.0 or ball.paddle_lock > 0.0:
		return
	var paddle := get_paddle_rect()
	var crossed_top := previous.y + BALL_RADIUS <= paddle.position.y and ball.position.y + BALL_RADIUS >= paddle.position.y
	var inside_x := ball.position.x >= paddle.position.x - BALL_RADIUS and ball.position.x <= paddle.end.x + BALL_RADIUS
	if not crossed_top or not inside_x:
		return
	ball.position.y = paddle.position.y - BALL_RADIUS - 0.5
	var offset := clampf((ball.position.x - paddle.get_center().x) / (paddle.size.x * 0.5), -1.0, 1.0)
	var angle := deg_to_rad(offset * 67.0)
	ball.velocity = Vector2(sin(angle), -cos(angle)) * current_ball_speed()
	ball.paddle_lock = 0.12
	spawn_burst(Vector2(ball.position.x, paddle.position.y), ball_color(ball.kind), 6.0, 0.25)
	if ball.kind == BallKind.ORANGE_X2:
		trigger_special_ball(ball, 2)
	elif ball.kind == BallKind.BLUE_X4:
		trigger_special_ball(ball, 4)


func destroy_brick_cluster(col: int, row: int, source_kind: int) -> void:
	var cells: Array[Vector2i] = [Vector2i(col, row)]
	# A tiny cross-shaped erosion keeps the dense pixel wall beatable in one round.
	if combo >= 12 or balls.size() >= 8:
		cells.append(Vector2i(col - 1, row))
		cells.append(Vector2i(col + 1, row))
		cells.append(Vector2i(col, row - 1))
		cells.append(Vector2i(col, row + 1))
	var destroyed := 0
	for cell in cells:
		if cell.x < 0 or cell.x >= BRICK_COLS or cell.y < 0 or cell.y >= BRICK_ROWS:
			continue
		var index := brick_index(cell.x, cell.y)
		if bricks[index] == 0:
			continue
		bricks[index] = 0
		brick_flash[index] = 1.0
		remaining_bricks -= 1
		destroyed += 1
		spawn_burst(brick_rect(cell.x, cell.y).get_center(), GREEN_HIT, 4.0, 0.28)
	if destroyed == 0:
		return
	combo += destroyed
	combo_clock = 1.0
	var multiplier := mini(5, 1 + combo / 10)
	score += destroyed * 10 * multiplier
	special_spawn_counter += destroyed
	maybe_spawn_special(Vector2(
		SIDE_MARGIN + (float(col) + 0.5) * cell_width,
		BRICK_TOP + (float(row) + 0.5) * cell_height
	), source_kind)
	if remaining_bricks <= 0:
		finish_game(true, "清除完成")


func maybe_spawn_special(position: Vector2, source_kind: int) -> void:
	if source_kind != BallKind.NORMAL:
		return
	var kind := -1
	# Guaranteed early drop makes the prototype demonstrate its signature mechanic.
	if special_spawn_counter >= 18 and count_special_balls() == 0:
		kind = BallKind.ORANGE_X2
		special_spawn_counter = 0
	elif rng.randf() < 0.012:
		kind = BallKind.BLUE_X4
	elif rng.randf() < 0.028:
		kind = BallKind.ORANGE_X2
	if kind < 0 or balls.size() >= BALL_CAP:
		return
	var horizontal := rng.randf_range(-0.45, 0.45)
	var velocity := Vector2(horizontal, 1.0).normalized() * current_ball_speed() * 0.88
	spawn_ball(position, velocity, kind)
	show_message("蓝色 ×4" if kind == BallKind.BLUE_X4 else "橙色 ×2", 1.1)


func trigger_special_ball(ball: BallData, amount: int) -> void:
	var origin := ball.position
	ball.kind = BallKind.NORMAL
	var available := BALL_CAP - balls.size()
	var to_spawn := mini(amount - 1, available)
	for i in range(to_spawn):
		var spread_index := float(i) - float(to_spawn - 1) * 0.5
		var angle := deg_to_rad(spread_index * 13.0)
		var direction := ball.velocity.normalized().rotated(angle)
		spawn_ball(origin + direction * 2.0, direction * current_ball_speed(), BallKind.NORMAL)
	show_message("×%d 多球展开!" % amount, 1.0)
	spawn_burst(origin, ORANGE if amount == 2 else BLUE, 18.0, 0.45)


func spawn_ball(position: Vector2, velocity: Vector2, kind: int) -> BallData:
	var ball := BallData.new()
	ball.position = position
	ball.velocity = velocity
	ball.kind = kind
	balls.append(ball)
	return ball


func count_special_balls() -> int:
	var count := 0
	for ball in balls:
		if ball.kind != BallKind.NORMAL:
			count += 1
	return count


func launch_ready_ball() -> void:
	if state != GameState.READY or balls.is_empty():
		return
	var origin := Vector2(paddle_x, PADDLE_Y - 22.0)
	var target := Vector2(aim_x, BRICK_BOTTOM + 10.0)
	var direction := (target - origin).normalized()
	if direction.y > -0.35:
		direction.y = -0.35
		direction = direction.normalized()
	balls[0].position = origin
	balls[0].velocity = direction * current_ball_speed()
	state = GameState.PLAYING
	accumulator = 0.0
	show_message("接住特殊球，制造更多小球", 2.2)


func current_ball_speed() -> float:
	return BALL_SPEED + float(level_number - 1) * 14.0


func ensure_playable_velocity(ball: BallData) -> void:
	var speed := maxf(ball.velocity.length(), current_ball_speed() * 0.8)
	var direction := ball.velocity.normalized()
	if absf(direction.y) < 0.22:
		direction.y = 0.22 * signf(direction.y if direction.y != 0.0 else -1.0)
		direction = direction.normalized()
	ball.velocity = direction * speed


func update_paddle(delta: float) -> void:
	var key_axis := Input.get_axis("move_left", "move_right")
	if absf(key_axis) > 0.01:
		paddle_target_x += key_axis * 390.0 * delta
	var half_width := PADDLE_WIDTH * 0.5
	paddle_target_x = clampf(paddle_target_x, half_width + 4.0, VIEW_SIZE.x - half_width - 4.0)
	paddle_x = lerpf(paddle_x, paddle_target_x, 1.0 - exp(-delta * 18.0))
	if state == GameState.READY and not balls.is_empty():
		balls[0].position = Vector2(paddle_x, PADDLE_Y - 22.0)


func update_bursts(delta: float) -> void:
	for burst in bursts:
		burst.life -= delta
	bursts = bursts.filter(func(item: BurstData) -> bool: return item.life > 0.0)


func spawn_burst(position: Vector2, color: Color, size: float, lifetime: float) -> void:
	var burst := BurstData.new()
	burst.position = position
	burst.color = color
	burst.life = lifetime
	burst.max_life = lifetime
	burst.size = size
	bursts.append(burst)


func finish_game(won: bool, reason: String) -> void:
	if state == GameState.WIN or state == GameState.FAIL:
		return
	state = GameState.WIN if won else GameState.FAIL
	if won:
		score += int(time_left) * 50
	show_message(reason, 3.0)


func show_message(text: String, lifetime: float) -> void:
	message_text = text
	message_life = lifetime


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_SPACE:
			if state == GameState.READY:
				launch_ready_ball()
			elif state == GameState.PLAYING or state == GameState.PAUSED:
				toggle_pause()
		elif event.keycode == KEY_P or event.keycode == KEY_ESCAPE:
			toggle_pause()
		elif event.keycode == KEY_R:
			start_level(level_number)
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		handle_pointer(event.position, event.pressed)
	elif event is InputEventMouseMotion:
		handle_pointer_move(event.position)
	elif event is InputEventScreenTouch:
		handle_pointer(event.position, event.pressed)
	elif event is InputEventScreenDrag:
		handle_pointer_move(event.position)


func handle_pointer(position: Vector2, pressed: bool) -> void:
	if pressed:
		if pause_button_rect().has_point(position) and (state == GameState.PLAYING or state == GameState.PAUSED):
			toggle_pause()
			return
		if state == GameState.WIN or state == GameState.FAIL:
			if primary_button_rect().has_point(position):
				start_level(level_number + 1 if state == GameState.WIN else level_number)
			elif secondary_button_rect().has_point(position):
				start_level(level_number)
			return
		if state == GameState.PAUSED:
			if primary_button_rect().has_point(position):
				toggle_pause()
			elif secondary_button_rect().has_point(position):
				start_level(level_number)
			return
		pointer_down = true
		handle_pointer_move(position)
	else:
		if pointer_down and state == GameState.READY:
			launch_ready_ball()
		pointer_down = false


func handle_pointer_move(position: Vector2) -> void:
	if state == GameState.READY:
		aim_x = clampf(position.x, 30.0, VIEW_SIZE.x - 30.0)
		paddle_target_x = clampf(position.x, PADDLE_WIDTH * 0.5, VIEW_SIZE.x - PADDLE_WIDTH * 0.5)
	elif state == GameState.PLAYING and (pointer_down or position.y > BRICK_BOTTOM):
		paddle_target_x = position.x


func toggle_pause() -> void:
	if state == GameState.PLAYING:
		state_before_pause = state
		state = GameState.PAUSED
	elif state == GameState.PAUSED:
		state = state_before_pause


func brick_index(col: int, row: int) -> int:
	return row * BRICK_COLS + col


func brick_rect(col: int, row: int) -> Rect2:
	return Rect2(
		SIDE_MARGIN + float(col) * cell_width + BRICK_GAP * 0.5,
		BRICK_TOP + float(row) * cell_height + BRICK_GAP * 0.5,
		cell_width - BRICK_GAP,
		cell_height - BRICK_GAP
	)


func get_paddle_rect() -> Rect2:
	return Rect2(paddle_x - PADDLE_WIDTH * 0.5, PADDLE_Y, PADDLE_WIDTH, PADDLE_HEIGHT)


func pause_button_rect() -> Rect2:
	return Rect2(VIEW_SIZE.x - 56.0, 18.0, 38.0, 38.0)


func primary_button_rect() -> Rect2:
	return Rect2(120.0, 580.0, 300.0, 58.0)


func secondary_button_rect() -> Rect2:
	return Rect2(120.0, 654.0, 300.0, 52.0)


func ball_color(kind: int) -> Color:
	if kind == BallKind.ORANGE_X2:
		return ORANGE
	if kind == BallKind.BLUE_X4:
		return BLUE
	return WHITE


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, VIEW_SIZE), BG)
	draw_hud()
	draw_bricks()
	draw_special_legend()
	for ball in balls:
		draw_ball(ball)
	draw_paddle()
	for burst in bursts:
		draw_burst(burst)
	if state == GameState.READY:
		draw_aim_guide()
	if message_life > 0.0 and state != GameState.WIN and state != GameState.FAIL:
		draw_centered_text(message_text, Vector2(0.0, 506.0), VIEW_SIZE.x, 20, WHITE)
	if state == GameState.PAUSED:
		draw_overlay("已暂停", "继续游戏", "重新开始")
	elif state == GameState.WIN:
		draw_overlay("关卡完成!", "下一关", "再玩一次")
	elif state == GameState.FAIL:
		draw_overlay("挑战失败", "重新挑战", "重新开始")


func draw_hud() -> void:
	draw_rect(Rect2(0.0, 0.0, VIEW_SIZE.x, HUD_HEIGHT), PANEL)
	draw_string(ThemeDB.fallback_font, Vector2(20.0, 34.0), "关卡 %02d" % level_number, HORIZONTAL_ALIGNMENT_LEFT, -1, 18, WHITE)
	draw_string(ThemeDB.fallback_font, Vector2(20.0, 62.0), "剩余 %d" % remaining_bricks, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, MUTED)
	var timer_color := RED if time_left <= 10.0 and state == GameState.PLAYING else WHITE
	var minutes := int(time_left) / 60
	var seconds := int(time_left) % 60
	draw_centered_text("%02d:%02d" % [minutes, seconds], Vector2(170.0, 20.0), 200.0, 28, timer_color)
	draw_string(ThemeDB.fallback_font, Vector2(382.0, 35.0), "%06d" % score, HORIZONTAL_ALIGNMENT_RIGHT, 90.0, 17, GOLD)
	var pause_rect := pause_button_rect()
	draw_rounded_rect(pause_rect, Color("1d294b"), 10.0)
	draw_rect(Rect2(pause_rect.position + Vector2(12.0, 10.0), Vector2(4.0, 18.0)), WHITE)
	draw_rect(Rect2(pause_rect.position + Vector2(22.0, 10.0), Vector2(4.0, 18.0)), WHITE)


func draw_bricks() -> void:
	for row in range(BRICK_ROWS):
		for col in range(BRICK_COLS):
			var index := brick_index(col, row)
			if bricks[index] == 0:
				continue
			var color := GREEN.lerp(GREEN_HIT, brick_flash[index])
			draw_rect(brick_rect(col, row), color)
	draw_line(Vector2(0.0, BRICK_BOTTOM + 1.0), Vector2(VIEW_SIZE.x, BRICK_BOTTOM + 1.0), Color(GREEN, 0.16), 1.0)


func draw_special_legend() -> void:
	draw_circle(Vector2(25.0, 596.0), 15.0, ORANGE)
	draw_circle(Vector2(20.0, 591.0), 3.0, WHITE)
	draw_circle(Vector2(30.0, 601.0), 3.0, WHITE)
	draw_string(ThemeDB.fallback_font, Vector2(10.0, 630.0), "×2", HORIZONTAL_ALIGNMENT_LEFT, -1, 18, WHITE)
	draw_circle(Vector2(25.0, 670.0), 15.0, BLUE)
	for offset in [Vector2(-6.0, 2.0), Vector2(0.0, -5.0), Vector2(6.0, 2.0)]:
		draw_circle(Vector2(25.0, 670.0) + offset, 2.5, WHITE)
	draw_string(ThemeDB.fallback_font, Vector2(10.0, 704.0), "×4", HORIZONTAL_ALIGNMENT_LEFT, -1, 18, WHITE)


func draw_ball(ball: BallData) -> void:
	var color := ball_color(ball.kind)
	for i in range(ball.trail.size() - 1, -1, -1):
		var alpha := (1.0 - float(i) / float(maxi(1, ball.trail.size()))) * 0.42
		draw_circle(ball.trail[i], maxf(1.5, BALL_RADIUS - float(i) * 0.3), Color(color, alpha))
	draw_circle(ball.position, BALL_RADIUS + 2.0, Color(color, 0.18))
	draw_circle(ball.position, BALL_RADIUS, color)
	draw_circle(ball.position + Vector2(-2.0, -2.0), 1.7, Color.WHITE)
	if ball.kind != BallKind.NORMAL:
		var label := "2" if ball.kind == BallKind.ORANGE_X2 else "4"
		draw_centered_text(label, ball.position + Vector2(-BALL_RADIUS, 4.0), BALL_RADIUS * 2.0, 9, BG)


func draw_paddle() -> void:
	var rect := get_paddle_rect()
	draw_rounded_rect(rect.grow(4.0), Color(WHITE, 0.12), 12.0)
	draw_rounded_rect(rect, WHITE, 9.0)


func draw_aim_guide() -> void:
	if balls.is_empty():
		return
	var origin := balls[0].position
	var target := Vector2(aim_x, BRICK_BOTTOM + 10.0)
	var direction := (target - origin).normalized()
	if direction.y > -0.35:
		direction.y = -0.35
		direction = direction.normalized()
	for i in range(1, 19):
		var point := origin + direction * float(i) * 20.0
		if point.y < BRICK_BOTTOM:
			break
		draw_circle(point, 2.4, Color(WHITE, 0.72 - float(i) * 0.022))


func draw_burst(burst: BurstData) -> void:
	var progress := 1.0 - burst.life / burst.max_life
	var alpha := 1.0 - progress
	for i in range(6):
		var angle := TAU * float(i) / 6.0
		var point := burst.position + Vector2.from_angle(angle) * burst.size * progress
		draw_circle(point, maxf(1.0, 2.8 * alpha), Color(burst.color, alpha))


func draw_overlay(title: String, primary: String, secondary: String) -> void:
	draw_rect(Rect2(Vector2.ZERO, VIEW_SIZE), Color(0.01, 0.02, 0.07, 0.78))
	draw_rounded_rect(Rect2(62.0, 445.0, 416.0, 315.0), PANEL, 24.0)
	draw_centered_text(title, Vector2(80.0, 495.0), 380.0, 36, WHITE)
	var detail := "得分 %d  ·  最大球数 %d" % [score, max_ball_count]
	if state == GameState.PAUSED:
		detail = "计时和物理已冻结"
	draw_centered_text(detail, Vector2(80.0, 540.0), 380.0, 17, MUTED)
	draw_rounded_rect(primary_button_rect(), GREEN, 16.0)
	draw_centered_text(primary, primary_button_rect().position + Vector2(0.0, 37.0), primary_button_rect().size.x, 21, BG)
	draw_rounded_rect(secondary_button_rect(), Color("263353"), 14.0)
	draw_centered_text(secondary, secondary_button_rect().position + Vector2(0.0, 33.0), secondary_button_rect().size.x, 18, WHITE)


func draw_rounded_rect(rect: Rect2, color: Color, radius: float) -> void:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.corner_radius_top_left = int(radius)
	style.corner_radius_top_right = int(radius)
	style.corner_radius_bottom_left = int(radius)
	style.corner_radius_bottom_right = int(radius)
	draw_style_box(style, rect)


func draw_centered_text(text: String, position: Vector2, width: float, size: int, color: Color) -> void:
	draw_string(ThemeDB.fallback_font, position, text, HORIZONTAL_ALIGNMENT_CENTER, width, size, color)
