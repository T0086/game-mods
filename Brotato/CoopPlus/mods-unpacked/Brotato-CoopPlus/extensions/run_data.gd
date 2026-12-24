extends "res://singletons/run_data.gd"

const BO_SETTINGS = preload("res://mods-unpacked/Brotato-CoopPlus/global/bo_settings.gd")

var _send_it_busy = false


func send_it_get_owned(selected: ItemParentData, sender: int):
        if selected == null or sender < 0 or sender >= get_player_count():
                return null
        var inventory = get_player_weapons_ref(sender) if selected is WeaponData else get_player_items_ref(sender)
        if selected in inventory:
                return selected
        for owned in inventory:
                if selected is WeaponData and owned is WeaponData and ItemService.is_same_weapon(owned, selected):
                        return owned
                if selected is ItemData and owned is ItemData and ItemService.is_same_item(owned, selected):
                        return owned
        return null


func send_it_make_locator(selected: ItemParentData, sender: int) -> Dictionary:
        var owned = send_it_get_owned(selected, sender)
        if owned == null:
                return {}
        var is_weapon = owned is WeaponData
        var inventory = get_player_weapons_ref(sender) if is_weapon else get_player_items_ref(sender)
        return {
                "kind": "weapon" if is_weapon else "item",
                "index": inventory.find(owned),
                "my_id": str(owned.my_id),
                "my_id_hash": int(owned.my_id_hash),
                "tier": int(owned.tier),
                "is_cursed": bool(owned.is_cursed),
                "curse_factor": float(owned.curse_factor),
                "weapon_id_hash": int(owned.weapon_id_hash) if is_weapon else 0
        }


func send_it_resolve_locator(locator: Dictionary, sender: int):
        if sender < 0 or sender >= get_player_count() or typeof(locator) != TYPE_DICTIONARY:
                return null
        var is_weapon = str(locator.get("kind", "")) == "weapon"
        var inventory = get_player_weapons_ref(sender) if is_weapon else get_player_items_ref(sender)
        var index = int(locator.get("index", -1))
        if index >= 0 and index < inventory.size() and _send_it_matches_locator(inventory[index], locator, is_weapon):
                return inventory[index]
        for owned in inventory:
                if _send_it_matches_locator(owned, locator, is_weapon):
                        return owned
        return null


func _send_it_matches_locator(owned, locator: Dictionary, is_weapon: bool) -> bool:
        if owned == null or (is_weapon and not (owned is WeaponData)) or (not is_weapon and not (owned is ItemData)):
                return false
        var wanted_hash = int(locator.get("my_id_hash", 0))
        var wanted_id = str(locator.get("my_id", ""))
        if wanted_hash != 0 and int(owned.my_id_hash) != wanted_hash:
                return false
        if wanted_id != "" and str(owned.my_id) != wanted_id:
                return false
        if is_weapon:
                if int(locator.get("tier", int(owned.tier))) != int(owned.tier):
                        return false
                if int(locator.get("weapon_id_hash", int(owned.weapon_id_hash))) != int(owned.weapon_id_hash):
                        return false
                if bool(locator.get("is_cursed", bool(owned.is_cursed))) != bool(owned.is_cursed):
                        return false
        return wanted_hash != 0 or wanted_id != ""


func send_it_reason(selected: ItemParentData, sender: int, recipient: int) -> String:
        # Blocks *initiating* a gift. The popup's button state, the sender's
        # pre-check and the Host's request-time re-validation all route through
        # here, so one gate covers the whole request path.
        #
        # Deliberately NOT used by send_it_transfer_locator(): that is the apply
        # path every peer runs for the Host's broadcast commit, and a peer that
        # refused it would silently fall out of sync with the room. Use
        # send_it_apply_reason() there instead -- see its comment.
        if not BO_SETTINGS.gate(self, "ENABLE_ITEM_GIFT"):
                return "SEND_IT_DISABLED"
        return send_it_apply_reason(selected, sender, recipient)


