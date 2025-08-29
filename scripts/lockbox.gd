extends Control

# =========================
# DEFAULTS
# =========================
const DEFAULTS := {
	"box_size": [400.0, 400.0],
	"box_color": [0.0, 1.0, 0.0, 0.8],
	"line_width": 2.0,
	"corner_length": 20.0,

	"close_range": 20.0,
	"mid_range": 50.0,
	"long_range": 150.0,

	"close_lock_speed": 0.5,
	"mid_lock_speed": 1.5,
	"long_lock_speed": 3.0,

	"close_lock_refresh": 12.0,
	"mid_lock_refresh": 8.0,
	"long_lock_refresh": 5.0,

	"reticle_locked_color": [1.0, 0.0, 0.0, 1.0],
	"reticle_unlocked_color": [0.5, 0.5, 0.5, 1.0],

	"jitter_radius_start": 60.0,
	"jitter_radius_end": 5.0,
	"jitter_change_interval": 0.1,
	"return_speed": 5.0
}

# =========================
# TUNE STORAGE
# =========================
var tune: Dictionary = DEFAULTS.duplicate(true)

# =========================
# NODES
# =========================
@onready var camera: Camera3D = $"../../Pivot/Pitch/Camera3D"
@onready var anchor: Node3D = $"../../Anchor"
@onready var tracker: Node3D = $"../../Anchor/TargetTracker"
@onready var bar: ProgressBar = $ProgressBar
@onready var player: RigidBody3D = $"../.."
@export var reticle_texture: Texture2D = preload("res://ui/lock_on_reticle.png")

# =========================
# STATE
# =========================
var screen_pos: Vector2 = Vector2.ZERO
var candidate_target: Node3D = null

# =========================
# HELPERS
# =========================
func vec2_from(v) -> Vector2:
	if typeof(v) == TYPE_VECTOR2:
		return v
	elif typeof(v) == TYPE_ARRAY and v.size() >= 2:
		return Vector2(v[0], v[1])
	return Vector2.ZERO

func vec3_from(v) -> Vector3:
	if typeof(v) == TYPE_VECTOR3:
		return v
	elif typeof(v) == TYPE_ARRAY and v.size() >= 3:
		return Vector3(v[0], v[1], v[2])
	return Vector3.ZERO

func color_from(v) -> Color:
	if typeof(v) == TYPE_COLOR:
		return v
	elif typeof(v) == TYPE_ARRAY and v.size() >= 3:
		var a = 1.0
		if v.size() > 3:
			a = v[3]
		return Color(v[0], v[1], v[2], a)
	elif typeof(v) == TYPE_STRING:
		return Color.html(v)
	return Color.WHITE

func _deep_merge(base: Dictionary, extra: Dictionary) -> void:
	for k in extra.keys():
		if base.has(k) and typeof(base[k]) == TYPE_DICTIONARY and typeof(extra[k]) == TYPE_DICTIONARY:
			_deep_merge(base[k], extra[k])
		else:
			base[k] = extra[k]

# =========================
# LOADING
# =========================
func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	load_tune("res://tunes/characters/reimu.json")

func load_tune(path: String) -> void:
	tune = DEFAULTS.duplicate(true)
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		printerr("Failed to load tune: ", path, " (using defaults)")
		return
	var parsed = JSON.parse_string(file.get_as_text())
	if parsed == null:
		printerr("JSON parse error in: ", path, " (using defaults)")
		return
	if typeof(parsed) == TYPE_DICTIONARY:
		_deep_merge(tune, parsed)
	else:
		printerr("Invalid JSON structure in: ", path, " (using defaults)")

	# ✅ Debug: print merged values
	print("=== Loaded tune from ", path, " ===")
	for k in tune.keys():
		print(k, ": ", tune[k])

# =========================
# UPDATE LOOP
# =========================
func _process(_delta: float) -> void:
	if player:
		bar.value = player.get_energy_ratio() * bar.max_value
	screen_pos = camera.unproject_position(anchor.global_transform.origin)

	# Find closest valid target
	var enemies := get_tree().get_nodes_in_group("enemies")
	candidate_target = null
	var best_dist := INF
	var center := get_viewport_rect().size * 0.5

	for e in enemies:
		if not (e is Node3D and e.get("is_enemy") == true):
			continue

		var enemy_pos = e.global_transform.origin
		if camera.is_position_behind(enemy_pos):
			continue

		var pos2d := camera.unproject_position(enemy_pos)
		var half_size = vec2_from(tune["box_size"]) * 0.5
		var top_left = screen_pos - half_size
		var bottom_right = screen_pos + half_size

		if pos2d.x > top_left.x and pos2d.x < bottom_right.x and pos2d.y > top_left.y and pos2d.y < bottom_right.y:
			var dist := pos2d.distance_to(center)
			if dist < best_dist:
				best_dist = dist
				candidate_target = e

	# Break lock if target too far
	if candidate_target:
		var dist3d = anchor.global_position.distance_to(candidate_target.global_position)
		if dist3d > float(tune["long_range"]):
			candidate_target = null

	# Send to tracker
	if candidate_target:
		tracker.set_target(candidate_target, anchor.global_position)
	else:
		tracker.set_target(null, anchor.global_position)

	queue_redraw()

# =========================
# DRAW
# =========================
func _draw() -> void:
	if screen_pos != Vector2.ZERO:
		var box_size: Vector2 = vec2_from(tune["box_size"])
		var half_size = box_size * 0.5
		var top_left = screen_pos - half_size
		var bottom_right = screen_pos + half_size

		var c: Color = color_from(tune["box_color"])
		var lw: float = float(tune["line_width"])
		var cl: float = float(tune["corner_length"])

		draw_line(top_left, top_left + Vector2(cl, 0), c, lw)
		draw_line(top_left, top_left + Vector2(0, cl), c, lw)
		draw_line(Vector2(bottom_right.x, top_left.y), Vector2(bottom_right.x - cl, top_left.y), c, lw)
		draw_line(Vector2(bottom_right.x, top_left.y), Vector2(bottom_right.x, top_left.y + cl), c, lw)
		draw_line(Vector2(top_left.x, bottom_right.y), Vector2(top_left.x + cl, bottom_right.y), c, lw)
		draw_line(Vector2(top_left.x, bottom_right.y), Vector2(top_left.x, bottom_right.y - cl), c, lw)
		draw_line(bottom_right, bottom_right - Vector2(cl, 0), c, lw)
		draw_line(bottom_right, bottom_right - Vector2(0, cl), c, lw)

	# Reticle (from tracker)
	if tracker.lock_target and reticle_texture:
		var tracker_screen = camera.unproject_position(tracker.global_position)
		var tex_half = reticle_texture.get_size() * 0.5
		var reticle_color: Color = color_from(tune["reticle_unlocked_color"])
		if tracker.current_lock_progress >= 1.0:
			reticle_color = color_from(tune["reticle_locked_color"])
		draw_texture(reticle_texture, tracker_screen - tex_half, reticle_color)
