extends Node3D

@onready var head_look: LookAtModifier3D = $rig/Skeleton3D/Head
@onready var chest_look: LookAtModifier3D = $rig/Skeleton3D/Chest

func _ready() -> void:
	call_deferred("_setup_lookat")

func _setup_lookat() -> void:
	var tracker := get_tree().get_first_node_in_group("tracker")
	if tracker == null:
		push_warning("No TargetTracker3D found in group 'tracker'. LookAt will stay disabled.")
		return

	var path := tracker.get_path()
	head_look.target_node = path
	chest_look.target_node = path
	
