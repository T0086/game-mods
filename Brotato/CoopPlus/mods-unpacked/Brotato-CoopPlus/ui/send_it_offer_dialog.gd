extends Control

# Recipient-side confirmation dialog for a shop-offer gift.
#
# A teammate is offering to buy an unpurchased shop item *for you*: they pick the
# item, you pay its price (in materials) and receive it. Because the recipient's
# purse is what gets charged, the recipient is the one who must agree — otherwise
# a teammate could spend your materials without consent.
#
# The dialog is self-contained: it renders its own CanvasLayer UI, announces
# itself to CoopPlusModal so the shop's polling mouse router stands down
# while it is open, and reports the answer through CoopPlusService. Nothing
# here mutates game state; the Host performs the actual transaction.

const API_GROUP := "brotato_online_api"
const SERVICE_PATH := "/root/CoopPlusService"
const MODAL_PATH := "/root/CoopPlusModal"
const BO_UI = preload("res://mods-unpacked/Brotato-CoopPlus/ui/bo_ui.gd")
# Must stay below the base mod's player-list overlay (which is above 100) but
# above every shop surface.
const DIALOG_LAYER := 95
# Fallback deadline if the invite carries no timeout. The Host also enforces its
# own expiry, so this only stops a stale dialog lingering on screen.
const FALLBACK_TIMEOUT := 20.0
# How long to wait for the Host's result after accepting. The Host commits almost
# immediately; this is a safety net for a lost reply, not a protocol deadline.
const RESULT_TIMEOUT := 8.0
# How long a success notice stays up before the dialog closes itself.
const SUCCESS_LINGER := 1.6
const PAD_A := 0
const PAD_B := 1
const MODAL_OWNER := "send_it_offer_dialog"

var _api = null
var _service = null
var _modal = null

var _root: Control
var _title: Label
var _body: Label
var _price: Label
var _status: Label
var _accept_button: Button
var _decline_button: Button

var _active_invite = null
var _time_left := 0.0
var _answered := false
# After accepting, the dialog stays up as a "waiting" notice until the Host's
# result arrives. `_result_deadline` bounds that wait so a dropped Host reply
# cannot leave the dialog holding the modal lock forever.
var _result_deadline := 0.0
# Countdown for a terminal notice ("sent", "timed out") before it auto-closes.
var _notice_left := 0.0
var _pad_accept_was := false
var _pad_decline_was := false
var _last_focus_button: Button = null
var _focus_log_msec := -1000


func _ready() -> void:
        pause_mode = Node.PAUSE_MODE_PROCESS
        mouse_filter = Control.MOUSE_FILTER_IGNORE
        set_process(true)
        _build_ui()
        call_deferred("_connect_service")


func _build_ui() -> void:
        var frame = BO_UI.build_dialog_frame(self, "SendItOfferLayer", DIALOG_LAYER)
        _root = frame[0]
        var column = frame[1]

        _title = Label.new()
        _title.name = "Title"
        BO_UI.style_title(_title)
        column.add_child(_title)

        _body = Label.new()
        _body.name = "Body"
        BO_UI.style_body(_body)
        column.add_child(_body)

        _price = Label.new()
        _price.name = "Price"
        BO_UI.style_body(_price)
        column.add_child(_price)

        var spacer := Control.new()
        spacer.rect_min_size = Vector2(0, 4)
        column.add_child(spacer)

        var row := HBoxContainer.new()
        row.name = "Buttons"
        row.alignment = BoxContainer.ALIGN_CENTER
        row.add_constant_override("separation", 16)
        column.add_child(row)

        _accept_button = Button.new()
        _accept_button.name = "AcceptButton"
        BO_UI.style_button(_accept_button)
        _accept_button.rect_min_size = Vector2(160, BO_UI.BUTTON_HEIGHT)
        _accept_button.connect("pressed", self, "_on_accept")
        row.add_child(_accept_button)

        _decline_button = Button.new()
        _decline_button.name = "DeclineButton"
        BO_UI.style_button(_decline_button)
        _decline_button.rect_min_size = Vector2(160, BO_UI.BUTTON_HEIGHT)
        _decline_button.connect("pressed", self, "_on_decline")
        row.add_child(_decline_button)

        _status = Label.new()
        _status.name = "Status"
        BO_UI.style_small(_status)
        column.add_child(_status)


