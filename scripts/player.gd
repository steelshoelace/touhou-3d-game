extends RigidBody3D

# =========================
# JSON-TUNED CONTROLLER
# =========================

# 1) Built-in defaults (used as fallbacks)
const DEFAULTS := {
	"name": "Default",

	# Forces / speeds
	"ground_force": 1500.0,
	"flight_force": 4300.0,
	"max_speed_ground": 6.0,
	"max_speed_flight": 9.0,

	# Camera (SpringArm lag + sway)
	"pitch_speed": 1.5,
	"pitch_min_deg": -80.0,
	"pitch_max_deg": 80.0,
	"cam_lag_speed": 6.0,
	"cam_max_offset": 1.5,
	"cam_vel_to_offset": 0.05,
	"cam_yaw_to_offset": 0.25,

	# Turning
	"fixed_turn_speed": 1.0,

	# Flight / jump / takeoff
	"boost_impulse": [0.0, 10.0, 0.0],
	"vertical_thrust": 1000.0,
	"boost_window": 0.25,
	"takeoff_airborne_grace": 0.15,

	# Gravity & damping
	"normal_gravity_scale": 1.0,
	"fall_gravity_multiplier": 2.2,
	"fly_gravity_scale": 0.15,
	"ground_linear_damp": 2.0,
	"air_linear_damp": 0.6,
	"fall_linear_damp": 0.3,

	# Grounding hysteresis
	"ground_grace_time": 0.12,

	# Momentum drag
	"boost_planar_drag": 4.5,
	"normal_planar_drag": 8.0,

	# QuickBoost
	"quickboost_speed": 45.0,
	"quickboost_duration": 0.35,
	"quickboost_cooldown": 0.6,
	"quickboost_side_drift": 0.25,

	# QuickTurn
	"quickturn_threshold": 0.7,
	"quickturn_turn_scale": 0.5,
	"quickturn_min_angle_deg": 100.0,
	"quickturn_max_angle_deg": 150.0,
	"quickturn_decay_rate": 8.0,
	"quickturn_back_kick": 40.0,
	"quickturn_yaw_agility": 1.0,
	"quickturn_hook_angle": 35.0,

	# Energy system
	"energy_max": 100.0,
	"energy_regen_rate": 20.0,          # per second
	"energy_regen_debuff": 5.0,         # when grounded + holding flight
	"energy_flight_cost": 15.0,         # per second, only airborne
	"energy_quickboost_cost": 25.0,     # per boost/turn
	"energy_redline_threshold": 20.0,   # how much energy must be regained before flight is allowed again

	# Animation blending
	"avg_ratio_ground": 0.60,
	"avg_ratio_flight": 0.60,
	"anim_top_boost": 1.25
}

# Energy
var energy: float = 0.0
var _redline := false

# 2) The active tune (defaults deep-merged with JSON)
var tune: Dictionary = DEFAULTS.duplicate(true)

# -----------------
# State variables
# -----------------
var cam_yaw := 0.0
var cam_pitch := 0.0

var _last_quickboost_time := -1.0
var _quickboost_active_until := 0.0
var _quickboost_direction := Vector3.ZERO

var _qt_end_time := 0.0
var _qt_omega := 0.0
var _qt_omega_peak := 0.0
var _qt_dir := 0.0

var _last_fly_press_time := -1.0
var _flight_armed_until := 0.0

var _quickturn_blend := 0.0
var _last_boost_like_motion := 0.0

var _ground_timer := 0.0

# Camera offset state (for SpringArm3D)
var _cam_base_local := Vector3.ZERO
var _cam_offset := Vector3.ZERO

