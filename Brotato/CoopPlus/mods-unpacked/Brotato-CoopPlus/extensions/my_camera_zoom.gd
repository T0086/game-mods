extends "res://global/my_camera.gd"

# CoopPlus: camera distance control (local only).
#
# Normal mode: the user factor is applied around vanilla's auto zoom: before the
# parent adjusts, the displayed zoom is divided by the factor; after it adjusts,
# the result is multiplied by the factor again.
#
# Fixed mode (`ENABLE_FIXED_CAMERA_ZOOM`): camera height is HARD-LOCKED. Every
# frame the zoom is forced to the locked value before and after vanilla camera
# processing, and the parent's zoom adjustment is skipped. Teammates moving far
# apart, dying, or the wave's target count changing can no longer alter zoom.
# The value comes from the ModOptions slider `FIXED_CAMERA_ZOOM_SCALE`
# (0.75x-1.75x, default 1.0x); mouse wheel / right stick still adjust it live.
#
# Controls: mouse wheel up / right stick up = closer (smaller zoom value),
#           mouse wheel down / right stick down = farther (larger zoom value).
# The right stick is skipped while manual aiming is enabled (it aims there).

const BO_SETTINGS = preload("res://mods-unpacked/Brotato-CoopPlus/global/bo_settings.gd")

const ZOOM_FACTOR_MIN := 0.75
const ZOOM_FACTOR_MAX := 1.75
const ZOOM_STEP := 0.1
const STICK_AXIS_RIGHT_Y := 3
const STICK_DEADZONE := 0.3
const STICK_ZOOM_RATE := 1.2
const ROOT_META_ZOOM := "coopplus_camera_zoom_factor"
const SETTING_ZOOM_SCALE := "FIXED_CAMERA_ZOOM_SCALE"
const SELF_LOCK_SETTING := "ENABLE_SELF_CAMERA_LOCK"

var _cp_zoom_factor := 1.0
var _cp_factor_loaded := false
var _cp_input_ready := false
var _cp_setting_scale_seen := -1.0


func _process(delta: float) -> void:
	_cp_load_factor()
	_cp_sync_setting_scale()
	if not _cp_input_ready:
		# Vanilla MyCamera has no _ready(); enable unhandled input lazily so we
		# never override its lifecycle methods.
		set_process_unhandled_input(true)
		_cp_input_ready = true
	if _cp_zoom_active():
		_cp_update_right_stick(delta)
	._process(delta)


func _physics_process(delta: float) -> void:
	_cp_load_factor()
	_cp_sync_setting_scale()
	if _cp_fixed_lock_enabled():
		_cp_apply_fixed_zoom()
		._physics_process(delta)
		_cp_apply_fixed_zoom()
	else:
		._physics_process(delta)


func _process_internal(delta: float) -> void:
	_cp_load_factor()
	_cp_sync_setting_scale()
	if _cp_fixed_lock_enabled():
		_cp_apply_fixed_zoom()
		._process_internal(delta)
		_cp_apply_fixed_zoom()
	else:
		._process_internal(delta)


func _adjust_zoom(alive_targets: Array, delta: float) -> void:
	_cp_load_factor()
	_cp_sync_setting_scale()
	if _cp_fixed_lock_enabled():
		_cp_apply_fixed_zoom()
		return
	if not BO_SETTINGS.gate(self, "ENABLE_CAMERA_ZOOM"):
		._adjust_zoom(alive_targets, delta)
		return
	var factor = _cp_zoom_factor
	if abs(factor - 1.0) < 0.0001:
		._adjust_zoom(alive_targets, delta)
		return
	var base = zoom.x / factor
	if base <= 0.0:
		base = zoom.x
	zoom = Vector2(base, base)
	._adjust_zoom(alive_targets, delta)
	zoom = zoom * factor


func _get_zoom_for_bounds(bounds: Rect2) -> float:
	# Belt-and-suspenders: any parent zoom derivation still sees a constant
	# target while fixed mode is on (the hard lock itself is in _apply_fixed_zoom).
	if _cp_fixed_lock_enabled():
		return 1.0
	return ._get_zoom_for_bounds(bounds)


func _get_alive_targets():
	# Lock camera follow to this machine's own character(s): remote teammates
	# moving or dying no longer drag/recenter the camera. In online play each
	# machine owns one slot (host P0, client slots 1/2/3); local co-op can own
	# several. If none of the local characters is alive/found, fall back to
	# vanilla targets (spectating).
	if BO_SETTINGS.gate(self, SELF_LOCK_SETTING):
		var targets = get("targets")
		if typeof(targets) == TYPE_ARRAY:
			var local_indices = _cp_local_player_indices()
			var own_targets := []
			for candidate in targets:
				if not is_instance_valid(candidate):
					continue
				if not _cp_target_alive(candidate):
					continue
				var raw = candidate.get("player_index")
				if raw != null and local_indices.has(int(raw)):
					own_targets.append(candidate)
			if not own_targets.empty():
				return own_targets
	return ._get_alive_targets()


