extends "res://ui/menus/shop/coop_shop.gd"

# Enables mouse navigation for the locally owned online-shop panel only. Mouse
# hover updates that player's FocusEmulator, so BrotatoOnline's existing focus
# synchronization and purchase intercepts remain the single action pipeline.

const BO03_SHOP_MOUSE_WIRE_META := "better_online_mouse_wired"
const BO03_SHOP_FOCUS_GRANTED_META := "better_online_focus_mode_granted"
# Marks a buy button whose FOCUS_NONE was forced by us because the slot is empty,
# so that re-activation can restore it without clobbering vanilla's own state.
const BO03_SHOP_EMPTY_SLOT_META := "better_online_empty_slot_focus_guard"
# Published on the tree root by CoopPlusModal while one of our dialogs is up.
# The routing below polls input directly instead of consuming GUI events, so it
# cannot notice a CanvasLayer dialog on its own -- without this gate a click on a
# dialog button also activates the shop card behind it.
const BO03_MODAL_META := "bo_better_online_modal_open"
const BO_SETTINGS = preload("res://mods-unpacked/Brotato-CoopPlus/global/bo_settings.gd")
# 键鼠商店翻页：X = 往左（回商店/上一页），C = 往右（看属性/下一页）。
# 与手柄 LB/RB（ltrigger/rtrigger）等价，调用同一个 Carousel 翻页方法。
const SHOP_PREV_KEY := KEY_X
const SHOP_NEXT_KEY := KEY_C
const CP_PAD_DPAD_UP := 11
const CP_PAD_DPAD_DOWN := 12
const CP_PAD_LEFT_Y := 1

var _mouse_shop_api = null
var _mouse_shop_player_indices := []
var _mouse_shop_refresh_timer := 0.0
var _last_local_mouse_control_by_player := {}
var _last_local_mouse_target_by_player := {}
var _mouse_shop_menu_sync = null
var _wired_local_mouse_controls := {}
var _native_mouse_down_ids := {}
var _manual_mouse_was_down := false
var _manual_mouse_down_control = null
var _manual_mouse_down_player := -1
var _manual_hover_control_id := 0
var _send_it_service = null
# 空槽位跳过后的商店物品焦点链签名（按玩家），只在内容变化时重写邻居。
var _shop_item_focus_key_by_player := {}
# Reused between frames so the occlusion scan does not allocate per candidate.
var _occlusion_scratch := []
var _endless_focus_key_by_player := {}
var _cp_pad_down_prev := false
var _cp_pad_up_prev := false
var _cp_event_stick_down_prev := false
var _cp_event_stick_up_prev := false
# 上一帧各玩家的焦点控件。手柄按键到达时 FocusEmulator 会先处理；如果焦点
# 已经变了，说明它自己动过了，兜底逻辑不能再补一次，否则一次按键会连跳两格。
var _cp_pad_last_focus_by_player := {}


func _input(event: InputEvent) -> void:
    # 手柄方向键在商店边界（道具/武器/无尽/准备）用事件直接接管，不再只靠
    # _process 轮询：轮询对“上”方向的原始按键判断在部分手柄/驱动组合下会
    # 漏掉，原版 FocusEmulator 就会把“上”当成别的方向（例如道具栏里往左
    # 一格）或者不动。事件驱动绕过这个判断，且只在跨区边界真正动作。
    if event is InputEventJoypadButton:
        if event.pressed:
            var b = int(event.button_index)
            var joy_dir = 0
            # 用游戏自己的 ui_up/ui_down 动作判断，不用原始按键索引：
            # 部分 Xbox 手柄/驱动下 D-pad 上在原始枚举里会落到 12，和
            # 我们写死的 11/12 正好相反（“上”被当成“下”）。
            if _cp_event_matches_vertical_action(event, -1):
                joy_dir = -1
            elif _cp_event_matches_vertical_action(event, 1):
                joy_dir = 1
            ModLoaderLog.info("CoopPlus: shop joy button=%d device=%d dir=%d" % [b, int(event.device), joy_dir], "Brotato-CoopPlus-ShopPad")
            if joy_dir != 0:
                if _cp_event_pad_boundary(joy_dir):
                    if joy_dir > 0:
                        _cp_pad_down_prev = true
                    else:
                        _cp_pad_up_prev = true
                    get_viewport().set_input_as_handled()
        return
    if event is InputEventJoypadMotion:
        var motion_dir = 0
        if _cp_event_matches_vertical_action(event, -1):
            motion_dir = -1
        elif _cp_event_matches_vertical_action(event, 1):
            motion_dir = 1
        var down_now = motion_dir == 1
        var up_now = motion_dir == -1
        var stick_dir = 0
        if down_now and not _cp_event_stick_down_prev:
            stick_dir = 1
        elif up_now and not _cp_event_stick_up_prev:
            stick_dir = -1
        _cp_event_stick_down_prev = down_now
        _cp_event_stick_up_prev = up_now
        if stick_dir != 0:
            ModLoaderLog.info("CoopPlus: shop joy motion axis=%d value=%.2f dir=%d device=%d" % [int(event.axis), float(event.axis_value), stick_dir, int(event.device)], "Brotato-CoopPlus-ShopPad")
            if _cp_event_pad_boundary(stick_dir):
                if stick_dir > 0:
                    _cp_pad_down_prev = true
                else:
                    _cp_pad_up_prev = true
                get_viewport().set_input_as_handled()
        return
    if event is InputEventKey and event.pressed and not event.echo:
        var key = event.scancode
        if key != SHOP_PREV_KEY and key != SHOP_NEXT_KEY:
            key = event.physical_scancode
        if key == SHOP_PREV_KEY or key == SHOP_NEXT_KEY:
            if _bo_modal_is_open() or _has_focused_local_item_popup():
                return
            if _switch_shop_carousel(-1 if key == SHOP_PREV_KEY else 1):
                get_viewport().set_input_as_handled()
            return
    if not (event is InputEventMouseButton) or not event.pressed:
        return
    if event.button_index != BUTTON_WHEEL_UP and event.button_index != BUTTON_WHEEL_DOWN:
        return
    if not BO_SETTINGS.gate(self, "ENABLE_MOUSE_CONTROL") or _bo_modal_is_open():
        return
    var mouse_pos = get_viewport().get_mouse_position()
    if _is_mouse_over_any_local_item_popup(mouse_pos):
        return
    var direction = -1 if event.button_index == BUTTON_WHEEL_UP else 1
    for player_index in _shop_focus_guard_player_indices():
        if has_method("_get_gear_container"):
            var gear = _get_gear_container(int(player_index))
            if not _is_live_mouse_ref(gear):
                continue
            for property_name in ["weapons_container", "items_container"]:
                var inventory = gear.get(property_name) if property_name in gear else null
                if not _is_live_mouse_ref(inventory):
                    continue
                var scroll = inventory.get_node_or_null("ScrollSizeContainer/ScrollContainer")
                if not _is_live_mouse_ref(scroll) or not scroll.is_visible_in_tree():
                    continue
                if not scroll.get_global_rect().has_point(mouse_pos):
                    continue
                # 道具栏是横向滚动（GridContainer 一行 + 横向滚动条），只改
                # scroll_vertical 时滚轮完全没反应；两个轴都按各自的步长推进，
                # 内容不溢出的轴会被 ScrollContainer 自己夹在 0，不会乱动。
                var horizontal_step = max(48.0, scroll.rect_size.x * 0.25)
                var vertical_step = max(48.0, scroll.rect_size.y * 0.25)
                scroll.scroll_horizontal += int(horizontal_step) * direction
                scroll.scroll_vertical += int(vertical_step) * direction
                get_viewport().set_input_as_handled()
                return

func _ready() -> void:
    call_deferred("_send_it_wire")
    set_process(true)
    set_process_input(true)
    call_deferred("_refresh_online_mouse_controls", true)


func _switch_shop_carousel(direction: int) -> bool:
    if not is_inside_tree():
        return false
    if has_node("Content"):
        var content = get_node("Content")
        if content is CanvasItem and not content.visible:
            return false
    var switched := false
    for player_index in _shop_focus_guard_player_indices():
        if not has_method("_get_coop_player_container"):
            continue
        var player_container = _get_coop_player_container(int(player_index))
        if not _is_live_mouse_ref(player_container):
            continue
        var carousel = player_container.get_node_or_null("MarginContainer/Carousel")
        if not _is_live_mouse_ref(carousel):
            continue
        var method_name = "_on_ArrowRight_pressed" if direction > 0 else "_on_ArrowLeft_pressed"
        if carousel.has_method(method_name):
            carousel.call(method_name)
        else:
            var arrow_name = "ArrowRight" if direction > 0 else "ArrowLeft"
            var arrow = player_container.find_node(arrow_name, true, false)
            if arrow is BaseButton and not arrow.disabled and arrow.is_visible_in_tree():
                arrow.emit_signal("pressed")
        switched = true
    return switched

