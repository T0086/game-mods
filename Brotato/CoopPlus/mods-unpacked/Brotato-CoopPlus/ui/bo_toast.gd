extends Node

# Top-of-screen toast feed for room-wide events every player should see without
# a modal and without ever owning the mouse. Consumers: item gifts, and the
# shop-offer (recommend) flow.
#
# Gifts hang off transfer_committed, which is emitted only where the item has
# actually moved (the Host first, remote peers as they apply the broadcast), so
# each client announces exactly what it applied. Offers work the same way through
# shop_offer_committed, emitted from the success result the Host broadcasts after
# the purchase -- "each peer reports what it applied" is the invariant that keeps
# a notice from ever disagreeing with the local game state.
#
# The offer flow additionally reports to the *initiator* alone: shop_offer_sent
# when the request leaves this client, and shop_offer_resolved when it fails. The
# initiator is the one player with nothing on screen during the wait, so those two
# are filtered to "player I control" before showing.
#
# Deliberately ungated by ENABLE_ITEM_GIFT / ENABLE_SHOP_OFFER: those switches
# decide who may *initiate*, while the apply path stays gate-free on purpose (see
# run_data.gd). A player can therefore still be on the receiving end of a gift or
# a purchase with the switch off, and an inventory change they did not initiate is
# exactly what a toast is for.
#
# Brotato ships no project-wide theme (see bo_ui.gd), so the cards borrow the
# game theme and the CJK-capable fonts explicitly. The whole layer ignores the
# mouse: CoopPlus's mouse routers poll raw input state, and vanilla focus
# emulation owns keyboard focus, so a toast must never look interactive. The
# layer sits at 90 -- above the game world and the vanilla HUD, below the offer
# dialog/picker (95) and the base mod's player-list overlay (>100), so a modal
# always wins over a leftover toast.

const BO_UI = preload("res://mods-unpacked/Brotato-CoopPlus/ui/bo_ui.gd")

const SERVICE_PATH := "/root/CoopPlusService"
const API_GROUP := "brotato_online_api"

const LAYER_INDEX := 90
const TOP_OFFSET := 48.0
const MAX_CARDS := 4
const CARD_LIFETIME := 4.5
const FADE_SECONDS := 0.5

var _stack: VBoxContainer
var _cards := []


func _ready() -> void:
        var layer = CanvasLayer.new()
        layer.name = "CoopPlusToastLayer"
        layer.layer = LAYER_INDEX
        add_child(layer)

        var root = Control.new()
        root.name = "Root"
        root.anchor_right = 1.0
        root.anchor_bottom = 1.0
        root.mouse_filter = Control.MOUSE_FILTER_IGNORE
        layer.add_child(root)

        _stack = VBoxContainer.new()
        _stack.name = "Stack"
        # Centered on the top edge; grow BOTH keeps it centered while cards of
        # different widths come and go.
        _stack.anchor_left = 0.5
        _stack.anchor_right = 0.5
        _stack.grow_horizontal = Control.GROW_DIRECTION_BOTH
        _stack.rect_position = Vector2(0, TOP_OFFSET)
        _stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
        _stack.add_constant_override("separation", 6)
        root.add_child(_stack)

        # The service mounts before this node (mod_main._ready registers it
        # first and both mount deferred in order); connect directly, and once
        # more deferred as a belt-and-braces fallback.
        _connect_service()
        call_deferred("_connect_service")


func _process(delta: float) -> void:
        if _cards.empty():
                return
        for index in range(_cards.size() - 1, -1, -1):
                var card = _cards[index]
                var node = card["node"]
                if not is_instance_valid(node) or node.is_queued_for_deletion():
                        _cards.remove(index)
                        continue
                card["left"] = float(card["left"]) - delta
                if float(card["left"]) <= 0.0:
                        node.queue_free()
                        _cards.remove(index)
                        continue
                node.modulate.a = clamp(float(card["left"]) / FADE_SECONDS, 0.0, 1.0)


