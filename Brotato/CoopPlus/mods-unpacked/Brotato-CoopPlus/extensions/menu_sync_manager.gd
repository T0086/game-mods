extends "res://mods-unpacked/six666-BrotatoOnline/scripts/menu_sync_manager.gd"

var _cp_modal_focus_log_msec := -1000

# CoopPlus extension for six666-BrotatoOnline menu_sync_manager.gd
# Fixes addressed:
# 5. Premature action deduplication: erase action_id if rejected by guard or unresolvable player index [audit menu_sync:770-790]
# 6. Shop state merge: merge incoming states by player_index instead of wiping pending queue [audit menu_sync:2675]
# 7. Input freeze watchdog & safety reset for _applying_remote_run_page_action [audit menu_sync:799+]

const BO_LOG_NAME = "Brotato-CoopPlus-MenuSyncManager"
var _bo_applying_remote_action_since_msec: int = 0


# ==============================================================================
# Fix 7: Watchdog for _applying_remote_run_page_action stuck state
# ==============================================================================

# ==============================================================================
# Crash fix: reject selection messages addressed to a slot the current selection
# UI does not have. After a kick + roster compaction, a reconnecting peer used to
# receive a new slot (RunData count grew back) while the rebuilt selection scene
# still had the old array sizes; _apply_focus_element()/._on_element_focused()
# then indexed past the selection arrays and crashed natively at 0x16f8192.
# ==============================================================================

func receive_menu_message(from_steam_id: String, message: Dictionary) -> void:
	var msg_type = str(message.get("msg_type", ""))
	if msg_type in ["menu_focus", "select_character", "select_weapon"]:
		var slots = _get_slot_manager()
		if slots != null and slots.has_method("get_player_index_for_steam_id"):
			var player_index = int(slots.get_player_index_for_steam_id(from_steam_id))
			if not _cp_selection_player_safe(player_index):
				ModLoaderLog.info("CoopPlus: dropping %s from %s (player_index=%d not in current selection UI)." % [msg_type, from_steam_id, player_index], BO_LOG_NAME)
				return
	.receive_menu_message(from_steam_id, message)


func apply_remote_focus_by_item_id(player_index: int, item_id) -> void:
	if not _cp_selection_player_safe(player_index):
		return
	.apply_remote_focus_by_item_id(player_index, item_id)


func apply_remote_select_by_item_id(player_index: int, item_id, expected_screen: String = "") -> void:
	if not _cp_selection_player_safe(player_index):
		return
	.apply_remote_select_by_item_id(player_index, item_id, expected_screen)


func _cp_selection_player_safe(player_index: int) -> bool:
	if player_index < 0:
		return false
	if RunData == null:
		return false
	if player_index >= RunData.get_player_count():
		return false
	var selection = _find_current_selection_node()
	if selection == null:
		return true
	var screen = _get_selection_screen(selection)
	if screen == "weapon_selection":
		var weapons = selection.get("_player_weapons")
		if typeof(weapons) == TYPE_ARRAY and weapons.size() > 0 and player_index >= weapons.size():
			return false
	elif screen == "character_selection":
		var characters = selection.get("_player_characters")
		if typeof(characters) == TYPE_ARRAY and characters.size() > 0 and player_index >= characters.size():
			return false
	var displayed = selection.get("displayed_elements")
	if typeof(displayed) == TYPE_ARRAY and displayed.size() > 0 and player_index >= displayed.size():
		return false
	return true


# 送物品/推荐目标弹窗打开时，别的玩家在商店里移动焦点会广播 shop_focus；
# 这些视觉包在本地弹窗期间不应该把本地玩家的原生/手柄焦点抢走。
# 弹窗关闭后恢复原逻辑。
func _apply_shop_focus_visual_action(player_index: int, message: Dictionary) -> bool:
	# 弹窗期间任何玩家的商店焦点视觉包都不要应用：队友移动手柄时，
	# six666 会按对方的 player_index 调 FocusEmulator；在只有本机一个
	# 输入玩家的客户端里，这次调用仍可能把手柄/界面焦点从弹窗按钮上抢走
	# （表现为接受/拒绝按钮的焦点高亮消失）。弹窗期间全忽略，关闭后恢复。
	var modal = _cp_modal_open()
	var inventory_popup = _cp_inventory_popup_focused()
	if modal or inventory_popup:
		var now = OS.get_ticks_msec()
		if now - _cp_modal_focus_log_msec >= 500:
			_cp_modal_focus_log_msec = now
			ModLoaderLog.info("CoopPlus: ignoring remote shop_focus during %s (player=%d target=%s)" % ["modal" if modal else "inventory popup", player_index, str(message.get("target", ""))], BO_LOG_NAME)
		return true
	return ._apply_shop_focus_visual_action(player_index, message)