func _cp_pad_poll() -> void:
    # 弹窗或库存物品确认页（赠送/合成/丢弃/机械化选择）打开时，手柄方向键
    # 交给原版/FocusEmulator 在该弹窗内部走；我们的商店兜底只在商店页面上
    # 生效，否则会把焦点从弹窗按钮上带走。
    if _bo_modal_is_open() or _cp_inventory_popup_has_gui_focus() or _has_focused_local_item_popup():
        _cp_pad_down_prev = false
        _cp_pad_up_prev = false
        _cp_pad_last_focus_by_player.clear()
        return
    var pressed_down := _cp_any_vertical_action_held(1)
    var pressed_up := _cp_any_vertical_action_held(-1)
    if pressed_down and not _cp_pad_down_prev:
        _cp_handle_pad_nav(1)
    if pressed_up and not _cp_pad_up_prev:
        _cp_handle_pad_nav(-1)
    _cp_pad_down_prev = pressed_down
    _cp_pad_up_prev = pressed_up
    _cp_pad_remember_focus()


func _cp_pad_remember_focus() -> void:
    for player_index in _shop_focus_guard_player_indices():
        var pidx = int(player_index)
        var fe = Utils.get_focus_emulator(pidx)
        if not _is_live_mouse_ref(fe):
            continue
        var current = fe.get("focused_control") if "focused_control" in fe else null
        if _is_live_mouse_ref(current):
            _cp_pad_last_focus_by_player[pidx] = current
        else:
            _cp_pad_last_focus_by_player.erase(pidx)


# 手柄方向键/左摇杆的兜底移动。FocusEmulator 的选人/商店焦点导航在
# “道具栏最下面一行 → 无尽/准备”和“属性页 准备完毕 → 属性面板”这两处
# 不可靠（focus_neighbour 被库存脚本重写/目标不在当前焦点树内时直接不动）。
# 这里在 FocusEmulator 自己处理完输入后，只在确实该跨区且它没动时补一次，
# 直接调用游戏自己的 Utils.focus_player_control，并把焦点同步排队给 six666。
# 库存物品弹窗真正的“模态”判断看当前 GUI 焦点是否在弹窗按钮里，而不是看
# 弹窗节点的 _focused/_is_inventory_element 残留标志；否则玩家用鼠标点过
# 一次库存物品后，这两个标志可能一直为真，手柄在道具栏/无尽/准备之间的
# 兜底整段失效（第 20 波尤其明显）。
func _cp_inventory_popup_has_gui_focus() -> bool:
    var owner = get_viewport().gui_get_focus_owner()
    if owner == null or not is_instance_valid(owner):
        return false
    if not (owner is Control) or not owner.is_visible_in_tree():
        # 弹窗隐藏后 Godot 不一定马上把 GUI 焦点交给新控件；隐藏按钮仍可能是
        # focus owner。若只看祖先不看可见性，玩家点过一次库存物品/机械化后
        # 手柄兜底会永久被误停用。
        return false
    return _is_control_in_any_local_item_popup(owner)


# 按游戏动作判断上/下：ui_up / ui_down 及各个按设备生成的 ui_up_<device>、
# ui_down_<device>。方向和按键索引完全交给 InputMap，避免不同手柄/驱动下
# 的原始按钮或轴符号差异导致上当成下。
func _cp_event_matches_vertical_action(event, direction: int) -> bool:
    var prefix = "ui_up" if direction < 0 else "ui_down"
    for action in InputMap.get_actions():
        var action_name = str(action)
        if action_name != prefix and not action_name.begins_with(prefix + "_"):
            continue
        if event.is_action(action_name):
            return true
    return false


func _cp_any_vertical_action_held(direction: int) -> bool:
    var prefix = "ui_up" if direction < 0 else "ui_down"
    for action in InputMap.get_actions():
        var action_name = str(action)
        if action_name != prefix and not action_name.begins_with(prefix + "_"):
            continue
        if Input.is_action_pressed(action_name):
            return true
    return false


# 事件版的方向键边界移动：只看当前焦点所在位置是否已经到了跨区边界，
# 到了就把焦点移到目标，返回是否动作。不比较上一帧焦点，因此不依赖
# FocusEmulator 先处理还是后处理；同一按键也不会被轮询再补一次。
func _cp_shop_item_target_above_weapons(player_index: int):
    if not has_method("_get_shop_items_container"):
        return null
    var container = _get_shop_items_container(player_index)
    if not _is_live_mouse_ref(container):
        return null
    var shop_items = container.get("_shop_items") if "_shop_items" in container else null
    if typeof(shop_items) != TYPE_ARRAY:
        return null
    var target = null
    for shop_item in shop_items:
        if not _is_live_mouse_ref(shop_item):
            continue
        var button = shop_item.get("_button") if "_button" in shop_item else null
        if _is_shop_control_focusable(button):
            target = button
    return target


func _cp_event_pad_boundary(direction: int) -> bool:
    # 库存物品弹窗（合成/丢弃/赠送/机械化）打开期间，上下键必须留给弹窗
    # 自己的按钮/滚动区；否则 FocusEmulator.focused_control 还可能指着武器格，
    # 会把“上”当成从武器栏跨到商店卡，直接跳出合成弹窗。
    if _bo_modal_is_open() or _cp_inventory_popup_has_gui_focus() or _has_focused_local_item_popup():
        return false
    if not has_method("_get_coop_player_container") or not has_method("_get_gear_container"):
        return false
    var moved := false
    for player_index in _shop_focus_guard_player_indices():
        var pidx = int(player_index)
        var fe = Utils.get_focus_emulator(pidx)
        if not _is_live_mouse_ref(fe):
            continue
        var current = fe.get("focused_control") if "focused_control" in fe else null
        if not _is_live_mouse_ref(current) or not (current is Control):
            continue
        var player_container = _get_coop_player_container(pidx)
        if not _is_live_mouse_ref(player_container):
            continue
        var gear = _get_gear_container(pidx)
        if not _is_live_mouse_ref(gear):
            continue
        var items_container = gear.get("items_container") if "items_container" in gear else null
        var weapons_container = gear.get("weapons_container") if "weapons_container" in gear else null
        var items_elements = _inventory_elements_node(items_container)
        var weapons_elements = _inventory_elements_node(weapons_container)
        var go_button = _get_go_button(pidx) if has_method("_get_go_button") else null
        var endless = player_container.get_node_or_null("%EndlessButton")
        if endless == null:
            endless = player_container.find_node("EndlessButton", true, false)
        var in_items = _cp_is_descendant_of(current, items_elements)
        var in_weapons = _cp_is_descendant_of(current, weapons_elements)
        var target = null
        if direction > 0:
            if in_weapons and _cp_is_bottom_row(current, weapons_elements):
                target = _cp_first_focusable(items_elements)
                if target == null:
                    target = _cp_shop_down_target(endless, go_button)
            elif in_items and _cp_is_bottom_row(current, items_elements):
                target = _cp_shop_down_target(endless, go_button)
            elif _is_live_mouse_ref(endless) and current == endless:
                target = go_button
        else:
            if _is_live_mouse_ref(go_button) and current == go_button:
                var stats = _cp_visible_stats_container(player_container)
                if stats != null:
                    stats.focus_mode = Control.FOCUS_ALL
                    stats.focus_neighbour_bottom = stats.get_path_to(go_button)
                    target = stats
                else:
                    target = _cp_shop_down_target(endless, null)
                    if target == null:
                        target = _cp_last_visible_focusable(items_elements)
                    if target == null:
                        target = _cp_last_visible_focusable(weapons_elements)
            elif _is_live_mouse_ref(endless) and current == endless:
                target = _cp_last_visible_focusable(items_elements)
                if target == null:
                    target = _cp_last_visible_focusable(weapons_elements)
            elif in_items and _cp_is_top_row(current, items_elements):
                target = _cp_weapon_above_target(weapons_elements, current)
            elif in_weapons and _cp_is_top_row(current, weapons_elements):
                target = _cp_shop_item_target_above_weapons(pidx)
        if _is_live_mouse_ref(target) and target != current:
            _cp_focus_shop_target(target, pidx, fe)
            moved = true
    return moved


