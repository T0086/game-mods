extends "res://mods-unpacked/six666-BrotatoOnline/scripts/session_manager.gd"

# CoopPlus extension for six666-BrotatoOnline session_manager.gd
# Fixes addressed:
# 1. LAN join timeout & failure cleanup (prevent permanent joining overlay) [audit session_manager:511-528]
# 2. Steam hello & phase setup cache cleanup on member leave/reconnect [audit session_manager:3510+]
# 3. LAN dead slot accumulation in lobby & takeover leak [audit session_manager:687-730]
# 4. RetryWave expected-ids dead-slot deadlock & generation-scoped safety timeout
#    [audit session_manager:4270+]

const BO_LOG_NAME = "Brotato-CoopPlus-SessionManager"
const CP_RECENT_REMOVED_MSEC := 180000
var _cp_recently_removed_peers := {}


# ==============================================================================
# Crash fix: selection-phase hello guard.
#
# 2026-12-27 的崩溃链路是 peer_timeout -> kick -> roster 4->3 压缩 -> 被踢者
# 再次 hello -> 新槽位/旧选人界面不匹配 -> select_weapon 原生空指针
# (0xc0000005 @ 0x16f8192)。
# 2026-12-28 13:40 的崩溃则没有 kick：一个仍在槽位里的老玩家超时后恢复，
# 在选人阶段发 first=True 的 hello；six666 的 hello 会 ensure slot、刷新成员、
# 重发 setup/selection，把选人场景中途改乱，后面的 select_weapon 同样崩溃。
#
# 但不能一刀切挡掉所有 first hello：新玩家在选人阶段正常加入时也要收到内容
# 配置和 selection 状态，否则客机会看到角色全锁、不同步（v0.3.26 的问题）。
# 所以：
#   - 已有槽位的老玩家 first hello：选人阶段先忽略其副作用（保留旧状态），
#     等选人结束后的重试再走正常 setup；
#   - 被踢/刚断开的玩家（短时间内在 recently_removed 里）重连：继续挡到
#     选人结束，避免旧选人界面上多出槽位；
#   - 真正的新玩家（无槽位且不在 recently_removed）：正常放行 hello，让
#     six666 完成加入与内容/选择状态同步。
# ==============================================================================

func _handle_p2p_message(from_steam_id: String, message: Dictionary) -> void:
	if _is_game_host() and str(message.get("msg_type", "")) == "hello" and _cp_in_selection_scene():
		var hello_id = str(message.get("hello_id", ""))
		var first_hello = not _seen_client_hello_by_steam_id.has(from_steam_id) or (hello_id != "" and str(_seen_client_hello_by_steam_id[from_steam_id]) != hello_id)
		var slots = _get_slot_manager()
		var slot_index = -1
		if slots != null and slots.has_method("get_player_index_for_steam_id"):
			slot_index = int(slots.get_player_index_for_steam_id(from_steam_id))
		if slot_index >= 0:
			if first_hello:
				ModLoaderLog.info("CoopPlus: ignoring first hello from seated peer %s during selection." % from_steam_id, BO_LOG_NAME)
				return
		elif _cp_was_recently_removed(from_steam_id):
			ModLoaderLog.info("CoopPlus: deferring rejoin of recently removed peer %s until selection ends." % from_steam_id, BO_LOG_NAME)
			return
		# 真正的新玩家（无槽位且近期未被移除）：放行，保证客机拿到内容和选择状态。
	._handle_p2p_message(from_steam_id, message)


func _cp_was_recently_removed(peer_key: String) -> bool:
	if not _cp_recently_removed_peers.has(peer_key):
		return false
	var stamp = int(_cp_recently_removed_peers.get(peer_key, 0))
	if stamp <= 0 or OS.get_ticks_msec() - stamp > CP_RECENT_REMOVED_MSEC:
		_cp_recently_removed_peers.erase(peer_key)
		return false
	return true


