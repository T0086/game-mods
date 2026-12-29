extends Control

const BO_SETTINGS = preload("res://mods-unpacked/Brotato-CoopPlus/global/bo_settings.gd")

# CoopPlus owns online mouse/cursor behavior. This controller covers
# character/weapon selection and keeps the cursor visible in online UI phases;
# shop and progression pages use their dedicated script extensions.
const BO03_SELECTION_MODAL_SUSPEND_META := "bo_player_list_modal_input_suspended"
# Published on the tree root by CoopPlusModal while one of our dialogs is up.
const BO03_MODAL_META := "bo_better_online_modal_open"
const API_GROUP := "brotato_online_api"

var _api = null
var _wired := {}
var _native_down := {}
var _mouse_was_down := false
var _mouse_down_element = null
var _mouse_down_inventory = null
var _mouse_down_scene = null
var _mouse_down_player := -1
var _hover_element_id := 0
var _selection_back_down := false
var _selection_back_id := 0
var _selection_back_poll_armed := false
var _selection_back_poll_id := 0
var _selection_back_emitted_id := 0
var _selection_back_emitted_msec := -1

func _ready() -> void:
    mouse_filter = MOUSE_FILTER_IGNORE
    set_process(true)
    set_process_input(true)

# 多人联机选人/选武器界面的左上角「返回」按钮：原版/联机下鼠标左键不触发，
# 只能手柄确认或空格。这里直接接管该按钮的鼠标按下/抬起，消费掉事件并
# 在按钮内抬起时 emit pressed，让原版 BackButton 的处理器照常执行。
func _input(event: InputEvent) -> void:
    if not (event is InputEventMouseButton) or event.button_index != BUTTON_LEFT:
        return
    var scene = get_tree().current_scene
    if not _is_selection_scene(scene):
        return
    var api = _get_api()
    if not _live(api) or not api.has_method("is_online") or not bool(api.is_online()):
        return
    if not BO_SETTINGS.gate(self, "ENABLE_MOUSE_CONTROL") or _bo_modal_is_open():
        return
    var back = _find_selection_back_button(scene)
    # 用 viewport 的鼠标坐标，而不是 event.position：窗口有缩放/拉伸时
    # event.position 和 Control.get_global_rect() 不在同一坐标系，这里一比对
    # 就永远不命中，返回键的鼠标点击就漏回原版（而原版在大厅里不响应鼠标）。
    var mouse_pos = get_viewport().get_mouse_position()
    if event.pressed:
        if back == null or not _live(back) or back.disabled or not back.is_visible_in_tree():
            _selection_back_down = false
            return
        if back.get_global_rect().has_point(mouse_pos):
            _selection_back_down = true
            _selection_back_id = int(back.get_instance_id())
            get_viewport().set_input_as_handled()
        else:
            _selection_back_down = false
    elif _selection_back_down:
        _selection_back_down = false
        get_viewport().set_input_as_handled()
        if back != null and _live(back) and not back.disabled and int(back.get_instance_id()) == _selection_back_id:
            if back.is_visible_in_tree() and back.get_global_rect().has_point(mouse_pos):
                _emit_selection_back(back)
        _selection_back_id = 0


func _emit_selection_back(back) -> void:
    if not _live(back) or back.disabled or not back.is_visible_in_tree():
        return
    var back_id = int(back.get_instance_id())
    var now = OS.get_ticks_msec()
    # _input 和 _process 轮询都可能走到这里；同一按钮短时间只发一次。
    if _selection_back_emitted_id == back_id and now - _selection_back_emitted_msec < 120:
        return
    _selection_back_emitted_id = back_id
    _selection_back_emitted_msec = now
    back.emit_signal("pressed")


func _find_selection_back_button(scene):
    if not _live(scene):
        return null
    var back = scene.get_node_or_null("BackButton")
    if back == null:
        back = scene.find_node("BackButton", true, false)
    if back is BaseButton:
        return back
    return null