func _cp_handle_pad_nav(direction: int) -> void:
    for player_index in _shop_focus_guard_player_indices():
        var pidx = int(player_index)
        var fe = Utils.get_focus_emulator(pidx)
        if not _is_live_mouse_ref(fe):
            continue
        var current = fe.get("focused_control") if "focused_control" in fe else null
        if not _is_live_mouse_ref(current) or not (current is Control):
            continue
        if not has_method("_get_coop_player_container") or not has_method("_get_gear_container"):
            continue
        var player_container = _get_coop_player_container(pidx)
        if not _is_live_mouse_ref(player_container):
            continue
        var gear = _get_gear_container(pidx)
        if not _is_live_mouse_ref(gear):
            continue
        var items_container = gear.get("items_container") if "items_container" in gear else null
        var weapons_container = gear.get("weapons_container") if "weapons_container" in gear else null
        var items_elements = _inventory_elements_node(items_container)
        var weapons_elements = _inventory_elements_node(weapons_container)
        var go_button = _get_go_button(pidx) if has_method("_get_go_button") else null
        var endless = player_container.get_node_or_null("%EndlessButton")
        if endless == null:
            endless = player_container.find_node("EndlessButton", true, false)
        var in_items = _cp_is_descendant_of(current, items_elements)
        var in_weapons = _cp_is_descendant_of(current, weapons_elements)
        var previous_focus = _cp_pad_last_focus_by_player.get(pidx, null)
        ModLoaderLog.info("CoopPlus: shop pad dir=%d player=%d current=%s in_items=%s in_weapons=%s endless=%s go=%s prev=%s" % [direction, pidx, str(current.get_path()), str(in_items), str(in_weapons), str(endless != null and endless == current), str(go_button == current), str(previous_focus.get_path()) if _is_live_mouse_ref(previous_focus) and previous_focus is Node else "null"], "Brotato-CoopPlus-ShopPad")
        if _is_live_mouse_ref(previous_focus) and previous_focus != current:
            # 只有 FocusEmulator 在同一个库存容器内部把焦点移了一行（多行
            # 武器/道具）时才跳过，避免一次按键连跳两格。若它移到了无尽/
            # 准备按钮，下面基于 current 的分支本来就不会再触发；不能因为
            # 焦点变了就无条件跳过，否则在特殊边界上会漏掉兜底。
            var prev_in_items = _cp_is_descendant_of(previous_focus, items_elements)
            var prev_in_weapons = _cp_is_descendant_of(previous_focus, weapons_elements)
            if (prev_in_items and in_items) or (prev_in_weapons and in_weapons):
                continue
        if direction > 0:
            if in_weapons and _cp_is_bottom_row(current, weapons_elements):
                var target = _cp_first_focusable(items_elements)
                if target == null:
                    target = _cp_shop_down_target(endless, go_button)
                _cp_focus_shop_target(target, pidx, fe)
            elif in_items and _cp_is_bottom_row(current, items_elements):
                _cp_focus_shop_target(_cp_shop_down_target(endless, go_button), pidx, fe)
            elif _is_live_mouse_ref(endless) and current == endless:
                _cp_focus_shop_target(go_button, pidx, fe)
        else:
            if _is_live_mouse_ref(go_button) and current == go_button:
                var stats = _cp_visible_stats_container(player_container)
                if stats != null:
                    stats.focus_mode = Control.FOCUS_ALL
                    if _is_live_mouse_ref(go_button):
                        stats.focus_neighbour_bottom = stats.get_path_to(go_button)
                    _cp_focus_shop_target(stats, pidx, fe)
                    continue
                var up_target = _cp_shop_down_target(endless, null)
                if up_target == null:
                    up_target = _cp_last_visible_focusable(items_elements)
                if up_target == null:
                    up_target = _cp_last_visible_focusable(weapons_elements)
                _cp_focus_shop_target(up_target, pidx, fe)
            elif _is_live_mouse_ref(endless) and current == endless:
                var up_target = _cp_last_visible_focusable(items_elements)
                if up_target == null:
                    up_target = _cp_last_visible_focusable(weapons_elements)
                _cp_focus_shop_target(up_target, pidx, fe)
            elif in_items and _cp_is_top_row(current, items_elements):
                # 道具栏顶行往上回到武器栏：优先同一列，其次取横坐标最近的格子。
                _cp_focus_shop_target(_cp_weapon_above_target(weapons_elements, current), pidx, fe)
            elif in_weapons and _cp_is_top_row(current, weapons_elements):
                # 武器栏顶行往上回到最下面那张商店卡，再往上由原版接刷新。
                _cp_focus_shop_target(_cp_shop_item_target_above_weapons(pidx), pidx, fe)


func _cp_shop_down_target(endless, go_button):
    if _is_live_mouse_ref(endless) and endless is Control and endless.is_visible_in_tree():
        if not (endless is BaseButton and endless.disabled):
            endless.focus_mode = Control.FOCUS_ALL
            return endless
    if _is_live_mouse_ref(go_button) and go_button is Control and go_button.is_visible_in_tree():
        return go_button
    return null


func _cp_visible_stats_container(player_container):
    for name in ["PrimaryStatsContainer", "SecondaryStatsContainer"]:
        var stats = player_container.find_node(name, true, false)
        if stats is Control and stats.is_visible_in_tree():
            return stats
    return null


func _cp_first_focusable(elements):
    if not _is_live_mouse_ref(elements):
        return null
    for child in elements.get_children():
        if _is_inventory_focus_target(child):
            return child
    return null


func _cp_last_focusable(elements):
    if not _is_live_mouse_ref(elements):
        return null
    var target = null
    for child in elements.get_children():
        if _is_inventory_focus_target(child):
            target = child
    return target


# 优先取 ScrollContainer 可视区内的最后一格，避免把焦点丢到水平/垂直滚动
# 容器外面看不见的格子上（看起来像焦点消失了）。
func _cp_last_visible_focusable(elements):
    if not _is_live_mouse_ref(elements):
        return null
    var scroll = elements.get_parent()
    var view = scroll.get_global_rect() if _is_live_mouse_ref(scroll) and scroll is Control else Rect2()
    var target = null
    for child in elements.get_children():
        if not _is_inventory_focus_target(child):
            continue
        if view.size.x > 0.0 and view.size.y > 0.0 and not view.intersects(child.get_global_rect()):
            continue
        target = child
    if target == null:
        return _cp_last_focusable(elements)
    return target


func _cp_is_bottom_row(control, elements) -> bool:
    if not _is_live_mouse_ref(control) or not _is_live_mouse_ref(elements):
        return false
    if not (control is Control):
        return false
    var max_bottom := -INF
    var found := false
    for child in elements.get_children():
        if _is_inventory_focus_target(child):
            found = true
            max_bottom = max(max_bottom, child.get_global_rect().end.y)
    if not found:
        return false
    return control.get_global_rect().end.y >= max_bottom - 8.0


func _cp_is_top_row(control, elements) -> bool:
    if not _is_live_mouse_ref(control) or not _is_live_mouse_ref(elements):
        return false
    if not (control is Control):
        return false
    var min_top := INF
    var found := false
    for child in elements.get_children():
        if _is_inventory_focus_target(child):
            found = true
            min_top = min(min_top, child.get_global_rect().position.y)
    if not found:
        return false
    return control.get_global_rect().position.y <= min_top + 8.0


# 从道具栏顶行往上回到武器栏时，落到武器栏最下面一行里横坐标最近的一格。
func _cp_weapon_above_target(elements, reference):
    if not _is_live_mouse_ref(elements):
        return null
    var max_bottom := -INF
    var found := false
    for child in elements.get_children():
        if _is_inventory_focus_target(child):
            found = true
            max_bottom = max(max_bottom, child.get_global_rect().end.y)
    if not found:
        return null
    var ref_rect = reference.get_global_rect() if _is_live_mouse_ref(reference) and reference is Control else Rect2()
    var ref_center = ref_rect.position.x + ref_rect.size.x * 0.5
    var best = null
    var best_distance := INF
    for child in elements.get_children():
        if not _is_inventory_focus_target(child):
            continue
        var rect = child.get_global_rect()
        if rect.end.y < max_bottom - 8.0:
            continue
        var distance = abs(rect.position.x + rect.size.x * 0.5 - ref_center)
        if distance < best_distance:
            best_distance = distance
            best = child
    if best == null:
        return _cp_last_focusable(elements)
    return best


func _cp_is_descendant_of(control, ancestor) -> bool:
    if not _is_live_mouse_ref(control) or not _is_live_mouse_ref(ancestor):
        return false
    var current = control
    while _is_live_mouse_ref(current):
        if current == ancestor:
            return true
        current = current.get_parent()
    return false


func _cp_focus_shop_target(target, player_index: int, focus_emulator) -> void:
    if not _is_live_mouse_ref(target) or not (target is Control):
        return
    if target.focus_mode == Control.FOCUS_NONE:
        target.focus_mode = Control.FOCUS_ALL
    Utils.focus_player_control(target, player_index, focus_emulator)
    var menu_sync = _get_mouse_shop_menu_sync()
    if _is_live_mouse_ref(menu_sync) and menu_sync.has_method("_queue_shop_focus_from_control"):
        menu_sync._queue_shop_focus_from_control(self, player_index, target)


func _process(delta: float) -> void:
    # Gamepad焦点链和空槽位守卫不依赖鼠标开关，必须在下面的鼠标门禁之前跑；
    # 否则关闭鼠标操作时，道具→无尽/准备 的焦点修复会整个停掉。
    _apply_empty_slot_focus_guard()
    _cp_pad_poll()
    # Only the mouse routing is gated here. The gift/offer wiring also lives in
    # this file (`_send_it_wire` and friends) and must stay active regardless, so
    # this early return deliberately only stops the mouse polling below.
    if not BO_SETTINGS.gate(self, "ENABLE_MOUSE_CONTROL"):
        _manual_hover_control_id = 0
        _manual_mouse_down_control = null
        _manual_mouse_down_player = -1
        _manual_mouse_was_down = Input.is_mouse_button_pressed(BUTTON_LEFT)
        _native_mouse_down_ids.clear()
        return
    # A CoopPlus dialog (offer confirm / target picker) is up. Stand down
    # completely: keep polling would re-focus shop controls and fire shop actions
    # underneath the dialog, because this router reads input directly rather than
    # through GUI events. Wired state is left intact so nothing needs re-wiring
    # when the dialog closes.
    if _bo_modal_is_open():
        _manual_hover_control_id = 0
        _manual_mouse_down_control = null
        _manual_mouse_down_player = -1
        _manual_mouse_was_down = Input.is_mouse_button_pressed(BUTTON_LEFT)
        _native_mouse_down_ids.clear()
        return
    _mouse_shop_refresh_timer += delta
    if _mouse_shop_refresh_timer >= 0.25:
        _mouse_shop_refresh_timer = 0.0
        _refresh_online_mouse_controls(false)
    _poll_shop_mouse_fallback()

