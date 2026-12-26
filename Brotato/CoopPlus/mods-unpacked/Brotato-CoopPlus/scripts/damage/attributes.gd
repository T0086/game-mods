extends Reference

# Same public stat accessor as the game's primary-stat UI. Ownership comes from
# BrotatoOnline's local slot map; never substitute P1 for an unidentified client.
const FIELDS = [
	["stat_max_hp", "生命", ""], ["stat_hp_regeneration", "再生", ""],
	["stat_lifesteal", "吸血", "%"], ["stat_percent_damage", "伤害", "%"],
	["stat_melee_damage", "近战", ""], ["stat_ranged_damage", "远程", ""],
	["stat_elemental_damage", "元素", ""], ["stat_attack_speed", "攻速", "%"],
	["stat_crit_chance", "暴击", "%"], ["stat_engineering", "工程", ""],
	["stat_range", "范围", ""], ["stat_armor", "护甲", ""],
	["stat_dodge", "闪避", "%"], ["stat_speed", "速度", "%"],
	["stat_luck", "幸运", ""], ["stat_harvesting", "收获", ""],
	["stat_curse", "诅咒", ""]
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
	for index in indices:
		if typeof(index) != TYPE_INT or index < 0 or index >= player_count:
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