func _cp_in_selection_scene() -> bool:
	var scene = get_tree().current_scene if get_tree() != null else null
	if scene == null:
		return false
	var path = str(scene.filename).to_lower()
	return path.find("character_selection") != -1 or path.find("weapon_selection") != -1


# ==============================================================================
# Fix 1: LAN Join Timeout & Failure Cleanup
# ==============================================================================

func _poll_join_request_timeout() -> void:
	if _pending_lan_join:
		var now = OS.get_ticks_msec()
		if _client_join_request_started_msec > 0 and (now - _client_join_request_started_msec) >= LOBBY_JOIN_TIMEOUT_MSEC:
			ModLoaderLog.warning("CoopPlus: LAN join timed out after %d ms. Cleaning up pending join overlay." % [now - _client_join_request_started_msec], BO_LOG_NAME)
			_pending_lan_join = false
			_clear_pending_join_request()
			if _lan_transport != null:
				_lan_transport.stop()
			_show_join_failure(_ui_text("join_failed_timeout"))
			return
	._poll_join_request_timeout()


func _handle_transport_welcome(transport: Node, peer, welcome: Dictionary) -> void:
	._handle_transport_welcome(transport, peer, welcome)
	if _pending_lan_join and (_session_id == "" or _self_steam_id == "" or _game_host_steam_id == ""):
		ModLoaderLog.warning("CoopPlus: LAN welcome packet was invalid or missing required session fields.", BO_LOG_NAME)
		_pending_lan_join = false
		_clear_pending_join_request()
		if _lan_transport != null:
			_lan_transport.stop()
		_show_join_failure(_ui_text("join_failed_invalid"))


func _on_transport_peer_disconnected(transport: Node, peer) -> void:
	if _pending_lan_join:
		ModLoaderLog.warning("CoopPlus: Transport disconnected while LAN join was pending.", BO_LOG_NAME)
		_pending_lan_join = false
		_clear_pending_join_request()
		_show_join_failure(_ui_text("join_failed_connection_lost"))
	._on_transport_peer_disconnected(transport, peer)


# ==============================================================================
# Fix 2 & 3: Peer cleanup on disconnect & lobby dead LAN slot pruning
# ==============================================================================

func _remove_player_connection(peer_key: String) -> void:
	_cp_recently_removed_peers[peer_key] = OS.get_ticks_msec()
	_bo_clear_peer_hello_and_setup_caches(peer_key)
	._remove_player_connection(peer_key)
	# In lobby phase, prune disconnected LAN keys so slots do not accumulate
	if not _should_freeze_online_run_slots() and peer_key.begins_with("lan:"):
		if _session_remote_peer_keys.has(peer_key):
			_session_remote_peer_keys.erase(peer_key)
		if _host_known_remote_ids.has(peer_key):
			_host_known_remote_ids.erase(peer_key)


