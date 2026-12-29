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
const MODAL_OWNER := "send_it_offer_picker"
const PAD_A := 0
const PAD_B := 1
const PAD_DPAD_UP := 11
const PAD_DPAD_DOWN := 12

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
var _pad_accept_was := false
var _pad_cancel_was := false
var _pad_up_was := false
var _pad_down_was := false
var _pad_repeat := 0.0
var _last_focus_button: Button = null
var _focus_log_msec := -1000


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
        _disable_native_focus_step(_cancel_button)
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
        # Swallow the gamepad button that opened this picker so it cannot select
        # the first teammate in the same frame.
        _pad_accept_was = _any_joy_button(PAD_A)
        _pad_cancel_was = _any_joy_button(PAD_B)
        _pad_up_was = _pad_up_pressed()
        _pad_down_was = _pad_down_pressed()
        _pad_repeat = 0.0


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
                _disable_native_focus_step(button)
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


# 选中P几的弹窗用的是 Godot 原生焦点。原生方向键导航和下面的轮询各走一次，
# 会造成一次按键跳两格/往下后回不去。这里把每个按钮的四向焦点都指回自己，
# 只让 _poll_gamepad 负责上下移动。
func _disable_native_focus_step(button: Button) -> void:
        button.focus_neighbour_top = NodePath(".")
        button.focus_neighbour_bottom = NodePath(".")
        button.focus_neighbour_left = NodePath(".")
        button.focus_neighbour_right = NodePath(".")
        button.focus_next = NodePath(".")
        button.focus_previous = NodePath(".")


func _focus_first_enabled() -> void:
        var selectable = _selectable_buttons()
        if not selectable.empty():
                _last_focus_button = selectable[0]
                selectable[0].grab_focus()
                return
        if is_instance_valid(_cancel_button):
                _last_focus_button = _cancel_button
                _cancel_button.grab_focus()


func _selectable_buttons() -> Array:
        var out := []
        for button in _rows:
                if is_instance_valid(button) and button.visible and not button.disabled:
                        out.append(button)
        if is_instance_valid(_cancel_button):
                out.append(_cancel_button)
        return out


func _any_joy_button(button: int) -> bool:
        for device in Input.get_connected_joypads():
                if Input.is_joy_button_pressed(int(device), button):
                        return true
        return false


func _pad_up_pressed() -> bool:
        for device in Input.get_connected_joypads():
                var d = int(device)
                if Input.is_joy_button_pressed(d, PAD_DPAD_UP):
                        return true
                if Input.get_joy_axis(d, 1) < -0.55:
                        return true
        return false


func _pad_down_pressed() -> bool:
        for device in Input.get_connected_joypads():
                var d = int(device)
                if Input.is_joy_button_pressed(d, PAD_DPAD_DOWN):
                        return true
                if Input.get_joy_axis(d, 1) > 0.55:
                        return true
        return false


func _poll_gamepad(delta: float) -> void:
        var accept = _any_joy_button(PAD_A)
        var cancel = _any_joy_button(PAD_B)
        var up_held = _pad_up_pressed()
        var down_held = _pad_down_pressed()
        var up_edge = up_held and not _pad_up_was
        var down_edge = down_held and not _pad_down_was
        _pad_repeat -= delta
        var up_repeat = up_held and _pad_up_was and _pad_repeat <= 0.0
        var down_repeat = down_held and _pad_down_was and _pad_repeat <= 0.0
        if up_edge or down_edge:
                _pad_repeat = 0.32
        elif up_repeat or down_repeat:
                _pad_repeat = 0.16
        var move = -1 if (up_edge or up_repeat) else (1 if (down_edge or down_repeat) else 0)
        if move != 0:
                var selectable = _selectable_buttons()
                if selectable.size() > 1:
                        var current = get_viewport().gui_get_focus_owner()
                        var index = selectable.find(current)
                        if index < 0:
                                index = 0
                        else:
                                index = (index + move + selectable.size()) % selectable.size()
                        _last_focus_button = selectable[index]
                        selectable[index].grab_focus()
        if accept and not _pad_accept_was:
                var focused = get_viewport().gui_get_focus_owner()
                if is_instance_valid(focused) and focused is BaseButton and not focused.disabled:
                        focused.emit_signal("pressed")
        if cancel and not _pad_cancel_was:
                _on_cancel()
        _pad_accept_was = accept
        _pad_cancel_was = cancel
        _pad_up_was = up_held
        _pad_down_was = down_held


func _process(delta: float) -> void:
        if not _open:
                return
        # 别人在商店里移动光标/焦点时，可能有焦点同步/修复把原生焦点抢走；
        # 弹窗打开期间始终把焦点拉回本弹窗当前按钮。先立刻检查一次，再排队到
        # 本帧所有 _process 结束后复查一次，避免“我们刚拉回、别的节点同帧又
        # 抢走”的顺序问题。
        _lock_dialog_focus()
        call_deferred("_lock_dialog_focus")
        _poll_gamepad(delta)
        _time_left -= delta
        if _time_left <= 0.0:
                _close()
                return
        _status.text = _format(tr("SEND_IT_OFFER_PICK_COUNTDOWN"), int(ceil(_time_left)))


func _lock_dialog_focus() -> void:
        if not _open:
                return
        var selectable = _selectable_buttons()
        if selectable.empty():
                return
        var focused_now = get_viewport().gui_get_focus_owner()
        if selectable.has(focused_now):
                _last_focus_button = focused_now
                return
        var keep = _last_focus_button if is_instance_valid(_last_focus_button) and selectable.has(_last_focus_button) else selectable[0]
        if keep == null:
                return
        _last_focus_button = keep
        var now = OS.get_ticks_msec()
        if now - _focus_log_msec >= 500:
                _focus_log_msec = now
                var owner_path = "null"
                if is_instance_valid(focused_now) and focused_now is Node:
                        owner_path = str(focused_now.get_path())
                ModLoaderLog.info("CoopPlus: picker focus was stolen by %s, regrab %s" % [owner_path, str(keep.name)], "Brotato-CoopPlus-OfferPicker")
        keep.grab_focus()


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
                        _modal.open(MODAL_OWNER)
        elif _modal.has_method("close"):
                _modal.close(MODAL_OWNER)


func _close() -> void:
        _open = false
        _shop_item = null
        set_process(false)
        if is_instance_valid(_root):
                _root.visible = false
        _set_modal(false)

