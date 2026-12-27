extends Node

# Settings > Mods page (dami-ModOptions): keep gamepad focus moving through all
# generated rows and keep the focused row inside the ScrollContainer. The tab is
# a ScrollContainer with dynamically built CheckButtons / OptionButtons / sliders;
# without explicit vertical neighbours gamepad down can get stuck on a control or
# on the last visible row.

var _timer := 0.0
var _last_key := ""
var _focusables := []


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
	if tab == null or not is_instance_valid(tab) or not (tab is ScrollContainer) or not tab.is_visible_in_tree():
		_last_key = ""
		_focusables.clear()
		return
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
