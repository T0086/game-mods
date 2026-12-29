extends Node

const MOD_DIR = "res://mods-unpacked/Brotato-CoopPlus/"
const LOG_NAME = "Brotato-CoopPlus"
const BO_SETTINGS = preload("res://mods-unpacked/Brotato-CoopPlus/global/bo_settings.gd")

# Extensions every build installs. Their behaviour is gated at runtime from inside
# (see the `_bo_*_enabled()` helpers in each file), so the ModOptions switches take
# effect immediately without a restart.
const BASE_EXTENSIONS = [
        "run_data",
        "coop_item_popup",
        "coop_shop",
        "inventory",
        "progression_mouse_router",
        "main_box_share",
        "my_camera_zoom",
        "main_auto_pickup",
]

# Extensions that patch upstream BrotatoOnline internals. Disabling one means "this
# fix is causing me trouble", which is a decision that only makes sense to apply
# from a clean start -- and these override many methods each, so a per-method
# runtime gate would be invasive for no real benefit. Gated at install time.
const HOTFIX_EXTENSIONS = ["session_manager", "menu_sync_manager", "battle_replica_manager", "public_lobby_browser"]

# Settings-screen labels, keyed by the exact (uppercase) config key.
#
# ModOptions builds each row from `config_key.to_upper()` for the toggle button's
# text and does NOT translate it itself; the readable name comes from Godot's own
# tr() pass on Button/Label text. So a translation registered under the schema key
# is what turns `ENABLE_ITEM_GIFT` into a readable label -- the same trick
# QianMo-ShowEnemyHealth uses with its CSV keyed by field name.
#
# The schema therefore carries no `title`: with one, ModOptions would also render
# a left-hand label and the row would show the same text twice.
#
# The room-wide marker stays in the label rather than only in the tooltip, since
# setting these inconsistently across a room is what actually causes drift.
const SETTINGS_LABELS = {
        "ENABLE_ITEM_GIFT": ["Item gifting (all players)", "物品赠送（需全房一致）"],
        "ENABLE_SHOP_OFFER": ["Shop offer / T or button (all players)", "商品推荐 / T 或按钮（需全房一致）"],
        "ENABLE_MATERIAL_RECOVERY_SYNC": ["Material recovery sync (all players)", "飘落材料回收同步（需全房一致）"],
        "ENABLE_CRATE_FOR_ALL": ["Crate for all (all players)", "箱子全队共享（需全房一致）"],
        "ENABLE_PLAYER_MARKERS": ["Player markers (this PC)", "队友定位箭头（仅本机）"],
        "ENABLE_MOUSE_CONTROL": ["Mouse control (this PC)", "全场景鼠标操作（仅本机）"],
        "ENABLE_CAMERA_ZOOM": ["Camera zoom (this PC)", "视角远近调节（仅本机）"],
        "ENABLE_FIXED_CAMERA_ZOOM": ["Fixed camera size (this PC)", "固定视角大小（仅本机）"],
        "FIXED_CAMERA_ZOOM_SCALE": ["Fixed camera zoom scale (this PC)", "固定视角缩放比例（仅本机）"],
        "ENABLE_SELF_CAMERA_LOCK": ["Lock camera to own character (this PC)", "锁定镜头到自己角色（仅本机）"],
        "ENABLE_DAMAGE_METER": ["Damage meter panel (this PC)", "伤害测算面板（仅本机，可拖动）"],
        "ENABLE_PLAYER_ATTRIBUTES": ["Own attributes panel (this PC)", "本人属性面板（仅本机）"],
        "COOP_TEAMMATE_HUD_MODE": ["Teammate HP/XP display (3 modes)", "队友血量/经验显示（三档，仅本机）"],
        "ENABLE_HUD_DRAG": ["Draggable HP/XP bars (this PC)", "可拖动血条/经验条（仅本机）"],
        "ENABLE_SPECIAL_PICKUP_SHARE": ["Share mutation jars & meca parts on pickup (all players)", "直接拾取变异罐子/机械芯片全队共享（需全房一致）"],
        "ENABLE_SPECIAL_AUTO_COLLECT": ["Auto pickup mutation jars & meca parts (all players)", "回合结束自动吸纳变异罐子与机械芯片（需全房一致）"],
        "ENABLE_LINKED_STATS_FIX": ["Stat link fix (all players)", "二阶属性修复（需全房一致）"],
        "ENABLE_UPSTREAM_HOTFIXES": ["Upstream hotfixes (all players)", "上游联机热修复（需全房一致）"],
        "VERBOSE_LOG": ["Verbose log", "详细日志输出"],
}