# 道具赠送/合成/丢弃用的库存物品弹窗（原版 ItemPopup，不是 bo_modal 管理的
# 自绘弹窗）：点击库存格后 _focused + _is_inventory_element 为 true。它打开
# 期间也属于模态确认，队友移动手柄的 shop_focus 不能来抢它的按钮焦点。
func _cp_inventory_popup_focused() -> bool:
	var shop = _find_shop_node()
	if not _is_valid_shop_node(shop) or not shop.has_method("_get_item_popup"):
		return false
	var count = 4
	if RunData != null and RunData.has_method("get_player_count"):
		count = max(4, int(RunData.get_player_count()))
	for idx in range(count):
		var popup = shop._get_item_popup(idx)
		if not _is_live_ref(popup) or not (popup is Control) or not popup.is_visible_in_tree():
			continue
		if not ("_focused" in popup and bool(popup.get("_focused"))):
			continue
		if "_is_inventory_element" in popup and bool(popup.get("_is_inventory_element")):
			return true
	return false


func _cp_modal_open() -> bool:
	var tree = get_tree()
	if tree == null or tree.root == null:
		return false
	return tree.root.has_meta("bo_better_online_modal_open") and bool(tree.root.get_meta("bo_better_online_modal_open"))


func _cp_is_local_player(player_index: int) -> bool:
	if player_index < 0 or get_tree() == null:
		return false
	for node in get_tree().get_nodes_in_group("brotato_online_api"):
		if node.has_method("owns_player"):
			return bool(node.owns_player(player_index))
		if node.has_method("get_local_player_indices"):
			var raw = node.get_local_player_indices()
			if typeof(raw) == TYPE_ARRAY:
				for value in raw:
					if int(value) == player_index:
						return true
			return false
	return false


func _process(delta: float) -> void:
	._process(delta)
	_bo_watchdog_remote_action_freeze()


func _bo_watchdog_remote_action_freeze() -> void:
	if _applying_remote_run_page_action:
		var now = OS.get_ticks_msec()
		if _bo_applying_remote_action_since_msec == 0:
			_bo_applying_remote_action_since_msec = now
		elif (now - _bo_applying_remote_action_since_msec) > 250:
			ModLoaderLog.warning("CoopPlus: _applying_remote_run_page_action was stuck for %d ms! Unlocking local shop inputs." % [now - _bo_applying_remote_action_since_msec], BO_LOG_NAME)
			_applying_remote_run_page_action = false
			_bo_applying_remote_action_since_msec = 0
	else:
		_bo_applying_remote_action_since_msec = 0


# ==============================================================================
# Fix 5 & 7: Premature deduplication rollback & safety execution wrap
# ==============================================================================

func receive_run_page_action_sync(from_steam_id: String, message: Dictionary, self_steam_id: String) -> Dictionary:
	var action_id = str(message.get("action_id", ""))
	var had_action = _processed_run_page_action_ids.has(action_id) if action_id != "" else false
	var result = .receive_run_page_action_sync(from_steam_id, message, self_steam_id)
	# Fix 7: Always ensure local input lock flag is cleared after execution
	_applying_remote_run_page_action = false
	_bo_applying_remote_action_since_msec = 0
	# Fix 5: If rejected without applying (empty return), erase premature action_id registration
	if result.empty() and action_id != "" and not had_action:
		_processed_run_page_action_ids.erase(action_id)
	return result


# ==============================================================================
# Fix 6: Deep merge pending shop states by player_index
# ==============================================================================

func _apply_or_queue_shop_states(states: Array, context: Dictionary = {}) -> void:
	if not _apply_all_shop_states_to_ui(states, context):
		_bo_merge_pending_shop_states(states)


func _bo_merge_pending_shop_states(states: Array) -> void:
	if typeof(_pending_shop_states_from_host) != TYPE_ARRAY:
		_pending_shop_states_from_host = []
	for state in states:
		if typeof(state) != TYPE_DICTIONARY:
			continue
		var player_index = int(state.get("player_index", -1))
		if player_index < 0:
			continue
		var merged = false
		for i in range(_pending_shop_states_from_host.size()):
			var existing = _pending_shop_states_from_host[i]
			if typeof(existing) == TYPE_DICTIONARY and int(existing.get("player_index", -1)) == player_index:
				_pending_shop_states_from_host[i] = state.duplicate(true)
				merged = true
				break
		if not merged:
			_pending_shop_states_from_host.append(state.duplicate(true))


func _apply_all_shop_states_to_ui(states: Array, context: Dictionary = {}) -> bool:
	var applied = ._apply_all_shop_states_to_ui(states, context)
	# Fix 7: Guarantee flag is cleared after UI state application
	_applying_remote_run_page_action = false
	_bo_applying_remote_action_since_msec = 0
	return applied
