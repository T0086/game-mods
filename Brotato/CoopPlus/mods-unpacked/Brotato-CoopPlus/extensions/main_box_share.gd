extends "res://main.gd"

# CoopPlus: 捡到箱子全队共享。
#
# 物品箱（普通/传奇）在联机里由主机权威：主机每个玩家的 _consumables_to_process
# 队列会在回合末通过 BrotatoOnline 的 progression 快照发给客户端。
# 做法：主机在一次拾取前后对比各玩家的箱子数量——父类（原版）给谁加了，就不管谁；
# 没加到的玩家各补一个同款箱子（拾取者也算）。这样不管原版把这次拾取记在哪个
# player_index 上，最终都是全队每人各得一份。客户端不做，避免和主机快照重复。

const BO_SETTINGS = preload("res://mods-unpacked/Brotato-CoopPlus/global/bo_settings.gd")
const BOX_SHARED_META := "coopplus_box_shared"


func on_consumable_picked_up(consumable: Node, player_index: int) -> void:
	# 先判定/打标并记录各玩家现有的同款箱子数，再调父类：父类处理完会把箱子
	# 节点还回对象池，事后查节点/属性不可靠。
	var data = null
	var is_box = false
	var should_share = false
	if is_instance_valid(consumable):
		data = consumable.consumable_data
		is_box = _cp_is_item_box_data(data)
		should_share = _cp_should_share_box(data, consumable)
		if should_share:
			consumable.set_meta(BOX_SHARED_META, true)
	var before = []
	if should_share:
		before = _cp_box_counts(data)
	if is_box:
		_cp_log_box("pickup", player_index, data, should_share)
	.on_consumable_picked_up(consumable, player_index)
	if should_share:
		_cp_fill_missing_box(data, before)
		_cp_log_box("shared", player_index, data, true, before, _cp_box_counts(data))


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


func _cp_is_authority() -> bool:
	if has_method("_brotato_online_is_online_session_active") and _brotato_online_is_online_session_active():
		if has_method("_brotato_online_is_game_host"):
			return bool(_brotato_online_is_game_host())
		return false
	return true


func _cp_box_kind(data) -> String:
	if data == null:
		return ""
	if "my_id" in data:
		return str(data.my_id)
	return ""


func _cp_box_counts(data) -> Array:
	var out = []
	var kind = _cp_box_kind(data)
	var all_queues = get("_consumables_to_process")
	if typeof(all_queues) != TYPE_ARRAY:
		return out
	for queue in all_queues:
		var n = 0
		if typeof(queue) == TYPE_ARRAY:
			for entry in queue:
				if entry != null and "consumable_data" in entry:
					if _cp_box_kind(entry.consumable_data) == kind and kind != "":
						n += 1
		out.append(n)
	return out


# 每个玩家若相比拾取前没有多出一个同款箱子，就补一个（含拾取者本人）。
func _cp_fill_missing_box(data, before: Array) -> void:
	var all_queues = get("_consumables_to_process")
	if typeof(all_queues) != TYPE_ARRAY:
		return
	var kind = _cp_box_kind(data)
	var player_count = RunData.get_player_count()
	for target in range(player_count):
		if target < 0 or target >= all_queues.size():
			continue
		var queue = all_queues[target]
		if typeof(queue) != TYPE_ARRAY:
			continue
		var had = int(before[target]) if target < before.size() else 0
		var now_count = 0
		for entry in queue:
			if entry != null and "consumable_data" in entry:
				if _cp_box_kind(entry.consumable_data) == kind and kind != "":
					now_count += 1
		if now_count > had:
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


# 箱子会被对象池复用。共享标记必须在重新取出节点时清掉，否则同一节点第二次
# 被当成箱子捡起时会带着旧标记，静默跳过共享。
func get_node_from_pool(id: int, parent: Node):
	var node = .get_node_from_pool(id, parent)
	if is_instance_valid(node) and node.has_meta(BOX_SHARED_META):
		node.remove_meta(BOX_SHARED_META)
	return node


func _cp_queue_sizes() -> Array:
	var out = []
	var all_queues = get("_consumables_to_process")
	if typeof(all_queues) != TYPE_ARRAY:
		return out
	for queue in all_queues:
		out.append(queue.size() if typeof(queue) == TYPE_ARRAY else -1)
	return out


func _cp_log_box(phase: String, player_index: int, data, share: bool, before = null, after = null) -> void:
	var online = false
	var host = false
	if has_method("_brotato_online_is_online_session_active"):
		online = bool(_brotato_online_is_online_session_active())
	if has_method("_brotato_online_is_game_host"):
		host = bool(_brotato_online_is_game_host())
	var kind = _cp_box_kind(data)
	var gate = BO_SETTINGS.gate(self, "ENABLE_CRATE_FOR_ALL")
	var prefix = "[CoopPlus][Box] "
	if phase == "shared":
		print(prefix + "shared picker=%d kind=%s counts=%s -> %s queues=%s" % [
			player_index, kind, str(before), str(after), str(_cp_queue_sizes())])
	else:
		print(prefix + "pickup picker=%d kind=%s coop=%s count=%d online=%s host=%s gate=%s share=%s" % [
			player_index, kind, str(RunData.is_coop_run), RunData.get_player_count(), str(online), str(host), str(gate), str(share)])