func _register_remote_connection(peer_key: String, transport: Node, peer) -> bool:
	# Identity-first reconnect slot takeover, self-contained in CoopPlus.
	# Upstream takes the first dead slot, so two clients reconnecting after a
	# shared hiccup can bind to each other's slots (player identity swap). We
	# prefer the dead slot this exact peer owned before its connection dropped.
	if peer_key == "" or peer_key == _self_steam_id:
		return false
	_rejected_peer_keys.erase(peer_key)
	if _connection_by_peer_key.has(peer_key):
		_connection_by_peer_key[peer_key] = {"transport": transport, "peer": peer, "peer_key": peer_key}
		_peer_key_by_connection[_connection_lookup_key(transport, peer)] = peer_key
		_refresh_player_connection(peer_key)
		return true

	var takeover_key = ""
	for existing_key_value in _session_remote_peer_keys:
		var existing_key = str(existing_key_value)
		if existing_key == peer_key and not _connection_by_peer_key.has(existing_key):
			takeover_key = existing_key
			break
	if takeover_key == "" and not _should_freeze_online_run_slots():
		# In lobby phase also prune stale dead LAN slots before fallback to
		# upstream behaviour, so ephemeral reconnect keys do not accumulate
		# and falsely fill the room.
		_bo_prune_dead_lan_slots_if_in_lobby()
	if takeover_key == "":
		for existing_key_value in _session_remote_peer_keys:
			var existing_key = str(existing_key_value)
			if not _connection_by_peer_key.has(existing_key):
				takeover_key = existing_key
				break
	if takeover_key != "":
		var slot = _session_remote_peer_keys.find(takeover_key)
		_session_remote_peer_keys[slot] = peer_key
		_rebind_remote_slot(takeover_key, peer_key)
		_host_known_remote_ids.erase(takeover_key)
	elif get_session_member_count() >= MAX_LOBBY_MEMBERS:
		_rejected_peer_keys[peer_key] = true
		if transport != null and transport.has_method("close_peer"):
			transport.close_peer(peer)
		return false
	else:
		_session_remote_peer_keys.append(peer_key)

	_connection_by_peer_key[peer_key] = {"transport": transport, "peer": peer, "peer_key": peer_key}
	_peer_key_by_connection[_connection_lookup_key(transport, peer)] = peer_key
	_remember_host_remote_id(peer_key)
	_refresh_player_connection(peer_key)
	return true


func _bo_clear_peer_hello_and_setup_caches(peer_key: String) -> void:
	if _seen_client_hello_by_steam_id.has(peer_key):
		_seen_client_hello_by_steam_id.erase(peer_key)
	if _sent_character_setup_key_by_steam_id.has(peer_key):
		_sent_character_setup_key_by_steam_id.erase(peer_key)
	if _sent_weapon_setup_key_by_steam_id.has(peer_key):
		_sent_weapon_setup_key_by_steam_id.erase(peer_key)


func _bo_prune_dead_lan_slots_if_in_lobby() -> void:
	if _should_freeze_online_run_slots():
		return
	for i in range(_session_remote_peer_keys.size() - 1, -1, -1):
		var k = str(_session_remote_peer_keys[i])
		if k.begins_with("lan:") and not _connection_by_peer_key.has(k):
			ModLoaderLog.info("CoopPlus: Pruning dead LAN key '%s' from lobby remote slots." % [k], BO_LOG_NAME)
			_session_remote_peer_keys.remove(i)
			_host_known_remote_ids.erase(k)


# ==============================================================================
# Fix 4: RetryWave only expects connected peers & generation-scoped stall timeout
#
# The stall timeout used to be a single timestamp that was only cleared when a
# retry was cancelled, never when one succeeded. Because the RetryWave context
# key is "<wave>:<retries>" and retries increments on every successful retry, the
# SECOND retry of a run reused the first retry's timestamp: the moment any single
# player pressed Retry, (now - stale_stamp) was already far past 15s and the
# watchdog fired instantly, starting the new wave with only the players who had
# confirmed so far. Everyone else - still connected, still on the retry screen -
# received no game_start_prepare/game_start_commit, so the Host kept their
# full-health proxy in the new wave (invincible to the other players) until the
# wave ended. The timestamp is now bound to the context key it belongs to and is
# cleared whenever that generation ends, so it can only ever fire for a retry
# that has genuinely made no progress for 15 seconds.
# ==============================================================================

const BO_RETRY_WAVE_STALL_TIMEOUT_MSEC = 15000

var _bo_retry_wave_stall_context_key: String = ""
var _bo_retry_wave_stall_msec: int = 0
var _bo_retry_wave_stall_ready_count: int = 0


func _bo_reset_retry_wave_stall_watchdog() -> void:
	_bo_retry_wave_stall_context_key = ""
	_bo_retry_wave_stall_msec = 0
	_bo_retry_wave_stall_ready_count = 0