func _bo_modal_is_open() -> bool:
    var tree = get_tree()
    if tree == null or tree.root == null:
        return false
    return tree.root.has_meta(BO03_MODAL_META) and bool(tree.root.get_meta(BO03_MODAL_META))

func _get_mouse_shop_api():
    if _is_live_mouse_ref(_mouse_shop_api):
        return _mouse_shop_api
    var tree = get_tree()
    if tree == null:
        return null
    for node in tree.get_nodes_in_group("brotato_online_api"):
        _mouse_shop_api = node
        return node
    return null

func _refresh_online_mouse_controls(force: bool = false) -> void:
    var api = _get_mouse_shop_api()
    if api == null or not api.has_method("is_online") or not bool(api.is_online()):
        return
    var local_indices = api.get_local_player_indices() if api.has_method("get_local_player_indices") else []
    if typeof(local_indices) != TYPE_ARRAY:
        return
    var normalized := []
    for index_value in local_indices:
        var player_index = int(index_value)
        if player_index >= 0 and not normalized.has(player_index):
            normalized.append(player_index)
    normalized.sort()
    if not force and normalized == _mouse_shop_player_indices:
        for player_index in normalized:
            _wire_local_player_mouse_controls(int(player_index))
        return
    _mouse_shop_player_indices = normalized
    for player_index in normalized:
        _wire_local_player_mouse_controls(int(player_index))

func _wire_local_player_mouse_controls(player_index: int) -> void:
    var controls := []
    if has_method("_get_shop_items_container"):
        var shop_items_container = _get_shop_items_container(player_index)
        _collect_shop_item_controls(shop_items_container, controls)
        _collect_mouse_buttons(shop_items_container, controls)
    if has_method("_get_gear_container"):
        var gear = _get_gear_container(player_index)
        if _is_live_mouse_ref(gear):
            for property_name in ["weapons_container", "items_container"]:
                var inventory_container = gear.get(property_name)
                if _is_live_mouse_ref(inventory_container):
                    if "mouse_focus_enabled" in inventory_container and not bool(inventory_container.mouse_focus_enabled):
                        inventory_container.mouse_focus_enabled = true
                    var elements = _inventory_elements_node(inventory_container)
                    _collect_inventory_element_controls(elements, controls)
                    _collect_mouse_buttons(elements, controls)
    if has_method("_get_reroll_button"):
        _append_mouse_button(_get_reroll_button(player_index), controls)
    if has_method("_get_go_button"):
        _append_mouse_button(_get_go_button(player_index), controls)

    var player_container = _get_coop_player_container(player_index) if has_method("_get_coop_player_container") else null
    if _is_live_mouse_ref(player_container):
        for optional_name in ["ArrowLeft", "ArrowRight", "EndlessButton"]:
            var optional = player_container.get_node_or_null("%" + optional_name)
            if optional == null:
                optional = player_container.find_node(optional_name, true, false)
            _append_mouse_button(optional, controls)

    for control in controls:
        _wire_mouse_button(control, player_index)
    _wire_local_item_popup(player_index)
    _sync_shop_focus_modes()
    _repair_local_mouse_focus(player_index)

func _get_owning_shop_item(control):
    var current = control
    while _is_live_mouse_ref(current):
        if "active" in current and current.has_method("deactivate") and current.has_method("set_shop_item"):
            return current
        current = current.get_parent()
    return null

func _is_shop_item_active(shop_item) -> bool:
    if not _is_live_mouse_ref(shop_item):
        return true
    return bool(shop_item.get("active"))

func _is_shop_control_focusable(control) -> bool:
    if not _is_usable_mouse_target(control):
        return false
    var shop_item = _get_owning_shop_item(control)
    if shop_item != null and not _is_shop_item_active(shop_item):
        return false
    return true

func _sync_shop_focus_modes() -> void:
    var stale := []
    for raw_id in _wired_local_mouse_controls.keys():
        var entry = _wired_local_mouse_controls[raw_id]
        var ref = entry.get("control", null) if typeof(entry) == TYPE_DICTIONARY else null
        var control = ref.get_ref() if ref != null and ref.has_method("get_ref") else null
        if not _is_live_mouse_ref(control):
            stale.append(raw_id)
            continue
        var shop_item = _get_owning_shop_item(control)
        if shop_item != null and not _is_shop_item_active(shop_item):
            if control.has_meta(BO03_SHOP_FOCUS_GRANTED_META):
                control.focus_mode = Control.FOCUS_NONE
                control.remove_meta(BO03_SHOP_FOCUS_GRANTED_META)
            continue
        if control.focus_mode == Control.FOCUS_NONE:
            control.focus_mode = Control.FOCUS_ALL
            control.set_meta(BO03_SHOP_FOCUS_GRANTED_META, true)
    for raw_id in stale:
        _wired_local_mouse_controls.erase(raw_id)
        _native_mouse_down_ids.erase(raw_id)


# Vanilla `ShopItem.deactivate()` only calls `Button.disable()`; it never touches
# `focus_mode`, and Godot's `disable()` does not reset `FOCUS_ALL`. The slot keeps
# its buy button in the focus chain, so the keyboard/gamepad cursor can land on a
# blank card and stall. The container's own `get_focus_control()` filter cannot
# help: it only covers focus that vanilla assigns, while step-by-step movement goes
# through `focus_neighbour` nodes resolved by the FocusEmulator.
#
# The mouse-wiring table cannot be used to find these slots -- it is built while
# the shop is entering the tree, so a slot emptied by a later purchase is not in it.
# Scan the container instead, every frame. The cost is four `active` reads per
# player per frame, and a write only happens on an actual transition.
func _apply_empty_slot_focus_guard() -> void:
    for player_index in _shop_focus_guard_player_indices():
        var container = _get_shop_items_container(player_index) if has_method("_get_shop_items_container") else null
        if not _is_live_mouse_ref(container):
            continue
        var shop_items = container.get("_shop_items") if "_shop_items" in container else null
        if typeof(shop_items) != TYPE_ARRAY:
            continue
        var active_buttons := []
        for shop_item in shop_items:
            if not _is_live_mouse_ref(shop_item):
                continue
            var button = shop_item.get("_button") if "_button" in shop_item else null
            if not _is_live_mouse_ref(button):
                continue
            var active := _is_shop_item_active(shop_item)
            if active:
                # Never fight the lock/selection flow, which legitimately drops
                # focus to FOCUS_NONE while the player inspects an inventory item.
                if bool(button.get_meta(BO03_SHOP_EMPTY_SLOT_META, false)):
                    button.focus_mode = Control.FOCUS_ALL
                    button.remove_meta(BO03_SHOP_EMPTY_SLOT_META)
                active_buttons.append(button)
            else:
                if button.focus_mode != Control.FOCUS_NONE:
                    button.focus_mode = Control.FOCUS_NONE
                    button.set_meta(BO03_SHOP_EMPTY_SLOT_META, true)
        _rewire_shop_item_focus_chain(player_index, container, shop_items, active_buttons)
        # inventory 自己会在聚焦/元素变化时重写焦点邻居，所以焦点出口每帧
        # 都重新压回去（`_rewire_endless_focus_chain` 不再走缓存早退）。
        _rewire_endless_focus_chain(player_index)


# 商店物品是竖排 4 张卡；买到中间某一格后，空格子的按钮被设为 FOCUS_NONE。
# 手柄往下走时若顺着相邻槽位的焦点链会撞上这个不可聚焦的空格而停住。
# 这里把当前所有可买的卡片按上下顺序重新串起来：上一张/下一张只指向另一张
# 可买的卡，跳过空格；最上面接 Reroll，最下面接物品栏第一格（没有就接 Go）。
func _rewire_shop_item_focus_chain(player_index: int, container, shop_items: Array, active_buttons: Array) -> void:
    var upper = _shop_item_upper_boundary(player_index)
    var lower = _shop_item_lower_boundary(player_index)
    var key_parts := [str(container.get_instance_id())]
    for button in active_buttons:
        key_parts.append(str(button.get_instance_id()))
    key_parts.append(str(upper.get_instance_id()) if upper != null else "-")
    key_parts.append(str(lower.get_instance_id()) if lower != null else "-")
    var key := "|".join(key_parts)
    if str(_shop_item_focus_key_by_player.get(player_index, "")) == key:
        return
    _shop_item_focus_key_by_player[player_index] = key
    for shop_item in shop_items:
        if not _is_live_mouse_ref(shop_item):
            continue
        var button = shop_item.get("_button") if "_button" in shop_item else null
        if not _is_live_mouse_ref(button):
            continue
        button.focus_neighbour_top = NodePath("")
        button.focus_neighbour_bottom = NodePath("")
    for index in range(active_buttons.size()):
        var button = active_buttons[index]
        var previous = active_buttons[index - 1] if index > 0 else upper
        var next = active_buttons[index + 1] if index < active_buttons.size() - 1 else lower
        if previous != null and _is_live_mouse_ref(previous):
            button.focus_neighbour_top = button.get_path_to(previous)
        if next != null and _is_live_mouse_ref(next):
            button.focus_neighbour_bottom = button.get_path_to(next)


func _shop_item_upper_boundary(player_index: int):
    if has_method("_get_reroll_button"):
        var reroll = _get_reroll_button(player_index)
        if _is_shop_control_focusable(reroll):
            return reroll
    return null