func _process(_delta: float) -> void:
    var scene = get_tree().current_scene
    var api = _get_api()
    if not _live(api) or not api.has_method("is_online") or not bool(api.is_online()):
        _reset_state()
        return
    # Switched off: hand the pages back to vanilla's keyboard-only navigation.
    if not BO_SETTINGS.gate(self, "ENABLE_MOUSE_CONTROL"):
        _reset_state()
        return
    _ensure_cursor_visible(api, scene)
    # A CoopPlus dialog is up: this router polls input directly rather than
    # consuming GUI events, so without standing down it would keep focusing and
    # activating selection controls underneath the dialog. State is only cleared,
    # never un-wired, so closing the dialog resumes without a re-wire pass.
    if _bo_modal_is_open():
        _reset_state()
        return
    if _is_selection_scene(scene):
        _restrict_selection_mouse(scene, api)
        _poll_selection_mouse(scene, api)
    elif _is_difficulty_scene(scene):
        _poll_difficulty_mouse(scene, api)

func _bo_modal_is_open() -> bool:
    var tree = get_tree()
    if tree == null or tree.root == null:
        return false
    return tree.root.has_meta(BO03_MODAL_META) and bool(tree.root.get_meta(BO03_MODAL_META))

func _ensure_cursor_visible(api, scene) -> void:
    var phase = str(api.get_phase()) if api.has_method("get_phase") else ""
    var scene_name = str(scene.name).to_lower() if _live(scene) else ""
    var scene_path = str(scene.filename).to_lower() if _live(scene) else ""
    var needs_cursor = phase in ["selection", "shop", "progression"]         or scene_name.find("shop") != -1         or scene_name.find("upgrades") != -1         or scene_path.find("character_selection") != -1         or scene_path.find("weapon_selection") != -1         or scene_path.find("difficulty") != -1
    if needs_cursor and Input.get_mouse_mode() != Input.MOUSE_MODE_VISIBLE:
        Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

func _restrict_selection_mouse(scene, api) -> void:
    if not _is_selection_scene(scene) or not scene.has_method("_get_inventories"):
        return
    var local_indices = api.get_local_player_indices() if api.has_method("get_local_player_indices") else []
    if typeof(local_indices) != TYPE_ARRAY or local_indices.empty():
        return
    var inventories = scene._get_inventories()
    if typeof(inventories) != TYPE_ARRAY:
        return
    for inventory_index in range(inventories.size()):
        var inventory = inventories[inventory_index]
        if not _live(inventory) or not ("mouse_focus_enabled" in inventory):
            continue
        var should_enable = local_indices.has(inventory_index)
        if bool(inventory.mouse_focus_enabled) != should_enable:
            inventory.mouse_focus_enabled = should_enable

