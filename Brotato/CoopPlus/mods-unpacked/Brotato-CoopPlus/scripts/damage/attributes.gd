extends Reference

# Same public stat accessor as the game's primary-stat UI. Ownership comes from
# BrotatoOnline's local slot map; never substitute P1 for an unidentified client.
const FIELDS = [
	["stat_max_hp", "生命", ""], ["stat_hp_regeneration", "再生", ""],
	["stat_lifesteal", "吸血", "%"], ["stat_percent_damage", "伤害", "%"],
	["stat_melee_damage", "近战", ""], ["stat_ranged_damage", "远程", ""],
	["stat_elemental_damage", "元素", ""], ["stat_attack_speed", "攻速", "%"],
	["stat_crit_chance", "暴击", "%"], ["stat_crit_damage", "暴伤", "%"],
	["stat_engineering", "工程", ""], ["stat_range", "范围", ""],
	["stat_armor", "护甲", ""], ["stat_dodge", "闪避", "%"],
	["stat_speed", "速度", "%"], ["stat_luck", "幸运", ""],
	["stat_harvesting", "收获", ""], ["stat_curse", "诅咒", ""],
	["stat_structure_percent_damage", "建筑增伤", "%"],
	["stat_structure_range", "建筑射程", ""],
	["stat_evolution", "进化", ""], ["stat_levels", "等级", ""],
	["stat_materials", "材料", ""]
]

func sample(utils, keys, api, player_count: int) -> Array:
	var indices = []
	var online = is_instance_valid(api) and api.has_method("is_online") and api.is_online()
	if online:
		if api.has_method("get_local_player_indices"):
			indices = api.get_local_player_indices()
	else:
		indices = range(player_count)
	var result = []
	if not is_instance_valid(utils) or not utils.has_method("get_stat"):
		return result
	# Utils.get_stat(hash, slot) dereferences RunData.players_data[slot]; calling it
	# for a local slot that does not exist yet (selection / scene transition, or a
	# client before its slot data is installed) crashes the engine at the native
	# Variant call with 0xc0000005 (same offset as the old lobby crash). Skip such
	# slots instead -- the panel shows "等待玩家槽位" and resumes once data exists.
	var players_data = null
	var tree = Engine.get_main_loop()
	if tree != null and tree is SceneTree and tree.root != null:
		var run_data = tree.root.get_node_or_null("RunData")
		if run_data != null:
			players_data = run_data.get("players_data")
	for index in indices:
		if typeof(index) != TYPE_INT or index < 0 or index >= player_count:
			continue
		if typeof(players_data) != TYPE_ARRAY or index >= players_data.size() or players_data[index] == null:
			continue
		var values = []
		for field in FIELDS:
			var stat_hash = keys.get(field[0] + "_hash") if is_instance_valid(keys) else field[0].hash()
			# DLC-only keys can be absent on installations without that DLC.
			if stat_hash == null:
				continue
			var value = utils.get_stat(int(stat_hash), index)
			if typeof(value) in [TYPE_INT, TYPE_REAL] and not is_nan(float(value)) and not is_inf(float(value)):
				values.append({"key": field[0], "name": field[1], "value": floor(float(value)), "suffix": field[2]})
		result.append({"player": index, "values": values})
	return result