func _shop_item_lower_boundary(player_index: int):
    if has_method("_get_gear_container"):
        var gear = _get_gear_container(player_index)
        if _is_live_mouse_ref(gear):
            for property_name in ["weapons_container", "items_container"]:
                var inventory = gear.get(property_name) if property_name in gear else null
                if not _is_live_mouse_ref(inventory):
                    continue
                var elements = _inventory_elements_node(inventory)
                if not _is_live_mouse_ref(elements):
                    continue
                for child in elements.get_children():
                    if _is_inventory_focus_target(child):
                        return child
    if has_method("_get_go_button"):
        var go_button = _get_go_button(player_index)
        if _is_shop_control_focusable(go_button):
            return go_button
    return null


func _is_inventory_focus_target(control) -> bool:
    if not _is_live_mouse_ref(control) or not (control is Control):
        return false
    if not control.is_inside_tree() or not control.is_visible_in_tree():
        return false
    if control is BaseButton and control.disabled:
        return false
    return control.focus_mode != Control.FOCUS_NONE


# The guard must run even when no local player index could be resolved. When the
# online API is not ready yet `_mouse_shop_player_indices` is empty, but local
# keyboard players still collide with empty slots. In that case cover every
# player the run actually has.
func _shop_focus_guard_player_indices() -> Array:
    if not _mouse_shop_player_indices.empty():
        return _mouse_shop_player_indices
    var indices := []
    # Explicit type on purpose: `RunData` has no inferred script type, so the
    # ternary's value type cannot be resolved and `:=` fails with
    # "The assigned value doesn't have a set type; the variable type can't be
    # inferred" -- which is a Parse Error and kills this whole extension.
    var count: int = RunData.get_player_count() if RunData != null else 0
    for player_index in count:
        indices.append(player_index)
    return indices


func _find_shop_focus_fallback_control(player_index: int):
    if has_method("_get_shop_items_container"):
        var container = _get_shop_items_container(player_index)
        if _is_live_mouse_ref(container):
            var shop_items = container.get("_shop_items") if "_shop_items" in container else null
            if typeof(shop_items) == TYPE_ARRAY:
                for shop_item in shop_items:
                    if not _is_shop_item_active(shop_item):
                        continue
                    var button = shop_item.get("_button") if "_button" in shop_item else null
                    if _is_shop_control_focusable(button):
                        return button
    if has_method("_get_reroll_button"):
        var reroll_button = _get_reroll_button(player_index)
        if _is_shop_control_focusable(reroll_button):
            return reroll_button
    if has_method("_get_go_button"):
        var go_button = _get_go_button(player_index)
        if _is_shop_control_focusable(go_button):
            return go_button
    return null

func _repair_local_mouse_focus(player_index: int) -> void:
    if _bo_modal_is_open():
        return
    var api = _get_mouse_shop_api()
    if api == null or not api.has_method("owns_player") or not bool(api.owns_player(player_index)):
        return
    var focus_emulator = Utils.get_focus_emulator(player_index)
    if not _is_live_mouse_ref(focus_emulator):
        return
    if focus_emulator.has_meta("bo_player_list_modal_input_suspended") and bool(focus_emulator.get_meta("bo_player_list_modal_input_suspended")):
        return

    var menu_sync = _get_mouse_shop_menu_sync()
    var current = focus_emulator.get("focused_control") if "focused_control" in focus_emulator else null
    if _is_live_mouse_ref(current) and current is Control and current.is_visible_in_tree():
        var current_shop_item = _get_owning_shop_item(current)
        if current_shop_item != null and not _is_shop_item_active(current_shop_item):
            _last_local_mouse_control_by_player.erase(player_index)
            _last_local_mouse_target_by_player.erase(player_index)
            var replacement = _find_shop_focus_fallback_control(player_index)
            if replacement != null:
                _focus_local_shop_control(replacement, player_index)
            return
        var current_target = _get_online_shop_target(menu_sync, current, player_index)
        if current_target != "":
            _last_local_mouse_control_by_player[player_index] = current
            _last_local_mouse_target_by_player[player_index] = current_target
            return
        if _is_control_in_local_item_popup(current, player_index):
            return

    var target = _last_local_mouse_control_by_player.get(player_index, null)
    if not _is_shop_control_focusable(target):
        target = _resolve_last_online_shop_target(menu_sync, player_index)
    if not _is_shop_control_focusable(target):
        target = _find_shop_focus_fallback_control(player_index)
    if not _is_shop_control_focusable(target):
        return
    Utils.focus_player_control(target, player_index, focus_emulator)

func _wire_local_item_popup(player_index: int) -> void:
    if not has_method("_get_item_popup"):
        return
    var item_popup = _get_item_popup(player_index)
    if not _is_live_mouse_ref(item_popup):
        return
    if not item_popup.is_connected("visibility_changed", self, "_on_local_item_popup_visibility_changed"):
        item_popup.connect("visibility_changed", self, "_on_local_item_popup_visibility_changed", [player_index])
    _wire_item_popup_buttons(player_index, item_popup)


func _wire_item_popup_buttons(player_index: int, item_popup) -> void:
    # The shop's detail popup hosts the combine/recycle/cancel action buttons and
    # CoopPlus's per-recipient send buttons. Fold them into the same mouse
    # wiring as the rest of the shop so hover focuses and clicks reach them.
    if item_popup == null:
        return
    var popup_buttons := []
    _collect_mouse_buttons(item_popup, popup_buttons)
    for control in popup_buttons:
        _wire_mouse_button(control, player_index)

func _on_local_item_popup_visibility_changed(player_index: int) -> void:
    call_deferred("_repair_local_mouse_focus_after_event", player_index, -1, 2)

func _repair_local_mouse_focus_after_event(player_index: int, expected_control_id: int = -1, remaining_frames: int = 1) -> void:
    if expected_control_id >= 0:
        var last_control = _last_local_mouse_control_by_player.get(player_index, null)
        if _is_live_mouse_ref(last_control) and int(last_control.get_instance_id()) != expected_control_id:
            return
    _repair_local_mouse_focus(player_index)
    if remaining_frames > 0:
        call_deferred("_repair_local_mouse_focus_after_event", player_index, expected_control_id, remaining_frames - 1)

func _get_online_shop_target(menu_sync, control, player_index: int) -> String:
    if not _is_live_mouse_ref(menu_sync) or not menu_sync.has_method("_get_shop_focus_target_info") or not _is_live_mouse_ref(control):
        return ""
    var info = menu_sync._get_shop_focus_target_info(self, player_index, control)
    if typeof(info) == TYPE_DICTIONARY:
        return str(info.get("target", ""))
    return ""

func _resolve_last_online_shop_target(menu_sync, player_index: int):
    var target_key = str(_last_local_mouse_target_by_player.get(player_index, ""))
    if target_key == "" or not _is_live_mouse_ref(menu_sync) or not menu_sync.has_method("_get_control_for_shop_target"):
        return null
    return menu_sync._get_control_for_shop_target(self, player_index, target_key)

# 商店里只要聚焦某件物品，物品说明卡（ItemPopup）就会显示；这张说明卡不能
# 当成模态窗口，否则鼠标从说明卡移到商店时会被拦住，点不到任何商品。
# 只有「点击库存物品后进入的弹窗」才是真正的模态：此时 _focused 为 true 且
# _is_inventory_element 为 true（例如合成武器/丢弃/赠送时的弹窗）。
func _has_focused_local_item_popup() -> bool:
    if not has_method("_get_item_popup"):
        return false
    for player_index in _shop_focus_guard_player_indices():
        var popup = _get_item_popup(int(player_index))
        if not _is_live_mouse_ref(popup) or not (popup is Control) or not popup.is_visible_in_tree():
            continue
        if not ("_focused" in popup and bool(popup.get("_focused"))):
            continue
        if "_is_inventory_element" in popup and not bool(popup.get("_is_inventory_element")):
            continue
        # 光看 _focused/_is_inventory_element 不够：点开过一次库存物品后这两个
        # 标志可能残留，而弹窗现在只是普通的说明卡（操作按钮已隐藏）。只有
        # 确实显示着可点的操作按钮（合成/丢弃/赠送/机械化/取消）才算模态确认页。
        if not _cp_popup_has_visible_action_button(popup):
            continue
        return true
    return false


func _cp_popup_has_visible_action_button(node) -> bool:
    if node == null or not is_instance_valid(node):
        return false
    for child in node.get_children():
        if child is BaseButton:
            var button = child
            if button.is_visible_in_tree() and not button.disabled and button.focus_mode != Control.FOCUS_NONE:
                return true
        if _cp_popup_has_visible_action_button(child):
            return true
    return false


func _is_control_in_any_local_item_popup(control) -> bool:
    if not has_method("_get_item_popup"):
        return false
    for player_index in _shop_focus_guard_player_indices():
        if _is_control_in_local_item_popup(control, int(player_index)):
            return true
    return false


func _is_mouse_over_any_local_item_popup(point: Vector2) -> bool:
    if not has_method("_get_item_popup"):
        return false
    for player_index in _shop_focus_guard_player_indices():
        var popup = _get_item_popup(int(player_index))
        if _is_live_mouse_ref(popup) and popup is Control and popup.is_visible_in_tree() and popup.get_global_rect().has_point(point):
            return true
    return false