# -----------------
# Node refs
# -----------------
@onready var pivot: Node3D = $Pivot
@onready var pitch: SpringArm3D = $Pivot/Pitch
@onready var cam: Camera3D = $Pivot/Pitch/Camera3D
@onready var anchor: Node3D = $Anchor
@onready var anim_tree: AnimationTree = $TACReimu/AnimationTree
@onready var ground_ray: RayCast3D = $GroundRay
@onready var energy_bar: ProgressBar = $CanvasLayer/Control/ProgressBar
@onready var tracker: Node3D = $Anchor/TargetTracker
@onready var player: RigidBody3D = $"."
@onready var LA: Node3D = $LA
@onready var RA: Node3D = $RA
@onready var RO: Node3D = $RO
@onready var LO: Node3D = $LO
@onready var projectile_pool = $ProjectilePool

# =========================
# The Stuff
# =========================
func _ready() -> void:
	load_tune("res://tunes/characters/reimu.json")
	anim_tree.active = true
	ground_ray.enabled = true
	_cam_base_local = pitch.position
	_cam_offset = Vector3.ZERO
	energy = F("energy_max")

func _physics_process(delta: float) -> void:
	var now := Time.get_ticks_msec() * 0.001

	# ========= INPUT ==========
	var move_vec := Vector3(
		Input.get_axis("left", "right"),
		0.0,
		Input.get_axis("forward", "backward")
	)
	var yaw_input := Input.get_axis("look_left", "look_right")
	var pitch_input := Input.get_axis("look_down", "look_up")

	var fly_held := Input.is_action_pressed("fly")
	var fly_pressed := Input.is_action_just_pressed("fly")
	var fly_released := Input.is_action_just_released("fly")

	# Camera pitch clamp
	if absf(pitch_input) > 0.01:
		pitch.rotation.x = clampf(
			pitch.rotation.x - pitch_input * F("pitch_speed") * delta,
			deg_to_rad(F("pitch_min_deg")),
			deg_to_rad(F("pitch_max_deg"))
		)

	var base_offset := Vector3(0, 2, 0)
	var forward := -pitch.global_transform.basis.z
	anchor.global_position = global_position + base_offset + forward * 5.0

	# Ground detection
	var grounded := _update_grounded(delta)

	# Rotate input into world space
	var rotated_input := move_vec.rotated(Vector3.UP, rotation.y)

	# ========= TAKEOFF ==========
	if fly_pressed:
		if grounded and _last_fly_press_time >= 0.0 and (now - _last_fly_press_time) <= F("boost_window"):
			apply_central_impulse(V3("boost_impulse"))
			_flight_armed_until = now + F("takeoff_airborne_grace")
			_last_fly_press_time = -1.0
		else:
			_last_fly_press_time = now
	if fly_released and (now - _last_fly_press_time) > F("boost_window"):
		_last_fly_press_time = -1.0

	# ========= QUICK ACTIONS ==========
	if Input.is_action_just_pressed("quickboost"):
		if now - _last_quickboost_time >= F("quickboost_cooldown"):
			_last_quickboost_time = now
			var quickboost_active := now < _quickboost_active_until
			if not fly_held and absf(yaw_input) >= F("quickturn_threshold") and not quickboost_active and now >= _qt_end_time:
				_start_quickturn(now, yaw_input)
			else:
				_start_quickboost(now, rotated_input)

	# ========= QUICKTURN ==========
	var quickturn_active := now < _qt_end_time
	if quickturn_active:
		_qt_omega *= exp(-F("quickturn_decay_rate") * delta)
		rotation.y += _qt_omega * delta
	else:
		_qt_omega = 0.0
		if absf(yaw_input) > 0.1:
			angular_velocity.y = -yaw_input * F("fixed_turn_speed")
		else:
			angular_velocity.y = move_toward(angular_velocity.y, 0.0, delta * 8.0)

	# ========= QUICKBOOST ==========
	var quickboost_active := now < _quickboost_active_until
	if quickboost_active and not quickturn_active:
		var dir := _quickboost_direction
		var side := Vector3(rotated_input.x, 0.0, rotated_input.z)
		if side.length() > 0.01:
			dir = (dir + side * F("quickboost_side_drift")).normalized()
		linear_velocity.x = dir.x * F("quickboost_speed")
		linear_velocity.z = dir.z * F("quickboost_speed")
		_last_boost_like_motion = 0.25
	else:
		# Normal forces
		var force := F("ground_force")
		if fly_held:
			force = F("flight_force")
		if rotated_input.length() > 0.01 and not quickturn_active:
			apply_central_force(rotated_input.normalized() * force * delta)

		# Drag
		var h := Vector3(linear_velocity.x, 0.0, linear_velocity.z)
		var drag := F("normal_planar_drag")
		if _last_boost_like_motion > 0.0:
			drag = F("boost_planar_drag")
			_last_boost_like_motion = maxf(0.0, _last_boost_like_motion - delta)
		h = h.move_toward(Vector3.ZERO, drag * delta)
		linear_velocity.x = h.x
		linear_velocity.z = h.z

	# ========= SPEED LIMIT ==========
	var cur_max_speed := F("max_speed_ground")
	if fly_held or not grounded:
		cur_max_speed = F("max_speed_flight")
	_soft_limit_planar_speed(cur_max_speed, delta)

	# ========= VERTICAL FORCES + ENERGY ==========
	var flight_thrust_allowed := false
	if fly_held and (not grounded or now <= _flight_armed_until) and not _redline:
		flight_thrust_allowed = true

	# Energy logic
	if fly_held and grounded:
		energy = minf(energy + F("energy_regen_debuff") * delta, F("energy_max"))
	elif flight_thrust_allowed:
		energy = maxf(0.0, energy - F("energy_flight_cost") * delta)
	else:
		energy = minf(energy + F("energy_regen_rate") * delta, F("energy_max"))

	# Redline checks
	if energy <= 0.0:
		_redline = true
	elif _redline and energy >= F("energy_redline_threshold"):
		_redline = false

	# Apply thrust if allowed
	if flight_thrust_allowed and energy > 0.0:
		apply_central_force(Vector3.UP * F("vertical_thrust") * delta)

	# Gravity / damping
	if flight_thrust_allowed:
		gravity_scale = F("fly_gravity_scale")
		linear_damp = F("air_linear_damp")
	else:
		if not grounded:
			if linear_velocity.y < -0.1:
				gravity_scale = F("normal_gravity_scale") * F("fall_gravity_multiplier")
				linear_damp = F("fall_linear_damp")
			else:
				gravity_scale = F("normal_gravity_scale")
				linear_damp = F("air_linear_damp")
		else:
			gravity_scale = F("normal_gravity_scale")
			linear_damp = F("ground_linear_damp")

	# ========= SPRING ARM CAMERA LAG ==========
	var local_vel := global_transform.basis.inverse() * linear_velocity
	var target_offset := Vector3.ZERO
	target_offset.x = clampf(-local_vel.x * F("cam_vel_to_offset") + angular_velocity.y * F("cam_yaw_to_offset"), -F("cam_max_offset"), F("cam_max_offset"))
	target_offset.z = clampf(-local_vel.z * F("cam_vel_to_offset"), -F("cam_max_offset"), F("cam_max_offset"))
	var w := clampf(F("cam_lag_speed") * delta, 0.0, 1.0)
	_cam_offset = _cam_offset.lerp(target_offset, w)
	pitch.position = _cam_base_local + _cam_offset

	# ========= ANIMATION ==========
	_update_animation(fly_held, grounded, delta, quickturn_active, quickboost_active)

