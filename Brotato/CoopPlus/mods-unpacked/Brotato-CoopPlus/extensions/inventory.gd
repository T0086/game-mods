extends "res://ui/menus/shop/inventory.gd"

# 商店库存（道具/武器）的原版 __set_focus_neighbours() 会把每个格子的上下左右
# 焦点邻居重写一遍。v0.3.22 只在 coop_shop._process 里补“最下面一行 → 无尽/准备”，
# 一旦 inventory 之后又跑自己的 __set_focus_neighbours()（聚焦进入、元素变化），
# 出口就被盖回去，手柄还是从道具往下走不动。
# 这里在它每次重写之后立刻再压一遍，保证不依赖帧顺序。

func __set_focus_neighbours() -> void:
	.__set_focus_neighbours()
	_cp_repair_bottom_exit()

func on_focus_entered() -> void:
	.on_focus_entered()
	_cp_repair_bottom_exit()

func _cp_find_shop_player_container():
	var current = get_parent()
	while current != null and current is Node:
		if current.find_node("EndlessButton", true, false) != null and current.find_node("GoButton", true, false) != null:
			return current
		current = current.get_parent()
	return null

func _cp_is_items_container() -> bool:
	# Elements -> ScrollContainer -> ScrollSizeContainer -> InventoryContainer -> PlayerGearContainer
	var inventory_container = get_parent()
	if inventory_container == null:
		return false
	inventory_container = inventory_container.get_parent()
	if inventory_container == null:
		return false
	inventory_container = inventory_container.get_parent()
	if inventory_container == null or inventory_container.get_parent() == null:
		return false
	var gear = inventory_container.get_parent()
	if "items_container" in gear:
		return gear.get("items_container") == inventory_container
	return str(inventory_container.name) == "ItemsContainer"


func _cp_repair_bottom_exit() -> void:
	if not is_inside_tree():
		return
	# 武器栏保留原版“往下 → 道具栏”的链路；只修道具栏的最终出口。
	if not _cp_is_items_container():
		return
	var container = _cp_find_shop_player_container()
	if container == null:
		return
	var endless = container.find_node("EndlessButton", true, false)
	var go_button = container.find_node("GoButton", true, false)
	if endless == null or go_button == null:
		return
	var rows = []
	var max_bottom = -INF
	for child in get_children():
		if not (child is Control) or not child.is_inside_tree() or not child.is_visible_in_tree():
			continue
		if child is BaseButton and child.disabled:
			continue
		if child.focus_mode == Control.FOCUS_NONE:
			continue
		rows.append(child)
		max_bottom = max(max_bottom, child.get_global_rect().end.y)
	var bottom_elements = []
	var last_element = null
	for child in rows:
		if child.get_global_rect().end.y >= max_bottom - 8.0:
			bottom_elements.append(child)
			last_element = child
	if bottom_elements.empty():
		return
	var endless_visible = false
	if endless is Control:
		endless_visible = endless.is_visible_in_tree() and not (endless is BaseButton and endless.disabled)
	var target = endless if endless_visible else go_button
	if target is Control:
		for element in bottom_elements:
			element.focus_neighbour_bottom = element.get_path_to(target)
	if endless is Control:
		if endless_visible:
			endless.focus_mode = Control.FOCUS_ALL
			if last_element != null:
				endless.focus_neighbour_top = endless.get_path_to(last_element)
			endless.focus_neighbour_bottom = endless.get_path_to(go_button)
		else:
			endless.focus_neighbour_top = NodePath("")
			endless.focus_neighbour_bottom = NodePath("")
	if go_button is Control:
		if endless_visible:
			go_button.focus_neighbour_top = go_button.get_path_to(endless)
		elif last_element != null:
			go_button.focus_neighbour_top = go_button.get_path_to(last_element)
