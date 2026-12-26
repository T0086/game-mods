extends Node

const MOD_ID = "Brotato-CoopPlus"
const ROUTE = "damage_state_v1"
const BASE_PATH = "res://mods-unpacked/Brotato-CoopPlus/scripts/damage"
var base_path = BASE_PATH
var ledger
var overlay
var api
var spawner
var scene_key = ""
var fresh_run = true
var run_id = ""
var attempt = 0
var sequence = 0
var remote_sequence = -1
var remote_attempt = -1
var remote_run = ""
var old_runs = []
var remote = {}
var remote_at = -1
var last_discovery = -1000
var last_send = -1000
var last_ui = -1000
var was_combat = false
var source_cache = {}
var attributes
var last_stats = -1000
var rejected_packets = 0
var received_packets = 0
var largest_hit = 0
var execution_adjustments = 0

func setup(path: String) -> void:
	base_path = path

func _ready() -> void:
	pause_mode = Node.PAUSE_MODE_PROCESS
	add_to_group("coopplus_damage_tracker")
	ledger = load(BASE_PATH + "/ledger.gd").new()
	attributes = load(BASE_PATH + "/attributes.gd").new()
	overlay = load(BASE_PATH + "/overlay.gd").new()
	add_child(overlay)
	get_tree().connect("node_added", self, "_node_added")
	_discover()
	set_process(true)

func _process(delta: float) -> void:
	var now = OS.get_ticks_msec()
	if now - last_discovery >= 500:
		last_discovery = now
		_discover()
	var main = _main()
	_observe_reset()
	if main != null:
		_ensure_wave(main)
	var combat = _combat_visible()
	var visible = _hud_visible()
	var paused = _paused()
	if _authority() and main != null and combat and not paused:
		ledger.elapsed += max(0.0, delta)
	if _host() and ledger.token != "":
		var interval = 500 if combat else 1500
		if was_combat and not combat:
			_send(true)
		elif now - last_send >= interval:
			_send(not combat or paused)
	var combat_changed = was_combat != combat
	was_combat = combat
	# Reward time never contributes to DPS, even though the small HUD stays visible.
	if not visible:
		overlay.refresh({}, false, false, "")
	elif combat_changed or now - last_ui >= 100:
		last_ui = now
		var state = remote if _client() else ledger.snapshot(paused)
		var message = ""
		if _client():
			if remote.empty() or int(remote.get("wave", -1)) != _wave():
				var waiting_rows = []
				for player in range(_players()):
					waiting_rows.append({"player": player, "pending": true})
				state = {"rows": waiting_rows}
				message = "等待房主统计…"
			elif now - remote_at > 3000:
				message = "同步暂缓 · 显示上次数据"
		overlay.refresh(state, true, paused and combat, message)
		if now - last_stats >= 500:
			last_stats = now
			overlay.refresh_attributes(attributes.sample(get_node_or_null("/root/Utils"), get_node_or_null("/root/Keys"), api, _players()), _players())

func _discover() -> void:
	if not is_instance_valid(api):
		api = null
		var candidates = get_tree().get_nodes_in_group("brotato_online_api")
		if not candidates.empty():
			api = candidates[0]
		if api != null and api.has_signal("mod_message_received"):
			api.connect("mod_message_received", self, "_message")
	var main = _main()
	if main != null:
		var found = main.get_node_or_null("EntitySpawner")
		if found != null and found != spawner:
			_watch_spawner(found)

func _node_added(node: Node) -> void:
	# Connect to spawn notifications before Main._ready starts spawning units.
	if node.name == "EntitySpawner" and node.has_signal("enemy_spawned"):
		_watch_spawner(node)

func _watch_spawner(value: Node) -> void:
	spawner = value
	for signal_name in ["enemy_spawned", "enemy_respawned"]:
		if value.has_signal(signal_name) and not value.is_connected(signal_name, self, "_watch_enemy"):
			value.connect(signal_name, self, "_watch_enemy")
	# One catch-up scan for enabling the mod in an existing battle, not polling.
	for key in ["enemies", "bosses"]:
		var units = _get(value, key)
		if typeof(units) == TYPE_ARRAY:
			for unit in units:
				_watch_enemy(unit)

func _watch_enemy(unit) -> void:
	if not is_instance_valid(unit) or not unit.has_signal("took_damage"):
		return
	if not unit.is_connected("took_damage", self, "_damage"):
		unit.connect("took_damage", self, "_damage")