func _process(delta: float) -> void:
	if is_instance_valid(energy_bar):
		energy_bar.value = get_energy_ratio() * energy_bar.max_value
	var yaw_input := Input.get_axis("look_left", "look_right")
	var pitch_input := Input.get_axis("look_up", "look_down")
	cam_yaw += -yaw_input * delta * 120.0
	cam_pitch += -pitch_input * delta * 120.0
	cam_pitch = clampf(cam_pitch, -45.0, 45.0)

	if Input.is_action_just_pressed("fire_LA"):
		shoot_left_arm()
	if Input.is_action_just_pressed("fire_RA"):
		shoot_right_arm()
	if Input.is_action_just_pressed("fire_LO"):
		shoot_left_orb()
	if Input.is_action_just_pressed("fire_RO"):
		shoot_right_orb()

# =========================
# Helpers: Tuning & Types
# =========================
func load_tune(path: String) -> void:
	tune = DEFAULTS.duplicate(true)
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		printerr("Failed to load tune: ", path, " (using defaults)")
		return
	var parsed = JSON.parse_string(file.get_as_text())
	if typeof(parsed) == TYPE_DICTIONARY:
		_deep_merge(tune, parsed)

func _deep_merge(base: Dictionary, add: Dictionary) -> void:
	for k in add.keys():
		var v = add[k]
		if base.has(k) and typeof(base[k]) == TYPE_DICTIONARY and typeof(v) == TYPE_DICTIONARY:
			_deep_merge(base[k], v)
		else:
			base[k] = v

