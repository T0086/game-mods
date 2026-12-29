extends "res://ui/menus/shop/coop_item_popup.gd"

signal send_it_requested(item, sender, recipient)
# Shop-offer gift (v0.3.6): the focused element is an *unpurchased* shop offer and
# the sender wants a teammate to pay for and receive it. The target is not chosen
# here anymore — holding T opens a picker instead, so this signal carries no
# recipient and the picker supplies it.
signal send_it_offer_picker_requested(shop_item, sender)

# Key that opens the target picker for a focused, unpurchased shop offer.
#
# A single press is enough: the picker it opens already asks "who gets this?", so
# the gesture needs no confirmation of its own. The earlier design required holding
# T for 1.5 s to "prove intent", but the picker's own Cancel button is the real
# safety net -- a tap that was not meant can simply be cancelled there.
#
# Because this is polled per frame rather than delivered as an event, the press is
# edge-detected (`_send_it_key_was_down`): without that, holding T would reopen the
# picker every frame.
const SEND_IT_OFFER_KEY = KEY_T
# Gamepad shortcut for the same offer entry point: right stick click (R3) or
# pushing the right stick down. In the shop the right stick is otherwise unused
# (battle aiming/camera zoom only apply in battle).
const PAD_R3 := 8
const STICK_AXIS_RIGHT_Y := 3
# Published by ui/bo_modal.gd while any of this mod's dialogs is open. With a
# tap-to-open gesture this matters: the picker is itself modal, so pressing T again
# while it is up must not rebuild it (which would discard the player's selection).
const MODAL_META = "bo_better_online_modal_open"
const BO_SETTINGS = preload("res://mods-unpacked/Brotato-CoopPlus/global/bo_settings.gd")

var _send_it_buttons = []
# Single "recommend" entry point, shown only for the shop-offer path. It is owned
# by show_shop_hints()/hide_hints() (see the offer section below), never by
# _update_button_visibilities().
var _send_it_offer_button = null
var _send_it_offer_active = false
# Key state from the previous frame, for edge detection of the T press.
var _send_it_key_was_down = false
# Set while this popup's picker request is in flight, so one press cannot open two
# pickers if the card is re-synced before the key is released.
var _send_it_offer_armed = false
var _cp_offer_log_key := ""


func _ready() -> void:
        var group = VBoxContainer.new()
        group.name = "CoopPlusButtons"
        _cancel_button.get_parent().add_child(group)
        _cancel_button.get_parent().move_child(group, _cancel_button.get_index())
        for recipient in range(CoopService.UI_MAX_PLAYER_COUNT):
                var row = HBoxContainer.new()
                row.name = "CoopPlusTargetRow" + str(recipient + 1)
                group.add_child(row)
                var button = Button.new()
                button.name = "CancelButton"
                button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
                button.add_font_override("font", _cancel_button.get_font("font"))
                button.rect_min_size.y = 36
                button.connect("pressed", self, "_send_it_on_pressed", [recipient])
                row.add_child(button)
                _send_it_buttons.append(button)
        # One extra row for the shop-offer entry point. The button's own label names
        # the hold gesture and doubles as the countdown readout, so there is exactly
        # one piece of hint text on the card -- a separate hint label above it said
        # the same thing twice.
        var offer_row = HBoxContainer.new()
        offer_row.name = "CoopPlusOfferRow"
        group.add_child(offer_row)
        _send_it_offer_button = Button.new()
        _send_it_offer_button.name = "CoopPlusOfferButton"
        _send_it_offer_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        _send_it_offer_button.add_font_override("font", _cancel_button.get_font("font"))
        _send_it_offer_button.rect_min_size.y = 36
        _send_it_offer_button.focus_mode = FOCUS_NONE
        _send_it_offer_button.connect("pressed", self, "_send_it_on_offer_button_pressed")
        offer_row.add_child(_send_it_offer_button)
        # Deliberately NOT set_process(false): vanilla keeps BasePopup processing on,
        # and _process() is now the chain point that preserves its repositioning.
        _update_button_visibilities()


