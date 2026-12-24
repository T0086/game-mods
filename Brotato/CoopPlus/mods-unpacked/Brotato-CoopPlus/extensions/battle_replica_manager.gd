extends "res://mods-unpacked/six666-BrotatoOnline/scripts/battle_replica_manager.gd"

# Fix: a remote enemy killed by a *remote* player is attributed to nobody, so the
# sea pig's curse (and every other "killed by player N" reward) lands on the wrong
# player -- observed as the curse being applied to the host.
#
# Root cause is a dropped field, not a missing feature. `state_snapshot.gd`'s
# `_queue_death_event_once(net_id, category, pos, cause, player_index)` already puts
# `"player_index"` into the event payload, and `session_manager.gd` forwards the
# event dictionary verbatim. But upstream's `_process_battle_events()` reads the
# event, calls `_schedule_remote_death(net_id, category, pos, at, "death_event")`
# -- dropping `player_index` -- and `_apply_pending_remote_death()` then hardcodes
# `killed_by_player_index = -1` with `enemy_killed_by_player = false`.
#
# The boss path does it right: `state_snapshot.gd:_make_remote_kill_die_args()`
# builds a proper `DieArgs` with `from` resolved from the locator. This extension
# does for the regular-enemy path what the boss path already does.
#
# Only the die-args assembly is overridden; the scheduling/dedup/cleanup machinery
# is inherited untouched, so death timing and the visual delay behave exactly as
# before.

# net_id -> killing player's index, as reported by the host's death_event. Kept
# beside `_pending_remote_deaths` and cleared with it, so a recycled net id can
# never inherit the previous entity's killer.
var _bo_pending_death_killers := {}


# The only host->client entry that carries the killer's index. Vanilla's signature
# has no such parameter, so the value is stashed in `_bo_pending_death_killers`
# before `_schedule_remote_death` -- which cannot accept it -- is called.
#
# `_process_battle_events` is reproduced here because the value is consumed at the
# call site, before `_schedule_remote_death` runs. Everything else in the loop is
# identical to upstream so behaviour does not drift.
func _process_battle_events(snapshot: Dictionary, server_time_msec: int, now: int) -> void:
    var events = snapshot.get("events", [])
    if typeof(events) != TYPE_ARRAY or events.empty():
        return
    for event in events:
        if typeof(event) != TYPE_DICTIONARY:
            continue
        var event_type = str(event.get("event_type", ""))
        var event_id = int(event.get("event_id", 0))
        var event_key = event_type + ":" + str(event_id)
        if event_id > 0:
            if _seen_battle_event_ids.has(event_key):
                continue
            _seen_battle_event_ids[event_key] = true
        if event_type == "death_event":
            var net_id = str(event.get("target_net_id", event.get("net_id", "")))
            if net_id == "":
                continue
            var category = str(event.get("category", _host_entity_category.get(net_id, "")))
            if not _should_sync_remote_death_for_category(category):
                continue
            var pos = _dict_to_vec2(event.get("pos", {}))
            var event_server_time = int(event.get("server_time_msec", server_time_msec))
            var elapsed = max(0, server_time_msec - event_server_time)
            var delay = max(0, DEATH_VISUAL_DELAY_MSEC - elapsed)
            # The fix: remember who the host says did the killing, before the
            # value is lost in the signature-less scheduler.
            _bo_pending_death_killers[net_id] = int(event.get("player_index", -1))
            _schedule_remote_death(net_id, category, pos, now + delay, "death_event")
    _prune_seen_battle_events()


# Killer table lifecycle. `_bo_pending_death_killers` is keyed by the same net id
# as `_pending_remote_deaths`, so it must be dropped exactly when that dict is, or
# a reused net id could inherit a stale killer. Both upstream clear sites are
# mirrored here rather than hooked, because the base methods erase the dict in
# place and an extension cannot observe that.
func _clear_all(reason: String) -> void:
    ._clear_all(reason)
    _bo_pending_death_killers.clear()


func _suspend_client_battle_layer(reason: String) -> void:
    ._suspend_client_battle_layer(reason)
    _bo_pending_death_killers.clear()


# Reproduced to consult the killer table. The attribute the vanilla path hardcodes
# is the only thing that changes; the node lookup, `dead` guard, meta flag and
# cleanup sequence all match upstream so the vanilla death lifecycle is preserved.
func _apply_pending_remote_death(id: String) -> void:
    var node = _host_entities.get(id, null)
    if _is_valid_node(node):
        var already_dead = bool(node.get("dead")) if node.get("dead") != null else false
        if node.has_method("die") and not already_dead:
            node.set_meta("brotato_online_remote_death_applying", true)
            node.call("die", _bo_make_remote_death_die_args(id))
        elif not already_dead and not node.is_queued_for_deletion():
            node.queue_free()
    _cleanup_host_entity_tracking(id)
    _pending_remote_deaths.erase(id)
    _locally_killed_until.erase(id)
    _sent_kill_claim_ids.erase(id)
    _bo_pending_death_killers.erase(id)


# Mirror of `state_snapshot.gd:_make_remote_kill_die_args()`, kept as close to it
# as the call site allows. When no killer index reached us (older host, or a death
# with no credited player) fall back to vanilla's neutral args so nothing regresses.
func _bo_make_remote_death_die_args(id: String):
    var killer = int(_bo_pending_death_killers.get(id, -1))
    var die_args = Entity.DieArgs.new()
    die_args.from = null
    die_args.knockback_vector = Vector2.ZERO
    die_args.cleaning_up = false
    die_args.is_burning = false
    if killer < 0 or killer >= RunData.get_player_count():
        die_args.enemy_killed_by_player = false
        die_args.killed_by_player_index = -1
        die_args.killing_blow_dmg_value = 0
        return die_args
    die_args.enemy_killed_by_player = true
    die_args.killed_by_player_index = killer
    # The host does not ship the killing-blow amount with the death event, and the
    # node is already at 0 HP by the time we apply the death, so there is no local
    # damage figure to use. 1 matches the "at least one point of damage" contract
    # of `_make_remote_kill_die_args()` without inventing a number.
    die_args.killing_blow_dmg_value = 1
    var locator = _get_runtime_locator()
    if locator != null and locator.has_method("get_players"):
        var players = locator.get_players()
        if typeof(players) == TYPE_ARRAY and killer < players.size():
            var player = players[killer]
            if _is_valid_node(player):
                die_args.from = player
    return die_args
