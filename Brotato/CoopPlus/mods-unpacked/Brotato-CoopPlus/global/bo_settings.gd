extends Node

# CoopPlus 运行期设置。
#
# 为什么值由本模块自己持久化，而不是交给设置界面：
# dami-ModOptions 只负责"渲染界面" —— 它的 on_setting_changed() 仅改写内存字典
# 并发一个信号，整个 mod 里没有任何 File.WRITE / save_to_file；而 ModLoader 的
# configs/<mod>/default.json 在每次启动时都会按 config_schema 的 default 重新生成
# （mod_manifest 中判断 schema md5 的那个分支实际恒为真，读回已存文件的一路是死代码）。
# 两处都不落盘，用户改动会在重启后丢失。因此：**界面用 ModOptions，值的持久化由本模块
# 负责**（与 Potato-CombatHelper 同款做法，保持两个子项目一致）。
#
# 兼容性分级（决定了某个开关能否按玩家单独设置）：
#   - 纯本地层（箭头、鼠标路由、日志）：各玩家可自由开关，不影响他人。
#   - 需全房一致的层（物品赠送、商品推荐、材料回收同步、二阶属性修复、上游热修复）：
#     这些会改变"主客双方对同一状态的计算/协议语义"。若只有部分玩家改动，会出现
#     材料计数长期漂移或属性分叉。默认全开；关闭时请全房统一，故标题一并标注提醒。

const LOG_NAME := "Brotato-CoopPlus"
const MOD_ID := "Brotato-CoopPlus"
const SETTINGS_DIR := "coop_plus"
const SETTINGS_FILE := "settings.json"
const SERVICE_PATH := "/root/CoopPlusSettings"
const MODOPTIONS_PATH := "ModLoader/dami-ModOptions/ModsConfigInterface"
# ModOptions 的配置界面通常晚于本节点创建，轮询上限约 3 秒后放弃（未安装即常驻放弃）。
const MODOPTIONS_CONNECT_FRAMES := 180

signal changed(key, value)

# 默认值必须与 manifest 的 config_schema.default 保持一致。
const DEFAULTS := {
	"ENABLE_ITEM_GIFT": true,
	"ENABLE_SHOP_OFFER": true,
	"ENABLE_MATERIAL_RECOVERY_SYNC": true,
	"ENABLE_CRATE_FOR_ALL": true,
	"ENABLE_PLAYER_MARKERS": true,
	"ENABLE_MOUSE_CONTROL": true,
	"ENABLE_CAMERA_ZOOM": true,
	"ENABLE_FIXED_CAMERA_ZOOM": false,
	"FIXED_CAMERA_ZOOM_SCALE": 1.0,
	"ENABLE_SELF_CAMERA_LOCK": false,
	"ENABLE_DAMAGE_METER": true,
	"ENABLE_PLAYER_ATTRIBUTES": true,
	"COOP_TEAMMATE_HUD_MODE": "全显示",
	"ENABLE_HUD_DRAG": true,
	"ENABLE_SPECIAL_PICKUP_SHARE": true,
	"ENABLE_SPECIAL_AUTO_COLLECT": true,
	"ENABLE_LINKED_STATS_FIX": true,
	"ENABLE_UPSTREAM_HOTFIXES": true,
	"VERBOSE_LOG": false,
}

var _values := {}
var _modoptions = null


# ---------------------------------------------------------------------------
# 静态读取：供 mod_main 在安装脚本扩展之前（早于任何节点 _ready）判断开关。
# ---------------------------------------------------------------------------

static func get_settings_path() -> String:
	return "user://" + SETTINGS_DIR + "/" + SETTINGS_FILE


static func read_settings_file() -> Dictionary:
	var file := File.new()
	var path := get_settings_path()
	if not file.file_exists(path):
		return {}
	if file.open(path, File.READ) != OK:
		return {}
	var text := file.get_as_text()
	file.close()
	var parsed = parse_json(text)
	return parsed if typeof(parsed) == TYPE_DICTIONARY else {}


