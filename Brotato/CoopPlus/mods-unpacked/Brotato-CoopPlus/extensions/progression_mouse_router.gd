extends "res://ui/menus/ingame/upgrades_ui.gd"

# CoopPlus scene-level mouse router for BrotatoOnline's level-up and item-box pages.
# Native GUI delivery remains authoritative. If an online input layer swallows a
# click, a deferred fallback emits the existing button signal exactly once.
const BO03_PROGRESSION_WIRE_META := "better_online_progression_router_wired"
const BO03_PROGRESSION_MODAL_SUSPEND_META := "bo_player_list_modal_input_suspended"
const REFRESH_INTERVAL := 0.15
const BO_SETTINGS = preload("res://mods-unpacked/Brotato-CoopPlus/global/bo_settings.gd")

var _router_api = null
var _router_menu_sync = null
var _router_refresh_elapsed := 0.0
var _router_controls := {}
var _router_last_control_by_player := {}
var _router_native_pressed := {}
var _router_hover_id := 0
var _router_frame := 0
var _router_mouse_was_down := false
var _router_press_started_frame := -1
var _router_press_finished_frame := -1
var _router_mouse_down_ref = null
var _router_mouse_down_player := -1

func _ready() -> void:
    set_process(true)
    set_process_input(true)
    call_deferred("_router_refresh")

func _process(delta: float) -> void:
    _router_frame += 1
    if not visible or not BO_SETTINGS.gate(self, "ENABLE_MOUSE_CONTROL"):
        _router_reset_pointer_state()
        return
    _router_refresh_elapsed += delta
    if _router_refresh_elapsed >= REFRESH_INTERVAL:
        _router_refresh_elapsed = 0.0
        _router_refresh()
    _router_update_hover()
    _router_poll_physical_mouse()

func _input(event: InputEvent) -> void:
    if not visible or not BO_SETTINGS.gate(self, "ENABLE_MOUSE_CONTROL"):
        return
    if event is InputEventMouseMotion:
        _router_focus_hit(_router_find_control_at_point(event.position))
        return
    if not (event is InputEventMouseButton) or event.button_index != BUTTON_LEFT:
        return
    var hit = _router_find_control_at_point(event.position)
    if event.pressed:
        _router_begin_pointer_press(hit)
    else:
        _router_finish_pointer_press(hit)

func _router_refresh() -> void:
    var api = _router_get_api()
    if not _router_live(api) or not api.has_method("is_online") or not bool(api.is_online()):
        _router_reset_pointer_state()
        return
    if not api.has_method("get_local_player_indices"):
        return
    var local_players = api.get_local_player_indices()
    if typeof(local_players) != TYPE_ARRAY:
        return
    for raw_player_index in local_players:
        var local_player_index = int(raw_player_index)
        var container = _router_get_player_container(local_player_index)
        if not _router_live(container) or not (container is Control) or not container.is_visible_in_tree():
            continue
        _router_wire_container(container, local_player_index)
        _router_repair_focus(container, local_player_index)
    _router_prune_controls()

func _router_wire_container(container: Node, local_player_index: int) -> void:
    var known := {}
    if container.has_method("_get_upgrade_uis"):
        var upgrade_uis = container._get_upgrade_uis()
        if typeof(upgrade_uis) == TYPE_ARRAY:
            for index in range(upgrade_uis.size()):
                var upgrade_ui = upgrade_uis[index]
                if not _router_live(upgrade_ui):
                    continue
                var choose_button = upgrade_ui.get("button") if "button" in upgrade_ui else null
                if _router_live(choose_button):
                    known[int(choose_button.get_instance_id())] = "upgrade_" + str(index)
    for spec in [
        ["_reroll_button", "reroll"],
        ["_take_button", "item_box_take"],
        ["_discard_button", "item_box_discard"],
        ["_ban_button", "item_box_ban"]
    ]:
        var property_name = str(spec[0])
        var control = container.get(property_name) if property_name in container else null
        if _router_live(control):
            known[int(control.get_instance_id())] = str(spec[1])

    var buttons := []
    _router_collect_buttons(container, buttons)
    for button in buttons:
        var target = str(known.get(int(button.get_instance_id()), "button"))
        _router_wire_control(button, local_player_index, target)

