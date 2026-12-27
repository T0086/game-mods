extends Control

# 玩家跟随箭头
# 在每个存活玩家头顶绘制一个跟随移动的箭头；玩家被移出可视区域时，
# 箭头贴到屏幕边缘并指向该玩家的真实位置。
# 纯本地显示层：只读取运行时节点位置，不修改游戏状态、不发送任何联机消息。

const LOG_NAME = "Brotato-CoopPlus"
const TOGGLE_KEY = KEY_F7

# Teammate HP/XP display mode (ModOptions enum):
#   full     - current full corner HUDs
#   compact  - shrink only the remote teammates' corner HUDs
#   overhead - hide remote corner HUDs; draw level + HP bar above their heads
const HUD_MODE_KEY := "COOP_TEAMMATE_HUD_MODE"
const HUD_MODE_FULL := "全显示"
const HUD_MODE_COMPACT := "缩小四角"
const HUD_MODE_OVERHEAD := "只在队友头上"
const HUD_CORNER_SCALE := 0.68
const HUD_LAYOUT_FILE := "user://coop_plus/hud_layout.json"
const HUD_DRAG_SETTING := "ENABLE_HUD_DRAG"

const API_GROUP = "brotato_online_api"
const LOCATOR_PATH = "/root/ModLoader/six666-BrotatoOnline/BrotatoOnlineRuntimeLocator"

# Full-screen / selection panels that must cover the markers. The marker canvas
# is on layer 60 so it can sit above the game world, but vanilla upgrade /
# item-box / end-run / shop panels live on the default CanvasLayer below it --
# without this check they would be drawn over the selection UI.
const BLOCKING_UI_PATHS = [
        "UI/UpgradesUI",
        "UI/CoopUpgradesUI",
        "UI/ItemBoxUI",
        "UI/RetryWave",
        "UI/EndRunUI",
        "UI/EndRun",
        "UI/PauseMenu",
        "UI/Shop",
]

# CoopService 不可用时的兜底配色（P1~P4）
const FALLBACK_COLORS = [
        Color("4da6ff"),
        Color("ff5252"),
        Color("55efc4"),
        Color("ffeaa7")
]

const OUTLINE_COLOR = Color(0.025, 0.03, 0.04, 1.0)
const OUTER_BORDER_COLOR = Color(1.0, 1.0, 1.0, 1.0)
const SHADOW_COLOR = Color(0.0, 0.0, 0.0, 0.55)
const LIGHT_TEXT_COLOR = Color(1.0, 1.0, 1.0, 1.0)
const DARK_TEXT_COLOR = Color(0.02, 0.025, 0.035, 1.0)

# 高对比玩家定位徽标：放在原版血条上方，绝不覆盖血条或人物脸部
const BADGE_WIDTH = 42.0
const BADGE_HEIGHT = 24.0
const BADGE_CORNER = 6.0
const BADGE_INSET = 2.0
const POINTER_LENGTH = 10.0
const POINTER_WIDTH = 12.0
const OUTER_BORDER = 5.0
const INNER_BORDER = 2.5
const HEAD_OFFSET = 78.0
const BOB_AMPLITUDE = 7.0
const BOB_SPEED = 5.0
const EDGE_MARGIN = 54.0
const EDGE_ARROW_SCALE = 1.08
const REMOTE_ALPHA = 0.92

var enabled: bool = true

# ModOptions 开关。与 F7 的关系：设置项是"总闸"，F7 只在总闸开启时切换临时显示。
# 这样用户既能用设置彻底关掉（F7 不会再把它打开），也能保留 F7 的临时开关手感。
const BO_SETTINGS = preload("res://mods-unpacked/Brotato-CoopPlus/global/bo_settings.gd")

var _font = null
var _time: float = 0.0
var _prev_toggle_pressed: bool = false
var _was_drawing: bool = false
var _locator = null
var _api = null