func show_toast(text: String) -> void:
        if text == "" or _stack == null or not is_instance_valid(_stack):
                return
        var panel = PanelContainer.new()
        panel.name = "Toast" + str(_cards.size() + 1)
        BO_UI.apply_game_theme(panel)
        panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
        _stack.add_child(panel)

        var margin = MarginContainer.new()
        margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
        margin.add_constant_override("margin_left", 14)
        margin.add_constant_override("margin_right", 14)
        margin.add_constant_override("margin_top", 8)
        margin.add_constant_override("margin_bottom", 8)
        panel.add_child(margin)

        # Single line: the panel grows to fit the text, so no autowrap (with it
        # a centered VBox would shrink to nothing and wrap into a thin column).
        var label = Label.new()
        label.text = text
        label.align = Label.ALIGN_CENTER
        label.add_font_override("font", BO_UI.body_font())
        label.mouse_filter = Control.MOUSE_FILTER_IGNORE
        margin.add_child(label)

        _cards.append({"node": panel, "left": CARD_LIFETIME})
        while _cards.size() > MAX_CARDS:
                var oldest = _cards.pop_front()
                var oldest_node = oldest["node"]
                if is_instance_valid(oldest_node):
                        oldest_node.queue_free()


func _connect_service() -> void:
        var service = get_node_or_null(SERVICE_PATH)
        if service == null or not is_instance_valid(service) or service.is_queued_for_deletion():
                return
        if service.has_signal("transfer_committed") and not service.is_connected("transfer_committed", self, "_on_transfer_committed"):
                service.connect("transfer_committed", self, "_on_transfer_committed")
        if service.has_signal("shop_offer_committed") and not service.is_connected("shop_offer_committed", self, "_on_shop_offer_committed"):
                service.connect("shop_offer_committed", self, "_on_shop_offer_committed")
        if service.has_signal("shop_offer_sent") and not service.is_connected("shop_offer_sent", self, "_on_shop_offer_sent"):
                service.connect("shop_offer_sent", self, "_on_shop_offer_sent")
        if service.has_signal("shop_offer_resolved") and not service.is_connected("shop_offer_resolved", self, "_on_shop_offer_resolved"):
                service.connect("shop_offer_resolved", self, "_on_shop_offer_resolved")


# A shop offer was paid for and delivered. Fires on every peer for the same
# authoritative result, mirroring the gift notice.
func _on_shop_offer_committed(sender, recipient, item_name, is_weapon, tier) -> void:
        var pair = _offer_notice_pair(sender, recipient)
        if pair.empty():
                return
        var item_text = _offer_item_text(item_name, is_weapon, tier)
        if item_text == "":
                return
        show_toast(_format(tr("SEND_IT_OFFER_TOAST"),
                [str(pair["sender"] + 1), item_text, str(pair["recipient"] + 1)]))


# This client's own offer is on its way to the Host. Only the initiator sees it:
# teammates must not be told about a purchase they are not part of, and the
# initiator is otherwise looking at nothing until the recipient answers.
func _on_shop_offer_sent(sender, recipient, item_name, is_weapon, tier) -> void:
        var pair = _offer_notice_pair(sender, recipient)
        if pair.empty() or not _owns_player(int(pair["sender"])):
                return
        var item_text = _offer_item_text(item_name, is_weapon, tier)
        if item_text == "":
                return
        show_toast(_format(tr("SEND_IT_OFFER_SENT"),
                [str(pair["recipient"] + 1), item_text]))