# ---------------------------------------------------------------------------
# Receiving a weapon with a full weapon row (v0.4.6).
#
# Vanilla does NOT require a free slot to acquire a weapon: BaseShop.buy_weapon()
# merges instead of appending when the row is full and the player already owns a
# copy that upgrades, so the row never grows past the cap. Its shop card states the
# same rule in ui/menus/shop/shop_items_container.gd `_can_weapon_be_bought()`:
#
#     if player_has_weapon and not weapon_slot_available
#        and weapon_data.upgrades_into != null
#        and weapon_data.upgrades_into.tier <= max_weapon_tier:
#         return true
#
# ONE existing copy is enough -- the merge consumes the incoming weapon plus that
# copy. Two copies are only required to press the Combine button by hand, which is
# what RunData.can_combine() gates; using that as the admission rule here would
# make the feature narrower than vanilla.
#
# The gift and shop-offer paths decide admission themselves, so the rule is
# mirrored here rather than read off the shop UI -- which may not even exist on a
# peer that is applying the Host's commit.
# ---------------------------------------------------------------------------

# Would receiving this weapon merge it into an existing copy instead of taking a
# free slot? Mirrors the shop-card rule, tier cap included.
func send_it_would_merge_on_receive(weapon_data: WeaponData, recipient: int) -> bool:
        if weapon_data == null or recipient < 0 or recipient >= get_player_count():
                return false
        if weapon_data.upgrades_into == null:
                return false
        # The cap applies to the *upgraded* weapon, not to the incoming one.
        if weapon_data.upgrades_into.tier > get_player_effect(Keys.max_weapon_tier_hash, recipient):
                return false
        for weapon in get_player_weapons_ref(recipient):
                if weapon is WeaponData and weapon.my_id == weapon_data.my_id:
                        return true
        return false


# Can the recipient end up with this weapon at all: a free slot, or a merge?
func send_it_can_receive_weapon(weapon_data: WeaponData, recipient: int) -> bool:
        return has_weapon_slot_available(weapon_data, recipient) or send_it_would_merge_on_receive(weapon_data, recipient)


# Structural validity of a gift, with no feature gates. Used on the commit/apply
# path, which must stay identical on every peer: the Host has already authorised
# the transfer, so a peer's own setting must never be able to reject it.
func send_it_apply_reason(selected: ItemParentData, sender: int, recipient: int) -> String:
        if not is_coop_run or get_player_count() < 2 or wave_in_progress:
                return "SEND_IT_SHOP_ONLY"
        if _send_it_busy:
                return "SEND_IT_IN_PROGRESS"
        if sender < 0 or recipient < 0 or sender >= get_player_count() or recipient >= get_player_count() or sender == recipient:
                return "SEND_IT_INVALID_PLAYER"
        if not (selected is WeaponData or selected is ItemData) or selected.get_category() == Category.CHARACTER:
                return "SEND_IT_CANNOT_TRADE"
        var owned = send_it_get_owned(selected, sender)
        if owned == null:
                return "SEND_IT_NOT_OWNED"
        if owned is WeaponData:
                if get_player_effect_bool(Keys.lock_current_weapons_hash, sender) or get_player_effect_bool(Keys.lock_current_weapons_hash, recipient):
                        return "SEND_IT_WEAPONS_LOCKED"
                if not send_it_can_receive_weapon(owned, recipient):
                        return "SEND_IT_NO_WEAPON_SLOT"
        elif get_remaining_max_nb_item(owned, recipient) <= 0:
                return "SEND_IT_ITEM_LIMIT"
        return ""


func send_it_reason_for_locator(locator: Dictionary, sender: int, recipient: int) -> String:
        var owned = send_it_resolve_locator(locator, sender)
        if owned == null:
                return "SEND_IT_NOT_OWNED"
        return send_it_reason(owned, sender, recipient)


# ---------------------------------------------------------------------------
# Shop-offer transfer (v0.3.6): send an *unpurchased* shop offer to a teammate
# who pays for it. This is a different operation from transferring an owned
# item, so it gets its own locator kind and its own validation path.
#
# The contract deliberately mirrors vanilla's parameterised purchase entry
# point `BaseShop.on_shop_item_bought(shop_item, player_index)`: everything the
# purchase does (charge currency, add to inventory, refresh containers) is
# already keyed by `player_index`. "Recipient pays" is therefore a matter of
# running the identical purchase with the recipient's index, on the Host.
# ---------------------------------------------------------------------------

