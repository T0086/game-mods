extends Control

# CoopPlus mouse router for the in-battle ESC / pause menu.
# While vanilla pause keeps its own FocusEmulator (whose player_index points at
# the player who opened the menu), mouse hover and click should reach the
# visible menu buttons for that local player. Native GUI delivery stays
# authoritative; we only re-focus on hover and replay a press when the online
# input layer swallowed the physical click (same pattern as the shop router).
#
# Runs during pause: pause_mode = PROCESS so it keeps polling while the tree is
# paused inside the menu.

const BO_PAUSE_WIRE_META := "better_online_pause_router_wired"
const BO_PAUSE_SUSPEND_META := "bo_player_list_modal_input_suspended"
const API_GROUP := "brotato_online_api"
const REFRESH_INTERVAL := 0.12
const BO_SETTINGS = preload("res://mods-unpacked/Brotato-CoopPlus/global/bo_settings.gd")

var _api = null
var _pause_menu = null
var _wired := {}
var _native_pressed := {}
var _hover_id := 0
var _was_down := false
var _down_control = null
var _down_player := -1
var _refresh_elapsed := 0.0


func _ready() -> void:
    pause_mode = Node.PAUSE_MODE_PROCESS
    mouse_filter = Control.MOUSE_FILTER_IGNORE
    set_process(true)
    set_process_input(true)


func _process(delta: float) -> void:
    var api = _get_api()
    if not _live(api) or not api.has_method("is_online") or not bool(api.is_online()):
        _reset()
        return
    if not BO_SETTINGS.gate(self, "ENABLE_MOUSE_CONTROL"):
        _reset()
        return
    var pause_menu = _find_pause_menu()
    if not _live_ref(pause_menu):
        _reset()
        return
    if pause_menu != _pause_menu or not _pause_visible(pause_menu):
        if pause_menu != _pause_menu:
            _pause_menu = pause_menu
            _clear_wired()
        if not _pause_visible(pause_menu):
            _reset_pointer()
            return
    if Input.get_mouse_mode() != Input.MOUSE_MODE_VISIBLE:
        Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
    _refresh_elapsed += delta
    if _refresh_elapsed >= REFRESH_INTERVAL:
        _refresh_elapsed = 0.0
        _wire_pause_menu(pause_menu)
    _update_hover(pause_menu)
    _poll_physical_mouse(pause_menu)


func _pause_visible(pause_menu) -> bool:
    return _live_ref(pause_menu) and pause_menu is CanvasItem and bool(pause_menu.is_visible_in_tree())


func _active_player_index(pause_menu) -> int:
    var focus = pause_menu.get_node_or_null("FocusEmulator")
    if _live_ref(focus) and "player_index" in focus:
        return int(focus.get("player_index"))
    var local = _get_local_indices()
    if not local.empty():
        return int(local[0])
    return -1


func _wire_pause_menu(pause_menu) -> void:
    var player_index = _active_player_index(pause_menu)
    if not _owns_player(player_index):
        return
    var buttons := []
    _collect_buttons(pause_menu, buttons)
    for button in buttons:
        _wire_button(button, player_index)


func _collect_buttons(node, out: Array) -> void:
    if not _live_ref(node):
        return
    if node is BaseButton and not out.has(node):
        out.append(node)
    for child in node.get_children():
        _collect_buttons(child, out)


func _wire_button(button: BaseButton, player_index: int) -> void:
    if not _live_ref(button):
        return
    if button.mouse_filter == Control.MOUSE_FILTER_IGNORE:
        button.mouse_filter = Control.MOUSE_FILTER_STOP
    var control_id = int(button.get_instance_id())
    _wired[control_id] = {"ref": weakref(button), "player_index": player_index}
    var wire_key = str(get_instance_id()) + ":" + str(player_index)
    if button.has_meta(BO_PAUSE_WIRE_META) and str(button.get_meta(BO_PAUSE_WIRE_META)) == wire_key:
        return
    if not button.is_connected("mouse_entered", self, "_on_mouse_entered"):
        button.connect("mouse_entered", self, "_on_mouse_entered", [button, player_index])
    if not button.is_connected("gui_input", self, "_on_gui_input"):
        button.connect("gui_input", self, "_on_gui_input", [button, player_index])
    if not button.is_connected("button_down", self, "_on_native_button_down"):
        button.connect("button_down", self, "_on_native_button_down", [button])
    button.set_meta(BO_PAUSE_WIRE_META, wire_key)


func _on_mouse_entered(button: Control, player_index: int) -> void:
    _focus_button(button, player_index)


func _on_gui_input(event: InputEvent, button: Control, player_index: int) -> void:
    if event is InputEventMouseButton and event.button_index == BUTTON_LEFT and event.pressed:
        _focus_button(button, player_index)


func _on_native_button_down(button: Control) -> void:
    if _live_ref(button):
        _native_pressed[int(button.get_instance_id())] = true


