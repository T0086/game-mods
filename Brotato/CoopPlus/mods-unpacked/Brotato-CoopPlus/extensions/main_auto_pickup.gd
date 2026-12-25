extends "res://main.gd"

# CoopPlus: wave-end sharing for DLC mutation jars and meca parts.
#
# Only `mutation_consumable_fruit` (mutation jar) and
# `meca_parts_consumable` (meca chip) are handled. The evolution fruits
# (`meca_consumable_fruit` / `mutant_consumable_fruit`, which add/subtract
# stat_evolution) are deliberately NOT auto-picked.
#
# Distribution rule:
# - All living players have the same evolution direction (or are all
#   neutral/dual): crate logic — every living player gets one copy of each
#   remaining jar/chip.
# - Players have different directions (some meca, some mutant): each pickup goes
#   only to players of its own direction — chips to meca players, jars to mutant
#   players; neutral/dual players are eligible for both.
#
# Rewards are applied on the host and sent through BrotatoOnline's dlc_pickups
# "items" message; rows are marked as host-cleaning so a client applies the
# reward even when it is for the client's own local player. Clients never run
# this distribution path.

const CP_BO_SETTINGS = preload("res://mods-unpacked/Brotato-CoopPlus/global/bo_settings.gd")

const SPECIAL_CONSUMABLE_IDS := {
	"mutation_consumable_fruit": true,
	"meca_parts_consumable": true,
}
const ITEM_DIRECTION := {
	"mutation_consumable_fruit": "mutant",
	"meca_parts_consumable": "meca",
}


func _on_EndWaveTimer_timeout() -> void:
	if CP_BO_SETTINGS.gate(self, "ENABLE_SPECIAL_AUTO_COLLECT"):
		_cp_auto_collect_specials()
	._on_EndWaveTimer_timeout()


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
	var directions := {}
	var seen_directions := {}
	for idx in targets:
		var dir = _cp_player_direction(int(idx))
		directions[int(idx)] = dir
		if dir != "neutral":
			seen_directions[dir] = true
	var same_direction = seen_directions.size() <= 1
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
		var item_dir = str(ITEM_DIRECTION.get(kind, ""))
		var receivers := []
		for idx in targets:
			var dir = str(directions.get(int(idx), "neutral"))
			# Same direction: crate logic for everyone.
			# Mixed directions: only the item's own route (+ neutral/dual).
			if same_direction or dir == "neutral" or dir == item_dir:
				receivers.append(int(idx))
		var handed = []
		for idx in receivers:
			var full_hp = _cp_player_full_hp(idx)
			if has_method("_bo_apply_remote_reward"):
				call("_bo_apply_remote_reward", kind, idx, full_hp)
			if online and id != "":
				_cp_queue_pickup_record(id, kind, idx, full_hp)
			handed.append("%d:%s" % [idx, str(directions.get(idx, "neutral"))])
		_cp_remove_special_node(consumable, id)
		print("[CoopPlus][AutoPick] id=%s kind=%s item_dir=%s same_dir=%s -> [%s]" % [
			id, kind, item_dir, str(same_direction), ", ".join(handed)])


func _cp_player_direction(player_index: int) -> String:
	if RunData.has_method("is_meca_only") and bool(RunData.is_meca_only(player_index)):
		return "meca"
	if RunData.has_method("is_mutant_only") and bool(RunData.is_mutant_only(player_index)):
		return "mutant"
	var evolution = 0.0
	if RunData.has_method("get_player_effect"):
		evolution = float(RunData.get_player_effect(Keys.stat_evolution_hash, player_index))
	var dual = false
	if RunData.has_method("is_dual_evolution"):
		dual = bool(RunData.is_dual_evolution(player_index))
	var threshold = float(ItemService.EVOLUTION_CAMP_LOCK_THRESHOLD)
	if not dual and abs(evolution) > threshold:
		return "meca" if evolution > 0.0 else "mutant"
	return "neutral"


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