# A shop offer is identified by its slot in the owner's shop row.
#
# Item identity alone is NOT sufficient: `ItemParentData.my_id` names the item
# *type* (it hashes to `my_id_hash`, the canonical item hash), so two copies of
# the same item in one row would be indistinguishable. Vanilla itself keys shop
# offers by visual slot (see `lock_shop_item_visually(i)`), and
# `_shop_items[player][slot]` maps 1:1 onto the visible card, so the slot is the
# stable identity. The item fingerprint rides along only to detect a slot that
# changed underneath us between request and commit (e.g. a reroll).
func send_it_make_shop_offer_locator(item: ItemParentData, owner_player: int) -> Dictionary:
        if item == null or owner_player < 0 or owner_player >= get_player_count():
                return {}
        var shop = _send_it_find_shop()
        if shop == null:
                return {}
        var slot_index = _send_it_find_offer_slot(shop, owner_player, item)
        if slot_index < 0:
                return {}
        return {
                "kind": "shop_offer",
                "owner": owner_player,
                "slot_index": slot_index,
                "my_id_hash": int(item.my_id_hash),
                "is_weapon": bool(item is WeaponData),
                "weapon_id_hash": int(item.weapon_id_hash) if item is WeaponData else 0
        }


func _send_it_find_offer_slot(shop, owner_player: int, item: ItemParentData) -> int:
        if not ("_shop_items" in shop):
                return -1
        var lists = shop._shop_items
        if typeof(lists) != TYPE_ARRAY or owner_player >= lists.size():
                return -1
        var row = lists[owner_player]
        if typeof(row) != TYPE_ARRAY:
                return -1
        for index in range(row.size()):
                var pair = row[index]
                if typeof(pair) != TYPE_ARRAY or pair.empty() or pair[0] == null:
                        continue
                if pair[0] == item:
                        return index
        # Fall back to a fingerprint match when the node was rebuilt (the visual
        # card and the row entry can be recreated on a state sync).
        for index in range(row.size()):
                var pair = row[index]
                if typeof(pair) != TYPE_ARRAY or pair.empty() or pair[0] == null:
                        continue
                if _send_it_same_offer_item(pair[0], item):
                        return index
        return -1


func _send_it_same_offer_item(candidate, item: ItemParentData) -> bool:
        if candidate == null or item == null:
                return false
        if int(candidate.my_id_hash) != int(item.my_id_hash):
                return false
        if bool(candidate is WeaponData) != bool(item is WeaponData):
                return false
        if item is WeaponData:
                return int(candidate.weapon_id_hash) == int(item.weapon_id_hash)
        return true


func send_it_resolve_shop_offer_locator(locator: Dictionary, owner_player: int) -> ShopItem:
        if owner_player < 0 or owner_player >= get_player_count() or typeof(locator) != TYPE_DICTIONARY:
                return null
        if str(locator.get("kind", "")) != "shop_offer":
                return null
        var shop = _send_it_find_shop()
        if shop == null or not shop.has_method("_get_shop_items_container"):
                return null
        var container = shop._get_shop_items_container(owner_player)
        if container == null:
                return null
        var visual_items = container._shop_items if "_shop_items" in container else []
        if typeof(visual_items) != TYPE_ARRAY:
                return null
        var slot = int(locator.get("slot_index", -1))
        if slot < 0 or slot >= visual_items.size():
                return null
        var visual = visual_items[slot]
        if not _send_it_is_live_shop_offer(visual):
                return null
        # Guard against a reroll having swapped a different item into this slot
        # while the invite was in flight; then the gift would deliver the wrong
        # item and charge the recipient for it.
        if not _send_it_shop_offer_matches(visual.item_data, locator):
                return null
        return visual


func _send_it_is_live_shop_offer(visual) -> bool:
        if visual == null or not is_instance_valid(visual) or visual.is_queued_for_deletion():
                return false
        if not bool(visual.get("active")):
                return false
        return visual.get("item_data") != null


func _send_it_shop_offer_matches(candidate, locator) -> bool:
        if candidate == null or locator == null:
                return false
        var wanted_hash = int(locator.get("my_id_hash", 0))
        if wanted_hash == 0 or int(candidate.my_id_hash) != wanted_hash:
                return false
        if bool(locator.get("is_weapon", false)):
                if not (candidate is WeaponData):
                        return false
                var wanted_weapon_hash = int(locator.get("weapon_id_hash", 0))
                if wanted_weapon_hash != 0 and int(candidate.weapon_id_hash) != wanted_weapon_hash:
                        return false
        elif candidate is WeaponData:
                return false
        return true