# 四角血条/经验条可拖动：偏移量按槽位（0..3）保存，原生位置按节点实例单独记，
# 这样换分辨率/重进战斗时都是“原生位置 + 偏移”，不会越拖越偏。
var _hud_offsets := {}
var _hud_native_positions := {}
var _hud_dragging := false
var _hud_drag_container = null
var _hud_drag_index := -1


func _ready() -> void:
        mouse_filter = MOUSE_FILTER_IGNORE
        rect_position = Vector2.ZERO
        _font = load("res://resources/fonts/actual/base/font_smallest_text.tres")
        _load_hud_layout()
        set_process(true)
        set_process_input(true)
        ModLoaderLog.info("Player marker overlay ready (F7 toggles).", LOG_NAME)


func _feature_enabled() -> bool:
        return BO_SETTINGS.gate(self, "ENABLE_PLAYER_MARKERS")


func _process(delta: float) -> void:
        _poll_toggle()
        _apply_corner_hud_mode()

        if not _is_in_battle_scene() or (not enabled or not _feature_enabled()) and _get_hud_mode() != HUD_MODE_OVERHEAD:
                # 从显示切到隐藏时重绘一次清空画布，随后停止每帧重绘
                if _was_drawing:
                        _was_drawing = false
                        update()
                return

        _was_drawing = true
        _sync_rect()
        _time += delta
        update()


func _get_hud_mode() -> String:
        var service = get_node_or_null("/root/CoopPlusSettings")
        if service != null and service.has_method("get_value"):
                return str(service.get_value(HUD_MODE_KEY))
        return HUD_MODE_FULL


func _local_indices_for_hud() -> Array:
        var indices = _get_local_indices()
        if indices.empty():
                return [0]
        return indices


func _apply_corner_hud_mode() -> void:
        var scene = _get_battle_scene()
        if scene == null:
                return
        var hud = scene.get_node_or_null("UI/HUD")
        if hud == null:
                return
        var mode = _get_hud_mode()
        var local_indices = _local_indices_for_hud()
        for index in range(4):
                var container = hud.get_node_or_null("LifeContainerP%d" % (index + 1))
                if not (container is Control):
                        continue
                if local_indices.has(index):
                        # Keep our own corner HUD untouched in every mode.
                        continue
                if mode == HUD_MODE_COMPACT:
                        container.rect_pivot_offset = _corner_pivot(container, index)
                        container.rect_scale = Vector2(HUD_CORNER_SCALE, HUD_CORNER_SCALE)
                else:
                        container.rect_scale = Vector2.ONE
                        container.rect_pivot_offset = Vector2.ZERO
                container.modulate = Color(1.0, 1.0, 1.0, 0.0 if mode == HUD_MODE_OVERHEAD else 1.0)
        _apply_hud_drag_positions(hud)


func _is_hud_drag_allowed() -> bool:
        return _is_in_battle_scene() and BO_SETTINGS.gate(self, HUD_DRAG_SETTING)


func _apply_hud_drag_positions(hud) -> void:
        var enabled = BO_SETTINGS.gate(self, HUD_DRAG_SETTING)
        var view = _get_view_size()
        for index in range(4):
                var container = hud.get_node_or_null("LifeContainerP%d" % (index + 1))
                if not (container is Control):
                        continue
                var instance_id = int(container.get_instance_id())
                if not _hud_native_positions.has(instance_id):
                        _hud_native_positions[instance_id] = container.rect_position
                if _hud_dragging and container == _hud_drag_container:
                        continue
                var target: Vector2 = _hud_native_positions[instance_id]
                if enabled and _hud_offsets.has(index):
                        target += _hud_offsets[index]
                var scaled_size = container.rect_size * container.rect_scale
                target.x = clamp(target.x, 0.0, max(0.0, view.x - scaled_size.x))
                target.y = clamp(target.y, 0.0, max(0.0, view.y - scaled_size.y))
                if container.rect_position.distance_to(target) > 0.01:
                        container.rect_position = target.round()


