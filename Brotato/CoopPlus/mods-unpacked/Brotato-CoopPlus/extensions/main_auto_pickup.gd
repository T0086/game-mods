extends "res://main.gd"

# CoopPlus: wave-end auto pickup for DLC evolution/mutation pickups.
#
# `meca_consumable_fruit` / `mutant_consumable_fruit` (evolution fruits) are not
# attracted by vanilla at wave end (`should_be_picked_up_at_end_of_wave()` is
# false); in online co-op leftover specials can also be discarded by the client
# cleanup before the vanilla attraction runs. Just before the end-wave cleanup,
# the local player picks up every remaining special pickup through the normal
# `Consumable.pickup()` path, so the reward is applied and synced exactly as a
# walk-over pickup would be.

const CP_BO_SETTINGS = preload("res://mods-unpacked/Brotato-CoopPlus/global/bo_settings.gd")

const SPECIAL_CONSUMABLE_IDS := {
	"meca_consumable_fruit": true,
	"mutant_consumable_fruit": true,
	"mutation_consumable_fruit": true,
	"meca_parts_consumable": true,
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
		if h == int(Keys.consumable_meca_fruit_hash) \
				or h == int(Keys.consumable_mutant_fruit_hash) \
				or h == int(Keys.consumable_mutation_fruit_hash) \
				or h == int(Keys.consumable_meca_parts_hash):
			return true
	return false


func _cp_auto_collect_specials() -> void:
	var consumables = get("_consumables")
	if typeof(consumables) != TYPE_ARRAY or consumables.empty():
		return
	var local_players = _cp_local_living_players()
	if local_players.empty():
		return
	var picked = []
	for consumable in consumables.duplicate():
		if not is_instance_valid(consumable):
			continue
		if bool(consumable.get("already_picked_up")):
			continue
		var data = consumable.get("consumable_data")
		if not _cp_is_special_pickup(data):
			continue
		# Use the first living local player, like vanilla's local pickup owner.
		var player_index = int(local_players[0])
		consumable.call("pickup", player_index)
		picked.append(str(data.my_id) + "@" + str(player_index))
	if not picked.empty():
		print("[CoopPlus][AutoPick] picked=%s" % str(picked))


func _cp_local_living_players() -> Array:
	var out = []
	var players = get("_players")
	for idx in _cp_local_player_indices():
		if _cp_player_is_alive(players, idx):
			out.append(idx)
	return out


func _cp_local_player_indices() -> Array:
	var out = []
	var online = false
	if has_method("_brotato_online_is_online_session_active"):
		online = bool(_brotato_online_is_online_session_active())
	if online:
		if has_method("_brotato_online_get_slot_manager"):
			var slots = _brotato_online_get_slot_manager()
			if slots != null and slots.has_method("get_local_player_indices"):
				var raw = slots.get_local_player_indices()
				if typeof(raw) == TYPE_ARRAY:
					for idx in raw:
						out.append(int(idx))
		if out.empty() and has_method("_brotato_online_get_local_client_player_index"):
			out.append(int(_brotato_online_get_local_client_player_index()))
	if out.empty():
		for idx in range(RunData.get_player_count()):
			out.append(idx)
	return out


func _cp_player_is_alive(players, idx: int) -> bool:
	if idx < 0:
		return false
	if typeof(players) == TYPE_ARRAY and idx < players.size():
		var player = players[idx]
		if is_instance_valid(player) and player.get("dead") != null and bool(player.get("dead")):
			return false
	return true