func _connect_service() -> void:
        _service = get_node_or_null(SERVICE_PATH)
        _modal = get_node_or_null(MODAL_PATH)
        if _service != null and _service.has_signal("shop_offer_invited"):
                if not _service.is_connected("shop_offer_invited", self, "_on_offer_invited"):
                        _service.connect("shop_offer_invited", self, "_on_offer_invited")
        if _service != null and _service.has_signal("shop_offer_resolved"):
                if not _service.is_connected("shop_offer_resolved", self, "_on_offer_resolved"):
                        _service.connect("shop_offer_resolved", self, "_on_offer_resolved")


func _on_offer_invited(invite) -> void:
        if typeof(invite) != TYPE_DICTIONARY:
                return
        # Only surface the invite for a player this client actually controls.
        var recipient = int(invite.get("recipient", -1))
        if recipient < 0 or not _owns_player(recipient):
                return
        if _active_invite != null:
                # Answer the older invite as declined so its Host does not wait out
                # the full timeout, then present the newest one.
                _respond(false)
        _active_invite = invite
        _answered = false
        _result_deadline = 0.0
        _time_left = float(invite.get("timeout", FALLBACK_TIMEOUT))
        _refresh_labels()
        _set_buttons_visible(true)
        _root.visible = true
        _set_modal(true)
        _pad_accept_was = _any_joy_button(PAD_A)
        _pad_decline_was = _any_joy_button(PAD_B)
        var initial_focus = _accept_button if (_accept_button.visible and not _accept_button.disabled) else _decline_button
        _last_focus_button = initial_focus
        initial_focus.grab_focus()


func _process(delta: float) -> void:
        if _active_invite == null:
                # A terminal notice (sent / timed out / rejected) is lingering. It
                # is non-modal already; just close it when the linger expires.
                if _root.visible and _notice_left > 0.0:
                        _notice_left -= delta
                        if _notice_left <= 0.0:
                                _root.visible = false
                return
        if _answered:
                # Waiting for the Host's result. Keep the modal up so the answer
                # cannot be changed, but release it if the reply never lands --
                # otherwise a dropped packet would lock the shop until a restart.
                if _result_deadline > 0.0:
                        _result_deadline -= delta
                        if _result_deadline <= 0.0:
                                _finish("")
                return
        # 队友在自己商店里移动时，焦点同步/修复可能把原生焦点从接受/拒绝按钮上
        # 抢走。本帧先检查一次，再排队到所有 _process 结束后复查并拉回。
        _lock_dialog_focus()
        call_deferred("_lock_dialog_focus")
        _poll_gamepad()
        if _answered or _active_invite == null:
                return
        _time_left -= delta
        if _time_left <= 0.0:
                _respond(false)
                _finish(tr("SEND_IT_OFFER_TIMED_OUT"))
                return
        _status.text = _format(tr("SEND_IT_OFFER_COUNTDOWN"), int(ceil(_time_left)))


func _lock_dialog_focus() -> void:
        if _active_invite == null or _answered:
                return
        if _root == null or not _root.visible:
                return
        var choices := []
        if _accept_button.visible and not _accept_button.disabled:
                choices.append(_accept_button)
        if _decline_button.visible and not _decline_button.disabled:
                choices.append(_decline_button)
        if choices.empty():
                return
        var focused_now = get_viewport().gui_get_focus_owner()
        if choices.has(focused_now):
                _last_focus_button = focused_now
                return
        var keep = _last_focus_button if is_instance_valid(_last_focus_button) and choices.has(_last_focus_button) else choices[0]
        if keep == null:
                return
        _last_focus_button = keep
        var now = OS.get_ticks_msec()
        if now - _focus_log_msec >= 500:
                _focus_log_msec = now
                var owner_path = "null"
                if is_instance_valid(focused_now) and focused_now is Node:
                        owner_path = str(focused_now.get_path())
                ModLoaderLog.info("CoopPlus: offer dialog focus was stolen by %s, regrab %s" % [owner_path, str(keep.name)], "Brotato-CoopPlus-OfferDialog")
        keep.grab_focus()