func _input(event: InputEvent) -> void:
        if not (event is InputEventMouseButton) and not (event is InputEventMouseMotion):
                return
        if event is InputEventMouseButton and event.button_index != BUTTON_LEFT:
                return
        if not _is_hud_drag_allowed():
                if _hud_dragging:
                        _finish_hud_drag()
                return
        if event is InputEventMouseButton and event.pressed:
                var hit = _hud_drag_hit(event.position)
                if hit == null:
                        return
                _hud_dragging = true
                _hud_drag_container = hit.get("container")
                _hud_drag_index = int(hit.get("index"))
                get_viewport().set_input_as_handled()
        elif event is InputEventMouseButton:
                if _hud_dragging:
                        _finish_hud_drag()
                        get_viewport().set_input_as_handled()
        elif event is InputEventMouseMotion and _hud_dragging:
                if not _is_live(_hud_drag_container) or not _hud_drag_container.is_visible_in_tree():
                        _finish_hud_drag()
                        return
                var scale = _hud_drag_container.rect_scale
                var factor = Vector2(1.0, 1.0)
                if abs(scale.x) > 0.001 and abs(scale.y) > 0.001:
                        factor = Vector2(1.0 / scale.x, 1.0 / scale.y)
                _hud_drag_container.rect_position += event.relative * factor
                get_viewport().set_input_as_handled()


func _hud_drag_hit(point: Vector2):
        var scene = _get_battle_scene()
        if scene == null:
                return null
        var hud = scene.get_node_or_null("UI/HUD")
        if hud == null:
                return null
        for index in range(3, -1, -1):
                var container = hud.get_node_or_null("LifeContainerP%d" % (index + 1))
                if not (container is Control) or not container.is_visible_in_tree():
                        continue
                if container.modulate.a <= 0.01:
                        continue
                if container.get_global_rect().has_point(point):
                        return {"container": container, "index": index}
        return null


func _finish_hud_drag() -> void:
        if _hud_dragging and _is_live(_hud_drag_container) and _hud_drag_index >= 0:
                var instance_id = int(_hud_drag_container.get_instance_id())
                if not _hud_native_positions.has(instance_id):
                        _hud_native_positions[instance_id] = _hud_drag_container.rect_position
                var offset = _hud_drag_container.rect_position - _hud_native_positions[instance_id]
                if offset.length() < 0.5:
                        _hud_offsets.erase(_hud_drag_index)
                else:
                        _hud_offsets[_hud_drag_index] = offset
                _save_hud_layout()
        _hud_dragging = false
        _hud_drag_container = null
        _hud_drag_index = -1


func _load_hud_layout() -> void:
        _hud_offsets.clear()
        var file = File.new()
        if not file.file_exists(HUD_LAYOUT_FILE):
                return
        if file.open(HUD_LAYOUT_FILE, File.READ) != OK:
                return
        var parsed = JSON.parse(file.get_as_text())
        file.close()
        if parsed.error != OK or typeof(parsed.result) != TYPE_DICTIONARY:
                return
        for key in parsed.result.keys():
                var text = str(key)
                if not text.begins_with("P"):
                        continue
                var index = int(text.substr(1)) - 1
                if index < 0 or index > 3:
                        continue
                var value = parsed.result[key]
                if typeof(value) != TYPE_DICTIONARY:
                        continue
                var x = value.get("x", null)
                var y = value.get("y", null)
                if typeof(x) in [TYPE_INT, TYPE_REAL] and typeof(y) in [TYPE_INT, TYPE_REAL]:
                        _hud_offsets[index] = Vector2(float(x), float(y))