func _router_collect_buttons(node: Node, out: Array) -> void:
    if not _router_live(node):
        return
    if node is BaseButton and not out.has(node):
        out.append(node)
    for child in node.get_children():
        _router_collect_buttons(child, out)

func _router_wire_control(control: BaseButton, local_player_index: int, target: String) -> void:
    if not _router_live(control):
        return
    if control.mouse_filter == Control.MOUSE_FILTER_IGNORE:
        control.mouse_filter = Control.MOUSE_FILTER_STOP
    var control_id = int(control.get_instance_id())
    _router_controls[control_id] = {
        "ref": weakref(control),
        "player_index": local_player_index,
        "target": target
    }
    var wire_key = str(get_instance_id()) + ":" + str(local_player_index)
    if control.has_meta(BO03_PROGRESSION_WIRE_META) and str(control.get_meta(BO03_PROGRESSION_WIRE_META)) == wire_key:
        return
    if not control.is_connected("mouse_entered", self, "_router_on_mouse_entered"):
        control.connect("mouse_entered", self, "_router_on_mouse_entered", [control, local_player_index])
    if not control.is_connected("gui_input", self, "_router_on_gui_input"):
        control.connect("gui_input", self, "_router_on_gui_input", [control, local_player_index])
    if not control.is_connected("button_down", self, "_router_on_native_button_down"):
        control.connect("button_down", self, "_router_on_native_button_down", [control])
    control.set_meta(BO03_PROGRESSION_WIRE_META, wire_key)

func _router_on_mouse_entered(control: Control, local_player_index: int) -> void:
    _router_focus_control(control, local_player_index)

func _router_on_gui_input(event: InputEvent, control: Control, local_player_index: int) -> void:
    if event is InputEventMouseButton and event.button_index == BUTTON_LEFT and event.pressed:
        _router_focus_control(control, local_player_index)

func _router_on_native_button_down(control: Control) -> void:
    if _router_live(control):
        _router_native_pressed[int(control.get_instance_id())] = true

func _router_update_hover() -> void:
    var hit = _router_find_control_at_point(get_viewport().get_mouse_position())
    if hit.empty():
        _router_hover_id = 0
        return
    var control = hit.get("control", null)
    if not _router_usable(control):
        _router_hover_id = 0
        return
    var control_id = int(control.get_instance_id())
    if control_id != _router_hover_id:
        _router_hover_id = control_id
        _router_focus_control(control, int(hit.get("player_index", -1)))

func _router_poll_physical_mouse() -> void:
    var mouse_down = Input.is_mouse_button_pressed(BUTTON_LEFT)
    if mouse_down and not _router_mouse_was_down:
        _router_begin_pointer_press(_router_find_control_at_point(get_viewport().get_mouse_position()))
    elif not mouse_down and _router_mouse_was_down:
        _router_finish_pointer_press(_router_find_control_at_point(get_viewport().get_mouse_position()))
    _router_mouse_was_down = mouse_down

func _router_begin_pointer_press(hit: Dictionary) -> void:
    if _router_press_started_frame == _router_frame:
        return
    _router_press_started_frame = _router_frame
    _router_mouse_was_down = true
    _router_mouse_down_ref = null
    _router_mouse_down_player = -1
    if hit.empty():
        return
    var control = hit.get("control", null)
    var local_player_index = int(hit.get("player_index", -1))
    if not _router_usable(control) or not _router_owns_player(local_player_index):
        return
    _router_native_pressed.erase(int(control.get_instance_id()))
    _router_mouse_down_ref = weakref(control)
    _router_mouse_down_player = local_player_index
    _router_focus_control(control, local_player_index)

