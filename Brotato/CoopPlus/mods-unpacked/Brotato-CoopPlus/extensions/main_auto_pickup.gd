extends "res://main.gd"

# CoopPlus: wave-end sharing for DLC mutation jars and meca parts.
#
# Only `mutation_consumable_fruit` (mutation jar) and
# `meca_parts_consumable` (meca chip) are handled. Evolution fruits
# (`meca_consumable_fruit` / `mutant_consumable_fruit`, which add/subtract
# stat_evolution) are deliberately NOT auto-picked.
#
# This runs at the start of `clean_up_room()`, BEFORE the parent cleans the room:
# `_on_EndWaveTimer_timeout` is too late -- vanilla's clean_up_room already ran
# and attracted/removed the ground pickups by then. Records queued here are
# flushed by the parent BrotatoOnline clean_up_room() / end-wave flush.
#
# Distribution follows the game's own pickup eligibility:
# - `RunData.can_pick_up_consumable(data, player)` must pass;
# - meca chip: meca-only, or (not mutant-only and evolution > 0);
# - mutation jar: mutant-only, or (not meca-only and evolution < 0);
# - dual evolution players can take either when evolution != 0.
# Every eligible living player gets one copy of each remaining pickup (crate
# logic within the eligible group): same-direction players all get one, while
# players of the other direction get nothing. No eligible player -> the pickup
# is left on the ground untouched.

const CP_BO_SETTINGS = preload("res://mods-unpacked/Brotato-CoopPlus/global/bo_settings.gd")

const SPECIAL_CONSUMABLE_IDS := {
	"mutation_consumable_fruit": true,
	"meca_parts_consumable": true,
}
const EVOLUTION_FRUIT_IDS := {
	"meca_consumable_fruit": true,
	"mutant_consumable_fruit": true,
}


func clean_up_room() -> void:
	if CP_BO_SETTINGS.gate(self, "ENABLE_SPECIAL_AUTO_COLLECT"):
		_cp_auto_collect_specials()
	.clean_up_room()


# Co-op evolution route lock: an evolution fruit of the opposite colour must not
# be picked up once the player is locked to a route (or is a meca-only /
# mutant-only character). BrotatoOnline can spawn a fruit from any killer's
# route and the vanilla pickup path does not always enforce the sign lock for a
# remote drop, so validate here before forwarding to the online/vanilla handler.
func on_consumable_picked_up(consumable, player_index: int) -> void:
	if is_instance_valid(consumable) and not bool(consumable.get("already_picked_up")):
		var data = consumable.get("consumable_data")
		if _cp_is_evolution_fruit(data) and not _cp_evolution_fruit_allowed(data, player_index):
			if CP_BO_SETTINGS.gate(self, "VERBOSE_LOG"):
				print("[CoopPlus][EvolutionLock] blocked %s for P%d" % [str(data.my_id), player_index + 1])
			consumable.set("already_picked_up", false)
			return
	.on_consumable_picked_up(consumable, player_index)


func _cp_is_evolution_fruit(data) -> bool:
	if data == null:
		return false
	if "my_id" in data and EVOLUTION_FRUIT_IDS.has(str(data.my_id)):
		return true
	if "my_id_hash" in data:
		var h = int(data.my_id_hash)
		return h == int(Keys.consumable_meca_fruit_hash) or h == int(Keys.consumable_mutant_fruit_hash)
	return false


func _cp_evolution_fruit_allowed(data, player_index: int) -> bool:
	if player_index < 0:
		return false
	if RunData.has_method("can_pick_up_consumable") and not RunData.can_pick_up_consumable(data, player_index):
		return false
	var kind = str(data.my_id) if "my_id" in data else ""
	var is_meca_fruit = kind == "meca_consumable_fruit"
	if not is_meca_fruit and kind != "mutant_consumable_fruit":
		var h = int(data.my_id_hash) if "my_id_hash" in data else 0
		is_meca_fruit = h == int(Keys.consumable_meca_fruit_hash)
		if not is_meca_fruit and h != int(Keys.consumable_mutant_fruit_hash):
			return true
	var meca_only = RunData.has_method("is_meca_only") and bool(RunData.is_meca_only(player_index))
	var mutant_only = RunData.has_method("is_mutant_only") and bool(RunData.is_mutant_only(player_index))
	var dual = RunData.has_method("is_dual_evolution") and bool(RunData.is_dual_evolution(player_index))
	if dual:
		return true
	if meca_only:
		return is_meca_fruit
	if mutant_only:
		return not is_meca_fruit
	var evolution = 0.0
	if RunData.has_method("get_player_effect"):
		evolution = float(RunData.get_player_effect(Keys.stat_evolution_hash, player_index))
	if abs(evolution) > 2.0:
		if evolution > 0.0:
			return is_meca_fruit
		if evolution < 0.0:
			return not is_meca_fruit
	return true


func _cp_is_special_pickup(data) -> bool:
	if data == null:
		return false
	if "my_id" in data and SPECIAL_CONSUMABLE_IDS.has(str(data.my_id)):
		return true
	if "my_id_hash" in data:
		var h = int(data.my_id_hash)
		if h == int(Keys.consumable_mutation_fruit_hash) \
				or h == int(Keys.consumable_meca_parts_hash):
			return true
	return false