func _save_hud_layout() -> void:
        var dir = Directory.new()
        dir.make_dir_recursive("user://coop_plus")
        var out := {}
        for index in _hud_offsets.keys():
                var offset = _hud_offsets[index]
                out["P%d" % (int(index) + 1)] = {"x": offset.x, "y": offset.y}
        var file = File.new()
        if file.open(HUD_LAYOUT_FILE, File.WRITE) != OK:
                return
        file.store_string(JSON.print(out))
        file.close()


# Scale toward the inside corner so a top-right/bottom-right HUD shrinks inward
# instead of sliding off-screen.
func _corner_pivot(container: Control, index: int) -> Vector2:
        var view = _get_view_size()
        var pos = container.rect_position
        var size = container.rect_size
        var pivot = Vector2.ZERO
        if pos.x + size.x * 0.5 > view.x * 0.5:
                pivot.x = size.x
        if pos.y + size.y * 0.5 > view.y * 0.5:
                pivot.y = size.y
        return pivot


func _poll_toggle() -> void:
        var pressed = Input.is_key_pressed(TOGGLE_KEY)
        if pressed and not _prev_toggle_pressed:
                # 总闸关闭时 F7 不改变 enabled，否则用户会以为"设置没生效"。
                # 这里仍然记录按键沿，避免总闸重新打开时把这次按键当成一次切换。
                if _feature_enabled():
                        enabled = not enabled
                        update()
        _prev_toggle_pressed = pressed


func _draw() -> void:
        if not _is_in_battle_scene():
                return
        var markers_on = enabled and _feature_enabled()
        var mode = _get_hud_mode()
        if not markers_on and mode != HUD_MODE_OVERHEAD:
                return

        var players = _get_players()
        if players.empty():
                return

        var view_size = _get_view_size()
        var inner = Rect2(Vector2.ZERO, view_size).grow(-EDGE_MARGIN)
        var inner_end = inner.position + inner.size
        var local_indices = _get_local_indices()
        var bob = sin(_time * BOB_SPEED) * BOB_AMPLITUDE

        for player in players:
                if not _is_live(player) or bool(player.get("dead")):
                        continue

                var raw_index = player.get("player_index")
                var index = int(raw_index) if typeof(raw_index) != TYPE_NIL else 0
                var pos = player.get_global_transform_with_canvas().origin
                # 只有本地操控的玩家用高对比白描边，远端玩家略透明
                var is_local = local_indices.empty() or local_indices.has(index)
                var marker_center = Vector2.ZERO
                var has_center = false

                if markers_on:
                        if inner.has_point(pos):
                                var offset = HEAD_OFFSET * _get_canvas_scale(player)
                                marker_center = _draw_marker(pos + Vector2(0.0, -offset + bob), Vector2.DOWN, index, is_local, 1.0)
                                has_center = true
                        else:
                                # 玩家在可视区域外：箭头贴边并指向其真实位置
                                var clamped = Vector2(
                                        clamp(pos.x, inner.position.x, inner_end.x),
                                        clamp(pos.y, inner.position.y, inner_end.y)
                                )
                                var dir = pos - clamped
                                if dir.length() < 0.001:
                                        dir = Vector2.DOWN
                                dir = dir.normalized()
                                marker_center = _draw_marker(clamped + dir * (POINTER_LENGTH * 0.5), dir, index, is_local, EDGE_ARROW_SCALE)
                                has_center = true
                elif inner.has_point(pos):
                        # Mode 3 with the P# marker layer switched off: still draw
                        # the overhead level/HP bar at the player's head anchor.
                        var off = HEAD_OFFSET * _get_canvas_scale(player)
                        marker_center = pos + Vector2(0.0, -off + bob)
                        has_center = true
                if has_center and mode == HUD_MODE_OVERHEAD and not is_local:
                        _draw_teammate_overhead(player, index, marker_center)