func _damage(_unit, value: int, _direction: Vector2, _critical: bool, dodge: bool, protected: bool, _armor: bool, args, _hit_type: int, _one_shot: bool) -> void:
	if not _authority() or value <= 0 or dodge or protected:
		return
	var main = _main()
	if main == null or not _combat_visible():
		return
	var player = _get(args, "from_player_index")
	if typeof(player) != TYPE_INT or player < 0 or player > 3:
		return
	_ensure_wave(main)
	if _one_shot:
		var adjusted = _one_shot_damage(_unit, value)
		if adjusted != value:
			execution_adjustments += 1
		value = adjusted
	largest_hit = max(largest_hit, value)
	var source = _source(args)
	ledger.record(player, value, source[0], source[1])

func _one_shot_damage(unit, value: int) -> int:
	# Execution effects can report an artificial huge damage value. Bound only
	# those events; legitimate high-damage normal attacks remain untouched.
	var health = _get(_get(unit, "current_stats"), "health")
	if typeof(health) in [TYPE_INT, TYPE_REAL]:
		if health > 0:
			return int(min(value, health))
		if health < 0:
			return int(clamp(value + health, 0, value))
	var maximum = _get(_get(unit, "stats"), "health")
	return int(min(value, max(0, maximum))) if typeof(maximum) in [TYPE_INT, TYPE_REAL] else 0

func _ensure_wave(main: Node) -> void:
	var key = str(main.get_instance_id()) + ":" + str(_wave())
	if key == scene_key:
		return
	if fresh_run:
		ledger.reset()
		run_id = str(OS.get_unix_time()) + "-" + str(OS.get_ticks_usec())
		fresh_run = false
		attempt = 0
		source_cache.clear()
	scene_key = key
	largest_hit = 0
	execution_adjustments = 0
	last_stats = -1000
	attempt += 1
	ledger.begin(_wave(), key, _players())
	last_send = -1000
	if _client():
		# A valid host packet can arrive before this client's scene is installed.
		if int(remote.get("wave", -1)) != _wave():
			remote.clear()

func _observe_reset() -> void:
	var scene = get_tree().current_scene
	if scene == null:
		return
	var path = str(scene.filename).to_lower()
	if path.find("main_menu") != -1 or path.find("character_selection") != -1 or path.find("difficulty_selection") != -1 or path.find("weapon_selection") != -1:
		fresh_run = true
		scene_key = ""
		remote.clear()

func _main():
	var scene = get_tree().current_scene
	if scene != null and (str(scene.filename).get_file().to_lower() == "main.tscn" or str(scene.name).to_lower() == "main"):
		return scene
	return null

func _combat_visible() -> bool:
	var main = _main()
	if main == null:
		return false
	if is_instance_valid(api) and api.has_method("is_online") and api.is_online() and api.has_method("get_phase"):
		if str(api.get_phase()) != "battle":
			return false
	for path in ["UI/UpgradesUI", "UI/CoopUpgradesUI", "UI/RetryWave", "UI/EndRunUI", "UI/EndRun", "UI/ItemBoxUI"]:
		var node = main.get_node_or_null(path)
		if node is CanvasItem and node.is_visible_in_tree():
			return false
	var timer = main.get_node_or_null("WaveTimer")
	return timer is Timer and not timer.is_stopped()

func _hud_visible() -> bool:
	if is_instance_valid(api) and api.has_method("is_online") and api.is_online() and api.has_method("get_phase"):
		var phase = str(api.get_phase())
		if phase == "shop":
			return false
		if phase in ["battle", "progression", "run_end"]:
			return true
	return _main() != null

func diagnostic_text() -> String:
	var scene = get_tree().current_scene
	return "DPS：%s · %s\n场景：%s\n显示条件=%s，面板启用=%s\n已收=%d，拒收=%d，快照年龄=%s\n本机权威统计：本波最大单次=%s，秒杀修正=%s" % ["客机" if _client() else "房主/单机", str(api.get_phase()) if is_instance_valid(api) else "API未发现", str(scene.filename) if scene != null else "无", _hud_visible(), overlay.enabled, received_packets, rejected_packets, str((OS.get_ticks_msec() - remote_at) / 1000.0) if remote_at >= 0 else "未收到", largest_hit, execution_adjustments]

func _paused() -> bool:
	if get_tree().paused:
		return true
	var main = _main()
	if main == null:
		return false
	var menu = main.get_node_or_null("UI/PauseMenu")
	if menu is CanvasItem and menu.is_visible_in_tree():
		return true
	var timer = main.get_node_or_null("WaveTimer")
	return timer is Timer and timer.paused

func _wave() -> int:
	var data = get_node_or_null("/root/RunData")
	return max(1, int(_get(data, "current_wave"))) if data != null else 1

func _players() -> int:
	var data = get_node_or_null("/root/RunData")
	if data != null and data.has_method("get_player_count"):
		return int(clamp(data.get_player_count(), 1, 4))
	return 1