# Validation for a shop-offer gift. Runs on both sides: the sender pre-checks so
# the button can be disabled with a reason, and the Host re-checks because it is
# the only authority that may commit. `payer` is always the recipient here.
#
# The feature gate lives in this wrapper only. The Host calls this at *request*
# time; commit/apply uses send_it_shop_offer_apply_reason() so the gate can never
# veto a transfer the Host itself already authorised.
func send_it_shop_offer_reason(locator: Dictionary, owner_player: int, recipient: int) -> String:
        if not BO_SETTINGS.gate(self, "ENABLE_SHOP_OFFER"):
                return "SEND_IT_DISABLED"
        return send_it_shop_offer_apply_reason(locator, owner_player, recipient)


# Structural validity of a shop offer, with no feature gates. See
# send_it_apply_reason() for why the apply path must stay peer-independent.
func send_it_shop_offer_apply_reason(locator: Dictionary, owner_player: int, recipient: int) -> String:
        if not is_coop_run or get_player_count() < 2 or wave_in_progress:
                return "SEND_IT_SHOP_ONLY"
        if _send_it_busy:
                return "SEND_IT_IN_PROGRESS"
        if owner_player < 0 or recipient < 0 or owner_player >= get_player_count() or recipient >= get_player_count() or owner_player == recipient:
                return "SEND_IT_INVALID_PLAYER"
        var shop_item = send_it_resolve_shop_offer_locator(locator, owner_player)
        if shop_item == null:
                return "SEND_IT_OFFER_GONE"
        var item_data = shop_item.item_data
        if not (item_data is WeaponData or item_data is ItemData) or item_data.get_category() == Category.CHARACTER:
                return "SEND_IT_CANNOT_TRADE"
        # The recipient pays, so the recipient's purse is what has to cover the
        # price. Quote the price at the recipient's index: vanilla's get_value()
        # applies per-player modifiers such as hp_shop and coupons.
        var price = send_it_shop_offer_price(shop_item, recipient)
        if get_player_currency(recipient) < price:
                return "SEND_IT_RECIPIENT_NO_GOLD"
        if item_data is WeaponData:
                if get_player_effect_bool(Keys.lock_current_weapons_hash, recipient):
                        return "SEND_IT_WEAPONS_LOCKED"
                if not send_it_can_receive_weapon(item_data, recipient):
                        return "SEND_IT_NO_WEAPON_SLOT"
        elif get_remaining_max_nb_item(item_data, recipient) <= 0:
                return "SEND_IT_ITEM_LIMIT"
        return ""


# Price the offer as the recipient would see it. Vanilla's ShopItem.value is
# computed for the shop's owner, so it must not be reused as the recipient's
# price: per-player price modifiers would otherwise be charged to the wrong
# player (or the wrong amount).
func send_it_shop_offer_price(shop_item, payer: int) -> int:
        if shop_item == null or payer < 0 or payer >= get_player_count():
                return 0
        var item_data = shop_item.item_data
        if item_data == null:
                return 0
        var wave_value = int(shop_item.wave_value)
        var price = int(ItemService.get_value(wave_value, item_data.value, payer, true, item_data is WeaponData, item_data.my_id_hash))
        if get_player_effect_bool(Keys.hp_shop_hash, payer):
                price = int(ceil(price / 20.0))
        return price


# Display identity of a shop offer, for notices and dialogs that must name the
# item. Only the *translation key* rides on the wire, never a translated string:
# vanilla's ItemParentData.get_name_text() is `tr(name)` (plus a weapon's tier
# suffix), so shipping the raw key lets each peer render the name in its own
# language. A pre-translated string would show the Host's language to everyone in
# a mixed-language room.
func send_it_offer_identity(shop_item) -> Dictionary:
        if shop_item == null:
                return {}
        var item_data = shop_item.item_data
        if item_data == null:
                return {}
        return {
                "name": str(item_data.name),
                "is_weapon": bool(item_data is WeaponData),
                "tier": int(item_data.tier)
        }


# Rebuild vanilla's display text from an identity shipped with an offer notice.
# Mirrors ItemParentData.get_name_text() so the text matches the inventory card
# exactly: tr(name), with a weapon's tier number appended.
func send_it_offer_text(name_key: String, is_weapon: bool, tier: int) -> String:
        if name_key == "":
                return ""
        var text = tr(name_key)
        if not is_weapon:
                return text
        var tier_number = ItemService.get_tier_number(tier)
        return text + (" " + tier_number if tier_number != "" else "")