func _draw_marker(tip: Vector2, dir: Vector2, index: int, is_local: bool, size_scale: float) -> Vector2:
        var color = _get_player_color(index)
        if not is_local:
                color.a = REMOTE_ALPHA

        var forward = dir.normalized()
        var side = Vector2(-forward.y, forward.x)
        var half_width = BADGE_WIDTH * size_scale * 0.5
        var half_height = BADGE_HEIGHT * size_scale * 0.5
        var support = abs(forward.x) * half_width + abs(forward.y) * half_height
        var pointer_length = POINTER_LENGTH * size_scale
        var center = tip - forward * (pointer_length + support - BADGE_INSET * size_scale)
        var pointer_base = center + forward * support
        var pointer_half_width = POINTER_WIDTH * size_scale * 0.5
        var outer = OUTER_BORDER * size_scale
        var inner = INNER_BORDER * size_scale

        # 阴影、白色外框、黑色分隔、玩家色填充形成四层高对比轮廓。
        # 即使周围全是怪物、武器和伤害数字，编号仍能立即被识别。
        var shadow_offset = Vector2(2.0, 3.0) * size_scale
        _draw_marker_layer(
                tip + shadow_offset,
                pointer_base + shadow_offset,
                side,
                pointer_half_width + outer + inner,
                center + shadow_offset,
                half_width + outer + inner,
                half_height + outer + inner,
                (BADGE_CORNER + OUTER_BORDER + INNER_BORDER) * size_scale,
                SHADOW_COLOR
        )
        _draw_marker_layer(
                tip, pointer_base, side, pointer_half_width + outer + inner,
                center, half_width + outer + inner, half_height + outer + inner,
                (BADGE_CORNER + OUTER_BORDER + INNER_BORDER) * size_scale,
                OUTLINE_COLOR
        )
        _draw_marker_layer(
                tip, pointer_base, side, pointer_half_width + outer,
                center, half_width + outer, half_height + outer,
                (BADGE_CORNER + OUTER_BORDER) * size_scale,
                OUTER_BORDER_COLOR
        )
        _draw_marker_layer(
                tip, pointer_base, side, pointer_half_width + inner,
                center, half_width + inner, half_height + inner,
                (BADGE_CORNER + INNER_BORDER) * size_scale,
                OUTLINE_COLOR
        )
        _draw_marker_layer(
                tip, pointer_base, side, pointer_half_width,
                center, half_width, half_height, BADGE_CORNER * size_scale,
                color
        )

        if _font == null:
                return center

        var text = "P" + str(index + 1)
        var text_width = _font.get_string_size(text).x
        var text_scale = 1.2 * size_scale
        var baseline = (_font.get_ascent() - _font.get_descent()) * 0.5
        var text_pos = Vector2(-text_width * 0.5, baseline)
        var text_color = DARK_TEXT_COLOR if _is_bright_color(color) else LIGHT_TEXT_COLOR
        # 文本单独缩放，不依赖游戏字体大小；四人局镜头拉远时 P1 仍然醒目。
        draw_set_transform(center, 0.0, Vector2(text_scale, text_scale))
        draw_string(_font, text_pos + Vector2(-1.0, 0.0), text, OUTLINE_COLOR)
        draw_string(_font, text_pos + Vector2(1.0, 0.0), text, OUTLINE_COLOR)
        draw_string(_font, text_pos + Vector2(0.0, -1.0), text, OUTLINE_COLOR)
        draw_string(_font, text_pos + Vector2(0.0, 1.0), text, OUTLINE_COLOR)
        draw_string(_font, text_pos, text, text_color)
        draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
        return center