func _authority() -> bool:
	if is_instance_valid(api) and api.has_method("should_run_authoritative_logic"):
		return bool(api.should_run_authoritative_logic())
	return not _client()

func _host() -> bool:
	return is_instance_valid(api) and api.has_method("is_host") and api.is_host()

func _client() -> bool:
	return is_instance_valid(api) and api.has_method("is_client") and api.is_client()

func _send(detailed: bool) -> void:
	if not is_instance_valid(api) or not api.has_method("broadcast"):
		return
	last_send = OS.get_ticks_msec()
	sequence += 1
	var state = ledger.snapshot(detailed)
	state["version"] = 1
	state["run_id"] = run_id
	state["attempt"] = attempt
	state["seq"] = sequence
	# Menu scope preserves final snapshots across wave/scene changes. The mod's
	# own run/attempt/sequence guards reject delayed and out-of-order packets.
	api.broadcast(MOD_ID, ROUTE, state, {"scope": "menu", "reliable": detailed})

func _message(mod: String, route: String, payload: Dictionary, meta: Dictionary) -> void:
	if mod != MOD_ID or route != ROUTE or not _client() or str(meta.get("from_role", "")) != "host":
		return
	if int(payload.get("version", 0)) != 1 or not ledger.valid_state(payload):
		rejected_packets += 1
		return
	var token = payload.get("run_id")
	var generation = payload.get("attempt")
	var seq = payload.get("seq")
	if typeof(token) != TYPE_STRING or token.empty() or token.length() > 96:
		return
	if not ledger.whole_number(generation) or generation < 1 or not ledger.whole_number(seq) or seq < 1:
		return
	if token != remote_run:
		if old_runs.has(token):
			return
		if remote_run != "":
			old_runs.append(remote_run)
		remote_run = token
		remote_attempt = -1
		remote_sequence = -1
	if generation < remote_attempt or seq <= remote_sequence:
		return
	remote_attempt = int(generation)
	remote_sequence = int(seq)
	remote = payload.duplicate(true)
	remote.wave = int(remote.wave)
	for row in remote.rows:
		row.player = int(row.player)
		row.wave = int(row.wave)
		row.run = int(row.run)
		row.dps = float(row.wave) / max(1.0, float(remote.elapsed))
		for item in row.get("sources", []):
			item.wave = int(item.wave)
			item.run = int(item.run)
	remote_at = OS.get_ticks_msec()
	received_packets += 1

func _source(args) -> Array:
	if bool(_get(args, "is_burning")):
		return ["燃烧", _data_label(_get(args, "burning_data"), "持续燃烧")]
	for pair in [["weapon_data", "武器"], ["item_data", "道具"], ["effect_data", "效果"]]:
		var data = _get(args, pair[0])
		var label = _data_label(data, "")
		if label != "":
			return [pair[1], label]
	var origin = _get(args, "from")
	for _depth in range(5):
		if not is_instance_valid(origin):
			break
		var script = origin.get_script()
		var description = str(script.resource_path if script is Resource else "").to_lower()
		var group = "武器"
		if description.find("turret") != -1 or description.find("structure") != -1:
			group = "炮塔"
		elif description.find("pet") != -1:
			group = "召唤物"
		elif description.find("explosion") != -1:
			group = "爆炸"
		for key in ["weapon_data", "_weapon_data", "item_data", "source_data", "data", "stats"]:
			var label = _data_label(_get(origin, key), "")
			if label != "":
				return [group, label]
		if group != "武器":
			return [group, "未识别具体来源"]
		origin = origin.get_parent() if origin is Node else null
	var label = _data_label(_get(args, "source_data"), "")
	return ["其他", label if label != "" else "未识别来源"]

func _data_label(data, fallback: String) -> String:
	if not is_instance_valid(data):
		return fallback
	for key in ["name", "display_name", "text_key", "my_id"]:
		var value = _get(data, key)
		if typeof(value) == TYPE_STRING and value.strip_edges() != "":
			var raw = value.strip_edges().replace("\t", " ").replace("\n", " ")
			if source_cache.has(raw):
				return source_cache[raw]
			var text_service = get_node_or_null("/root/Text")
			var translated = str(text_service.text(raw)) if text_service != null and text_service.has_method("text") else tr(raw)
			translated = translated.substr(0, 96).replace("\t", " ").replace("\n", " ")
			source_cache[raw] = translated
			return translated
	return fallback

func _get(value, key: String):
	if typeof(value) == TYPE_DICTIONARY:
		return value.get(key)
	if typeof(value) == TYPE_OBJECT and is_instance_valid(value):
		return value.get(key)
	return null