func should_show_buttons(item_data: ItemParentData, focused: bool) -> bool:
        if buttons_enabled and RunData.is_coop_run and RunData.get_player_count() > 1 and item_data is ItemData and item_data.get_category() == Category.ITEM:
                return focused
        return .should_show_buttons(item_data, focused)


# One card's content is replacing another's. PopupManager assigns `shop_item` only
# *after* this returns (via the shop_item_focused signal), so any offer state left
# from the previous card is stale here -- it belongs to a different ShopItem. Drop
# it and let show_shop_hints() re-arm the offer for the card actually being shown.
func display_item_data(item_data: ItemParentData, attachment: Control, is_inventory_element: bool = false) -> void:
        _send_it_offer_active = false
        .display_item_data(item_data, attachment, is_inventory_element)


# Vanilla drives the card's own hints (E lock / R ban) from here, and it is the
# only hook called *after* `shop_item` has been assigned. That ordering matters:
# PopupManager runs display_item_data() first and emits shop_item_focused()
# afterwards, so at display time `shop_item` is still null (or the previous
# card's). Owning the recommend entry point here therefore gives it a valid
# offer, and it must not be gated on `_focused` -- vanilla calls ItemPopup.focus()
# only from the inventory-element click path, so a shop card is never "focused".
func show_shop_hints(p_shop_item: ShopItem) -> void:
        .show_shop_hints(p_shop_item)
        _send_it_offer_active = p_shop_item != null and p_shop_item.item_data != null
        _send_it_sync_offer_button()


func hide_hints() -> void:
        # Clear before chaining: vanilla's hide_hints() hides the card's own hint
        # rows, and the shared row layout is re-synced from _update_button_visibilities.
        _send_it_offer_active = false
        .hide_hints()
        _send_it_sync_offer_button()


# Vanilla hides the popup from paths that never reach hide_hints() -- notably
# PopupManager.reset_focus() and its own shop_item_unfocused handler. Clearing the
# flag here keeps a stale offer from re-arming the entry point on the next show.
# Parameter is named `_player_index` to match vanilla and to avoid shadowing the
# `player_index` member this script reads for its ownership check.
func hide(_player_index = -1) -> void:
        # Clear before chaining: vanilla's hide() re-runs _update_button_visibilities(),
        # which would otherwise re-show the entry point from still-live offer state.
        _send_it_offer_active = false
        .hide(_player_index)
        _send_it_sync_offer_button()


func _update_button_visibilities() -> void:
        if _item_data is ItemData and _item_data.get_category() == Category.ITEM:
                _combine_button.hide()
                _discard_button.hide()
                _combine_button.focus_mode = FOCUS_NONE
                _discard_button.focus_mode = FOCUS_NONE
                _cancel_button.visible = buttons_enabled and _focused and _is_inventory_element
                _cancel_button.focus_mode = FOCUS_ALL if _cancel_button.visible else FOCUS_NONE
        else:
                ._update_button_visibilities()
        # The shop-offer entry point owns its own visibility and poll state; it is
        # synced before any early return so a hidden row cannot strand it.
        _send_it_sync_offer_button()
        if _send_it_buttons.empty():
                return
        var service = get_node_or_null("/root/CoopPlusService")
        var owns_player = service != null and service.has_method("owns_player") and service.owns_player(player_index)
        # These per-recipient rows serve the owned-item gift only: an inventory
        # element the sender already has. Shop offers go through the single T-hold
        # button above, which picks its target in the picker instead.
        var is_inventory_gift = _is_inventory_element and _item_data != null and _item_data.get_category() in [Category.ITEM, Category.WEAPON]
        var show_send = owns_player and buttons_enabled and _focused and RunData.is_coop_run and is_inventory_gift
        if show_send and _item_data is ItemData:
                _combine_button.hide()
                _discard_button.hide()
        for recipient in range(_send_it_buttons.size()):
                var button = _send_it_buttons[recipient]
                button.visible = show_send and recipient < RunData.get_player_count() and recipient != player_index
                button.focus_mode = FOCUS_NONE
                if not button.visible:
                        continue
                var reason = _send_it_reason_for_recipient(recipient)
                button.disabled = reason != ""
                button.text = _send_it_format(tr("SEND_IT_GIVE"), recipient + 1)
                if reason != "":
                        button.hint_tooltip = tr(reason)
                else:
                        button.hint_tooltip = ""
                if button.disabled:
                        button.text = tr("SEND_IT_UNAVAILABLE")
                else:
                        button.focus_mode = FOCUS_ALL
        _send_it_rewire_navigation()