func _rewire_endless_focus_chain(player_index: int) -> void:
    if not has_method("_get_coop_player_container"):
        return
    var player_container = _get_coop_player_container(player_index)
    if not _is_live_mouse_ref(player_container):
        return
    _ensure_shop_key_hint(player_container)
    var endless = player_container.get_node_or_null("%EndlessButton")
    if endless == null:
        endless = player_container.find_node("EndlessButton", true, false)
    var go_button = _get_go_button(player_index) if has_method("_get_go_button") else null
    if endless != null and not _is_live_mouse_ref(endless):
        endless = null
    if go_button != null and not _is_live_mouse_ref(go_button):
        go_button = null
    var last_element = null
    var bottom_elements := []
    var items_bottom := []
    var weapons_bottom := []
    if has_method("_get_gear_container"):
        var gear = _get_gear_container(player_index)
        if _is_live_mouse_ref(gear):
            for property_name in ["items_container", "weapons_container"]:
                var inventory = gear.get(property_name) if property_name in gear else null
                if not _is_live_mouse_ref(inventory):
                    continue
                var elements = _inventory_elements_node(inventory)
                if not _is_live_mouse_ref(elements):
                    continue
                var rows := []
                var max_bottom := -INF
                for child in elements.get_children():
                    if not _is_inventory_focus_target(child):
                        continue
                    rows.append(child)
                    max_bottom = max(max_bottom, child.get_global_rect().end.y)
                # 只给道具栏（items_container）接“往下到无尽/准备”的出口。
                # 武器栏的向下出口必须保留原版链路（武器 → 道具），否则手柄
                # 会从武器直接跳到准备完毕，永远选不到道具栏。
                var bottom_row := []
                for child in rows:
                    if child.get_global_rect().end.y >= max_bottom - 8.0:
                        bottom_row.append(child)
                if property_name == "items_container":
                    items_bottom = bottom_row
                else:
                    weapons_bottom = bottom_row
    # 极少数没有道具栏格子的情况才用武器栏兜底，避免完全走不出去。
    bottom_elements = items_bottom if not items_bottom.empty() else weapons_bottom
    if not bottom_elements.empty():
        last_element = bottom_elements[bottom_elements.size() - 1]
    var endless_visible := false
    if endless != null and endless is Control:
        endless_visible = endless.is_visible_in_tree() and not (endless is BaseButton and endless.disabled)
    var bottom_target = endless if endless_visible else go_button
    # 关键：不做“已经设过就跳过”的缓存。inventory 的 __set_focus_neighbours()
    # 会在元素变化/聚焦时把邻居重写回去；一旦被它覆盖，缓存仍以为已生效，
    # 方向键就永远下不去。每次重新写一遍，写入本身很便宜。
    if endless != null and endless is Control:
        if endless_visible:
            endless.focus_mode = Control.FOCUS_ALL
            if last_element != null:
                endless.focus_neighbour_top = endless.get_path_to(last_element)
            if go_button != null:
                endless.focus_neighbour_bottom = endless.get_path_to(go_button)
        else:
            endless.focus_neighbour_top = NodePath("")
            endless.focus_neighbour_bottom = NodePath("")
    if go_button != null and go_button is Control:
        if endless_visible:
            go_button.focus_neighbour_top = go_button.get_path_to(endless)
        elif last_element != null:
            go_button.focus_neighbour_top = go_button.get_path_to(last_element)
    if bottom_target != null and bottom_target is Control:
        for element in bottom_elements:
            if _is_inventory_focus_target(element):
                element.focus_neighbour_bottom = element.get_path_to(bottom_target)


func _ensure_shop_key_hint(player_container) -> void:
    if not _is_live_mouse_ref(player_container):
        return
    if player_container.find_node("CoopPlusShopKeyHint", true, false) != null:
        return
    var toggle = player_container.find_node("TogglePopupHint", true, false)
    if toggle == null or toggle.get_parent() == null:
        return
    var parent = toggle.get_parent()
    var label = Label.new()
    label.name = "CoopPlusShopKeyHint"
    label.text = tr("SHOP_SWITCH_HINT")
    label.align = Label.ALIGN_CENTER
    label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    label.rect_min_size = Vector2(0, 26)
    label.mouse_filter = Control.MOUSE_FILTER_IGNORE
    var font = null
    var toggle_label = toggle.find_node("Label2", true, false)
    if toggle_label != null:
        font = toggle_label.get_font("font")
    if font == null:
        var font_path = "res://resources/fonts/actual/base/font_22.tres"
        if ResourceLoader.exists(font_path):
            font = load(font_path)
    if font != null:
        label.add_font_override("font", font)
    label.add_color_override("font_color", Color(0.83, 0.89, 0.96, 0.95))
    parent.add_child(label)


func _is_control_in_local_item_popup(control, player_index: int) -> bool:
    if not _is_live_mouse_ref(control) or not has_method("_get_item_popup"):
        return false
    var popup = _get_item_popup(player_index)
    if not _is_live_mouse_ref(popup):
        return false
    var current = control
    while _is_live_mouse_ref(current):
        if current == popup:
            return true
        current = current.get_parent()
    return false

func _is_usable_mouse_target(control) -> bool:
    if not _is_live_mouse_ref(control) or not (control is Control) or not control.is_inside_tree() or not control.is_visible_in_tree():
        return false
    if control is BaseButton and control.disabled:
        return false
    return true

# InventoryContainer 的格子列表在 ScrollSizeContainer/ScrollContainer/Elements
# 这个子节点上；原版脚本里**没有** `_elements` 这个属性。之前焦点链/鼠标布线
# 一直在读 `inventory.get("_elements")`，拿到 null 就悄悄跳过了全部库存格子，
# 所以“道具→无尽/准备”和空槽位焦点修复其实从未生效。
func _inventory_elements_node(inventory):
    if not _is_live_mouse_ref(inventory):
        return null
    var elements = inventory.get_node_or_null("ScrollSizeContainer/ScrollContainer/Elements")
    if elements != null:
        return elements
    return inventory.get_node_or_null("%Elements")


func _collect_inventory_element_controls(elements_node, out: Array) -> void:
    if not _is_live_mouse_ref(elements_node):
        return
    for element in elements_node.get_children():
        if _is_live_mouse_ref(element) and element is Control and not out.has(element):
            out.append(element)

func _collect_shop_item_controls(container, out: Array) -> void:
    if not _is_live_mouse_ref(container):
        return
    var shop_items = container.get("_shop_items") if "_shop_items" in container else null
    if typeof(shop_items) != TYPE_ARRAY:
        return
    for shop_item in shop_items:
        if not _is_live_mouse_ref(shop_item):
            continue
        var buy_button = shop_item.get("_button") if "_button" in shop_item else null
        _append_mouse_button(buy_button, out)
        for property_name in ["_steal_button", "_lock_button", "_ban_button"]:
            var action_button = shop_item.get(property_name) if property_name in shop_item else null
            _append_mouse_button(action_button, out)

func _collect_mouse_buttons(node, out: Array) -> void:
    if not _is_live_mouse_ref(node):
        return
    if node is BaseButton:
        _append_mouse_button(node, out)
    for child in node.get_children():
        _collect_mouse_buttons(child, out)

func _append_mouse_button(control, out: Array) -> void:
    if _is_live_mouse_ref(control) and control is BaseButton and not out.has(control):
        out.append(control)

func _wire_mouse_button(control: Control, player_index: int) -> void:
    if not _is_live_mouse_ref(control):
        return
    if control is BaseButton:
        control.mouse_filter = Control.MOUSE_FILTER_STOP
    var wire_key = str(get_instance_id()) + ":" + str(player_index)
    if control.has_meta(BO03_SHOP_MOUSE_WIRE_META) and str(control.get_meta(BO03_SHOP_MOUSE_WIRE_META)) == wire_key:
        return
    if not control.is_connected("mouse_entered", self, "_on_local_shop_mouse_entered"):
        control.connect("mouse_entered", self, "_on_local_shop_mouse_entered", [control, player_index])
    if not control.is_connected("gui_input", self, "_on_local_shop_gui_input"):
        control.connect("gui_input", self, "_on_local_shop_gui_input", [control, player_index])
    if not control.is_connected("mouse_exited", self, "_on_local_shop_mouse_exited"):
        control.connect("mouse_exited", self, "_on_local_shop_mouse_exited", [control, player_index])
    if control is BaseButton and not control.is_connected("button_down", self, "_on_native_shop_button_down"):
        control.connect("button_down", self, "_on_native_shop_button_down", [control])
    _wired_local_mouse_controls[int(control.get_instance_id())] = {
        "control": weakref(control),
        "player_index": player_index
    }
    control.set_meta(BO03_SHOP_MOUSE_WIRE_META, wire_key)

func _on_native_shop_button_down(control: Control) -> void:
    if _is_live_mouse_ref(control):
        _native_mouse_down_ids[int(control.get_instance_id())] = true

func _on_local_shop_gui_input(event: InputEvent, control: Control, player_index: int) -> void:
    if not (event is InputEventMouseButton) or event.button_index != BUTTON_LEFT or not event.pressed:
        return
    _native_mouse_down_ids[int(control.get_instance_id())] = true
    _focus_local_shop_control(control, player_index)
    call_deferred("_repair_local_mouse_focus_after_event", player_index, int(control.get_instance_id()), 2)

