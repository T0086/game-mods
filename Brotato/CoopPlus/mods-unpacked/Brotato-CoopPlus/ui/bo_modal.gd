extends Node

# Modal-input gate for CoopPlus's runtime dialogs.
#
# Why this is needed: the shop's mouse routing (extensions/coop_shop.gd) does NOT
# consume GUI events -- it polls `Input.is_mouse_button_pressed()` directly and
# re-focuses a Control each time the cursor moves. A dialog added on its own
# CanvasLayer is therefore invisible to it: clicking a dialog button also
# activates whatever shop card sits behind it, and the 250ms focus repair keeps
# yanking focus back out of the dialog. Neither is fixable from inside the dialog,
# because both happen in code that never learns the dialog exists.
#
# So the dialog announces itself here, and the shop router bails out while a modal
# is open. FocusEmulator is additionally suspended using the protocol the base mod
# already established (`bo_player_list_modal_input_suspended`), which is the exact
# flag menu_sync_manager and our own shop repair path honour -- so vanilla's focus
# machinery backs off too, and the dialog's own Controls can hold focus.
#
# Flags are published as a meta on the tree root rather than looked up by node
# path: the shop polls this every frame, and a meta test is a cheap hash lookup.

const MODAL_META := "bo_better_online_modal_open"
const SUSPEND_META := "bo_player_list_modal_input_suspended"
# FocusEmulator instances are handed out per player index up to the 4-player cap;
# the base mod sweeps 8 for safety, so match it.
const EMULATOR_SWEEP := 8

# 弹窗可以叠着开（例如送物品选择页还开着时又收到一条推荐邀请）。按 owner
# 计数，只有最后一个弹窗关闭时才真正撤掉模态标记/恢复 FocusEmulator，否则
# 先关的那个会把后开弹窗的保护一起撤掉，队友移动手柄又能抢走焦点。
var _owners := {}
# Prior set_process_input state per emulator, so restoring never re-enables input
# on an emulator that was already off for an unrelated reason.
var _suspended := []


func _ready() -> void:
        pause_mode = Node.PAUSE_MODE_PROCESS
        set_process(false)
        _publish(false)


func is_open() -> bool:
        return not _owners.empty()


func open(owner_id: String = "default") -> void:
        var was_open = is_open()
        _owners[owner_id] = true
        if was_open:
                return
        _suspend_emulators(true)
        _publish(true)


func close(owner_id: String = "default") -> void:
        if not _owners.has(owner_id):
                return
        _owners.erase(owner_id)
        if not _owners.empty():
                return
        _suspend_emulators(false)
        _publish(false)


func _publish(active: bool) -> void:
        var tree = get_tree()
        if tree != null and tree.root != null:
                tree.root.set_meta(MODAL_META, active)


func _suspend_emulators(suspend: bool) -> void:
        if suspend:
                _suspend_all()
        else:
                _restore_all()


func _suspend_all() -> void:
        _restore_all()
        if Utils == null:
                return
        for player_index in range(EMULATOR_SWEEP):
                var emulator = Utils.get_focus_emulator(player_index)
                if emulator == null or not is_instance_valid(emulator):
                        continue
                if emulator.has_meta(SUSPEND_META) and bool(emulator.get_meta(SUSPEND_META)):
                        # Already suspended by another modal (the base mod's player
                        # list, say). Leave it alone and do not record it, so
                        # closing this dialog cannot un-suspend someone else's.
                        continue
                _suspended.append({
                        "node": emulator,
                        "was_processing_input": emulator.is_processing_input()
                })
                emulator.set_meta(SUSPEND_META, true)
                emulator.set_process_input(false)


func _restore_all() -> void:
        for state in _suspended:
                if typeof(state) != TYPE_DICTIONARY:
                        continue
                var emulator = state.get("node", null)
                if emulator == null or not is_instance_valid(emulator):
                        continue
                if emulator.has_meta(SUSPEND_META):
                        emulator.remove_meta(SUSPEND_META)
                emulator.set_process_input(bool(state.get("was_processing_input", false)))
        _suspended.clear()