# Called by upstream whenever a retry generation ends (scene restart, run end,
# new run, game_start reset). Without this hook the watchdog outlives the retry
# it was measuring, which is what produced the stuck-and-invincible player.
func _clear_retry_wave_sync_state(_reason: String = "") -> void:
	_bo_reset_retry_wave_stall_watchdog()
	._clear_retry_wave_sync_state(_reason)


# Any restart beginning a new generation invalidates the previous window.
func _start_synced_retry_wave_restart(context_key: String, expected_ids: Array) -> void:
	_bo_reset_retry_wave_stall_watchdog()
	._start_synced_retry_wave_restart(context_key, expected_ids)

func _get_retry_wave_expected_ids() -> Array:
	var expected = []
	var self_id = _get_retry_wave_self_id()
	if self_id != "":
		expected.append(self_id)
	if _lobby_id != 0:
		_refresh_lobby_members()
	for peer_key_value in _get_remote_ids_for_host_sync():
		var steam_id = str(peer_key_value)
		if steam_id == "" or steam_id == _self_steam_id or expected.has(steam_id):
			continue
		# CoopPlus fix: ONLY expect players who are currently connected!
		# Disconnected / dead slots must not hold the RetryWave confirmation hostage.
		if not _connection_by_peer_key.has(steam_id):
			continue
		expected.append(steam_id)
	return expected


func _try_start_retry_wave_if_all_ready() -> void:
	# Only the Host drives a synced retry; clients must never force a start.
	if not _is_game_host():
		._try_start_retry_wave_if_all_ready()
		return
	var context_key = _get_retry_wave_network_context_key()
	if context_key == "" or _retry_wave_ready_context_key != context_key:
		# Nothing (or a different generation) is being confirmed right now.
		_bo_reset_retry_wave_stall_watchdog()
		._try_start_retry_wave_if_all_ready()
		return

	var now = OS.get_ticks_msec()
	var ready_count = _retry_wave_ready_by_steam_id.size()

	# Bind the window to this generation. A stamp carried over from an earlier
	# retry (the old bug) can no longer fire the moment the next retry begins.
	if _bo_retry_wave_stall_context_key != context_key:
		_bo_retry_wave_stall_context_key = context_key
		_bo_retry_wave_stall_msec = now
		_bo_retry_wave_stall_ready_count = ready_count
	elif ready_count > _bo_retry_wave_stall_ready_count:
		# A peer just confirmed: the room is still making progress, so the
		# 15s window restarts instead of expiring under an active rollout.
		_bo_retry_wave_stall_ready_count = ready_count
		_bo_retry_wave_stall_msec = now

	# Let upstream take the normal all-ready path first; it is the preferred exit.
	._try_start_retry_wave_if_all_ready()
	if not _pending_host_game_start.empty():
		# A restart was already launched - this generation is over.
		_bo_reset_retry_wave_stall_watchdog()
		return
	if _retry_wave_last_started_context_key == context_key:
		_bo_reset_retry_wave_stall_watchdog()
		return

	# The binding above is the "armed" sentinel, not the timestamp value: a stamp
	# of 0 is a legitimate tick and must not read as "no window open".
	if _bo_retry_wave_stall_context_key == context_key and (now - _bo_retry_wave_stall_msec) > BO_RETRY_WAVE_STALL_TIMEOUT_MSEC:
		# Genuine stall: nobody has confirmed for 15s. Proceed with every
		# currently-connected peer rather than only the ones already ready, so a
		# slow confirmer is carried into the new wave by the normal
		# prepare/commit handshake instead of being left behind on the retry
		# screen as an invincible ghost on the Host's side.
		var expected_ids = _get_retry_wave_expected_ids()
		if expected_ids.empty():
			return
		ModLoaderLog.warning("CoopPlus: RetryWave stall timeout after %d ms for %s; starting with connected peers %s" % [now - _bo_retry_wave_stall_msec, context_key, str(expected_ids)], BO_LOG_NAME)
		_start_synced_retry_wave_restart(context_key, expected_ids)
