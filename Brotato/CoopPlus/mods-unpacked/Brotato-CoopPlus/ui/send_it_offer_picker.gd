extends Control

# Sender-side target picker for a shop-offer gift.
#
# Holding T on a focused, unpurchased shop offer opens this dialog. It lists the
# other players so the sender can choose who to recommend the offer to. Players
# who cannot take the offer are listed but disabled, with the blocking reason as
# the tooltip, so the sender understands *why* rather than just seeing them gone.
#
# Like the recipient dialog, this is deliberately self-contained: it renders its
# own CanvasLayer UI, announces itself to CoopPlusModal so the shop's polling
# mouse router stands down while it is open, and reports the choice back through
# CoopPlusService. Nothing here mutates game state; the Host performs the
# actual transaction.

const SERVICE_PATH := "/root/CoopPlusService"
const MODAL_PATH := "/root/CoopPlusModal"
const BO_UI = preload("res://mods-unpacked/Brotato-CoopPlus/ui/bo_ui.gd")
const DIALOG_LAYER := 95
# The picker is a local convenience, not part of the handshake, so a generous
# deadline only stops it lingering if the player walks away.
const IDLE_TIMEOUT := 30.0

var _service = null
var _modal = null

var _root: Control
var _title: Label
var _body: Label
var _status: Label
var _list: VBoxContainer
var _cancel_button: Button

var _shop_item = null
var _sender := -1
var _time_left := 0.0
var _open := false
# One Button per player index, built lazily; the row is rebuilt on every open so
# availability reflects the current state of the shop and the other purses.
var _rows := []


func _ready() -> void:
        pause_mode = Node.PAUSE_MODE_PROCESS
        mouse_filter = Control.MOUSE_FILTER_IGNORE
        set_process(false)
        _build_ui()
        call_deferred("_connect_service")


func _build_ui() -> void:
        var frame = BO_UI.build_dialog_frame(self, "SendItPickerLayer", DIALOG_LAYER)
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

        _list = VBoxContainer.new()
        _list.name = "Players"
        _list.add_constant_override("separation", 6)
        column.add_child(_list)

        _status = Label.new()
        _status.name = "Status"
        BO_UI.style_small(_status)
        column.add_child(_status)

        _cancel_button = Button.new()
        _cancel_button.name = "CancelButton"
        BO_UI.style_button(_cancel_button)
        _cancel_button.rect_min_size = Vector2(0, BO_UI.BUTTON_HEIGHT)
        _cancel_button.connect("pressed", self, "_on_cancel")
        column.add_child(_cancel_button)


func _connect_service() -> void:
        _service = get_node_or_null(SERVICE_PATH)
        _modal = get_node_or_null(MODAL_PATH)
        if _service == null:
                return
        if _service.has_signal("shop_offer_resolved") and not _service.is_connected("shop_offer_resolved", self, "_on_offer_resolved"):
                _service.connect("shop_offer_resolved", self, "_on_offer_resolved")
        if _service.has_signal("shop_offer_invited") and not _service.is_connected("shop_offer_invited", self, "_on_offer_invited"):
                _service.connect("shop_offer_invited", self, "_on_offer_invited")


# Called by the popup when a T-hold completes.
func open_picker(shop_item, sender: int) -> void:
        if shop_item == null or shop_item.item_data == null:
                return
        _shop_item = shop_item
        _sender = sender
        _time_left = IDLE_TIMEOUT
        _open = true
        _rebuild_rows()
        _root.visible = true
        _set_modal(true)
        set_process(true)
        _focus_first_enabled()


func _rebuild_rows() -> void:
        for row in _rows:
                if is_instance_valid(row):
                        row.queue_free()
        _rows.clear()
        _title.text = tr("SEND_IT_OFFER_PICK_TITLE")
        _body.text = tr("SEND_IT_OFFER_PICK_BODY")
        _cancel_button.text = tr("SEND_IT_OFFER_PICK_CANCEL")
        var locator = RunData.send_it_make_shop_offer_locator(_shop_item.item_data, _sender)
        var count = RunData.get_player_count()
        for recipient in range(count):
                var button = Button.new()
                button.name = "PickPlayer" + str(recipient + 1)
                BO_UI.style_button(button)
                button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
                _list.add_child(button)
                _rows.append(button)
                # Own players are not candidates: you cannot recommend an offer to
                # the player who is already looking at it.
                if recipient == _sender:
                        button.visible = false
                        continue
                var reason = "" if locator.empty() else RunData.send_it_shop_offer_reason(locator, _sender, recipient)
                button.disabled = reason != ""
                var label_key = "SEND_IT_OFFER_PICK_ENTRY" if reason == "" else "SEND_IT_OFFER_PICK_ENTRY_BLOCKED"
                button.text = _format(tr(label_key), recipient + 1)
                if reason != "":
                        button.hint_tooltip = tr(reason)
                else:
                        button.hint_tooltip = _format(tr("SEND_IT_OFFER_TOOLTIP"), recipient + 1)
                button.connect("pressed", self, "_on_pick", [recipient])
        _status.text = ""


func _format(template: String, value) -> String:
        if template.find("%") == -1:
                return template
        return template % str(value)


func _focus_first_enabled() -> void:
        for button in _rows:
                if is_instance_valid(button) and button.visible and not button.disabled:
                        button.grab_focus()
                        return
        if is_instance_valid(_cancel_button):
                _cancel_button.grab_focus()


func _process(delta: float) -> void:
        if not _open:
                return
        _time_left -= delta
        if _time_left <= 0.0:
                _close()
                return
        _status.text = _format(tr("SEND_IT_OFFER_PICK_COUNTDOWN"), int(ceil(_time_left)))


func _on_pick(recipient: int) -> void:
        if not _open or _shop_item == null:
                return
        var shop_item = _shop_item
        _close()
        if _service != null and _service.has_method("request_shop_offer"):
                _service.request_shop_offer(shop_item, _sender, recipient)


func _on_cancel() -> void:
        _close()


# The offer was resolved elsewhere (accepted, declined, or timed out). Close so
# the picker cannot outlive the transaction it belongs to.
func _on_offer_resolved(_sender, _recipient, _success, _reason) -> void:
        if _open:
                _close()


func _on_offer_invited(_invite) -> void:
        # An invite arriving while the picker is open means another offer is being
        # answered; this client must not be mid-decision on a stale one.
        if _open:
                _close()


# Hold the shop's polling mouse router (and the game's focus machinery) off while
# this dialog is up; see bo_modal.gd for why the dialog cannot do it alone.
func _set_modal(active: bool) -> void:
        if _modal == null or not is_instance_valid(_modal):
                _modal = get_node_or_null(MODAL_PATH)
        if _modal == null:
                return
        if active:
                if _modal.has_method("open"):
                        _modal.open()
        elif _modal.has_method("close"):
                _modal.close()


func _close() -> void:
        _open = false
        _shop_item = null
        set_process(false)
        if is_instance_valid(_root):
                _root.visible = false
        _set_modal(false)