# 手柄/方向键的焦点链。原版 BetterOnline 只把 combine/discard/cancel 串成
# 环，漏掉了 UpgradeButton（"机械化（-1）"）和推荐按钮，结果手柄往下移时焦点
# 在三个按钮间打转，选不到武器机械化。这里把当前所有可见、可聚焦的按钮按
# 界面上的纵向顺序重新串一遍。
func _send_it_rewire_navigation() -> void:
        var navigation = []
        for button in [_combine_button, _discard_button]:
                if _send_it_is_focusable(button):
                        navigation.append(button)
        for recipient in range(_send_it_buttons.size()):
                var button = _send_it_buttons[recipient]
                if _send_it_is_focusable(button):
                        navigation.append(button)
        if _send_it_is_focusable(_send_it_offer_button):
                navigation.append(_send_it_offer_button)
        if _send_it_is_focusable(_cancel_button):
                navigation.append(_cancel_button)
        if _send_it_is_focusable(_upgrade_button):
                navigation.append(_upgrade_button)
        for index in range(navigation.size()):
                var button = navigation[index]
                var previous = navigation[(index + navigation.size() - 1) % navigation.size()]
                var next = navigation[(index + 1) % navigation.size()]
                button.focus_neighbour_top = button.get_path_to(previous)
                button.focus_neighbour_bottom = button.get_path_to(next)
                button.focus_neighbour_left = button.get_path_to(previous)
                button.focus_neighbour_right = button.get_path_to(next)
                button.focus_previous = button.get_path_to(previous)
                button.focus_next = button.get_path_to(next)


func _send_it_is_focusable(button) -> bool:
        if button == null or not is_instance_valid(button) or not (button is Control):
                return false
        if not button.is_inside_tree() or not button.is_visible_in_tree():
                return false
        if button is BaseButton and button.disabled:
                return false
        if button.focus_mode == FOCUS_NONE:
                return false
        return true


# Resolve the blocking reason for one target of an owned-item gift.
func _send_it_reason_for_recipient(recipient: int) -> String:
        return RunData.send_it_reason(_item_data, player_index, recipient)


func _send_it_on_pressed(recipient: int) -> void:
        if not _focused or not is_visible_in_tree() or not _is_inventory_element:
                return
        emit_signal("send_it_requested", _item_data, player_index, recipient)


# tr() returns the key unchanged when the translation is absent, so a template
# that lost its placeholder would crash on %. Only format when a placeholder is
# actually present; otherwise render the raw string as-is.
func _send_it_format(template: String, player_number: int) -> String:
        if template.find("%") == -1:
                return template
        return template % str(player_number)


# --- Tap-T entry point for shop offers --------------------------------------
#
# Polled per frame rather than handled as an input event: the shop's own keyboard
# focus machinery owns the event stream, and this popup only cares whether the card
# it is showing right now is a valid, unpurchased shop offer.

var _cp_last_popup_focus = null
var _cp_focus_log_msec := -1000


func _process(delta: float) -> void:
        # BasePopup._process() owns the popup's per-frame repositioning, and this
        # override must keep chaining to it: the card grows when the offer row
        # appears, and the popup has to be re-measured against that. `set_process`
        # is therefore left alone (vanilla keeps it on) -- the key poll is gated by
        # `_send_it_offer_armed` instead, so the two concerns do not fight over one
        # flag. The per-frame cost is one key test.
        ._process(delta)
        # 道具赠送/合成/丢弃的库存物品弹窗：队友移动手柄的远程 shop_focus 可能
        # 把原生焦点从弹窗按钮上抢走。弹窗聚焦期间保住焦点（只在本弹窗按钮之间
        # 认定合法焦点，方向键在弹窗内切换不受影响），并在本帧末尾再复查一次。
        _cp_lock_inventory_popup_focus()
        call_deferred("_cp_lock_inventory_popup_focus")
        var offer_input = Input.is_key_pressed(SEND_IT_OFFER_KEY) or _send_it_pad_offer_pressed()
        var just_pressed = _send_it_note_key_state(offer_input)
        if not _send_it_offer_armed:
                return
        # The card was hidden or the offer vanished under us (hide_hints nulls
        # shop_item), so re-sync rather than let a stale entry point stay on screen.
        # This branch is rare -- a live offer is always "ready" -- so the re-sync's
        # tree walk is not a per-frame cost.
        if not _send_it_offer_ready():
                _send_it_sync_offer_button()
                return
        # A dialog is already up: pressing T again must not reopen the picker (that
        # would throw away whatever the player had selected in it).
        if just_pressed and not _send_it_modal_is_open():
                _send_it_open_picker()