func _poll_selection_mouse(scene, api) -> void:
    if not _is_selection_scene(scene) or not scene.has_method("_get_inventories"):
        _reset_state()
        return
    var local_indices = api.get_local_player_indices() if api.has_method("get_local_player_indices") else []
    var inventories = scene._get_inventories()
    if typeof(local_indices) != TYPE_ARRAY or typeof(inventories) != TYPE_ARRAY:
        return
    for raw_index in local_indices:
        var player_index = int(raw_index)
        if player_index < 0 or player_index >= inventories.size():
            continue
        var inventory = inventories[player_index]
        if _live(inventory):
            _wire_inventory(inventory, scene, player_index)

    var hovered = _find_element_at_mouse(api)
    if hovered != null:
        var element = hovered.get("element", null)
        if _usable(element):
            var element_id = int(element.get_instance_id())
            if element_id != _hover_element_id:
                _hover_element_id = element_id
                _focus_element(scene, element, int(hovered.get("player_index", -1)), api)
    else:
        _hover_element_id = 0

    var mouse_down = Input.is_mouse_button_pressed(BUTTON_LEFT)
    var back = _find_selection_back_button(scene)
    var back_pos = get_viewport().get_mouse_position()
    var back_usable = back != null and _live(back) and not back.disabled and back.is_visible_in_tree()
    var over_back = back_usable and back.get_global_rect().has_point(back_pos)
    if mouse_down and not _mouse_was_down:
        # _input 已经接住按下时不再重复处理；它没接住（事件被更早的节点
        # 消费、或坐标没命中）就由轮询兜底，抬起时补发 pressed。
        _selection_back_poll_armed = over_back and not _selection_back_down
        _selection_back_poll_id = int(back.get_instance_id()) if _selection_back_poll_armed else 0
        _mouse_down_element = hovered.get("element", null) if hovered != null else null
        _mouse_down_inventory = hovered.get("inventory", null) if hovered != null else null
        _mouse_down_scene = scene
        _mouse_down_player = int(hovered.get("player_index", -1)) if hovered != null else -1
    elif not mouse_down and _mouse_was_down:
        if _selection_back_poll_armed and over_back and int(back.get_instance_id()) == _selection_back_poll_id:
            _emit_selection_back(back)
        _selection_back_poll_armed = false
        _selection_back_poll_id = 0
        var element = _mouse_down_element
        var inventory = _mouse_down_inventory
        var pressed_scene = _mouse_down_scene
        var player_index = _mouse_down_player
        _mouse_down_element = null
        _mouse_down_inventory = null
        _mouse_down_scene = null
        _mouse_down_player = -1
        if _usable(element) and pressed_scene == scene:
            var release_hit = _find_element_at_mouse(api)
            var same_element = release_hit != null and release_hit.get("element", null) == element
            var element_id = int(element.get_instance_id())
            if same_element and not bool(_native_down.get(element_id, false)):
                _focus_element(scene, element, player_index, api)
                if _live(inventory) and inventory.has_signal("element_pressed"):
                    inventory.emit_signal("element_pressed", element)
            _native_down.erase(element_id)
    _mouse_was_down = mouse_down

func _wire_inventory(inventory, scene, player_index: int) -> void:
    var candidates := []
    _collect_controls(inventory, candidates)
    for element in candidates:
        var element_id = int(element.get_instance_id())
        _wired[element_id] = {
            "element": weakref(element),
            "inventory": weakref(inventory),
            "scene": weakref(scene),
            "player_index": player_index
        }
        # Do not change focus_mode: keyboard navigation remains vanilla-owned.
        # Selection cards need STOP so their gui_input receives physical clicks.
        if element.mouse_filter == Control.MOUSE_FILTER_IGNORE:
            element.mouse_filter = Control.MOUSE_FILTER_STOP
        if element is BaseButton and not element.is_connected("button_down", self, "_on_native_button_down"):
            element.connect("button_down", self, "_on_native_button_down", [element])
        if not element.is_connected("gui_input", self, "_on_element_gui_input"):
            element.connect("gui_input", self, "_on_element_gui_input", [element, scene, player_index])

func _collect_controls(node, out: Array) -> void:
    if not _live(node):
        return
    if node is Control and node != node.get_parent() and ("item" in node or node is BaseButton):
        if not out.has(node):
            out.append(node)
    for child in node.get_children():
        _collect_controls(child, out)

func _on_native_button_down(element: Control) -> void:
    if _live(element):
        _native_down[int(element.get_instance_id())] = true

func _on_element_gui_input(event: InputEvent, element: Control, scene, player_index: int) -> void:
    if not (event is InputEventMouseButton) or event.button_index != BUTTON_LEFT or not event.pressed:
        return
    _native_down[int(element.get_instance_id())] = true
    _focus_element(scene, element, player_index, _get_api())

func _focus_element(scene, element, player_index: int, api) -> void:
    if not _usable(element) or not _live(scene) or not _live(api):
        return
    if not api.has_method("owns_player") or not bool(api.owns_player(player_index)):
        return
    # player_index must be a real player slot. Vanilla's BaseSelection
    # _on_element_focused indexes a fixed [_panel1.._panel4] array with it, so a
    # negative/out-of-range value crashes the game outright.
    if player_index < 0 or player_index >= RunData.get_player_count():
        return
    var emulator = Utils.get_focus_emulator(player_index)
    if not _live(emulator):
        return
    if emulator.has_meta(BO03_SELECTION_MODAL_SUSPEND_META) and bool(emulator.get_meta(BO03_SELECTION_MODAL_SUSPEND_META)):
        return
    if "player_index" in emulator and int(emulator.player_index) != player_index:
        emulator.player_index = player_index
    if emulator is CanvasItem:
        emulator.show()
    emulator.set_process(true)
    emulator.set_process_input(true)
    Utils.focus_player_control(element, player_index, emulator)
    # Set the expected control immediately before the vanilla focused hook runs.
    # FocusEmulatorSignal clears itself every _process frame, and vanilla reads
    # it inside _on_element_focused to recover the player index, so this pairing
    # must stay adjacent to the call and in this order.
    FocusEmulatorSignal.set_expected_control(element, player_index)
    _notify_scene_element_focused(scene, element, player_index)