# Commit a shop-offer gift. Only ever called on the Host. `recipient` is both
# the new owner and the player who is charged, which is exactly the semantics of
# vanilla's parameterised purchase.
func send_it_commit_shop_offer(locator: Dictionary, owner_player: int, recipient: int) -> bool:
        # Commit path: gate-free validation, since the Host has already authorised
        # this offer and the commit must not be vetoed by a local setting.
        if send_it_shop_offer_apply_reason(locator, owner_player, recipient) != "":
                return false
        var shop_item = send_it_resolve_shop_offer_locator(locator, owner_player)
        if shop_item == null:
                return false
        var shop = _send_it_find_shop()
        if shop == null or not shop.has_method("on_shop_item_bought"):
                return false
        _send_it_busy = true
        var ok = _send_it_run_shop_purchase(shop, shop_item, owner_player, recipient)
        _send_it_busy = false
        return ok


# Drive vanilla's purchase with the recipient as the paying player.
#
# Vanilla's `on_shop_item_bought(shop_item, player_index)` performs the charge and
# the inventory insertion itself, but it charges `shop_item.value` — a price
# quoted for the *shop owner*. The recipient may have different price modifiers
# (hp_shop, coupons), so the value is temporarily rewritten to the recipient's
# price for the duration of the call and restored afterwards.
#
# The offer must be removed from the *sender's* shop row, because that is where
# it was displayed. Vanilla erases from `_shop_items[player_index]`, so with the
# recipient passed in, the sender's row entry is moved across first; otherwise the
# sender would keep a live copy and could gift the same offer repeatedly. The
# sender's visual card is deactivated separately, since the row list and the
# visible cards are distinct bookkeeping.
func _send_it_run_shop_purchase(shop, shop_item, owner_player: int, recipient: int) -> bool:
        var price = send_it_shop_offer_price(shop_item, recipient)
        if RunData.get_player_currency(recipient) < price:
                return false
        # Move the row entry first: vanilla erases from `_shop_items[recipient]`,
        # so without the move the sender would keep a live, re-giftable copy. The
        # move is validated before anything is spent, so there is no rollback path
        # to get wrong.
        if not _send_it_move_shop_offer_to_player(shop, shop_item, owner_player, recipient):
                return false
        var original_value = int(shop_item.value)
        shop_item.value = price
        # Vanilla charges the recipient, inserts the item, and refreshes stats.
        shop.on_shop_item_bought(shop_item, recipient)
        shop_item.value = original_value
        # Hide the sender's card; the row list and the visible cards are distinct
        # bookkeeping, and vanilla only touched the recipient's row.
        if shop_item.has_method("deactivate"):
                shop_item.deactivate()
        _send_it_notify_shop_rows_changed(shop, owner_player, recipient)
        return true


# Ask the owning shop to rebuild both affected rows from its authoritative row
# lists, so the sender's shop no longer advertises the sold offer.
func _send_it_notify_shop_rows_changed(shop, owner_player: int, recipient: int) -> void:
        if shop == null or not shop.has_method("_get_shop_items_container"):
                return
        for player_index in [owner_player, recipient]:
                if player_index < 0 or player_index >= get_player_count():
                        continue
                var container = shop._get_shop_items_container(player_index)
                if container == null:
                        continue
                if container.has_method("update_buttons_color"):
                        container.update_buttons_color()
                if shop.has_method("set_reroll_button_price"):
                        shop.set_reroll_button_price(player_index)
        if shop.has_method("_update_stats"):
                shop._update_stats()


func _send_it_move_shop_offer_to_player(shop, shop_item, from_player: int, to_player: int) -> bool:
        if not ("_shop_items" in shop):
                return false
        var lists = shop._shop_items
        if typeof(lists) != TYPE_ARRAY or from_player >= lists.size() or to_player >= lists.size():
                return false
        var source = lists[from_player]
        var target = lists[to_player]
        if typeof(source) != TYPE_ARRAY or typeof(target) != TYPE_ARRAY:
                return false
        # Match the row entry holding the resolved offer by object identity first
        # (row entry and card share the same ItemParentData instance) and by
        # fingerprint as a fallback. Slot position is not used because the row may
        # have been compacted since the card was built.
        for index in range(source.size()):
                var pair = source[index]
                if typeof(pair) != TYPE_ARRAY or pair.empty() or pair[0] == null:
                        continue
                if pair[0] == shop_item.item_data or _send_it_same_offer_item(pair[0], shop_item.item_data):
                        target.append(pair)
                        source.remove(index)
                        return true
        return false