func _draw_teammate_overhead(player, index: int, center: Vector2) -> void:
        if _font == null:
                return
        var current_stats = player.get("current_stats")
        var max_stats = player.get("max_stats")
        var hp = 0.0
        var max_hp = 1.0
        if current_stats != null:
                hp = float(current_stats.get("health"))
        if max_stats != null:
                max_hp = float(max_stats.get("health"))
        if max_hp <= 0.0:
                max_hp = 1.0
        var ratio = clamp(hp / max_hp, 0.0, 1.0)
        var level = _player_level(index)
        var bar_width = 62.0
        var bar_height = 7.0
        var bar_pos = Vector2(center.x - bar_width * 0.5, center.y - BADGE_HEIGHT * 0.5 - 14.0)
        draw_rect(Rect2(bar_pos - Vector2(1.5, 1.5), Vector2(bar_width + 3.0, bar_height + 3.0)), Color(0.02, 0.025, 0.035, 0.92), true)
        draw_rect(Rect2(bar_pos, Vector2(bar_width, bar_height)), Color(0.28, 0.08, 0.08, 0.95), true)
        var fill = Color(0.35, 0.85, 0.45) if ratio > 0.5 else Color(0.95, 0.8, 0.25) if ratio > 0.25 else Color(0.95, 0.3, 0.3)
        draw_rect(Rect2(bar_pos, Vector2(bar_width * ratio, bar_height)), fill, true)
        draw_rect(Rect2(bar_pos, Vector2(bar_width, bar_height)), Color(1.0, 1.0, 1.0, 0.85), false, 1.0)
        var text = "Lv.%d" % level
        var text_width = _font.get_string_size(text).x
        var text_pos = Vector2(center.x - text_width * 0.5 + 1.0, bar_pos.y - 4.0)
        draw_string(_font, text_pos + Vector2(-1.0, 0.0), text, OUTLINE_COLOR)
        draw_string(_font, text_pos + Vector2(1.0, 0.0), text, OUTLINE_COLOR)
        draw_string(_font, text_pos + Vector2(0.0, -1.0), text, OUTLINE_COLOR)
        draw_string(_font, text_pos + Vector2(0.0, 1.0), text, OUTLINE_COLOR)
        draw_string(_font, text_pos, text, LIGHT_TEXT_COLOR)


func _player_level(index: int) -> int:
        var run_data = get_node_or_null("/root/RunData")
        if run_data != null:
                var players_data = run_data.get("players_data")
                if typeof(players_data) == TYPE_ARRAY and index >= 0 and index < players_data.size() and players_data[index] != null:
                        var pd = players_data[index]
                        var value = pd.get("current_level")
                        if typeof(value) in [TYPE_INT, TYPE_REAL]:
                                return int(max(1, int(value)))
        return 1


func _draw_marker_layer(tip: Vector2, base: Vector2, side: Vector2, pointer_half_width: float, center: Vector2, half_width: float, half_height: float, corner: float, color: Color) -> void:
        draw_colored_polygon(_pointer_points(tip, base, side, pointer_half_width), color)
        draw_colored_polygon(_badge_points(center, half_width, half_height, corner), color)

func _pointer_points(tip: Vector2, base: Vector2, side: Vector2, half_width: float) -> PoolVector2Array:
        var points = PoolVector2Array()
        points.append(tip)
        points.append(base + side * half_width)
        points.append(base - side * half_width)
        return points


# 用八边形模拟圆角胶囊，轮廓比原来的实心大三角更柔和
func _badge_points(center: Vector2, half_width: float, half_height: float, corner: float) -> PoolVector2Array:
        var radius = min(corner, min(half_width, half_height))
        var points = PoolVector2Array()
        points.append(center + Vector2(-half_width + radius, -half_height))
        points.append(center + Vector2(half_width - radius, -half_height))
        points.append(center + Vector2(half_width, -half_height + radius))
        points.append(center + Vector2(half_width, half_height - radius))
        points.append(center + Vector2(half_width - radius, half_height))
        points.append(center + Vector2(-half_width + radius, half_height))
        points.append(center + Vector2(-half_width, half_height - radius))
        points.append(center + Vector2(-half_width, -half_height + radius))
        return points


func _is_bright_color(color: Color) -> bool:
        return color.r * 0.299 + color.g * 0.587 + color.b * 0.114 > 0.68

