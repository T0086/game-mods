extends Node

# Settings > Mods page (dami-ModOptions): keep gamepad focus moving through all
# generated rows and keep the focused row inside the ScrollContainer. The tab is
# a ScrollContainer with dynamically built CheckButtons / OptionButtons / sliders;
# without explicit vertical neighbours gamepad down can get stuck on a control or
# on the last visible row.

var _timer := 0.0
var _last_key := ""
var _focusables := []
var _main_menu_key := ""


func _ready() -> void:
	pause_mode = Node.PAUSE_MODE_PROCESS
	set_process(true)


func _process(delta: float) -> void:
	_timer -= delta
	if _timer > 0.0:
		return
	_timer = 0.2
	var tree = get_tree()
	if tree == null or tree.root == null:
		return
	var tab = tree.root.find_node("ModOptionsTab", true, false)
	if tab != null and is_instance_valid(tab) and tab is ScrollContainer and tab.is_visible_in_tree():
		_collect_focusables(tab, _focusables)
		_focusables.sort_custom(self, "_sort_focusables")
		var parts := []
		for control in _focusables:
			parts.append(str(control.get_instance_id()))
		var key = "|".join(parts)
		if key != _last_key:
			_last_key = key
			_wire_focus_chain()
		_scroll_focused_into_view(tab)
	else:
		_last_key = ""
		_focusables.clear()
	_repair_main_menu(tree)


# 主菜单（标题界面）的左右两列按钮：原版只给部分按钮写了上下邻居，而且
# six666/dami 又往两列里塞了「创建大厅/加入大厅/联机设置」等按钮，导致
# 手柄上下走时跳过没接进链里的选项（例如 ItemSet、Codex、Options、
# 联机设置等）。这里按两列各自的可见顺序重新串上下键；左右键保持原版。
func _repair_main_menu(tree) -> void:
	var scene = tree.current_scene
	if scene == null:
		return
	var menu = scene.get_node_or_null("Menus/MainMenu")
	if menu == null:
		menu = scene.get_node_or_null("MainMenu")
	if menu == null or not (menu is Control) or not menu.is_visible_in_tree():
		return
	var key_parts := []
	var columns := []
	for column_name in ["ButtonsLeft", "ButtonsRight"]:
		var column = menu.find_node(column_name, true, false)
		if column == null:
			continue
		var buttons := []
		for child in column.get_children():
			if child is BaseButton and child.is_visible_in_tree() and not child.disabled and child.focus_mode != Control.FOCUS_NONE:
				buttons.append(child)
		buttons.sort_custom(self, "_sort_focusables_vertical")
		columns.append(buttons)
		for button in buttons:
			key_parts.append(str(button.get_instance_id()))
	# Do not cache by key: six666-BrotatoOnline's public_lobby_browser rewrites
	# the left-column focus links every frame, and other mods can do the same.
	# Reapplying the full chain each poll keeps the visual order authoritative.
	_main_menu_key = "|".join(key_parts)
	for buttons in columns:
		var count = buttons.size()
		for i in range(count):
			var button = buttons[i]
			if not is_instance_valid(button):
				continue
			var previous = buttons[i - 1] if i > 0 else buttons[count - 1]
			var next = buttons[i + 1] if i + 1 < count else buttons[0]
			button.focus_neighbour_top = button.get_path_to(previous)
			button.focus_neighbour_bottom = button.get_path_to(next)


func _sort_focusables_vertical(a, b) -> bool:
	var ar = a.get_global_rect()
	var br = b.get_global_rect()
	if abs(ar.position.y - br.position.y) > 4.0:
		return ar.position.y < br.position.y
	return ar.position.x < br.position.x


func _collect_focusables(node: Node, out: Array) -> void:
	out.clear()
	_collect_recursive(node, out)


func _collect_recursive(node: Node, out: Array) -> void:
	for child in node.get_children():
		if child is ScrollContainer:
			# Do not make the container itself a focus stop.
			_collect_recursive(child, out)
			continue
		if child is Control:
			var control = child
			if control == node:
				continue
			if control.is_visible_in_tree() and control.focus_mode != Control.FOCUS_NONE:
				if control is BaseButton and control.disabled:
					pass
				else:
					out.append(control)
		_collect_recursive(child, out)


func _sort_focusables(a, b) -> bool:
	var ar = a.get_global_rect()
	var br = b.get_global_rect()
	if abs(ar.position.y - br.position.y) > 4.0:
		return ar.position.y < br.position.y
	return ar.position.x < br.position.x


func _wire_focus_chain() -> void:
	var count = _focusables.size()
	for i in range(count):
		var control = _focusables[i]
		if not is_instance_valid(control):
			continue
		var previous = _focusables[i - 1] if i > 0 else control
		var next = _focusables[i + 1] if i + 1 < count else control
		control.focus_neighbour_top = control.get_path_to(previous)
		control.focus_neighbour_bottom = control.get_path_to(next)


func _scroll_focused_into_view(tab: ScrollContainer) -> void:
	var focused = get_viewport().gui_get_focus_owner()
	if not is_instance_valid(focused) or not (focused is Control):
		return
	if focused != tab and not tab.is_a_parent_of(focused):
		return
	var rect = focused.get_global_rect()
	var view = tab.get_global_rect()
	var margin = 28.0
	if rect.position.y < view.position.y + margin:
		tab.scroll_vertical -= int(view.position.y + margin - rect.position.y)
	elif rect.end.y > view.end.y - margin:
		tab.scroll_vertical += int(rect.end.y - (view.end.y - margin))