func _any_joy_button(button: int) -> bool:
        for device in Input.get_connected_joypads():
                if Input.is_joy_button_pressed(int(device), button):
                        return true
        return false


func _poll_gamepad() -> void:
        var accept = _any_joy_button(PAD_A)
        var decline = _any_joy_button(PAD_B)
        if accept and not _pad_accept_was:
                if _accept_button.visible and not _accept_button.disabled:
                        _accept_button.emit_signal("pressed")
        if decline and not _pad_decline_was:
                if _decline_button.visible and not _decline_button.disabled:
                        _decline_button.emit_signal("pressed")
        _pad_accept_was = accept
        _pad_decline_was = decline


# Show or hide the answer buttons. During the post-accept wait they are hidden so
# the choice reads as final.
func _set_buttons_visible(visible_state: bool) -> void:
        _accept_button.visible = visible_state
        _decline_button.visible = visible_state


func _refresh_labels() -> void:
        var invite = _active_invite
        var sender = int(invite.get("sender", -1))
        var price = int(invite.get("price", 0))
        var recipient = int(invite.get("recipient", -1))
        var purse = _get_currency(recipient)
        _title.text = tr("SEND_IT_OFFER_TITLE")
        _body.text = _format(tr("SEND_IT_OFFER_BODY"), sender + 1, _offer_name(invite))
        _price.text = _format(tr("SEND_IT_OFFER_PRICE"), price, purse)
        _accept_button.text = tr("SEND_IT_OFFER_ACCEPT")
        _decline_button.text = tr("SEND_IT_OFFER_DECLINE")
        # The Host re-validates before committing, but disabling the accept button
        # on an unaffordable offer avoids a round trip that can only fail.
        var affordable = purse >= price
        _accept_button.disabled = not affordable
        # "Recommended to you" alone would understate that accepting spends the
        # recipient's own materials, so the payer is stated explicitly.
        if affordable:
                _status.text = tr("SEND_IT_OFFER_HINT")
        else:
                _status.text = tr("SEND_IT_RECIPIENT_NO_GOLD")


# Resolve a readable name for the offered item. The invite carries the canonical
# item hash; the live shop row holds the display data, so prefer reading it back
# from the local shop when the slot is available, then the item identity the Host
# shipped (a translation key, so it renders in the reader's own language). The raw
# locator hash is the last resort -- it is a number, not a name, so it only beats
# an empty string.
func _offer_name(invite) -> String:
        var locator = invite.get("locator", {})
        if typeof(locator) != TYPE_DICTIONARY:
                return ""
        var owner = int(locator.get("owner", -1))
        var slot = int(locator.get("slot_index", -1))
        var item = _get_offer_item_data(owner, slot)
        if item != null:
                var display = _item_display_name(item)
                if display != "":
                        return display
        var identity = invite.get("identity", {})
        if typeof(identity) == TYPE_DICTIONARY:
                var key = str(identity.get("name", ""))
                if key != "":
                        var run_data = get_node_or_null("/root/RunData")
                        if run_data != null and run_data.has_method("send_it_offer_text"):
                                return str(run_data.send_it_offer_text(key, bool(identity.get("is_weapon", false)), int(identity.get("tier", 0))))
                        return tr(key)
        return str(locator.get("my_id_hash", ""))


func _get_offer_item_data(owner: int, slot: int):
        if owner < 0 or slot < 0:
                return null
        var tree = get_tree()
        if tree == null or tree.current_scene == null:
                return null
        var shop = _find_shop(tree.current_scene)
        if shop == null or not shop.has_method("_get_shop_items_container"):
                return null
        var container = shop._get_shop_items_container(owner)
        if container == null or not ("_shop_items" in container):
                return null
        var visuals = container._shop_items
        if typeof(visuals) != TYPE_ARRAY or slot >= visuals.size():
                return null
        var visual = visuals[slot]
        if visual == null or not is_instance_valid(visual):
                return null
        return visual.get("item_data")