# Calls the vanilla `_on_element_focused` hook only when the scene genuinely
# exposes it, always passing all three parameters. The third one
# (`displayPanelData`) defaults to true in BaseSelection/CharacterSelection/
# WeaponSelection/DifficultySelection; passing it explicitly keeps the call
# compatible with every override instead of relying on the default.
func _notify_scene_element_focused(scene, element, player_index: int) -> void:
    if not _live(scene) or not scene.has_method("_on_element_focused"):
        return
    scene._on_element_focused(element, player_index, true)

func _find_element_at_mouse(api):
    var mouse_pos = get_viewport().get_mouse_position()
    var best = null
    var best_area = INF
    var stale := []
    for raw_id in _wired.keys():
        var entry = _wired[raw_id]
        var element_ref = entry.get("element", null)
        var element = element_ref.get_ref() if element_ref != null and element_ref.has_method("get_ref") else null
        var player_index = int(entry.get("player_index", -1))
        if not _usable(element):
            stale.append(raw_id)
            continue
        if not api.has_method("owns_player") or not bool(api.owns_player(player_index)):
            continue
        if not element.get_global_rect().has_point(mouse_pos):
            continue
        # Overlapping surfaces: an inventory element sits in front of its own
        # background controls, and the detail popup covers the grid. Without this
        # the smallest-area pick wins and hover leaks to whatever is behind.
        if _point_is_covered(element, mouse_pos):
            continue
        var rect = element.get_global_rect()
        var area = max(1.0, rect.size.x * rect.size.y)
        if best == null or area < best_area:
            var inventory_ref = entry.get("inventory", null)
            best = {
                "element": element,
                "inventory": inventory_ref.get_ref() if inventory_ref != null and inventory_ref.has_method("get_ref") else null,
                "player_index": player_index
            }
            best_area = area
    for raw_id in stale:
        _wired.erase(raw_id)
        _native_down.erase(raw_id)
    return best


# True when another surface drawn above `element` covers the point. Any non-wired
# ancestor of a wired element also counts, so a popup panel that hosts no buttons
# still blocks the inventory grid behind it.
func _point_is_covered(element: Control, point: Vector2) -> bool:
    for raw_id in _wired.keys():
        var entry = _wired[raw_id]
        var element_ref = entry.get("element", null)
        var other = element_ref.get_ref() if element_ref != null and element_ref.has_method("get_ref") else null
        if other == null or other == element:
            continue
        if not _usable(other) or not other.get_global_rect().has_point(point):
            continue
        var surface = _topmost_covering_ancestor(other, point)
        if surface == null:
            continue
        if not _paints_above(surface, element):
            continue
        if not _point_inside_clipping(surface, point):
            continue
        return true
    return false


func _topmost_covering_ancestor(control: Control, point: Vector2):
    var result = control
    var current = control.get_parent()
    while _live(current):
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


func _paints_above(higher: Control, lower: Control) -> bool:
    if higher == lower:
        return false
    var higher_layer = _canvas_layer_of(higher)
    var lower_layer = _canvas_layer_of(lower)
    if higher_layer != lower_layer:
        if higher_layer == null or lower_layer == null:
            return higher_layer != null
        return higher_layer.layer > lower_layer.layer
    var higher_chain = _index_chain(higher)
    var lower_chain = _index_chain(lower)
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


func _canvas_layer_of(control: Node):
    var current = control
    while _live(current):
        if current is CanvasLayer:
            return current
        current = current.get_parent()
    return null