func _router_finish_pointer_press(hit: Dictionary) -> void:
    if _router_press_finished_frame == _router_frame or not _router_mouse_was_down:
        return
    _router_press_finished_frame = _router_frame
    _router_mouse_was_down = false
    var pressed_control = _router_mouse_down_ref.get_ref() if _router_mouse_down_ref != null and _router_mouse_down_ref.has_method("get_ref") else null
    var pressed_player = _router_mouse_down_player
    _router_mouse_down_ref = null
    _router_mouse_down_player = -1
    if not _router_usable(pressed_control):
        return
    var released_control = hit.get("control", null) if not hit.empty() else null
    if released_control != pressed_control:
        _router_native_pressed.erase(int(pressed_control.get_instance_id()))
        return
    call_deferred("_router_resolve_pointer_click", weakref(pressed_control), pressed_player)

func _router_resolve_pointer_click(control_ref, local_player_index: int) -> void:
    var control = control_ref.get_ref() if control_ref != null and control_ref.has_method("get_ref") else null
    if not _router_usable(control) or not _router_owns_player(local_player_index):
        return
    var control_id = int(control.get_instance_id())
    if bool(_router_native_pressed.get(control_id, false)):
        # Wait one extra idle frame: BaseButton emits `pressed` after release, so
        # resolving in the same deferred turn can still race the native signal.
        _router_native_pressed.erase(control_id)
        call_deferred("_router_confirm_native_click", control_ref, local_player_index)
        return
    _router_emit_fallback_click(control, local_player_index)

func _router_confirm_native_click(control_ref, local_player_index: int) -> void:
    var control = control_ref.get_ref() if control_ref != null and control_ref.has_method("get_ref") else null
    if not _router_usable(control) or not _router_owns_player(local_player_index):
        return
    # button_down proves native GUI delivery reached this button. Its existing
    # signal chain is authoritative; never replay the action.
    return

func _router_emit_fallback_click(control: Control, local_player_index: int) -> void:
    _router_focus_control(control, local_player_index)
    if control is BaseButton:
        if control.toggle_mode:
            control.pressed = not control.pressed
        control.emit_signal("pressed")

func _router_focus_hit(hit: Dictionary) -> void:
    if hit.empty():
        return
    _router_focus_control(hit.get("control", null), int(hit.get("player_index", -1)))

func _router_focus_control(control: Control, local_player_index: int) -> void:
    if not _router_usable(control) or not _router_owns_player(local_player_index):
        return
    var emulator = _router_get_focus_emulator(local_player_index)
    if not _router_live(emulator):
        return
    if emulator.has_meta(BO03_PROGRESSION_MODAL_SUSPEND_META) and bool(emulator.get_meta(BO03_PROGRESSION_MODAL_SUSPEND_META)):
        return
    if "player_index" in emulator and int(emulator.player_index) != local_player_index:
        emulator.player_index = local_player_index
    if emulator is CanvasItem:
        emulator.show()
    emulator.set_process(true)
    emulator.set_process_input(true)
    _router_last_control_by_player[local_player_index] = weakref(control)
    Utils.focus_player_control(control, local_player_index, emulator)
    var container = _router_get_player_container(local_player_index)
    if _router_live(container) and "_resume_upgrade_control_focus" in container:
        container.set("_resume_upgrade_control_focus", control)
    var menu_sync = _router_get_menu_sync()
    if _router_live(menu_sync) and menu_sync.has_method("_queue_progression_focus_if_changed"):
        menu_sync._queue_progression_focus_if_changed(local_player_index, self)

func _router_repair_focus(container: Node, local_player_index: int) -> void:
    var emulator = _router_get_focus_emulator(local_player_index)
    if not _router_live(emulator):
        return
    if emulator.has_meta(BO03_PROGRESSION_MODAL_SUSPEND_META) and bool(emulator.get_meta(BO03_PROGRESSION_MODAL_SUSPEND_META)):
        return
    var current = emulator.get("focused_control") if "focused_control" in emulator else null
    if _router_usable(current) and _router_is_descendant_of(current, self):
        return
    var last_ref = _router_last_control_by_player.get(local_player_index, null)
    var target = last_ref.get_ref() if last_ref != null and last_ref.has_method("get_ref") else null
    if not _router_usable(target) or not _router_is_descendant_of(target, container):
        target = _router_default_focus(container)
    if _router_usable(target):
        _router_focus_control(target, local_player_index)