# Locate the live shop node. Vanilla registers no group for it, so detection is
# duck-typed on the shop's own container accessor and walked from the current
# scene. This mirrors the check BrotatoOnline itself uses, so both mods agree on
# which node is "the shop".
func _send_it_find_shop():
        var tree = get_tree()
        if tree == null or tree.current_scene == null:
                return null
        return _send_it_find_shop_recursive(tree.current_scene)


func _send_it_find_shop_recursive(node):
        if node == null or not is_instance_valid(node) or node.is_queued_for_deletion():
                return null
        if node.has_method("_get_shop_items_container") and node.has_method("on_shop_item_bought"):
                return node
        for child in node.get_children():
                var found = _send_it_find_shop_recursive(child)
                if found != null:
                        return found
        return null


func send_it_transfer_locator(locator: Dictionary, sender: int, recipient: int) -> bool:
        var owned = send_it_resolve_locator(locator, sender)
        # Apply path: use the gate-free validator. This runs on every peer for the
        # Host's broadcast commit, so a local feature setting must not veto it.
        if owned == null or send_it_apply_reason(owned, sender, recipient) != "":
                return false
        # A full weapon row does not block the gift: vanilla merges the incoming
        # weapon with an upgradeable copy instead of appending (see
        # send_it_would_merge_on_receive). BaseShop.buy_weapon() does that for a
        # purchase, but this path writes `players_data` directly and so bypasses it --
        # without the merge below the recipient would end up one weapon over the cap.
        var merges = owned is WeaponData and not has_weapon_slot_available(owned, recipient)
        _send_it_busy = true
        if owned is WeaponData:
                players_data[sender].weapons.erase(owned)
                after_weapon_removed(owned, sender)
                if merges:
                        _send_it_merge_weapon_into_recipient(owned, recipient)
                else:
                        players_data[recipient].weapons.append(owned)
        else:
                players_data[sender].items.erase(owned)
                _update_item_caches(owned, sender)
                unapply_item_effects(owned, sender)
                players_data[recipient].items.append(owned)
        if merges:
                # The merge consumed `owned` and handed the recipient the upgraded
                # weapon instead. add_weapon() / after_weapon_removed() already did
                # the cache, effect and set bookkeeping for both players, so the
                # generic tail below must not run: it assumes `owned` itself now
                # lives in the recipient's pack, and would register the consumed
                # weapon with the recipient and apply its effects a second time.
                for player_index in [sender, recipient]:
                        update_sets(player_index)
                        update_item_related_effects(player_index)
                        Utils.reset_stat_cache(player_index)
                        LinkedStats.reset_player(player_index)
                _send_it_busy = false
                return true
        _update_item_caches(owned, recipient)
        Utils.reset_stat_cache(recipient)
        # A ProjectileEffect that reached us without its weapon_stats must be repaired
        # before it is replayed here: apply() below duplicates that template straight
        # into the recipient's live effect array.
        _bo_repair_projectile_effects(owned)
        for effect in owned.effects:
                if effect is SwapMaxMinStatEffect:
                        continue
                if effect is ProjectileEffect:
                        if effect.weapon_stats == null:
                                # Nothing to repair it from either. Skipping is the safe
                                # failure: the item itself still reaches the recipient.
                                continue
                        _bo_heal_projectile_state(effect.key_hash, recipient)
                if effect is ConsumableDamageEffect:
                        effect.apply(recipient, owned)
                else:
                        effect.apply(recipient)
        for player_index in [sender, recipient]:
                if owned is WeaponData:
                        update_sets(player_index)
                else:
                        _send_it_rebuild_appearances(player_index)
                update_item_related_effects(player_index)
                Utils.reset_stat_cache(player_index)
                LinkedStats.reset_player(player_index)
        _send_it_busy = false
        return true