func _poll_shop_mouse_fallback() -> void:
    _sync_shop_focus_modes()
    var hovered = _find_wired_shop_control_at_mouse()
    # Only a *focused* inventory popup (clicked item, e.g. combine/discard) is
    # modal for the mouse router. The ordinary hover description card is shown
    # for shop cards too; treating it as modal made every shop item unclickable.
    if hovered != null and _has_focused_local_item_popup():
        var hovered_control = hovered.get("control", null)
        if not _is_control_in_any_local_item_popup(hovered_control):
            hovered = null
    if hovered != null:
        var hovered_control = hovered.get("control", null)
        var hovered_player = int(hovered.get("player_index", -1))
        if _is_shop_control_focusable(hovered_control):
            var hovered_id = int(hovered_control.get_instance_id())
            if hovered_id != _manual_hover_control_id:
                _manual_hover_control_id = hovered_id
                _focus_local_shop_control(hovered_control, hovered_player)
    else:
        _manual_hover_control_id = 0

    var mouse_down = Input.is_mouse_button_pressed(BUTTON_LEFT)
    if mouse_down and not _manual_mouse_was_down:
        _manual_mouse_down_control = hovered.get("control", null) if hovered != null else null
        _manual_mouse_down_player = int(hovered.get("player_index", -1)) if hovered != null else -1
    elif not mouse_down and _manual_mouse_was_down:
        var pressed_control = _manual_mouse_down_control
        var pressed_player = _manual_mouse_down_player
        _manual_mouse_down_control = null
        _manual_mouse_down_player = -1
        if _is_shop_control_focusable(pressed_control):
            var pressed_id = int(pressed_control.get_instance_id())
            var release_hit = _find_wired_shop_control_at_mouse()
            var released_on_same = release_hit != null and release_hit.get("control", null) == pressed_control
            if released_on_same and not bool(_native_mouse_down_ids.get(pressed_id, false)):
                _focus_local_shop_control(pressed_control, pressed_player)
                _activate_shop_mouse_control(pressed_control)
            _native_mouse_down_ids.erase(pressed_id)
    _manual_mouse_was_down = mouse_down

func _find_wired_shop_control_at_mouse():
    var mouse_pos = get_viewport().get_mouse_position()
    var best = null
    var best_area = INF
    var stale := []
    var popup_surfaces = _visible_shop_popup_surfaces()
    for raw_id in _wired_local_mouse_controls.keys():
        var entry = _wired_local_mouse_controls[raw_id]
        var ref = entry.get("control", null) if typeof(entry) == TYPE_DICTIONARY else null
        var control = ref.get_ref() if ref != null and ref.has_method("get_ref") else null
        if not _is_live_mouse_ref(control):
            stale.append(raw_id)
            continue
        if not _is_shop_control_focusable(control) or not control.get_global_rect().has_point(mouse_pos):
            continue
        # Smallest-area-wins alone is wrong when surfaces overlap: the shop grid
        # stays wired while a detail popup covers it, and a grid card is small
        # enough to beat the popup it sits behind. Reject anything drawn under a
        # control that the cursor is actually over.
        if _is_point_covered_by_higher_control(control, mouse_pos, entry, popup_surfaces):
            continue
        var rect = control.get_global_rect()
        var area = max(1.0, rect.size.x * rect.size.y)
        if best == null or area < best_area:
            best = {"control": control, "player_index": int(entry.get("player_index", -1))}
            best_area = area
    for raw_id in stale:
        _wired_local_mouse_controls.erase(raw_id)
        _native_mouse_down_ids.erase(raw_id)
    return best


# True when the point falls inside another surface that is drawn above `control`.
# This is what stops hover from leaking through a detail popup into the shop grid
# behind it.
#
# Only wired controls are candidates (the popup's own buttons are wired, so the
# popup is represented), but any *non-wired* ancestor of a wired control counts
# too: the popup's panel and labels are not wired, yet covering them must still
# block the grid. Comparing draw order decides the winner.
# 商店里的说明页/角色页/属性页本身没有可点的按钮，所以“只检查已接线的
# 控件”找不到它们：鼠标点在说明页上时，下面那张商店卡/库存格仍然算命中，
# 点击就穿过去了。这里把当前可见的弹层根节点收集出来，只要它画在候选控件
# 上面并且盖住了鼠标点，就判为挡住。普通按钮的覆盖仍由上面的已接线控件逻辑
# 处理（说明页的滚动区/文字区没有按钮，但整块面板要挡住穿透）。
func _visible_shop_popup_surfaces() -> Array:
    var out := []
    if not is_inside_tree():
        return out
    var tree = get_tree()
    if tree == null or tree.current_scene == null:
        return out
    _collect_shop_popup_surfaces(tree.current_scene, out)
    return out


func _collect_shop_popup_surfaces(node, out: Array) -> void:
    if not _is_live_mouse_ref(node):
        return
    if node is CanvasItem and not node.is_visible_in_tree():
        return
    if node is Control:
        var node_name = str(node.name)
        if node_name == "CharacterDescription" or node_name.begins_with("StatPopup") or node_name == "ItemPopup" or node_name == "CoopItemPopup":
            if not out.has(node):
                out.append(node)
    for child in node.get_children():
        _collect_shop_popup_surfaces(child, out)


func _is_point_covered_by_higher_control(control: Control, point: Vector2, own_entry, popup_surfaces: Array = []) -> bool:
    for raw_id in _wired_local_mouse_controls.keys():
        var entry = _wired_local_mouse_controls[raw_id]
        var ref = entry.get("control", null) if typeof(entry) == TYPE_DICTIONARY else null
        var other = ref.get_ref() if ref != null and ref.has_method("get_ref") else null
        if other == null or other == control:
            continue
        if not _is_live_mouse_ref(other) or not _is_shop_control_focusable(other):
            continue
        if not other.get_global_rect().has_point(point):
            continue
        # Decide on the topmost node that actually contains the cursor: a wired
        # button may be small, but its enclosing surface is what the user sees.
        var surface = _topmost_covering_ancestor(other, point)
        if surface == null:
            continue
        if not _control_paints_above(surface, control):
            continue
        if not _point_inside_clipping(surface, point):
            continue
        return true
    for raw_surface in popup_surfaces:
        var popup = raw_surface if _is_live_mouse_ref(raw_surface) else null
        if popup == null or not (popup is Control) or popup == control:
            continue
        if not popup.is_visible_in_tree():
            continue
        if popup.is_a_parent_of(control) or control.is_a_parent_of(popup):
            continue
        var popup_rect = popup.get_global_rect()
        if popup_rect.size.x <= 0.0 or popup_rect.size.y <= 0.0:
            continue
        if not popup_rect.has_point(point):
            continue
        if not _point_inside_clipping(popup, point):
            continue
        if not _control_paints_above(popup, control):
            continue
        return true
    return false


# The outermost ancestor of `control` (including itself) whose rect still holds
# the point. That node is the visible surface the cursor is over, so it — not the
# small wired child — is the right thing to compare draw order against.
func _topmost_covering_ancestor(control: Control, point: Vector2):
    var result = control
    var current = control.get_parent()
    while _is_live_mouse_ref(current):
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


# Whether `higher` paints over `lower`. Godot has no direct "is above" query, so
# this walks up both nodes and compares their positions in the draw order.
func _control_paints_above(higher: Control, lower: Control) -> bool:
    if higher == lower:
        return false
    # A different CanvasLayer decides by layer number first.
    var higher_layer = _control_canvas_layer(higher)
    var lower_layer = _control_canvas_layer(lower)
    if higher_layer != lower_layer:
        if higher_layer == null or lower_layer == null:
            # One side has no CanvasLayer (the default layer 0) — it draws below
            # any explicit layer.
            return higher_layer != null
        return higher_layer.layer > lower_layer.layer
    # Same layer: compare index chains from the nearest common ancestor, so a
    # sibling drawn later wins.
    var higher_chain = _control_index_chain(higher)
    var lower_chain = _control_index_chain(lower)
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


func _control_canvas_layer(control: Node):
    var current = control
    while _is_live_mouse_ref(current):
        if current is CanvasLayer:
            return current
        current = current.get_parent()
    return null


func _control_index_chain(control: Node) -> Array:
    var chain := []
    var current = control
    while _is_live_mouse_ref(current):
        chain.push_front(current)
        current = current.get_parent()
    return chain


# Mirrors the progression router's clipping rule: an ancestor that clips content
# hides anything outside its own rect from the cursor.
func _point_inside_clipping(control: Control, point: Vector2) -> bool:
    var current = control.get_parent()
    while _is_live_mouse_ref(current):
        if current is Control and current.rect_clip_content and not current.get_global_rect().has_point(point):
            return false
        current = current.get_parent()
    return true


func _activate_shop_mouse_control(control: Control) -> void:
    if not _is_shop_control_focusable(control) or not (control is BaseButton):
        return
    if control.toggle_mode:
        control.pressed = not control.pressed
    control.emit_signal("pressed")

func _on_local_shop_mouse_exited(control: Control, player_index: int) -> void:
    if not _is_live_mouse_ref(control):
        return
    call_deferred("_repair_local_mouse_focus_after_event", player_index, int(control.get_instance_id()), 1)

func _on_local_shop_mouse_entered(control: Control, player_index: int) -> void:
    _focus_local_shop_control(control, player_index)