func _cp_auto_collect_specials() -> void:
	if _cp_is_online_client():
		# The host distributes and syncs every player's copy.
		return
	var consumables = get("_consumables")
	if typeof(consumables) != TYPE_ARRAY or consumables.empty():
		return
	var targets = _cp_alive_players()
	if targets.empty():
		return
	var online = _cp_is_online_session()
	var seen_ids := {}
	for consumable in consumables.duplicate():
		if not is_instance_valid(consumable):
			continue
		if bool(consumable.get("already_picked_up")):
			continue
		var data = consumable.get("consumable_data")
		if not _cp_is_special_pickup(data):
			continue
		var id = ""
		if consumable.has_meta("bo_pickup"):
			id = str(consumable.get_meta("bo_pickup"))
		if id != "":
			if seen_ids.has(id):
				continue
			seen_ids[id] = true
		elif online:
			# Online specials always carry an id; without it we cannot sync.
			continue
		var kind = str(data.my_id)
		var receivers := []
		for idx in targets:
			if _cp_player_eligible(data, int(idx)):
				receivers.append(int(idx))
		if receivers.empty():
			print("[CoopPlus][AutoPick] skip id=%s kind=%s no eligible player" % [id, kind])
			continue
		var handed = []
		for idx in receivers:
			var full_hp = _cp_player_full_hp(idx)
			if has_method("_bo_apply_remote_reward"):
				call("_bo_apply_remote_reward", kind, idx, full_hp)
			if online and id != "":
				_cp_queue_pickup_record(id, kind, idx, full_hp)
			handed.append(str(idx))
		_cp_remove_special_node(consumable, id)
		print("[CoopPlus][AutoPick] id=%s kind=%s -> players=[%s]" % [id, kind, ", ".join(handed)])


# Mirrors the game's pickup eligibility for these two pickups (see
# l4l-MoreThanEnoughPickup pickup_rules.gd / RunData.can_pick_up_consumable).
func _cp_player_eligible(data, player_index: int) -> bool:
	if RunData.has_method("can_pick_up_consumable") and not RunData.can_pick_up_consumable(data, player_index):
		return false
	var kind = str(data.my_id) if "my_id" in data else ""
	var evolution = 0.0
	if RunData.has_method("get_player_effect"):
		evolution = float(RunData.get_player_effect(Keys.stat_evolution_hash, player_index))
	var meca_only = RunData.has_method("is_meca_only") and bool(RunData.is_meca_only(player_index))
	var mutant_only = RunData.has_method("is_mutant_only") and bool(RunData.is_mutant_only(player_index))
	var dual = RunData.has_method("is_dual_evolution") and bool(RunData.is_dual_evolution(player_index))
	if dual:
		return evolution != 0.0
	if kind == "meca_parts_consumable":
		return meca_only or ((not mutant_only) and evolution > 0.0)
	if kind == "mutation_consumable_fruit":
		return mutant_only or ((not meca_only) and evolution < 0.0)
	return true


func _cp_queue_pickup_record(id: String, kind: String, player_index: int, full_hp: bool) -> void:
	var received = get("_bo_received")
	if typeof(received) == TYPE_DICTIONARY:
		var key = str(player_index) + ":" + id
		if received.has(key):
			return
		received[key] = true
	var removed = get("_bo_removed")
	if typeof(removed) == TYPE_DICTIONARY:
		removed[id] = true
	var outbox = get("_bo_outbox")
	if typeof(outbox) != TYPE_ARRAY:
		return
	# Last column (host-cleaning flag) makes clients apply the reward even when
	# the row belongs to their own local player, since they did not pick it up.
	outbox.append([id, kind, player_index, full_hp, true])


func _cp_remove_special_node(consumable, id: String) -> void:
	if not is_instance_valid(consumable):
		return
	if consumable.has_meta("bo_pickup"):
		consumable.remove_meta("bo_pickup")
	if id != "":
		var ground = get("_bo_ground")
		if typeof(ground) == TYPE_DICTIONARY:
			ground.erase(id)
		var removed = get("_bo_removed")
		if typeof(removed) == TYPE_DICTIONARY:
			removed[id] = true
	if has_method("despawn_consumable"):
		call("despawn_consumable", consumable)
	else:
		consumable.queue_free()


func _cp_alive_players() -> Array:
	var out = []
	var players = get("_players")
	for idx in range(RunData.get_player_count()):
		if not _cp_player_dead(players, idx):
			out.append(idx)
	return out


func _cp_player_dead(players, idx: int) -> bool:
	if idx < 0:
		return true
	if typeof(players) == TYPE_ARRAY and idx < players.size():
		var player = players[idx]
		if is_instance_valid(player) and player.get("dead") != null and bool(player.get("dead")):
			return true
	return false


func _cp_player_full_hp(idx: int) -> bool:
	var players = get("_players")
	if typeof(players) != TYPE_ARRAY or idx < 0 or idx >= players.size():
		return false
	var player = players[idx]
	if not is_instance_valid(player):
		return false
	var cur = player.get("current_stats")
	var mx = player.get("max_stats")
	if cur == null or mx == null:
		return false
	return float(cur.get("health", 0.0)) >= float(mx.get("health", 1.0))


func _cp_is_online_session() -> bool:
	if has_method("_brotato_online_is_online_session_active"):
		return bool(_brotato_online_is_online_session_active())
	return false


func _cp_is_online_client() -> bool:
	if has_method("_brotato_online_is_online_client"):
		return bool(_brotato_online_is_online_client())
	return false
