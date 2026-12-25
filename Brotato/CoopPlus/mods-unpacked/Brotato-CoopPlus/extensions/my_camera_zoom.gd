extends "res://global/my_camera.gd"

# CoopPlus: camera distance control (local only).
#
# Vanilla MyCamera._adjust_zoom() picks a target zoom and lerps toward it, with a
# hard MIN_ZOOM clamp. To keep the auto-follow/auto-fit behaviour and still let
# the player go closer or farther, the user factor is applied around the zoom
# state: before the parent adjusts, the displayed zoom is divided by the factor
# (back to the vanilla base zoom); after it adjusts, the result is multiplied by
# the factor again. The parent therefore always sees and smooths its own base
# zoom, and the final zoom can also go below the vanilla MIN_ZOOM.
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

var _cp_zoom_factor := 1.0
var _cp_factor_loaded := false
var _cp_input_ready := false


func _process(delta: float) -> void:
	_cp_load_factor()
	if not _cp_input_ready:
		# Vanilla MyCamera has no _ready(); enable unhandled input lazily so we
		# never override its lifecycle methods.
		set_process_unhandled_input(true)
		_cp_input_ready = true
	if _cp_zoom_active():
		_cp_update_right_stick(delta)
	._process(delta)


func _adjust_zoom(alive_targets: Array, delta: float) -> void:
	_cp_load_factor()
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
	# Fixed camera size: always give the auto-zoom the same target (base 1.0),
	# so players spreading apart no longer pulls the camera out. The user zoom
	# factor (wheel/right stick) still multiplies this in _adjust_zoom().
	if BO_SETTINGS.gate(self, "ENABLE_FIXED_CAMERA_ZOOM"):
		return 1.0
	return ._get_zoom_for_bounds(bounds)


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
