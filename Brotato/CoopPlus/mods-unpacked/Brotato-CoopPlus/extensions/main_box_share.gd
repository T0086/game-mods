extends "res://main.gd"

# CoopPlus: 捡到箱子全队共享。
#
# 物品箱（普通/传奇）在联机里由主机权威：主机每个玩家的 _consumables_to_process
# 队列会在回合末通过 BrotatoOnline 的 progression 快照发给客户端。
# 所以在主机本地拾取处理完之后，把同一个箱子复制进其他玩家的待处理队列
# （以及他们头顶的 "待处理" HUD 列表），其他玩家就会各自开自己的那份箱子。
# 客户端不做这件事，避免和主机快照重复。
#
# 兼容本地多人：非在线会话时同样在本地主机 Main 上执行。

const BO_SETTINGS = preload("res://mods-unpacked/Brotato-CoopPlus/global/bo_settings.gd")
const BOX_SHARED_META := "coopplus_box_shared"


func on_consumable_picked_up(consumable: Node, player_index: int) -> void:
	var data = null
	if is_instance_valid(consumable):
		data = consumable.consumable_data
	.on_consumable_picked_up(consumable, player_index)
	if not _cp_should_share_box(data, consumable):
		return
	consumable.set_meta(BOX_SHARED_META, true)
	_cp_share_box(data, player_index)


func _cp_should_share_box(data, consumable) -> bool:
	if not RunData.is_coop_run or RunData.get_player_count() < 2:
		return false
	if not BO_SETTINGS.gate(self, "ENABLE_CRATE_FOR_ALL"):
		return false
	if not is_instance_valid(consumable) or consumable.has_meta(BOX_SHARED_META):
		return false
	if not _cp_is_item_box_data(data):
		return false
	return _cp_is_authority()


func _cp_is_item_box_data(data) -> bool:
	if data == null:
		return false
	if "my_id" in data:
		var my_id = str(data.my_id)
		if my_id == "consumable_item_box" or my_id == "consumable_legendary_item_box":
			return true
	if "my_id_hash" in data:
		var id_hash = int(data.my_id_hash)
		if id_hash == int(Keys.consumable_item_box_hash) or id_hash == int(Keys.consumable_legendary_item_box_hash):
			return true
	return false


func _cp_is_authority() -> bool:
	if has_method("_brotato_online_is_online_session_active") and _brotato_online_is_online_session_active():
		if has_method("_brotato_online_is_game_host"):
			return bool(_brotato_online_is_game_host())
		return false
	return true


func _cp_share_box(data, picker: int) -> void:
	var all_queues = get("_consumables_to_process")
	if typeof(all_queues) != TYPE_ARRAY:
		return
	var player_count = RunData.get_player_count()
	for target in range(player_count):
		if target == picker:
			continue
		if target < 0 or target >= all_queues.size():
			continue
		var queue = all_queues[target]
		if typeof(queue) != TYPE_ARRAY:
			continue
		var box_data = data.duplicate() if data is Resource else data
		var to_process = UpgradesUI.ConsumableToProcess.new()
		to_process.consumable_data = box_data
		to_process.player_index = target
		queue.append(to_process)
		all_queues[target] = queue
		_cp_refresh_box_marker(target, box_data)
	set("_consumables_to_process", all_queues)


# 同步一下该玩家头顶的 "待处理" 消耗品列表；队列本身会在回合末被正常结算。
func _cp_refresh_box_marker(player_index: int, box_data) -> void:
	var containers = get("_things_to_process_player_containers")
	if typeof(containers) != TYPE_ARRAY:
		return
	if player_index < 0 or player_index >= containers.size():
		return
	var holder = containers[player_index]
	if not is_instance_valid(holder):
		return
	var consumables_list = holder.get("consumables")
	if consumables_list != null and consumables_list.has_method("add_element"):
		consumables_list.add_element(box_data)