func _update_hover(pause_menu) -> void:
    var hit = _find_at_mouse()
    if hit == null:
        _hover_id = 0
        return
    var control = hit.get("control", null)
    if not _usable(control):
        _hover_id = 0
        return
    var control_id = int(control.get_instance_id())
    if control_id != _hover_id:
        _hover_id = control_id
        _focus_button(control, int(hit.get("player_index", -1)))


func _poll_physical_mouse(pause_menu) -> void:
    var down = Input.is_mouse_button_pressed(BUTTON_LEFT)
    if down and not _was_down:
        var hit = _find_at_mouse()
        _down_control = hit.get("control", null) if hit != null else null
        _down_player = int(hit.get("player_index", -1)) if hit != null else -1
    elif not down and _was_down:
        var pressed = _down_control
        var pressed_player = _down_player
        _down_control = null
        _down_player = -1
        if _usable(pressed):
            var pressed_id = int(pressed.get_instance_id())
            var release_hit = _find_at_mouse()
            var same = release_hit != null and release_hit.get("control", null) == pressed
            if same and not bool(_native_pressed.get(pressed_id, false)):
                _focus_button(pressed, pressed_player)
                if pressed is BaseButton:
                    if pressed.toggle_mode:
                        pressed.pressed = not pressed.pressed
                    pressed.emit_signal("pressed")
            _native_pressed.erase(pressed_id)
    _was_down = down


func _find_at_mouse():
    var mouse_pos = get_viewport().get_mouse_position()
    var best = null
    var best_area = INF
    var stale := []
    for raw_id in _wired.keys():
        var entry = _wired[raw_id]
        var ref = entry.get("ref", null) if typeof(entry) == TYPE_DICTIONARY else null
        var control = ref.get_ref() if ref != null and ref.has_method("get_ref") else null
        if not _live_ref(control):
            stale.append(raw_id)
            continue
        var player_index = int(entry.get("player_index", -1))
        if not _usable(control) or not _owns_player(player_index):
            continue
        if not control.get_global_rect().has_point(mouse_pos):
            continue
        var rect = control.get_global_rect()
        var area = max(1.0, rect.size.x * rect.size.y)
        if best == null or area < best_area:
            best = {"control": control, "player_index": player_index}
            best_area = area
    for raw_id in stale:
        _wired.erase(raw_id)
        _native_pressed.erase(raw_id)
    return best


func _focus_button(button: Control, player_index: int) -> void:
    if not _usable(button) or not _owns_player(player_index):
        return
    var emulator = Utils.get_focus_emulator(player_index)
    if not _live_ref(emulator):
        return
    if emulator.has_meta(BO_PAUSE_SUSPEND_META) and bool(emulator.get_meta(BO_PAUSE_SUSPEND_META)):
        return
    if "player_index" in emulator and int(emulator.player_index) != player_index:
        emulator.player_index = player_index
    if emulator is CanvasItem:
        emulator.show()
    emulator.set_process(true)
    emulator.set_process_input(true)
    Utils.focus_player_control(button, player_index, emulator)


func _usable(control) -> bool:
    if not _live_ref(control) or not (control is Control) or not control.is_inside_tree() or not control.is_visible_in_tree():
        return false
    if control is BaseButton and control.disabled:
        return false
    return true


func _owns_player(player_index: int) -> bool:
    var api = _get_api()
    return player_index >= 0 and _live(api) and api.has_method("owns_player") and bool(api.owns_player(player_index))


func _get_local_indices() -> Array:
    var api = _get_api()
    if _live(api) and api.has_method("get_local_player_indices"):
        var indices = api.get_local_player_indices()
        if typeof(indices) == TYPE_ARRAY:
            return indices
    return []


func _find_pause_menu():
    var scene = get_tree().current_scene
    if not _live_ref(scene):
        return null
    var direct = scene.get_node_or_null("UI/PauseMenu")
    if _live_ref(direct) and direct.get_node_or_null("FocusEmulator") != null:
        return direct
    direct = scene.get_node_or_null("PauseMenu")
    if _live_ref(direct) and direct.get_node_or_null("FocusEmulator") != null:
        return direct
    return _find_pause_menu_recursive(scene)


func _find_pause_menu_recursive(node):
    if node == null:
        return null
    if str(node.name) == "PauseMenu" and node.get_node_or_null("FocusEmulator") != null:
        return node
    for child in node.get_children():
        var found = _find_pause_menu_recursive(child)
        if found != null:
            return found
    return null


func _clear_wired() -> void:
    _wired.clear()
    _native_pressed.clear()


func _reset_pointer() -> void:
    _hover_id = 0
    _was_down = false
    _down_control = null
    _down_player = -1


func _reset() -> void:
    _pause_menu = null
    _clear_wired()
    _reset_pointer()


func _get_api():
    if _live(_api):
        return _api
    var tree = get_tree()
    if tree == null:
        return null
    for node in tree.get_nodes_in_group(API_GROUP):
        _api = node
        return node
    return null


func _live(value) -> bool:
    return value != null and typeof(value) == TYPE_OBJECT and is_instance_valid(value) and not value.is_queued_for_deletion()


func _live_ref(value) -> bool:
    return _live(value)