# Feed this frame's key state in; returns true only on the frame T goes DOWN while
# the offer is takeable.
#
# The edge detection is the whole point of this function: the key is polled, not
# delivered as an event, so a bare "is it down" test would reopen the picker on
# every frame the player holds T. Keeping the edge state here (rather than inline
# in _process) also means the latch keeps updating while the entry point is
# disarmed -- otherwise releasing T behind a hidden card would leave a stale "down"
# reading that swallows the next press.
func _send_it_pad_offer_pressed() -> bool:
        for device in Input.get_connected_joypads():
                var d = int(device)
                if Input.is_joy_button_pressed(d, PAD_R3):
                        return true
                if Input.get_joy_axis(d, STICK_AXIS_RIGHT_Y) > 0.65:
                        return true
        return false


func _send_it_note_key_state(pressed: bool) -> bool:
        var just_pressed = pressed and not _send_it_key_was_down
        _send_it_key_was_down = pressed
        return just_pressed and _send_it_offer_armed


# Deliberately does NOT test `_focused`. Vanilla sets that flag only from
# ItemPopup.focus(), which PopupManager calls on the inventory-element click path
# alone -- a focused *shop offer* never sets it, so gating here made the entry
# point permanently dead. `_send_it_offer_active` is owned by show_shop_hints().
func _send_it_offer_ready() -> bool:
        if not _send_it_offer_active or not is_visible_in_tree() or _is_inventory_element:
                return false
        if shop_item == null or shop_item.item_data == null:
                return false
        if not RunData.is_coop_run or RunData.get_player_count() < 2:
                return false
        return _send_it_owns_player()


func _send_it_owns_player() -> bool:
        var service = get_node_or_null("/root/CoopPlusService")
        return service == null or not service.has_method("owns_player") or bool(service.owns_player(player_index))


func _send_it_sync_offer_button() -> void:
        if _send_it_offer_button == null:
                return
        # Visibility comes from the card hook, never from `focus_mode`: the button
        # is deliberately FOCUS_NONE so it stays out of the keyboard focus ring the
        # shop navigates with. `not _is_inventory_element` keeps the offer button
        # off an owned-item card, whose own gift row is the correct entry point.
        # The gift row below is gated by send_it_reason(), which returns a blocking
        # reason when the feature is off, so it needs no separate check here.
        var should_show = _send_it_offer_active and not _is_inventory_element and RunData.is_coop_run and RunData.get_player_count() > 1 and _send_it_owns_player() and BO_SETTINGS.gate(self, "ENABLE_SHOP_OFFER")
        _send_it_offer_button.visible = should_show
        if not should_show:
                _send_it_offer_armed = false
                _send_it_offer_button.focus_mode = FOCUS_NONE
                _send_it_rewire_navigation()
                return
        var enabled = _send_it_offer_has_target()
        _send_it_offer_button.disabled = not enabled
        # 让手柄/方向键也能把焦点移到推荐按钮上，按确认键打开队友选择框。
        _send_it_offer_button.focus_mode = FOCUS_ALL if enabled else FOCUS_NONE
        # A disabled button must not still answer the key: the reason is written onto
        # the button (below), and arming would let a stray press open a picker whose
        # every entry is greyed out. Not set_process() though -- BasePopup._process()
        # is what keeps the card positioned.
        _send_it_offer_armed = enabled
        _send_it_refresh_offer_text()
        if not enabled:
                # The button is the card's only hint text, so the reason a teammate
                # cannot take the offer has to live here too -- a silently greyed
                # control with no explanation is worse than no control.
                _send_it_offer_button.text = tr("SEND_IT_OFFER_HINT_UNAVAILABLE")
                _send_it_offer_button.hint_tooltip = tr("SEND_IT_RECIPIENT_NO_GOLD")
                _cp_log_offer_unavailable()
        else:
                _send_it_offer_button.hint_tooltip = tr("SEND_IT_OFFER_TAP_TOOLTIP")
        _send_it_rewire_navigation()


