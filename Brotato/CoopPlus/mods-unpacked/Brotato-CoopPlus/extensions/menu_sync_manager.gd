extends "res://mods-unpacked/six666-BrotatoOnline/scripts/menu_sync_manager.gd"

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
