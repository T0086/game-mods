extends Control

# 玩家跟随箭头
# 在每个存活玩家头顶绘制一个跟随移动的箭头；玩家被移出可视区域时，
# 箭头贴到屏幕边缘并指向该玩家的真实位置。
# 纯本地显示层：只读取运行时节点位置，不修改游戏状态、不发送任何联机消息。

const LOG_NAME = "Brotato-CoopPlus"
const TOGGLE_KEY = KEY_F7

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


func _ready() -> void:
        mouse_filter = MOUSE_FILTER_IGNORE
        rect_position = Vector2.ZERO
        _font = load("res://resources/fonts/actual/base/font_smallest_text.tres")
        set_process(true)
        ModLoaderLog.info("Player marker overlay ready (F7 toggles).", LOG_NAME)


func _feature_enabled() -> bool:
        return BO_SETTINGS.gate(self, "ENABLE_PLAYER_MARKERS")


func _process(delta: float) -> void:
        _poll_toggle()

        if not enabled or not _feature_enabled() or not _is_in_battle_scene():
                # 从显示切到隐藏时重绘一次清空画布，随后停止每帧重绘
                if _was_drawing:
                        _was_drawing = false
                        update()
                return

        _was_drawing = true
        _sync_rect()
        _time += delta
        update()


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
        if not enabled or not _feature_enabled() or not _is_in_battle_scene():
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

                if inner.has_point(pos):
                        var offset = HEAD_OFFSET * _get_canvas_scale(player)
                        _draw_marker(pos + Vector2(0.0, -offset + bob), Vector2.DOWN, index, is_local, 1.0)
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
                        _draw_marker(clamped + dir * (POINTER_LENGTH * 0.5), dir, index, is_local, EDGE_ARROW_SCALE)


func _draw_marker(tip: Vector2, dir: Vector2, index: int, is_local: bool, size_scale: float) -> void:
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
                return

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