func F(name: String) -> float:
	var v = tune.get(name, null)
	match typeof(v):
		TYPE_FLOAT, TYPE_INT:
			return float(v)
		_:
			return float(DEFAULTS.get(name, 0.0))

func V3(name: String) -> Vector3:
	var v = tune.get(name, null)
	if typeof(v) == TYPE_ARRAY and v.size() >= 3:
		return Vector3(float(v[0]), float(v[1]), float(v[2]))
	var d = DEFAULTS.get(name, [0.0, 0.0, 0.0])
	return Vector3(float(d[0]), float(d[1]), float(d[2]))

# =========================
# Gameplay helpers
# =========================
func get_energy_ratio() -> float:
	return energy / F("energy_max")

func _update_grounded(delta: float) -> bool:
	if ground_ray.is_colliding():
		_ground_timer = F("ground_grace_time")
	else:
		_ground_timer = maxf(0.0, _ground_timer - delta)
	return _ground_timer > 0.0

func _soft_limit_planar_speed(max_speed: float, delta: float) -> void:
	if max_speed <= 0.0:
		return
	var v := linear_velocity
	var h := Vector3(v.x, 0.0, v.z)
	var spd := h.length()
	if spd > max_speed:
		var target := h.normalized() * max_speed
		h = h.lerp(target, clampf(6.0 * delta, 0.0, 1.0))
		linear_velocity = Vector3(h.x, v.y, h.z)

func _start_quickboost(now: float, rotated_input: Vector3) -> void:
	if energy > 0.0:
		energy = maxf(0.0, energy - F("energy_quickboost_cost"))
		if energy <= 0.0:
			_redline = true
	else:
		return

	_quickboost_active_until = now + F("quickboost_duration")
	_quickboost_direction = rotated_input
	if _quickboost_direction.length() < 0.1:
		_quickboost_direction = -global_transform.basis.z
	_quickboost_direction = _quickboost_direction.normalized()
	_last_boost_like_motion = 0.35

func _start_quickturn(now: float, yaw_input: float) -> void:
	if energy > 0.0:
		energy = maxf(0.0, energy - F("energy_quickboost_cost"))
		if energy <= 0.0:
			_redline = true
	else:
		return

	_qt_dir = -signf(yaw_input)
	var desired_angle := deg_to_rad(clampf(
		F("quickboost_speed") * F("quickboost_duration") * F("quickturn_yaw_agility") * F("quickturn_turn_scale"),
		F("quickturn_min_angle_deg"),
		F("quickturn_max_angle_deg")
	))
	var Tdur := maxf(0.001, F("quickboost_duration"))
	var decay := maxf(0.001, F("quickturn_decay_rate"))
	var denom := 1.0 - exp(-decay * Tdur)
	_qt_omega_peak = (desired_angle * decay) / maxf(0.0001, denom)
	_qt_omega = _qt_dir * _qt_omega_peak
	_qt_end_time = now + Tdur
	var backward := global_transform.basis.z.normalized()
	var side := global_transform.basis.x.normalized() * _qt_dir
	var hook_dir := (backward.rotated(Vector3.UP, deg_to_rad(F("quickturn_hook_angle")) * _qt_dir) + side * 0.5).normalized()
	linear_velocity += hook_dir * (F("quickturn_back_kick") / mass)
	_last_boost_like_motion = 0.25