func _item_display_name(item) -> String:
        if item == null:
                return ""
        if "name" in item and str(item.name) != "":
                return tr(str(item.name))
        return ""


func _find_shop(node):
        if node == null or not is_instance_valid(node):
                return null
        if node.has_method("_get_shop_items_container"):
                return node
        for child in node.get_children():
                var found = _find_shop(child)
                if found != null:
                        return found
        return null


func _on_accept() -> void:
        if _active_invite == null or _answered:
                return
        _respond(true)
        # Stay modal while the Host commits, but bounded: see _result_deadline.
        _set_buttons_visible(false)
        _status.text = tr("SEND_IT_OFFER_WAITING")
        _result_deadline = RESULT_TIMEOUT


func _on_decline() -> void:
        if _active_invite == null or _answered:
                return
        _respond(false)
        _finish("")


func _respond(accepted: bool) -> void:
        if _active_invite == null or _answered:
                return
        _answered = true
        var tx_id = str(_active_invite.get("tx_id", ""))
        if _service != null and _service.has_method("respond_shop_offer") and tx_id != "":
                _service.respond_shop_offer(tx_id, accepted)


# Tear the dialog down and release the modal lock. Every exit path funnels here so
# no route can leave the shop's input standing down forever.
func _finish(status_text: String) -> void:
        _active_invite = null
        _answered = false
        _result_deadline = 0.0
        _status.text = status_text
        _set_buttons_visible(true)
        _set_modal(false)
        # A notice with text lingers briefly so the player reads the outcome; a
        # blank one just closes.
        if status_text == "":
                _notice_left = 0.0
                _root.visible = false
        else:
                _notice_left = SUCCESS_LINGER
                _root.visible = true


# The Host resolved the offer (committed, rejected, or timed out). Close, showing
# the reason so the recipient knows what happened to their answer.
func _on_offer_resolved(_sender, _recipient, success, reason) -> void:
        if _active_invite == null:
                return
        if success:
                _finish(tr("SEND_IT_SUCCESS"))
        elif _answered:
                # We accepted but the Host could not commit; surface why.
                _finish(tr(reason) if reason != "" else tr("SEND_IT_REJECTED"))
        else:
                _finish("")


# Hold the shop's polling mouse router (and the game's focus machinery) off while
# this dialog is up; see bo_modal.gd for why the dialog cannot do it alone.
func _set_modal(active: bool) -> void:
        if _modal == null or not is_instance_valid(_modal):
                _modal = get_node_or_null(MODAL_PATH)
        if _modal == null:
                return
        if active:
                if _modal.has_method("open"):
                        _modal.open(MODAL_OWNER)
        elif _modal.has_method("close"):
                _modal.close(MODAL_OWNER)


func _owns_player(player_index: int) -> bool:
        var api = _get_api()
        if api == null or not api.has_method("owns_player"):
                # Offline: a single-player client trivially owns player 0.
                return player_index == 0
        return bool(api.owns_player(player_index))


func _get_currency(player_index: int) -> int:
        if player_index < 0:
                return 0
        var run_data = get_node_or_null("/root/RunData")
        if run_data != null and run_data.has_method("get_player_currency"):
                return int(run_data.get_player_currency(player_index))
        return 0


func _get_api():
        if _api != null and is_instance_valid(_api):
                return _api
        var tree = get_tree()
        if tree == null:
                return null
        for node in tree.get_nodes_in_group(API_GROUP):
                _api = node
                return node
        return null


# tr() returns the key unchanged when a translation is missing, so a template
# without placeholders would raise on %. Only format when one is present.
func _format(template: String, a, b = null) -> String:
        if template.find("%") == -1:
                return template
        if b == null:
                return template % str(a)
        return template % [str(a), str(b)]