# Merge a gifted weapon into an upgradeable copy the recipient already owns,
# reproducing the data-level effect of BaseShop._combine_weapon().
#
# That function is not reusable here: it drives the shop's gear containers and
# removes the incoming weapon from the *recipient's* gear list, but a gifted weapon
# has not been added there yet (it arrives straight from the sender's pack). What has
# to be reproduced is the net result -- consume the existing copy plus the incoming
# weapon, grant `upgrades_into`, and carry the tracked value and the cursed state.
func _send_it_merge_weapon_into_recipient(incoming: WeaponData, recipient: int) -> void:
        var existing = null
        for weapon in get_player_weapons_ref(recipient):
                if weapon is WeaponData and weapon.my_id == incoming.my_id:
                        existing = weapon
                        break
        if existing == null or incoming.upgrades_into == null:
                # Unreachable when send_it_would_merge_on_receive() gated this, but
                # appending is the safe failure: a validation gap must not destroy the
                # player's weapon. (That is also why this is not an assert.)
                players_data[recipient].weapons.append(incoming)
                return
        var tracked = int(incoming.tracked_value) + int(existing.tracked_value)
        var cursed = bool(incoming.is_cursed) or bool(existing.is_cursed)
        # Vanilla takes the highest curse factor across both weapons and their
        # effects, so the upgraded weapon is at least as cursed as what went in.
        var curse_factor = 0.0
        for source in [incoming, existing]:
                if not bool(source.is_cursed):
                        continue
                curse_factor = max(curse_factor, float(source.curse_factor))
                for effect in source.effects:
                        curse_factor = max(curse_factor, float(effect.curse_factor))
        players_data[recipient].weapons.erase(existing)
        after_weapon_removed(existing, recipient)
        var weapon_to_upgrade_into = incoming.upgrades_into
        if cursed:
                for dlc_id in enabled_dlcs:
                        var dlc_data = ProgressData.get_dlc_data(dlc_id)
                        if dlc_data and dlc_data.has_method("curse_item"):
                                weapon_to_upgrade_into = dlc_data.curse_item(weapon_to_upgrade_into, recipient, false, curse_factor)
        var merged = add_weapon(weapon_to_upgrade_into, recipient)
        if merged != null:
                merged.tracked_value = tracked


func _send_it_rebuild_appearances(player_index: int) -> void:
        var appearances = players_data[player_index].appearances
        appearances.clear()
        var seen = {}
        for item in get_player_items_ref(player_index):
                if seen.has(item.my_id_hash):
                        continue
                seen[item.my_id_hash] = true
                for appearance in item.item_appearances:
                        if appearance == null or (ProgressData.settings.no_item_appearance and not appearance.is_character_appearance):
                                continue
                        var display = true
                        if appearance.position != 0:
                                for existing in appearances:
                                        if existing.position == appearance.position:
                                                if appearance.display_priority >= existing.display_priority:
                                                        appearances.erase(existing)
                                                else:
                                                        display = false
                                                break
                        if display:
                                appearances.append(appearance)
        appearances.sort_custom(Sorter, "sort_depth_ascending")


# Brotato's material-recovery counter is global RunData state rather than part of
# PlayerRunData. BrotatoOnline's regular economy snapshots only carry each
# player's spendable materials (RunData.get_player_currency(), which vanilla
# names "gold" internally), so mirror every authoritative counter mutation via
# CoopPlusService.
func set_bonus_gold(value: int) -> void:
        .set_bonus_gold(value)
        _better_online_notify_material_recovery_changed()


func add_bonus_gold(value: int, check_conversions: bool = true) -> void:
        .add_bonus_gold(value, check_conversions)
        _better_online_notify_material_recovery_changed()


func remove_bonus_gold(value: int) -> void:
        .remove_bonus_gold(value)
        _better_online_notify_material_recovery_changed()


func _better_online_notify_material_recovery_changed() -> void:
        var tree = get_tree()
        if tree == null or tree.root == null:
                return
        var service = tree.root.get_node_or_null("CoopPlusService")
        if service != null and service.has_method("notify_material_recovery_changed"):
                service.notify_material_recovery_changed()