# =========================
# Animation
# =========================
func _update_animation(fly_held: bool, grounded: bool, delta: float, quickturn_active: bool, quickboost_active: bool) -> void:
	var local_velocity := global_transform.basis.inverse() * linear_velocity
	var vel2 := Vector2(local_velocity.x, -local_velocity.z)
	var spd := vel2.length()

	var in_air := false
	if fly_held or not grounded or _last_boost_like_motion > 0.0:
		in_air = true

	var cur_max_speed_anim := F("max_speed_ground")
	if in_air:
		cur_max_speed_anim = F("max_speed_flight")

	var ratio := F("avg_ratio_ground")
	if in_air and tune.has("avg_ratio_flight"):
		ratio = F("avg_ratio_flight")

	var effective_avg := cur_max_speed_anim * clampf(ratio, 0.05, 0.95)
	var top_boost := maxf(1.0, F("anim_top_boost"))

	var blend_scale: float
	if spd <= effective_avg:
		blend_scale = spd / maxf(0.001, effective_avg)
	elif spd <= cur_max_speed_anim:
		var t := (spd - effective_avg) / maxf(0.001, (cur_max_speed_anim - effective_avg))
		blend_scale = lerp(1.0, top_boost, clampf(t, 0.0, 1.0))
	else:
		blend_scale = top_boost

	var blend_vec := Vector2.ZERO
	if spd > 0.01:
		blend_vec = vel2.normalized() * blend_scale

	if quickturn_active:
		var ratio_ang := 0.0
		if _qt_omega_peak > 0.0:
			ratio_ang = clampf(absf(_qt_omega) / _qt_omega_peak, 0.0, 1.0)
		var target_blend := _qt_dir * ratio_ang
		_quickturn_blend = move_toward(_quickturn_blend, target_blend, delta * 20.0)

		anim_tree["parameters/playback/conditions/QuickTurn"] = true
		anim_tree["parameters/playback/conditions/QuickBoost"] = false
		anim_tree["parameters/playback/conditions/Flight"] = false
		anim_tree["parameters/playback/conditions/Move"] = false
		anim_tree.set("parameters/playback/QuickTurn/blend_position", _quickturn_blend)
	else:
		_quickturn_blend = move_toward(_quickturn_blend, 0.0, delta * 10.0)

		if quickboost_active:
			anim_tree["parameters/playback/conditions/QuickBoost"] = true
			anim_tree["parameters/playback/conditions/QuickTurn"] = false
			anim_tree["parameters/playback/conditions/Flight"] = false
			anim_tree["parameters/playback/conditions/Move"] = false
			anim_tree.set("parameters/playback/QuickBoost/blend_position", blend_vec)
		else:
			anim_tree["parameters/playback/conditions/QuickTurn"] = false
			anim_tree["parameters/playback/conditions/QuickBoost"] = false

			var use_flight_anims := false
			if in_air or (linear_velocity.y < -0.1):
				use_flight_anims = true

			anim_tree["parameters/playback/conditions/Flight"] = use_flight_anims
			anim_tree["parameters/playback/conditions/Move"] = not use_flight_anims

			if use_flight_anims:
				anim_tree.set("parameters/playback/Flight/blend_position", blend_vec)
			else:
				anim_tree.set("parameters/playback/Move/blend_position", blend_vec)

func shoot_left_arm():
	var target = tracker.lock_target
	projectile_pool.shoot(LA.global_transform, target)

func shoot_right_arm():
	var target = tracker.lock_target
	projectile_pool.shoot(RA.global_transform, target)

func shoot_left_orb():
	var target = tracker.lock_target
	projectile_pool.shoot(LO.global_transform, target)

func shoot_right_orb():
	var target = tracker.lock_target
	projectile_pool.shoot(RO.global_transform, target)