func _init() -> void:
        # _init() runs before any node exists, so the settings come straight off
        # disk. This is the only point where a setting can prevent an extension
        # from being installed at all.
        var settings = BO_SETTINGS.effective_values()
        for extension in BASE_EXTENSIONS:
                ModLoaderMod.install_script_extension(MOD_DIR + "extensions/" + extension + ".gd")
        if bool(settings.get("ENABLE_LINKED_STATS_FIX", true)):
                ModLoaderMod.install_script_extension(MOD_DIR + "extensions/linked_stats.gd")
        if bool(settings.get("ENABLE_UPSTREAM_HOTFIXES", true)):
                for extension in HOTFIX_EXTENSIONS:
                        ModLoaderMod.install_script_extension(MOD_DIR + "extensions/" + extension + ".gd")


func _ready() -> void:
        _install_translations()
        # Settings first: every other node and the mod's own gates look it up by
        # path. Adding it deferred keeps the ordering identical to the rest.
        _install_node("CoopPlusSettings", "global/bo_settings.gd")
        _install_node("CoopPlusService", "global/send_it_service.gd")
        _install_node("CoopPlusMouseController", "ui/online_mouse_controller.gd")
        _install_node("CoopPlusPauseRouter", "ui/online_pause_router.gd")
        _install_player_marker_overlay()
        _install_node("CoopPlusDamageMeter", "scripts/damage/tracker.gd")
        _install_node("CoopPlusMenuNavHelper", "ui/coop_menu_nav_helper.gd")
        _install_node("CoopPlusModal", "ui/bo_modal.gd")
        _install_node("CoopPlusOfferDialog", "ui/send_it_offer_dialog.gd")
        _install_node("CoopPlusOfferPicker", "ui/send_it_offer_picker.gd")
        _install_node("CoopPlusToast", "ui/bo_toast.gd")
        ModLoaderLog.info("CoopPlus ready", LOG_NAME)


# Create one of the mod's runtime nodes, unless it is already mounted. The node
# itself decides at run time whether its feature is switched on, so a ModOptions
# change applies live; only extension installs need a restart.
func _install_node(node_name: String, script_rel_path: String) -> void:
        var root = get_tree().root
        if root == null or root.get_node_or_null(node_name) != null:
                return
        var script = load(MOD_DIR + script_rel_path)
        if script == null:
                ModLoaderLog.error("Failed to load " + script_rel_path, LOG_NAME)
                return
        var node = script.new()
        node.name = node_name
        root.call_deferred("add_child", node)


# The marker overlay is a pure drawing layer -- it has no input, no Control
# children and no CanvasLayer of its own. Adding the bare Control straight to
# root puts it on the default canvas (layer 0), which is drawn *before*
# main.tscn's own $UI / $CanvasLayer, so every badge renders underneath the
# world and HUD and looks like the arrows simply stopped working. v0.3.1 wrapped
# it correctly; the v0.3.3 rewrite dropped the wrapper. Keep it on an explicit
# CanvasLayer so it survives selection/shop/progression/battle transitions.
func _install_player_marker_overlay() -> void:
        if get_tree().root.get_node_or_null("CoopPlusMarkerCanvas") != null:
                return
        var marker_script = load(MOD_DIR + "ui/player_marker_overlay.gd")
        if marker_script == null:
                ModLoaderLog.error("Failed to load player_marker_overlay.gd", LOG_NAME)
                return
        var canvas = CanvasLayer.new()
        canvas.name = "CoopPlusMarkerCanvas"
        # 60: above the game world and below the vanilla HUD.
        canvas.layer = 60
        var overlay = marker_script.new()
        overlay.name = "CoopPlusPlayerMarkers"
        canvas.add_child(overlay)
        # root is still busy during ModLoader's _ready phase -- mount deferred.
        get_tree().root.call_deferred("add_child", canvas)