# 头顶偏移必须随摄像机缩放变化，否则四人局镜头拉远时箭头会飘得太高
func _get_canvas_scale(player) -> float:
        var transform = player.get_canvas_transform()
        var zoom = transform.get_scale().y
        if zoom <= 0.0:
                return 1.0
        return clamp(zoom, 0.25, 2.0)


func _get_player_color(index: int) -> Color:
        if CoopService != null and CoopService.has_method("get_player_color"):
                var color = CoopService.get_player_color(index)
                if typeof(color) == TYPE_COLOR:
                        color.a = 1.0
                        return color
        if index >= 0 and index < FALLBACK_COLORS.size():
                return FALLBACK_COLORS[index]
        return Color(1.0, 1.0, 1.0, 1.0)


func _get_players() -> Array:
        if not _is_live(_locator):
                _locator = get_node_or_null(LOCATOR_PATH)
        if _is_live(_locator) and _locator.has_method("get_players"):
                var located = _locator.get_players()
                if typeof(located) == TYPE_ARRAY and not located.empty():
                        return located
        return _find_players_fallback()


# 单机或 BrotatoOnline 未加载时的兜底：直接读 EntitySpawner._players
func _find_players_fallback() -> Array:
        var players = []
        var scene = _get_battle_scene()
        if scene == null:
                return players

        var candidates = null
        var spawner = scene.get_node_or_null("EntitySpawner")
        if spawner != null:
                candidates = spawner.get("_players")
        if typeof(candidates) != TYPE_ARRAY or candidates.empty():
                candidates = scene.get("_players")
        if typeof(candidates) != TYPE_ARRAY:
                return players

        for player in candidates:
                if _is_live(player):
                        players.append(player)
        return players


func _get_local_indices() -> Array:
        if not _is_live(_api):
                _api = null
                var tree = get_tree()
                if tree == null:
                        return []
                for node in tree.get_nodes_in_group(API_GROUP):
                        _api = node
                        break
        if not _is_live(_api):
                return []
        if not _api.has_method("is_online") or not bool(_api.is_online()):
                return []
        if not _api.has_method("get_local_player_indices"):
                return []
        var indices = _api.get_local_player_indices()
        if typeof(indices) != TYPE_ARRAY:
                return []
        return indices


func _get_battle_scene() -> Node:
        var tree = get_tree()
        if tree == null:
                return null
        var scene = tree.current_scene
        if scene == null:
                return null
        if str(scene.filename) == "res://main.tscn" or scene.name == "Main":
                return scene
        return null


func _is_in_battle_scene() -> bool:
        var scene = _get_battle_scene()
        if scene == null:
                return false
        # Post-wave upgrade / item-box / end-run / pause / shop panels are on
        # the default canvas layer; layer 60 markers would otherwise render on
        # top of them ("P1/P2 穿刺选择面板").
        for ui_path in BLOCKING_UI_PATHS:
                var panel = scene.get_node_or_null(ui_path)
                if panel is CanvasItem and panel.is_visible_in_tree():
                        return false
        var api = _api
        if not _is_live(api):
                var tree = get_tree()
                if tree != null:
                        var candidates = tree.get_nodes_in_group(API_GROUP)
                        if not candidates.empty():
                                api = candidates[0]
        if _is_live(api) and api.has_method("is_online") and bool(api.is_online()) and api.has_method("get_phase"):
                if str(api.get_phase()) != "battle":
                        return false
        return true


func _get_view_size() -> Vector2:
        var viewport = get_viewport()
        if viewport == null:
                return rect_size
        return viewport.get_visible_rect().size


func _sync_rect() -> void:
        if rect_position != Vector2.ZERO:
                rect_position = Vector2.ZERO
        var size = _get_view_size()
        if rect_size != size:
                rect_size = size


func _is_live(value) -> bool:
        return value != null and typeof(value) == TYPE_OBJECT and is_instance_valid(value) and not value.is_queued_for_deletion()