func _index_chain(control: Node) -> Array:
    var chain := []
    var current = control
    while _live(current):
        chain.push_front(current)
        current = current.get_parent()
    return chain


func _point_inside_clipping(control: Control, point: Vector2) -> bool:
    var current = control.get_parent()
    while _live(current):
        if current is Control and current.rect_clip_content and not current.get_global_rect().has_point(point):
            return false
        current = current.get_parent()
    return true

func _usable(control) -> bool:
    if not _live(control) or not (control is Control) or not control.is_inside_tree() or not control.is_visible_in_tree():
        return false
    if control is BaseButton and control.disabled:
        return false
    return true

func _is_selection_scene(scene) -> bool:
    if not _live(scene):
        return false
    var path = str(scene.filename).to_lower()
    return path.find("character_selection") != -1 or path.find("weapon_selection") != -1


func _is_difficulty_scene(scene) -> bool:
    if not _live(scene):
        return false
    var path = str(scene.filename).to_lower()
    return path.find("difficulty") != -1


func _poll_difficulty_mouse(scene, api) -> void:
    var local_indices = api.get_local_player_indices() if api.has_method("get_local_player_indices") else []
    if typeof(local_indices) != TYPE_ARRAY or local_indices.empty():
        _reset_state()
        return
    var player_index = int(local_indices[0])
    if not api.has_method("owns_player") or not bool(api.owns_player(player_index)):
        _reset_state()
        return
    _gather_difficulty_buttons(scene, player_index)

    var hovered = _find_element_at_mouse(api)
    if hovered != null:
        var element = hovered.get("element", null)
        if _usable(element):
            var element_id = int(element.get_instance_id())
            if element_id != _hover_element_id:
                _hover_element_id = element_id
                _focus_element(scene, element, player_index, api)
    else:
        _hover_element_id = 0

    var mouse_down = Input.is_mouse_button_pressed(BUTTON_LEFT)
    if mouse_down and not _mouse_was_down:
        _mouse_down_element = hovered.get("element", null) if hovered != null else null
        _mouse_down_inventory = null
        _mouse_down_scene = scene
        _mouse_down_player = player_index
    elif not mouse_down and _mouse_was_down:
        var element = _mouse_down_element
        var pressed_scene = _mouse_down_scene
        _mouse_down_element = null
        _mouse_down_scene = null
        _mouse_down_player = -1
        if _usable(element) and pressed_scene == scene:
            var release_hit = _find_element_at_mouse(api)
            var same_element = release_hit != null and release_hit.get("element", null) == element
            var element_id = int(element.get_instance_id())
            if same_element and not bool(_native_down.get(element_id, false)):
                _focus_element(scene, element, player_index, api)
                if element is BaseButton:
                    if element.toggle_mode:
                        element.pressed = not element.pressed
                    element.emit_signal("pressed")
            _native_down.erase(element_id)
    _mouse_was_down = mouse_down


func _gather_difficulty_buttons(scene, player_index: int) -> void:
    var buttons := []
    _collect_controls(scene, buttons)
    for button in buttons:
        var element_id = int(button.get_instance_id())
        _wired[element_id] = {
            "element": weakref(button),
            "inventory": null,
            "scene": weakref(scene),
            "player_index": player_index
        }
        if button.mouse_filter == Control.MOUSE_FILTER_IGNORE:
            button.mouse_filter = Control.MOUSE_FILTER_STOP
        if button is BaseButton and not button.is_connected("button_down", self, "_on_native_button_down"):
            button.connect("button_down", self, "_on_native_button_down", [button])
        if not button.is_connected("gui_input", self, "_on_element_gui_input"):
            button.connect("gui_input", self, "_on_element_gui_input", [button, scene, player_index])

func _reset_state() -> void:
    _wired.clear()
    _native_down.clear()
    _mouse_down_element = null
    _mouse_down_inventory = null
    _mouse_down_scene = null
    _mouse_down_player = -1
    _hover_element_id = 0
    _selection_back_poll_armed = false
    _selection_back_poll_id = 0
    _mouse_was_down = Input.is_mouse_button_pressed(BUTTON_LEFT)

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