func _install_translations() -> void:
        var translation_server = TranslationServer
        var en = Translation.new()
        en.locale = "en"
        en.add_message("SEND_IT_BUTTON_LABEL", "Send to P%s")
        en.add_message("SEND_IT_GIVE", "Send to P%s")
        en.add_message("SEND_IT_UNAVAILABLE", "Unavailable")
        en.add_message("SEND_IT_CONFIRM_TITLE", "Send Item")
        en.add_message("SEND_IT_CONFIRM_BODY", "Send this item to Player %s?")
        en.add_message("SEND_IT_SHOP_ONLY", "Only available in the co-op shop")
        en.add_message("SEND_IT_IN_PROGRESS", "Another transfer is in progress")
        en.add_message("SEND_IT_INVALID_PLAYER", "Invalid player")
        en.add_message("SEND_IT_CANNOT_TRADE", "This item cannot be traded")
        en.add_message("SEND_IT_NOT_OWNED", "You do not own this item")
        en.add_message("SEND_IT_WEAPONS_LOCKED", "Weapons are locked")
        en.add_message("SEND_IT_NO_WEAPON_SLOT", "No free weapon slot")
        en.add_message("SEND_IT_ITEM_LIMIT", "Item limit reached")
        en.add_message("SEND_IT_OFFER_BUTTON", "Offer to P%s")
        # Tap-to-recommend entry point (T). One press opens the picker; the button
        # below carries the same instruction for mouse users.
        en.add_message("SEND_IT_OFFER_TAP", "Recommend (T / R3)")
        en.add_message("SEND_IT_OFFER_TAP_TOOLTIP", "Press T, press the right stick (R3), or push the right stick down, to choose who receives this offer")
        en.add_message("SEND_IT_OFFER_HINT_UNAVAILABLE", "No teammate can take this offer")
        # Target picker
        en.add_message("SEND_IT_OFFER_PICK_TITLE", "Recommend to whom?")
        en.add_message("SEND_IT_OFFER_PICK_BODY", "They pay the price and receive the item")
        en.add_message("SEND_IT_OFFER_PICK_ENTRY", "Player %s")
        en.add_message("SEND_IT_OFFER_PICK_ENTRY_BLOCKED", "Player %s (unavailable)")
        en.add_message("SEND_IT_OFFER_PICK_CANCEL", "Cancel")
        en.add_message("SEND_IT_OFFER_PICK_COUNTDOWN", "Closing in %s s")
        en.add_message("SEND_IT_OFFER_GONE", "That shop offer is no longer available")
        en.add_message("SEND_IT_RECIPIENT_NO_GOLD", "The recipient does not have enough materials")
        en.add_message("SEND_IT_OFFER_DECLINED", "The recipient declined")
        en.add_message("SEND_IT_OFFER_TIMEOUT", "No answer from the recipient")
        en.add_message("SEND_IT_OFFER_TIMED_OUT", "Offer timed out")
        en.add_message("SEND_IT_OFFER_TITLE", "Shop item recommended")
        en.add_message("SEND_IT_OFFER_BODY", "Player %s recommends: %s")
        en.add_message("SEND_IT_OFFER_PRICE", "You pay %s materials (you have %s)")
        en.add_message("SEND_IT_OFFER_HINT", "Accepting spends your own materials")
        en.add_message("SEND_IT_OFFER_TOOLTIP", "Player %s pays the price and receives the item")
        en.add_message("SEND_IT_OFFER_ACCEPT", "Accept")
        en.add_message("SEND_IT_OFFER_DECLINE", "Decline")
        en.add_message("SEND_IT_OFFER_COUNTDOWN", "Expires in %s s")
        en.add_message("SEND_IT_OFFER_WAITING", "Waiting for confirmation...")
        # Initiator-only toast when the request leaves this client (bo_toast.gd):
        # args are recipient label, item name.
        en.add_message("SEND_IT_OFFER_SENT", "Recommendation sent to Player %s: %s")
        # Gift-commit toast (bo_toast.gd). Args: sender label, item name,
        # recipient label; the player labels reuse SEND_IT_OFFER_PICK_ENTRY.
        en.add_message("SEND_IT_GIFT_TOAST", "Player %s gifted %s to Player %s")
        # Shop-offer toasts. SEND_IT_OFFER_TOAST is room-wide and fires on commit
        # (args: sender label, item name, recipient label, matching the gift
        # toast); SEND_IT_OFFER_FAILED_TOAST is initiator-only (args: recipient
        # label, translated reason). Placeholder order must stay identical across
        # languages because the code passes positionally.
        en.add_message("SEND_IT_OFFER_TOAST", "Player %s bought %s for Player %s")
        en.add_message("SEND_IT_OFFER_FAILED_TOAST", "Could not recommend to Player %s: %s")
        # Service-side outcome reasons. These reach the player through
        # _send_result()/tooltips, so they must be registered or tr() would show
        # the raw key name.
        en.add_message("SEND_IT_SUCCESS", "Sent")
        en.add_message("SEND_IT_REJECTED", "Transfer rejected")
        en.add_message("SEND_IT_NOT_ONLINE", "Not in a co-op shop")
        en.add_message("SEND_IT_NOT_OWNER", "You do not control that player")
        en.add_message("SEND_IT_NETWORK_ERROR", "Network error")
        en.add_message("SEND_IT_DISABLED", "Disabled in CoopPlus settings")
        en.add_message("SHOP_SWITCH_HINT", "X / C switch shop / stats")
        for settings_key in SETTINGS_LABELS:
                en.add_message(settings_key, SETTINGS_LABELS[settings_key][0])
        translation_server.add_translation(en)

        var zh = Translation.new()
        zh.locale = "zh"
        zh.add_message("SEND_IT_BUTTON_LABEL", "发送给 P%s")
        zh.add_message("SEND_IT_GIVE", "发送给 P%s")
        zh.add_message("SEND_IT_UNAVAILABLE", "不可用")
        zh.add_message("SEND_IT_CONFIRM_TITLE", "赠送物品")
        zh.add_message("SEND_IT_CONFIRM_BODY", "确定将该物品发送给玩家 %s 吗？")
        zh.add_message("SEND_IT_SHOP_ONLY", "仅联机商店中可用")
        zh.add_message("SEND_IT_IN_PROGRESS", "另一笔赠送正在进行")
        zh.add_message("SEND_IT_INVALID_PLAYER", "玩家无效")
        zh.add_message("SEND_IT_CANNOT_TRADE", "该物品不可赠送")
        zh.add_message("SEND_IT_NOT_OWNED", "你未拥有该物品")
        zh.add_message("SEND_IT_WEAPONS_LOCKED", "武器已锁定")
        zh.add_message("SEND_IT_NO_WEAPON_SLOT", "没有空闲武器槽")
        zh.add_message("SEND_IT_ITEM_LIMIT", "已达物品上限")
        zh.add_message("SEND_IT_OFFER_BUTTON", "推荐给 P%s")
        # 按一下 T 即触发推荐；按钮文字给出同样的说明，供鼠标玩家使用
        zh.add_message("SEND_IT_OFFER_TAP", "推荐给队友（T / 右摇杆）")
        zh.add_message("SEND_IT_OFFER_TAP_TOOLTIP", "按 T、按下右摇杆（R3），或把右摇杆向下拨，选择推荐给哪位队友")
        zh.add_message("SEND_IT_OFFER_HINT_UNAVAILABLE", "没有队友可以接收该商品")
        # 玩家选择对话框
        zh.add_message("SEND_IT_OFFER_PICK_TITLE", "推荐给哪位队友？")
        zh.add_message("SEND_IT_OFFER_PICK_BODY", "由对方支付材料并获得该物品")
        zh.add_message("SEND_IT_OFFER_PICK_ENTRY", "玩家 %s")
        zh.add_message("SEND_IT_OFFER_PICK_ENTRY_BLOCKED", "玩家 %s（不可选）")
        zh.add_message("SEND_IT_OFFER_PICK_CANCEL", "取消")
        zh.add_message("SEND_IT_OFFER_PICK_COUNTDOWN", "%s 秒后关闭")
        zh.add_message("SEND_IT_OFFER_GONE", "该商店商品已不可用")
        zh.add_message("SEND_IT_RECIPIENT_NO_GOLD", "对方材料不足")
        zh.add_message("SEND_IT_OFFER_DECLINED", "对方已拒绝")
        zh.add_message("SEND_IT_OFFER_TIMEOUT", "对方未响应")
        zh.add_message("SEND_IT_OFFER_TIMED_OUT", "赠送请求已超时")
        zh.add_message("SEND_IT_OFFER_TITLE", "队友推荐了一件商品")
        zh.add_message("SEND_IT_OFFER_BODY", "玩家 %s 推荐给你：%s")
        zh.add_message("SEND_IT_OFFER_PRICE", "你将支付 %s 材料（现有 %s）")
        zh.add_message("SEND_IT_OFFER_HINT", "接受后将扣除你自己的材料")
        zh.add_message("SEND_IT_OFFER_TOOLTIP", "由玩家 %s 支付材料并获得该物品")
        zh.add_message("SEND_IT_OFFER_ACCEPT", "接受")
        zh.add_message("SEND_IT_OFFER_DECLINE", "拒绝")
        zh.add_message("SEND_IT_OFFER_COUNTDOWN", "%s 秒后失效")
        zh.add_message("SEND_IT_OFFER_WAITING", "等待确认中……")
        zh.add_message("SEND_IT_OFFER_SENT", "已向玩家 %s 推荐「%s」")
        zh.add_message("SEND_IT_GIFT_TOAST", "玩家 %s 将「%s」赠予了玩家 %s")
        zh.add_message("SEND_IT_OFFER_TOAST", "玩家 %s 将「%s」买下赠予了玩家 %s")
        zh.add_message("SEND_IT_OFFER_FAILED_TOAST", "推荐给玩家 %s 失败：%s")
        zh.add_message("SEND_IT_SUCCESS", "已发送")
        zh.add_message("SEND_IT_REJECTED", "赠送被拒绝")
        zh.add_message("SEND_IT_NOT_ONLINE", "不在联机商店中")
        zh.add_message("SEND_IT_NOT_OWNER", "你无法控制该玩家")
        zh.add_message("SEND_IT_NETWORK_ERROR", "网络错误")
        zh.add_message("SEND_IT_DISABLED", "已在 CoopPlus 设置中关闭")
        zh.add_message("SHOP_SWITCH_HINT", "X / C 切换商店与属性")
        for settings_key in SETTINGS_LABELS:
                zh.add_message(settings_key, SETTINGS_LABELS[settings_key][1])
        translation_server.add_translation(zh)