# 诊断：按钮不可用时把真正挡住它的原因打进日志（只在该弹窗/玩家首次出现时打一次）。
func _cp_log_offer_unavailable() -> void:
        var item_id = 0
        if shop_item != null:
                item_id = int(shop_item.get_instance_id())
        var key = str(item_id) + ":" + str(player_index)
        if key == _cp_offer_log_key:
                return
        _cp_offer_log_key = key
        var parts = []
        if shop_item == null or shop_item.item_data == null:
                parts.append("shop_item=null")
        else:
                var locator = RunData.send_it_make_shop_offer_locator(shop_item.item_data, player_index)
                parts.append("locator_empty=%s" % str(locator.empty()))
                if not locator.empty():
                        for recipient in range(RunData.get_player_count()):
                                if recipient == player_index:
                                        continue
                                var reason = RunData.send_it_shop_offer_reason(locator, player_index, recipient)
                                var price = RunData.send_it_shop_offer_price(shop_item, recipient)
                                var currency = RunData.get_player_currency(recipient)
                                parts.append("P%d reason=%s price=%d cur=%d" % [recipient, str(reason), price, currency])
        print("[CoopPlus][Offer] unavailable player=%d wave_running=%s busy=%s %s" % [
                player_index, str(RunData.wave_in_progress), str(RunData.get("_send_it_busy")), " ".join(parts)])


# The button's static label. There is no countdown any more: a single press opens
# the picker immediately, so there is no elapsed time to report.
func _send_it_refresh_offer_text() -> void:
        if _send_it_offer_button == null:
                return
        _send_it_offer_button.text = tr("SEND_IT_OFFER_TAP")


func _send_it_offer_has_target() -> bool:
        if shop_item == null or shop_item.item_data == null:
                return false
        var locator = RunData.send_it_make_shop_offer_locator(shop_item.item_data, player_index)
        if locator.empty():
                return false
        for recipient in range(RunData.get_player_count()):
                if recipient == player_index:
                        continue
                if RunData.send_it_shop_offer_reason(locator, player_index, recipient) == "":
                        return true
        return false


func _send_it_modal_is_open() -> bool:
        var tree = get_tree()
        if tree == null or tree.root == null:
                return false
        return tree.root.has_meta(MODAL_META) and bool(tree.root.get_meta(MODAL_META))


func _send_it_open_picker() -> void:
        if shop_item == null or shop_item.item_data == null:
                return
        emit_signal("send_it_offer_picker_requested", shop_item, player_index)


# The button is a mouse equivalent of the T press, so it goes through the same
# readiness and modal checks.
func _send_it_on_offer_button_pressed() -> void:
        if not _send_it_offer_ready() or _send_it_modal_is_open():
                return
        _send_it_open_picker()


