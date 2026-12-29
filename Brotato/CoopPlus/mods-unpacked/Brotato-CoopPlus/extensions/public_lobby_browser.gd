extends "res://mods-unpacked/six666-BrotatoOnline/scripts/public_lobby_browser.gd"

# public_lobby_browser.gd repolls its main-menu button every frame and rewrites
# the left column focus links every time. Its `_refresh_main_menu_button_focus`
# connects 加入大厅 straight down to 档案, skipping 物品套组 (ItemSetButton), which
# sits visually between them. Re-apply the complete left-column order right after
# the upstream rewrite so the per-frame poll cannot undo the fix.


func _refresh_main_menu_button_focus(left_buttons, create_lobby_button) -> void:
	._refresh_main_menu_button_focus(left_buttons, create_lobby_button)
	if left_buttons == null or not is_instance_valid(left_buttons):
		return
	var item_set = left_buttons.get_node_or_null("ItemSetButton")
	if item_set == null or not (item_set is Control):
		return
	var profile = left_buttons.get_node_or_null("ProfileButton")
	var above = _main_menu_button
	if above == null or not is_instance_valid(above):
		above = create_lobby_button
	if above != null and is_instance_valid(above) and above is Control:
		above.focus_neighbour_bottom = above.get_path_to(item_set)
		item_set.focus_neighbour_top = item_set.get_path_to(above)
	if profile != null and is_instance_valid(profile) and profile is Control:
		item_set.focus_neighbour_bottom = item_set.get_path_to(profile)
		profile.focus_neighbour_top = profile.get_path_to(item_set)
		if profile.focus_neighbour_left != NodePath(""):
			item_set.focus_neighbour_left = profile.focus_neighbour_left
		if profile.focus_neighbour_right != NodePath(""):
			item_set.focus_neighbour_right = profile.focus_neighbour_right