func _router_default_focus(container: Node):
    if not _router_live(container):
        return null
    var items_container = container.get("_items_container") if "_items_container" in container else null
    if _router_canvas_visible(items_container):
        for property_name in ["_take_button", "_discard_button", "_ban_button"]:
            var item_button = container.get(property_name) if property_name in container else null
            if _router_keyboard_focusable(item_button):
                return item_button
    var upgrade_uis = container._get_upgrade_uis() if container.has_method("_get_upgrade_uis") else []
    if typeof(upgrade_uis) == TYPE_ARRAY:
        var order := []
        if upgrade_uis.size() > 1:
            order.append(1)
        for index in range(upgrade_uis.size()):
            if not order.has(index):
                order.append(index)
        for index in order:
            var upgrade_ui = upgrade_uis[index]
            var button = upgrade_ui.get("button") if _router_live(upgrade_ui) and "button" in upgrade_ui else null
            if _router_keyboard_focusable(button):
                return button
    var reroll = container.get("_reroll_button") if "_reroll_button" in container else null
    return reroll if _router_keyboard_focusable(reroll) else null

func _router_find_control_at_point(point: Vector2) -> Dictionary:
    var best := {}
    var best_area := INF
    var stale := []
    for raw_id in _router_controls.keys():
        var entry = _router_controls[raw_id]
        var ref = entry.get("ref", null) if typeof(entry) == TYPE_DICTIONARY else null
        var control = ref.get_ref() if ref != null and ref.has_method("get_ref") else null
        if not _router_live(control):
            stale.append(raw_id)
            continue
        var local_player_index = int(entry.get("player_index", -1))
        if not _router_owns_player(local_player_index) or not _router_usable(control):
            continue
        if not control.get_global_rect().has_point(point) or not _router_point_inside_clipping(control, point):
            continue
        # Smallest-area-wins is wrong when surfaces overlap: a modal or the item
        # popup covers the grid, and a small control behind it would otherwise
        # still win. Reject anything drawn under a control the cursor is over.
        if _router_point_covered(control, point):
            continue
        var rect = control.get_global_rect()
        var area = max(1.0, rect.size.x * rect.size.y)
        if best.empty() or area < best_area:
            best = {"control": control, "player_index": local_player_index}
            best_area = area
    for raw_id in stale:
        _router_controls.erase(raw_id)
        _router_native_pressed.erase(raw_id)
    return best


# True when another surface drawn above `control` covers the point. Any non-wired
# ancestor of a wired control also counts, so a modal panel with no buttons still
# blocks the grid behind it.
func _router_point_covered(control: Control, point: Vector2) -> bool:
    for raw_id in _router_controls.keys():
        var entry = _router_controls[raw_id]
        var ref = entry.get("ref", null) if typeof(entry) == TYPE_DICTIONARY else null
        var other = ref.get_ref() if ref != null and ref.has_method("get_ref") else null
        if other == null or other == control:
            continue
        if not _router_live(other) or not _router_usable(other):
            continue
        if not other.get_global_rect().has_point(point):
            continue
        var surface = _router_topmost_covering_ancestor(other, point)
        if surface == null:
            continue
        if not _router_control_paints_above(surface, control):
            continue
        if not _router_point_inside_clipping(surface, point):
            continue
        return true
    return false


func _router_topmost_covering_ancestor(control: Control, point: Vector2):
    var result = control
    var current = control.get_parent()
    while _router_live(current):
        if current is Control:
            if not current.is_visible_in_tree():
                break
            if not current.get_global_rect().has_point(point):
                break
            if current.rect_clip_content and not current.get_global_rect().has_point(point):
                break
            result = current
        current = current.get_parent()
    return result