# --- Fix: info-card position for inventory elements ------------------------
#
# Vanilla `BasePopup._get_new_position()` sizes the popup with
# `anchor_node.rect_size.x`, where `anchor_node = panel if anchor_to_panel else self`.
# CoopItemPopup sets `anchor_to_panel = false`, so `anchor_node` is the popup
# itself and that term becomes the popup's own width (~350) instead of the focused
# control's width.
#
# For shop-item cards this happens to look fine, because the buy button is roughly
# as wide as the popup. For inventory elements (96px tiles) it is badly wrong:
# as soon as the tile crosses the pane's horizontal midpoint the anchor flips to
# `anchor_right`, and the popup jumps left by `control.rect_size.x - popup_width`
# -- a constant ~254px offset that makes the card appear to belong to a different
# tile. The reported "info card offset" is this.
#
# The fix restores the intended semantics: the popup's left edge is placed so that
# its *right* edge lines up with the anchor's right edge (for anchor_right), which
# is what "attach to this control" means. Only the horizontal term changes, and
# only when the anchor is narrow relative to the popup, so shop-item cards keep
# their current appearance.
func _get_new_position(control: Control, panel: Node) -> Vector2:
        if not is_instance_valid(control) or not is_instance_valid(panel) or not control.is_inside_tree() or not panel.is_inside_tree():
                return rect_global_position
        # Only the inventory path is broken. `_is_inventory_element` is set by
        # `display_item_data()` and is exactly "the anchor is a gear tile", which is
        # a reliable discriminator -- unlike the tile's width, which overlaps with
        # the shop card's. Shop cards and stat popups keep the vanilla path.
        if not _is_inventory_element:
                return ._get_new_position(control, panel)

        var pos: = control.rect_global_position
        var parent_rect: = _get_parent_rect()

        var anchor_top: = pos.y >= parent_rect.position.y + parent_rect.size.y / 2
        var anchor_right: = pos.x + control.rect_size.x / 2.0 >= parent_rect.position.x + parent_rect.size.x / 2

        # Align the popup's near edge with the anchor's near edge. Vanilla subtracts
        # `anchor_node.rect_size.x`, and with `anchor_to_panel = false` that is the
        # popup's own width rather than the tile's, which is the ~254px offset.
        if anchor_right:
                pos.x = pos.x + control.rect_size.x - rect_size.x
        if anchor_top:
                pos.y = pos.y - rect_size.y - DIST
        else:
                pos.y = pos.y + control.rect_size.y + DIST

        # Keep the card fully inside the pane. This clamp is the part vanilla got
        # right and the reason a free-floating position is not acceptable.
        pos.x = clamp(pos.x, parent_rect.position.x, parent_rect.position.x + parent_rect.size.x - rect_size.x)
        pos.y = clamp(pos.y, parent_rect.position.y, parent_rect.position.y + parent_rect.size.y - rect_size.y)

        # Only dodge the anchor when the card would actually cover it.
        if Rect2(pos, rect_size).intersects(Rect2(control.rect_global_position, control.rect_size)):
                var offset: = control.rect_size.x + DIST
                if anchor_right:
                        if pos.x - parent_rect.position.x >= offset:
                                pos.x -= offset
                else:
                        if parent_rect.end.x - (pos.x + rect_size.x) >= offset:
                                pos.x += offset
        return pos


# 库存物品弹窗（道具赠送/合成/丢弃）打开时，把原生焦点保持在弹窗内的按钮上。
# 远程焦点同步或别的修复代码抢走焦点时，本帧末尾的 deferred 调用会再抢回来。
func _cp_lock_inventory_popup_focus() -> void:
        if not _focused or not _is_inventory_element or not is_visible_in_tree():
                return
        if _send_it_modal_is_open():
                return
        var buttons := []
        _cp_collect_popup_focus_buttons(self, buttons)
        if buttons.empty():
                return
        var focused = get_viewport().gui_get_focus_owner()
        if buttons.has(focused):
                _cp_last_popup_focus = focused
                return
        var keep = _cp_last_popup_focus if is_instance_valid(_cp_last_popup_focus) and buttons.has(_cp_last_popup_focus) else buttons[0]
        if keep == null:
                return
        _cp_last_popup_focus = keep
        var now = OS.get_ticks_msec()
        if now - _cp_focus_log_msec >= 500:
                _cp_focus_log_msec = now
                var owner_path = "null"
                if is_instance_valid(focused) and focused is Node:
                        owner_path = str(focused.get_path())
                ModLoaderLog.info("CoopPlus: inventory popup focus was stolen by %s, regrab %s" % [owner_path, str(keep.name)], "Brotato-CoopPlus-ItemPopup")
        keep.grab_focus()


func _cp_collect_popup_focus_buttons(node, out: Array) -> void:
        if node == null or not is_instance_valid(node):
                return
        if node is BaseButton:
                var button = node
                if button.is_visible_in_tree() and not button.disabled and button.focus_mode != Control.FOCUS_NONE:
                        if not out.has(button):
                                out.append(button)
        for child in node.get_children():
                _cp_collect_popup_focus_buttons(child, out)