# Only failed offers reach here for the initiator: success is announced by
# shop_offer_committed, which fires on the same result. Filtering to the sender
# keeps the recipient's client quiet -- it already has a dialog for the outcome.
func _on_shop_offer_resolved(sender, recipient, success, reason) -> void:
        if bool(success):
                return
        var pair = _offer_notice_pair(sender, recipient)
        if pair.empty() or not _owns_player(int(pair["sender"])):
                return
        var reason_key = str(reason)
        var reason_text = tr(reason_key) if reason_key != "" else tr("SEND_IT_REJECTED")
        show_toast(_format(tr("SEND_IT_OFFER_FAILED_TOAST"), [str(pair["recipient"] + 1), reason_text]))


# Shared validation for an offer notice: both indices must be real players and
# must differ, otherwise there is no coherent sentence to print. Returns
# {"sender": int, "recipient": int}, or {} when the notice must be dropped.
func _offer_notice_pair(sender, recipient) -> Dictionary:
        var sender_index = int(sender)
        var recipient_index = int(recipient)
        if sender_index < 0 or recipient_index < 0 or sender_index == recipient_index:
                return {}
        if sender_index >= int(RunData.get_player_count()) or recipient_index >= int(RunData.get_player_count()):
                return {}
        return {"sender": sender_index, "recipient": recipient_index}


# Name the offered item from the identity the Host shipped. The wire carries the
# translation *key*, so every peer renders it in its own language and the text
# matches the shop card / inventory exactly.
func _offer_item_text(name_key, is_weapon, tier) -> String:
        var key = str(name_key)
        if key == "":
                return ""
        var run_data = get_node_or_null("/root/RunData")
        if run_data != null and run_data.has_method("send_it_offer_text"):
                return str(run_data.send_it_offer_text(key, bool(is_weapon), int(tier)))
        # Without the RunData extension, fall back to the bare key translation
        # rather than dropping the notice entirely.
        return tr(key)


func _owns_player(player_index: int) -> bool:
        var api = _get_api()
        if api == null or not api.has_method("owns_player"):
                # Offline: a single-player client trivially owns player 0.
                return player_index == 0
        return bool(api.owns_player(player_index))


func _get_api():
        var tree = get_tree()
        if tree == null:
                return null
        for node in tree.get_nodes_in_group(API_GROUP):
                return node
        return null


# tr() returns the key unchanged when a translation is missing, so formatting a
# template without placeholders would raise. Only format when one is present.
func _format(template: String, values) -> String:
        if template.find("%") == -1:
                return template
        return template % values


func _on_transfer_committed(sender, recipient, locator) -> void:
        var sender_index = int(sender)
        var recipient_index = int(recipient)
        if sender_index < 0 or recipient_index < 0 or sender_index == recipient_index:
                return
        if sender_index >= int(RunData.get_player_count()) or recipient_index >= int(RunData.get_player_count()):
                return
        # The commit always carries a locator; without one we cannot say what
        # was gifted, and a toast with a blank item name is worse than silence.
        if typeof(locator) != TYPE_DICTIONARY:
                return
        var item_name = _resolve_item_name(locator, sender_index, recipient_index)
        if item_name == "":
                return
        # Bare numbers: SEND_IT_GIFT_TOAST embeds its own localized player
        # naming, so the picker's labels are not reused (they would double the
        # "玩家"/"Player" prefix).
        show_toast(tr("SEND_IT_GIFT_TOAST") % [str(sender_index + 1), item_name, str(recipient_index + 1)])


func _resolve_item_name(locator, sender_index: int, recipient_index: int) -> String:
        # The commit already moved the item into the recipient's inventory, so
        # resolve there first. A miss falls back to the sender side (another
        # copy of the same item type shares the display name) and finally to the
        # raw locator id, so the toast degrades instead of disappearing.
        if typeof(locator) != TYPE_DICTIONARY:
                return ""
        for owner_index in [recipient_index, sender_index]:
                var owned = RunData.send_it_resolve_locator(locator, owner_index)
                if owned != null and owned.has_method("get_name_text"):
                        var text = str(owned.get_name_text())
                        if text != "":
                                return text
        return str(locator.get("my_id", ""))
