extends Node3D

# ================
# Defaults (fallbacks)
# ================
const DEFAULTS := {
	"close_range": 20.0,
	"mid_range": 50.0,
	"long_range": 150.0,

	"close_lock_speed": 0.5,
	"mid_lock_speed": 1.5,
	"long_lock_speed": 3.0,

	"close_lock_refresh": 12.0,
	"mid_lock_refresh": 8.0,
	"long_lock_refresh": 5.0,

	"jitter_radius_start": 5.0,
	"jitter_radius_end": 0.2,
	"jitter_change_interval": 0.1,

	"return_speed": 5.0
}

var tune: Dictionary = DEFAULTS.duplicate(true)

# ================
# Runtime state
# ================
var lock_target: Node3D = null
var current_lock_progress: float = 0.0
var active_lock_speed: float = 1.0
var active_lock_refresh: float = 8.0

var jitter_timer: float = 0.0
var jitter_offset: Vector3 = Vector3.ZERO

var anchor: Node3D
var home_local_position: Vector3

# ================
# Init
# ================
func _ready() -> void:
	anchor = get_parent() as Node3D
	home_local_position = position

func load_tune(dict: Dictionary) -> void:
	tune = DEFAULTS.duplicate(true)
	for k in dict.keys():
		tune[k] = dict[k]

# ================
# Targeting
# ================
func set_target(target: Node3D, from_position: Vector3) -> void:
	# Ignore if same target
	if target == lock_target:
		return

	lock_target = target
	current_lock_progress = 0.0
	jitter_timer = 0.0
	jitter_offset = Vector3.ZERO

	if target:
		var dist = from_position.distance_to(target.global_position)
		if dist <= tune["close_range"]:
			active_lock_speed = tune["close_lock_speed"]
			active_lock_refresh = tune["close_lock_refresh"]
		elif dist <= tune["mid_range"]:
			active_lock_speed = tune["mid_lock_speed"]
			active_lock_refresh = tune["mid_lock_refresh"]
		else:
			active_lock_speed = tune["long_lock_speed"]
			active_lock_refresh = tune["long_lock_refresh"]

# ================
# Update loop
# ================
func _process(delta: float) -> void:
	if lock_target:
		var dist = anchor.global_position.distance_to(lock_target.global_position)

		# Break lock if out of max range
		if dist > tune["long_range"]:
			_clear_lock()
			return

		# Build progress
		current_lock_progress = min(1.0, current_lock_progress + delta / active_lock_speed)
		var target_pos = lock_target.global_position

		# While locking: jitter
		if current_lock_progress < 1.0:
			jitter_timer -= delta
			if jitter_timer <= 0.0:
				jitter_timer = tune["jitter_change_interval"]
				var radius = lerp(tune["jitter_radius_start"], tune["jitter_radius_end"], current_lock_progress)
				jitter_offset = Vector3(
					randf_range(-radius, radius),
					randf_range(-radius, radius),
					randf_range(-radius, radius)
				)
			target_pos += jitter_offset

		# Only move if not already nearly there
		if global_position.distance_to(target_pos) > 0.001:
			global_position = global_position.lerp(target_pos, delta * active_lock_refresh)

	else:
		# Return home smoothly
		var home_world = anchor.to_global(home_local_position)
		if global_position.distance_to(home_world) > 0.001:
			global_position = global_position.lerp(home_world, delta * tune["return_speed"])

# ================
# Helpers
# ================
func _clear_lock() -> void:
	lock_target = null
	current_lock_progress = 0.0
	jitter_timer = 0.0
	jitter_offset = Vector3.ZERO