# --- ProjectileEffect hardening (the gift crash) --------------------------------------
#
# ProjectileEffect.unapply() merges the removed copy back out of the player's live
# scaling stats with a division by (existing_proj_count - value). Gifting the LAST copy
# of the bearded baby makes that divisor zero, and Godot raises it as an error
# ("Division By Zero in operator '/'"): the abort abandons _merge_scaling_stats midway,
# so it implicitly returns null and the sender's effect slot is left holding
# scaling_stats == null. That null then survives the scan in WeaponStats.serialize()
# (which writes "scaling_stats": scaling_stats unconditionally) and crashes the OTHER
# peer in WeaponStats.deserialize_and_merge() -> Utils.convert_to_hash_array(null), on
# input_array.size().
#
# The same [count, WeaponStats, auto_target_enemy, cooldown] layout backs alien_eyes, so
# both keys are covered by the guards below. Empty [] is the safe state: every consumer
# iterates it and just produces nothing, while null is the crash state everywhere.
#
# The count reaching zero is also the correct outcome -- there is nothing left to
# subtract -- so the override applies that directly instead of letting vanilla divide.


func unapply_item_effects(item_data: ItemParentData, player_index: int) -> void:
        Utils.reset_stat_cache(player_index)
        for effect in item_data.effects:
                if effect is ProjectileEffect and _bo_absorb_projectile_unapply(effect, player_index):
                        continue
                effect.unapply(player_index)
        ChallengeService.check_stat_challenges(player_index)


# Returns true when this effect needs no vanilla work (already absorbed or absent).
func _bo_absorb_projectile_unapply(effect: ProjectileEffect, player_index: int) -> bool:
        if player_index < 0:
                return true
        var effects = get_player_effects(player_index)
        if not effects.has(effect.key_hash):
                # Vanilla indexes the key straight away; its assert is stripped in
                # release builds, so a missing key would be an "Invalid get index".
                return true
        var live = effects[effect.key_hash]
        if not live is Array or live.empty():
                return true
        if live.size() > 1:
                _bo_heal_weapon_stats(live[1])
        if int(live[0]) - int(effect.value) <= 0:
                # The last copy leaves nothing behind, so existing_proj_count - value is
                # 0 (negative only on a double unapply) -- exactly the division vanilla
                # cannot survive. Writing the count is all that is left to do, and with 0
                # the death handler's `for i in projectiles_on_death[0]` never runs.
                live[0] = 0
                return true
        return false


# Repair a ProjectileEffect delivered without its weapon_stats template, and neutralise
# a null scaling_stats inside one. Both are needed before the effect is replayed or
# serialised: apply() duplicates weapon_stats straight into the live effect array, and
# get_args() reads weapon_stats.scaling_stats for the item tooltip.
func _bo_repair_projectile_effects(item_data: ItemParentData) -> void:
        var has_projectile = false
        for effect in item_data.effects:
                if effect is ProjectileEffect:
                        has_projectile = true
                        break
        if not has_projectile:
                return
        var prototype = _bo_projectile_prototype(item_data)
        for effect in item_data.effects:
                if not effect is ProjectileEffect:
                        continue
                if effect.weapon_stats == null and prototype != null:
                        # A fresh copy: the global prototype must never be aliased into a
                        # live run's effect array.
                        effect.weapon_stats = prototype.duplicate()
                _bo_heal_weapon_stats(effect.weapon_stats)


# The registry holds one shared prototype per item; get_element_safe returns it by
# reference, which is why callers only ever read from it.
func _bo_projectile_prototype(item_data: ItemParentData) -> WeaponStats:
        if item_data == null or item_data.my_id == "":
                return null
        var registry_item = ItemService.get_element_safe(ItemService.items, item_data.my_id)
        if registry_item == null:
                return null
        for prototype_effect in registry_item.effects:
                if prototype_effect is ProjectileEffect and prototype_effect.weapon_stats != null:
                        return prototype_effect.weapon_stats
        return null


# The player's live effect slot for a projectiles_on_death / alien_eyes key.
func _bo_heal_projectile_state(key_hash: int, player_index: int) -> void:
        if player_index < 0:
                return
        var effects = get_player_effects(player_index)
        if not effects.has(key_hash):
                return
        var live = effects[key_hash]
        if not live is Array or live.size() < 2:
                return
        _bo_heal_weapon_stats(live[1])


func _bo_heal_weapon_stats(weapon_stats) -> void:
        if weapon_stats == null or not weapon_stats is WeaponStats:
                return
        if weapon_stats.scaling_stats == null:
                weapon_stats.scaling_stats = []