func _focus_local_shop_control(control: Control, player_index: int) -> void:
    if not _is_shop_control_focusable(control):
        return
    # 弹窗/库存物品确认页打开期间，鼠标悬停或延后的修复都不能再把焦点
    # 从弹窗按钮上抢到底下的商店控件；弹窗自己的按钮仍可被聚焦。
    if _bo_modal_is_open():
        return
    if _has_focused_local_item_popup() and not _is_control_in_any_local_item_popup(control):
        return
    var api = _get_mouse_shop_api()
    if api == null or not api.has_method("owns_player") or not bool(api.owns_player(player_index)):
        return
    var focus_emulator = Utils.get_focus_emulator(player_index)
    if not _is_live_mouse_ref(focus_emulator):
        return
    if focus_emulator.has_meta("bo_player_list_modal_input_suspended") and bool(focus_emulator.get_meta("bo_player_list_modal_input_suspended")):
        return
    if "player_index" in focus_emulator and int(focus_emulator.player_index) != player_index:
        focus_emulator.player_index = player_index
    if focus_emulator is CanvasItem:
        focus_emulator.show()
    focus_emulator.set_process(true)
    focus_emulator.set_process_input(true)
    _last_local_mouse_control_by_player[player_index] = control
    var menu_sync = _get_mouse_shop_menu_sync()
    var target_key = _get_online_shop_target(menu_sync, control, player_index)
    if target_key != "":
        _last_local_mouse_target_by_player[player_index] = target_key
    Utils.focus_player_control(control, player_index, focus_emulator)
    if _is_live_mouse_ref(menu_sync) and menu_sync.has_method("_queue_shop_focus_from_control"):
        menu_sync._queue_shop_focus_from_control(self, player_index, control)

func _get_mouse_shop_menu_sync():
    if _is_live_mouse_ref(_mouse_shop_menu_sync):
        return _mouse_shop_menu_sync
    var api = _get_mouse_shop_api()
    if not _is_live_mouse_ref(api):
        return null
    var parent = api.get_parent()
    if _is_live_mouse_ref(parent):
        _mouse_shop_menu_sync = parent.get_node_or_null("BrotatoOnlineMenuSyncManager")
    return _mouse_shop_menu_sync

func _is_live_mouse_ref(value) -> bool:
    return value != null and typeof(value) == TYPE_OBJECT and is_instance_valid(value) and not value.is_queued_for_deletion()


func _send_it_wire() -> void:
        _send_it_service = get_node_or_null("/root/CoopPlusService")
        for player_index in range(RunData.get_player_count()):
                var popup = _get_item_popup(player_index)
                if popup.has_signal("send_it_requested") and not popup.is_connected("send_it_requested", self, "_send_it_on_requested"):
                        popup.connect("send_it_requested", self, "_send_it_on_requested")
                if popup.has_signal("send_it_offer_picker_requested") and not popup.is_connected("send_it_offer_picker_requested", self, "_send_it_on_offer_picker_requested"):
                        popup.connect("send_it_offer_picker_requested", self, "_send_it_on_offer_picker_requested")
        if _send_it_service != null and _send_it_service.has_signal("transfer_committed") and not _send_it_service.is_connected("transfer_committed", self, "_send_it_on_committed"):
                _send_it_service.connect("transfer_committed", self, "_send_it_on_committed")
        if _send_it_service != null and _send_it_service.has_signal("transfer_rejected") and not _send_it_service.is_connected("transfer_rejected", self, "_send_it_on_rejected"):
                _send_it_service.connect("transfer_rejected", self, "_send_it_on_rejected")
        if _send_it_service != null and _send_it_service.has_signal("shop_offer_resolved") and not _send_it_service.is_connected("shop_offer_resolved", self, "_send_it_on_offer_resolved"):
                _send_it_service.connect("shop_offer_resolved", self, "_send_it_on_offer_resolved")


# A completed T-hold asks for the target picker rather than naming a recipient.
# The picker calls back into request_shop_offer() once the player chooses.
func _send_it_on_offer_picker_requested(shop_item, sender: int) -> void:
        if get_tree().paused or not $Content.visible or is_queued_for_deletion():
                return
        _send_it_wire()
        var picker = get_node_or_null("/root/CoopPlusOfferPicker")
        if picker != null and picker.has_method("open_picker"):
                picker.open_picker(shop_item, sender)


# An offer resolves on every peer. Refresh both shop rows because the offer moves
# out of the sender's row and into the recipient's inventory.
func _send_it_on_offer_resolved(sender: int, recipient: int, success: bool, _reason: String) -> void:
        if not is_inside_tree() or is_queued_for_deletion():
                return
        if success:
                _send_it_refresh_players([sender, recipient])
        else:
                # Nothing changed, but the popup buttons may need re-enabling.
                for player_index in [sender, recipient]:
                        if player_index >= 0 and player_index < RunData.get_player_count():
                                _get_item_popup(player_index)._update_button_visibilities()


func _send_it_refresh_players(player_indices: Array) -> void:
        for player_index in player_indices:
                if player_index < 0 or player_index >= RunData.get_player_count():
                        continue
                _popup_manager.reset_focus(player_index)
                _get_coop_player_container(player_index).on_hide_focused_inventory_popup()
                _clear_go_button_pressed(player_index)
                var gear = _get_gear_container(player_index)
                gear.set_items_data(RunData.get_player_items(player_index))
                gear.set_weapons_data(RunData.get_player_weapons(player_index))
                _get_shop_items_container(player_index).reload_shop_items()
                if _reroll_price[player_index] > 0:
                        var price = ItemService.get_reroll_price(RunData.current_wave, _paid_reroll_count[player_index], player_index)
                        _reroll_price[player_index] = price[0]
                        _reroll_discount[player_index] = price[1]
                _initial_free_rerolls[player_index] = RunData.get_player_effect(Keys.free_rerolls_hash, player_index)
                set_reroll_button_price(player_index)
        _update_stats()
        update_go_next_button_text()
        for player_index in range(RunData.get_player_count()):
                _get_item_popup(player_index)._update_button_visibilities()
        call_deferred("_apply_empty_slot_focus_guard")


func _send_it_on_requested(item: ItemParentData, sender: int, recipient: int) -> void:
        if BO_SETTINGS.gate(self, "VERBOSE_LOG"):
                print("[CoopPlus-SendIt] shop: requested sender=%d recipient=%d paused=%s content_visible=%s service=%s" % [sender, recipient, str(get_tree().paused), str($Content.visible), str(_send_it_service != null)])
        if get_tree().paused or not $Content.visible or is_queued_for_deletion():
                return
        _send_it_wire()
        var accepted = _send_it_service != null and _send_it_service.request_transfer(item, sender, recipient)
        if BO_SETTINGS.gate(self, "VERBOSE_LOG"):
                print("[CoopPlus-SendIt] shop: request_transfer -> %s" % str(accepted))
        if not accepted:
                _get_item_popup(sender)._update_button_visibilities()


func _send_it_on_committed(sender: int, recipient: int, _locator: Dictionary) -> void:
        if not is_inside_tree() or is_queued_for_deletion():
                return
        for player_index in [sender, recipient]:
                _popup_manager.reset_focus(player_index)
                _get_coop_player_container(player_index).on_hide_focused_inventory_popup()
                _clear_go_button_pressed(player_index)
                var gear = _get_gear_container(player_index)
                gear.set_items_data(RunData.get_player_items(player_index))
                gear.set_weapons_data(RunData.get_player_weapons(player_index))
                _get_shop_items_container(player_index).reload_shop_items()
                if _reroll_price[player_index] > 0:
                        var price = ItemService.get_reroll_price(RunData.current_wave, _paid_reroll_count[player_index], player_index)
                        _reroll_price[player_index] = price[0]
                        _reroll_discount[player_index] = price[1]
                _initial_free_rerolls[player_index] = RunData.get_player_effect(Keys.free_rerolls_hash, player_index)
                set_reroll_button_price(player_index)
                _item_steals[player_index] = min(_item_steals[player_index], RunData.get_player_effect(Keys.item_steals_hash, player_index))
                _get_shop_items_container(player_index).item_steals = _item_steals[player_index]
                _get_item_popup(player_index).item_steals = _item_steals[player_index]
        _update_stats()
        update_go_next_button_text()
        for player_index in range(RunData.get_player_count()):
                _get_item_popup(player_index)._update_button_visibilities()
        call_deferred("_apply_empty_slot_focus_guard")
        var api = _send_it_service.get_api() if _send_it_service != null else null
        if api != null and api.has_method("owns_player"):
                if api.owns_player(sender):
                        call_deferred("_send_it_restore_focus", sender, recipient)
                elif api.owns_player(recipient):
                        call_deferred("_send_it_restore_focus", recipient, sender)


func _send_it_on_rejected(sender: int, _recipient: int, _reason: String) -> void:
        if sender >= 0 and sender < RunData.get_player_count():
                _get_item_popup(sender)._update_button_visibilities()


func _send_it_restore_focus(local_player: int, other_player: int) -> void:
        # 转移完成时如果本机正开着赠送/推荐弹窗或库存确认页，不要把焦点从
        # 弹窗抢回「准备完毕」按钮。
        if _bo_modal_is_open() or _has_focused_local_item_popup():
                return
        Utils.focus_player_control(_get_go_button(local_player), local_player)
        var other_api = _send_it_service.get_api() if _send_it_service != null else null
        if other_api != null and other_api.has_method("owns_player") and other_api.owns_player(other_player):
                Utils.focus_player_control(_get_go_button(other_player), other_player)