func _cp_target_alive(target) -> bool:
	if target == null or not is_instance_valid(target):
		return false
	return target.get("dead") == null or not bool(target.get("dead"))


# All local player indices for this machine: online host P0 / each client's
# mirrored slot (1/2/3), or several for local co-op. Falls back to [0] in solo.
func _cp_local_player_indices() -> Array:
	var out := []
	var tree = get_tree()
	if tree != null:
		for node in tree.get_nodes_in_group("brotato_online_api"):
			if node == null:
				continue
			if node.has_method("is_online") and bool(node.is_online()) and node.has_method("get_local_player_indices"):
				var raw = node.get_local_player_indices()
				if typeof(raw) == TYPE_ARRAY:
					for value in raw:
						var idx = int(value)
						if idx >= 0 and not out.has(idx):
							out.append(idx)
			break
	if out.empty():
		out.append(0)
	return out


func _unhandled_input(event: InputEvent) -> void:
	if not _cp_zoom_active():
		return
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == BUTTON_WHEEL_UP:
			_cp_nudge_zoom(-ZOOM_STEP)
		elif event.button_index == BUTTON_WHEEL_DOWN:
			_cp_nudge_zoom(ZOOM_STEP)


func _cp_zoom_enabled() -> bool:
	return BO_SETTINGS.gate(self, "ENABLE_CAMERA_ZOOM")


func _cp_fixed_lock_enabled() -> bool:
	return BO_SETTINGS.gate(self, "ENABLE_FIXED_CAMERA_ZOOM")


func _cp_apply_fixed_zoom() -> void:
	var target = clamp(_cp_zoom_factor, ZOOM_FACTOR_MIN, ZOOM_FACTOR_MAX)
	zoom = Vector2(target, target)


func _cp_setting_zoom_scale() -> float:
	var service = get_node_or_null("/root/CoopPlusSettings")
	if service != null and service.has_method("get_value"):
		var raw = service.get_value(SETTING_ZOOM_SCALE)
		if raw != null:
			return clamp(float(raw), ZOOM_FACTOR_MIN, ZOOM_FACTOR_MAX)
	return 1.0


func _cp_sync_setting_scale() -> void:
	var setting = _cp_setting_zoom_scale()
	if _cp_setting_scale_seen < 0.0:
		_cp_setting_scale_seen = setting
		return
	if abs(setting - _cp_setting_scale_seen) < 0.0001:
		return
	_cp_setting_scale_seen = setting
	_cp_zoom_factor = setting
	if is_inside_tree() and get_tree().root != null:
		get_tree().root.set_meta(ROOT_META_ZOOM, _cp_zoom_factor)


func _cp_zoom_active() -> bool:
	if not _cp_zoom_enabled():
		return false
	if not is_inside_tree() or not is_visible_in_tree():
		return false
	var tree = get_tree()
	if tree != null and tree.paused:
		return false
	return true


func _cp_load_factor() -> void:
	if _cp_factor_loaded:
		return
	_cp_factor_loaded = true
	if not is_inside_tree():
		return
	var root = get_tree().root
	if root != null and root.has_meta(ROOT_META_ZOOM):
		_cp_zoom_factor = clamp(float(root.get_meta(ROOT_META_ZOOM)), ZOOM_FACTOR_MIN, ZOOM_FACTOR_MAX)
	else:
		_cp_zoom_factor = _cp_setting_zoom_scale()


func _cp_nudge_zoom(amount: float) -> void:
	_cp_load_factor()
	var next = clamp(_cp_zoom_factor + amount, ZOOM_FACTOR_MIN, ZOOM_FACTOR_MAX)
	if abs(next - _cp_zoom_factor) < 0.0001:
		return
	_cp_zoom_factor = next
	# The camera node is recreated every wave; keep the chosen distance for the
	# rest of this game session (and across waves).
	if is_inside_tree() and get_tree().root != null:
		get_tree().root.set_meta(ROOT_META_ZOOM, _cp_zoom_factor)
	if BO_SETTINGS.gate(self, "VERBOSE_LOG"):
		print("[CoopPlus][Zoom] factor=%.2f" % _cp_zoom_factor)


func _cp_update_right_stick(delta: float) -> void:
	if _cp_manual_aim_enabled():
		return
	var axis := 0.0
	for device in Input.get_connected_joypads():
		var value = Input.get_joy_axis(int(device), STICK_AXIS_RIGHT_Y)
		if abs(value) > abs(axis):
			axis = value
	var magnitude = abs(axis)
	if magnitude < STICK_DEADZONE:
		return
	var push = sign(axis) * (magnitude - STICK_DEADZONE) / (1.0 - STICK_DEADZONE)
	_cp_nudge_zoom(push * STICK_ZOOM_RATE * delta)


func _cp_manual_aim_enabled() -> bool:
	if ProgressData == null:
		return false
	var settings = ProgressData.get("settings")
	if settings == null:
		return false
	if "manual_aim" in settings and bool(settings.manual_aim):
		return true
	if "manual_aim_on_mouse_press" in settings and bool(settings.manual_aim_on_mouse_press):
		return true
	return false