# 默认值打底，再叠加磁盘上的用户值，并按默认值的类型做一次强转
# （JSON 会把整数读成 float 之类，强转可避免 bool(0.0)/str(true) 这类意外）。
static func effective_values() -> Dictionary:
	var out := {}
	for key in DEFAULTS.keys():
		out[key] = DEFAULTS[key]
	var saved := read_settings_file()
	for key in saved.keys():
		if out.has(key):
			out[key] = coerce_value(DEFAULTS[key], saved[key])
	return out


static func coerce_value(default_value, raw):
	match typeof(default_value):
		TYPE_BOOL:
			return bool(raw)
		TYPE_INT:
			return int(raw)
		TYPE_REAL:
			return float(raw)
		TYPE_ARRAY:
			return raw if typeof(raw) == TYPE_ARRAY else default_value
		_:
			return str(raw)


# 供 mod_main._init() 在场景树存在之前使用。
static func enabled_now(key: String) -> bool:
	return bool(effective_values().get(key, DEFAULTS.get(key, true)))


# 供各处功能代码使用。设置节点尚未挂载时按"默认放行"处理，
# 避免因为加载时序把功能误判为关闭。
static func gate(node: Node, key: String) -> bool:
	var service = node.get_node_or_null(SERVICE_PATH)
	if service == null:
		return bool(DEFAULTS.get(key, true))
	if not service.has_method("is_enabled"):
		return bool(DEFAULTS.get(key, true))
	return bool(service.is_enabled(key))


# ---------------------------------------------------------------------------
# 运行期节点
# ---------------------------------------------------------------------------

func _ready() -> void:
	pause_mode = Node.PAUSE_MODE_PROCESS
	_values = effective_values()
	# 设置界面里的改动要实时生效并落盘。connect 是信号回调，不受 pause 影响。
	call_deferred("_connect_modoptions")


func is_enabled(key: String) -> bool:
	return bool(_values.get(key, DEFAULTS.get(key, true)))


func get_value(key: String):
	return _values.get(key, DEFAULTS.get(key, null))


func get_values() -> Dictionary:
	return _values.duplicate()


func set_value(key: String, value) -> void:
	if not DEFAULTS.has(key):
		return
	var coerced = coerce_value(DEFAULTS[key], value)
	if _values.has(key) and _values[key] == coerced:
		return
	_values[key] = coerced
	emit_signal("changed", key, coerced)
	_persist()


func _connect_modoptions() -> void:
	# ModOptions 一般比本节点晚创建；未安装时该循环空转到上限后自然结束。
	for _attempt in range(MODOPTIONS_CONNECT_FRAMES):
		if _try_connect_modoptions():
			return
		yield(get_tree(), "idle_frame")


func _try_connect_modoptions() -> bool:
	var tree = get_tree()
	if tree == null or tree.root == null:
		return false
	var interface = tree.root.get_node_or_null(MODOPTIONS_PATH)
	if interface == null:
		return false
	_modoptions = interface
	if interface.has_signal("setting_changed") and not interface.is_connected("setting_changed", self, "_on_modoptions_setting_changed"):
		interface.connect("setting_changed", self, "_on_modoptions_setting_changed")
	return true


# ModOptions 对每个 mod 的每次改动都会发这个信号，按 mod_id 过滤出本模组的。
func _on_modoptions_setting_changed(setting_name, value, mod_name) -> void:
	if mod_name != MOD_ID:
		return
	set_value(str(setting_name), value)


func _persist() -> void:
	var path := get_settings_path()
	var base := path.get_base_dir()
	var dir := Directory.new()
	if not dir.dir_exists(base):
		var err := dir.make_dir_recursive(base)
		if err != OK:
			ModLoaderLog.warning("无法创建设置目录 %s (err=%d)" % [base, err], LOG_NAME)
			return
	var file := File.new()
	if file.open(path, File.WRITE) != OK:
		ModLoaderLog.warning("无法写入设置文件 %s" % path, LOG_NAME)
		return
	file.store_string(to_json(_values))
	file.close()