func _router_control_paints_above(higher: Control, lower: Control) -> bool:
    if higher == lower:
        return false
    var higher_layer = _router_canvas_layer_of(higher)
    var lower_layer = _router_canvas_layer_of(lower)
    if higher_layer != lower_layer:
        if higher_layer == null or lower_layer == null:
            return higher_layer != null
        return higher_layer.layer > lower_layer.layer
    var higher_chain = _router_index_chain(higher)
    var lower_chain = _router_index_chain(lower)
    var depth = 0
    while depth < higher_chain.size() and depth < lower_chain.size():
        var a = higher_chain[depth]
        var b = lower_chain[depth]
        if a.get_parent() != b.get_parent():
            break
        if a != b:
            return a.get_index() > b.get_index()
        depth += 1
    return false


func _router_canvas_layer_of(control: Node):
    var current = control
    while _router_live(current):
        if current is CanvasLayer:
            return current
        current = current.get_parent()
    return null


func _router_index_chain(control: Node) -> Array:
    var chain := []
    var current = control
    while _router_live(current):
        chain.push_front(current)
        current = current.get_parent()
    return chain

func _router_point_inside_clipping(control: Control, point: Vector2) -> bool:
    var current = control.get_parent()
    while _router_live(current) and current != self:
        if current is Control and current.rect_clip_content and not current.get_global_rect().has_point(point):
            return false
        current = current.get_parent()
    return true

func _router_get_player_container(local_player_index: int):
    if has_method("_get_player_container"):
        return _get_player_container(local_player_index)
    return null

func _router_get_focus_emulator(local_player_index: int):
    var container = _router_get_player_container(local_player_index)
    var emulator = container.get("focus_emulator") if _router_live(container) and "focus_emulator" in container else null
    if not _router_live(emulator):
        emulator = Utils.get_focus_emulator(local_player_index)
    return emulator

func _router_canvas_visible(value) -> bool:
    return _router_live(value) and value is CanvasItem and value.is_visible_in_tree()

func _router_keyboard_focusable(control) -> bool:
    return _router_usable(control) and control.focus_mode != Control.FOCUS_NONE

func _router_usable(control) -> bool:
    if not _router_live(control) or not (control is Control) or not control.is_inside_tree() or not control.is_visible_in_tree():
        return false
    if control is BaseButton and control.disabled:
        return false
    return true

func _router_is_descendant_of(node, ancestor) -> bool:
    var current = node
    while _router_live(current):
        if current == ancestor:
            return true
        current = current.get_parent()
    return false

func _router_owns_player(local_player_index: int) -> bool:
    var api = _router_get_api()
    return local_player_index >= 0 and _router_live(api) and api.has_method("owns_player") and bool(api.owns_player(local_player_index))

func _router_get_api():
    if _router_live(_router_api):
        return _router_api
    var tree = get_tree()
    if tree == null:
        return null
    for node in tree.get_nodes_in_group("brotato_online_api"):
        _router_api = node
        return node
    return null

func _router_get_menu_sync():
    if _router_live(_router_menu_sync):
        return _router_menu_sync
    var api = _router_get_api()
    if not _router_live(api):
        return null
    var parent = api.get_parent()
    if _router_live(parent):
        _router_menu_sync = parent.get_node_or_null("BrotatoOnlineMenuSyncManager")
    return _router_menu_sync

func _router_prune_controls() -> void:
    var stale := []
    for raw_id in _router_controls.keys():
        var entry = _router_controls[raw_id]
        var ref = entry.get("ref", null) if typeof(entry) == TYPE_DICTIONARY else null
        var control = ref.get_ref() if ref != null and ref.has_method("get_ref") else null
        if not _router_live(control):
            stale.append(raw_id)
    for raw_id in stale:
        _router_controls.erase(raw_id)
        _router_native_pressed.erase(raw_id)

func _router_reset_pointer_state() -> void:
    _router_hover_id = 0
    _router_mouse_was_down = false
    _router_press_started_frame = -1
    _router_press_finished_frame = -1
    _router_mouse_down_ref = null
    _router_mouse_down_player = -1

func _router_live(value) -> bool:
    return value != null and typeof(value) == TYPE_OBJECT and is_instance_valid(value) and not value.is_queued_for_deletion()
