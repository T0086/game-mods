extends Node

const BO_SETTINGS = preload("res://mods-unpacked/Brotato-CoopPlus/global/bo_settings.gd")

signal transfer_committed(sender, recipient, locator)
signal transfer_rejected(sender, recipient, reason)
# Shop-offer gift flow (v0.3.6). Emitted on the recipient's client when an offer
# invite arrives, and on every peer when the offer resolves.
signal shop_offer_invited(invite)
signal shop_offer_resolved(sender, recipient, success, reason)
# Emitted on the initiator's client the moment a request is on its way to the
# Host. The initiator is the only player who knows an offer was dispatched but
# has nothing to look at yet, so this is what closes the "sent" gap. Carries the
# same item identity as shop_offer_committed so the notice can name the item.
signal shop_offer_sent(sender, recipient, item_name, is_weapon, tier)
# Emitted on every peer once a shop offer has actually been paid for and
# delivered -- the shop-offer counterpart of transfer_committed, and the hook the
# room-wide notice hangs off. Carries the item's translation *key* plus the parts
# a peer needs to rebuild vanilla's display text locally (see
# RunData.send_it_offer_text), so a mixed-language room names the item in each
# player's own language rather than shipping the Host's translated string.
signal shop_offer_committed(sender, recipient, item_name, is_weapon, tier)

const MOD_ID = "Brotato-CoopPlus"
const API_GROUP = "brotato_online_api"
# The upstream mod this one extends; used to walk to its nodes (see
# _get_menu_sync_manager).
const BASE_MOD_ID = "six666-BrotatoOnline"
const MENU_SYNC_NODE_NAME = "BrotatoOnlineMenuSyncManager"
const ROUTE_REQUEST = "inventory_transfer_request_v1"
const ROUTE_COMMIT = "inventory_transfer_commit_v1"
const ROUTE_RESULT = "inventory_transfer_result_v1"
const ROUTE_MATERIAL_RECOVERY = "material_recovery_state_v1"
# Three-phase shop-offer gift: sender asks the Host, the Host asks the recipient
# to confirm, the recipient answers, and the Host commits and broadcasts.
const ROUTE_OFFER_REQUEST = "shop_offer_request_v1"
const ROUTE_OFFER_INVITE = "shop_offer_invite_v1"
const ROUTE_OFFER_RESPONSE = "shop_offer_response_v1"
const ROUTE_OFFER_RESULT = "shop_offer_result_v1"
const SEEN_LIMIT = 512
# How long the recipient has to answer an invite. On expiry the Host resolves the
# offer as timed out so a silent or older peer can never wedge the sender's UI.
const OFFER_TIMEOUT_SECONDS = 20.0

var _api = null
var _request_sequence = 0
var _processed_requests = {}
var _applied_transactions = {}
var _pending_requests = {}
var _material_recovery_revision = 0
var _last_applied_material_recovery_revision = -1
var _last_applied_material_recovery_wave = -1
var _applying_material_recovery_state = false
# tx_id -> {sender, recipient, owner, locator, expires_at}. Host-side only.
var _pending_offers = {}


func _ready() -> void:
        call_deferred("_connect_api")


# Expire unanswered offer invites. A recipient that never replies — an older
# build without this protocol, a peer that closed the dialog, or a dropped
# client — must not leave the sender waiting forever.
func _process(_delta: float) -> void:
        if _pending_offers.empty():
                return
        var now = OS.get_ticks_msec()
        var expired = []
        for tx_id in _pending_offers.keys():
                var offer = _pending_offers[tx_id]
                if now >= int(offer.get("expires_at", 0)):
                        expired.append(tx_id)
        for tx_id in expired:
                var offer = _pending_offers[tx_id]
                _pending_offers.erase(tx_id)
                _debug("offer: expired tx=%s" % tx_id)
                _broadcast_offer_result(int(offer.get("sender", -1)), int(offer.get("recipient", -1)), tx_id, false, "SEND_IT_OFFER_TIMEOUT")


func _connect_api() -> void:
        if _is_live(_api):
                return
        var tree = get_tree()
        if tree == null:
                return
        for node in tree.get_nodes_in_group(API_GROUP):
                _api = node
                if node.has_signal("mod_message_received") and not node.is_connected("mod_message_received", self, "_on_mod_message_received"):
                        node.connect("mod_message_received", self, "_on_mod_message_received")
                return


func get_api():
        _connect_api()
        return _api


func owns_player(player_index: int) -> bool:
        _connect_api()
        return _is_live(_api) and _api.has_method("owns_player") and bool(_api.owns_player(player_index))


func is_available() -> bool:
        _connect_api()
        return _is_live(_api) and _api.has_method("is_online") and bool(_api.is_online()) and _api.has_method("get_phase") and str(_api.get_phase()) == "shop"


func request_transfer(item: ItemParentData, sender: int, recipient: int) -> bool:
        _connect_api()
        _debug("request: sender=%d recipient=%d item=%s online=%s phase=%s owns_sender=%s" % [sender, recipient, str(item.my_id) if item != null else "null", str(_is_live(_api) and _api.has_method("is_online") and bool(_api.is_online())), str(_api.get_phase()) if _is_live(_api) and _api.has_method("get_phase") else "?", str(owns_player(sender))])
        if not is_available():
                _debug("request: rejected SEND_IT_NOT_ONLINE")
                emit_signal("transfer_rejected", sender, recipient, "SEND_IT_NOT_ONLINE")
                return false
        if not owns_player(sender):
                _debug("request: rejected SEND_IT_NOT_OWNER (local ownership check)")
                emit_signal("transfer_rejected", sender, recipient, "SEND_IT_NOT_OWNER")
                return false
        var reason = RunData.send_it_reason(item, sender, recipient)
        if reason != "":
                _debug("request: rejected by local RunData.send_it_reason -> %s" % reason)
                emit_signal("transfer_rejected", sender, recipient, reason)
                return false
        var locator = RunData.send_it_make_locator(item, sender)
        if locator.empty():
                _debug("request: rejected SEND_IT_NOT_OWNED (empty locator)")
                emit_signal("transfer_rejected", sender, recipient, "SEND_IT_NOT_OWNED")
                return false
        _request_sequence += 1
        var tx_id = str(OS.get_unix_time()) + ":" + str(OS.get_ticks_usec()) + ":" + str(get_instance_id()) + ":" + str(_request_sequence)
        var payload = {"tx_id": tx_id, "sender": sender, "recipient": recipient, "locator": locator}
        _pending_requests[tx_id] = payload.duplicate(true)
        var sent = bool(_api.send_to_host(MOD_ID, ROUTE_REQUEST, payload, {"reliable": true, "scope": "menu"}))
        _debug("request: send_to_host(%s) -> %s tx=%s" % [ROUTE_REQUEST, str(sent), tx_id])
        if not sent:
                _pending_requests.erase(tx_id)
                emit_signal("transfer_rejected", sender, recipient, "SEND_IT_NETWORK_ERROR")
                return false
        return true


func _debug(msg: String) -> void:
        if BO_SETTINGS.gate(self, "VERBOSE_LOG"):
                print("[CoopPlus-SendIt] " + msg)


func _on_mod_message_received(mod_id: String, route: String, payload: Dictionary, meta: Dictionary) -> void:
        if mod_id != MOD_ID:
                return
        if route == ROUTE_REQUEST or route == ROUTE_COMMIT or route == ROUTE_RESULT:
                _debug("recv: route=%s from_player=%s from_role=%s tx=%s sender=%s recipient=%s success=%s reason=%s" % [route, str(meta.get("from_player_index", "?")), str(meta.get("from_role", "?")), str(payload.get("tx_id", "?")), str(payload.get("sender", "?")), str(payload.get("recipient", "?")), str(payload.get("success", "-")), str(payload.get("reason", "-"))])
        if route == ROUTE_REQUEST:
                _handle_host_request(payload, meta)
        elif route == ROUTE_COMMIT:
                _handle_commit(payload)
        elif route == ROUTE_RESULT:
                _handle_result(payload)
        elif route == ROUTE_MATERIAL_RECOVERY:
                _handle_material_recovery_state(payload, meta)
        elif route == ROUTE_OFFER_REQUEST:
                _handle_offer_request(payload, meta)
        elif route == ROUTE_OFFER_INVITE:
                _handle_offer_invite(payload, meta)
        elif route == ROUTE_OFFER_RESPONSE:
                _handle_offer_response(payload, meta)
        elif route == ROUTE_OFFER_RESULT:
                _handle_offer_result(payload)


# ---------------------------------------------------------------------------
# Shop-offer gift (v0.3.6)
#
# Phase 1  sender  --offer_request-->  Host      (validate the offer locally)
# Phase 2  Host    --offer_invite--->  recipient (recipient confirms + pays)
# Phase 3  recip.  --offer_response->  Host      (accept / decline)
# Phase 4  Host    --offer_result--->  everyone  (commit or reject)
#
# Trust model: every phase is validated by the Host against its own live shop
# state. Peer identity comes from the API's meta, which maps the *transport-
# observed* sender to from_player_index/from_role; there is no from_steam_id.
# Invites are accepted only from a Host-role relay, and answers only from the
# invited index, so a third peer can neither invite in the Host's stead nor
# answer on the recipient's behalf.
# ---------------------------------------------------------------------------

func request_shop_offer(shop_item, sender: int, recipient: int) -> bool:
        _connect_api()
        if not is_available():
                emit_signal("shop_offer_resolved", sender, recipient, false, "SEND_IT_NOT_ONLINE")
                return false
        if not owns_player(sender):
                emit_signal("shop_offer_resolved", sender, recipient, false, "SEND_IT_NOT_OWNER")
                return false
        var locator = RunData.send_it_make_shop_offer_locator(shop_item.item_data, sender)
        if locator.empty():
                emit_signal("shop_offer_resolved", sender, recipient, false, "SEND_IT_OFFER_GONE")
                return false
        var reason = RunData.send_it_shop_offer_reason(locator, sender, recipient)
        if reason != "":
                emit_signal("shop_offer_resolved", sender, recipient, false, reason)
                return false
        _request_sequence += 1
        var tx_id = str(OS.get_unix_time()) + ":" + str(OS.get_ticks_usec()) + ":" + str(get_instance_id()) + ":" + str(_request_sequence)
        var payload = {"tx_id": tx_id, "sender": sender, "recipient": recipient, "owner": sender, "locator": locator}
        _pending_requests[tx_id] = payload.duplicate(true)
        var sent = bool(_api.send_to_host(MOD_ID, ROUTE_OFFER_REQUEST, payload, {"reliable": true, "scope": "menu"}))
        if not sent:
                _pending_requests.erase(tx_id)
                emit_signal("shop_offer_resolved", sender, recipient, false, "SEND_IT_NETWORK_ERROR")
                return false
        _debug("offer: requested tx=%s sender=%d recipient=%d" % [tx_id, sender, recipient])
        # Dispatched; the initiator now has nothing to look at until the
        # recipient answers, so tell its own UI an offer is in flight.
        var identity = RunData.send_it_offer_identity(shop_item)
        emit_signal("shop_offer_sent", sender, recipient,
                str(identity.get("name", "")),
                bool(identity.get("is_weapon", false)),
                int(identity.get("tier", 0)))
        return true


func _handle_offer_request(payload: Dictionary, meta: Dictionary) -> void:
        if not _is_host():
                return
        var tx_id = str(payload.get("tx_id", ""))
        if tx_id == "" or _processed_requests.has(tx_id) or _pending_offers.has(tx_id):
                return
        _processed_requests[tx_id] = true
        _trim_seen(_processed_requests)
        var sender = int(payload.get("sender", -1))
        var recipient = int(payload.get("recipient", -1))
        var locator = payload.get("locator", {})
        if typeof(locator) != TYPE_DICTIONARY:
                _broadcast_offer_result(sender, recipient, tx_id, false, "SEND_IT_OFFER_GONE")
                return
        # The offer belongs to the sender's own shop row; `owner` is pinned to the
        # requester rather than trusted from the payload.
        var reason = _validate_request_source(sender, meta)
        if reason == "":
                reason = RunData.send_it_shop_offer_reason(locator, sender, recipient)
        if reason != "":
                _debug("offer: request rejected -> %s" % reason)
                _broadcast_offer_result(sender, recipient, tx_id, false, reason)
                return
        var identity = RunData.send_it_offer_identity(RunData.send_it_resolve_shop_offer_locator(locator, sender))
        var invite = {
                "tx_id": tx_id, "sender": sender, "recipient": recipient, "owner": sender,
                "locator": locator.duplicate(true),
                "identity": identity,
                "price": int(RunData.send_it_shop_offer_price(RunData.send_it_resolve_shop_offer_locator(locator, sender), recipient)),
                "timeout": OFFER_TIMEOUT_SECONDS
        }
        _pending_offers[tx_id] = invite.duplicate(true)
        _pending_offers[tx_id]["expires_at"] = OS.get_ticks_msec() + int(OFFER_TIMEOUT_SECONDS * 1000.0)
        if not bool(_api.send_to_player(recipient, MOD_ID, ROUTE_OFFER_INVITE, invite, {"reliable": true, "scope": "menu"})):
                _pending_offers.erase(tx_id)
                _broadcast_offer_result(sender, recipient, tx_id, false, "SEND_IT_NETWORK_ERROR")
                return
        _debug("offer: invite sent tx=%s to=%d" % [tx_id, recipient])


func _handle_offer_invite(payload: Dictionary, meta: Dictionary) -> void:
        var recipient = int(payload.get("recipient", -1))
        # Only the invitee may act on the invite.
        if not owns_player(recipient):
                return
        # Only the Host may invite; a peer claiming to invite is ignored. The
        # transport sender of a genuine invite is the Host itself -- the payload's
        # `sender` field is not who delivered this packet. meta.from_role is
        # mapped by the API from the network-observed sender identity, which a
        # peer cannot forge, so it is the only trustworthy "did the Host relay
        # this" signal. Host self-delivery resolves from_role to "host" too, so
        # the check is safe to run unconditionally (and a spoofed peer-to-peer
        # invite can no longer reach a host-local recipient either).
        if str(meta.get("from_role", "")) != "host":
                return
        _debug("offer: invite received tx=%s from=%d" % [str(payload.get("tx_id", "")), int(payload.get("sender", -1))])
        emit_signal("shop_offer_invited", payload.duplicate(true))


# The invitee answers here. Only the invitee's client runs this, so the Host can
# authenticate the answer by the transport-observed sender identity.
func respond_shop_offer(tx_id: String, accepted: bool) -> void:
        _connect_api()
        if not _is_live(_api):
                return
        var payload = {"tx_id": tx_id, "accepted": accepted}
        _api.send_to_host(MOD_ID, ROUTE_OFFER_RESPONSE, payload, {"reliable": true, "scope": "menu"})
        _debug("offer: responded tx=%s accepted=%s" % [tx_id, str(accepted)])


func _handle_offer_response(payload: Dictionary, meta: Dictionary) -> void:
        if not _is_host():
                return
        var tx_id = str(payload.get("tx_id", ""))
        if not _pending_offers.has(tx_id):
                return
        var offer = _pending_offers[tx_id]
        var recipient = int(offer.get("recipient", -1))
        if not _offer_response_is_authentic(recipient, meta):
                _debug("offer: response rejected (from_player=%s from_role=%s expected=%d)" % [str(meta.get("from_player_index", "?")), str(meta.get("from_role", "?")), recipient])
                return
        _pending_offers.erase(tx_id)
        if not bool(payload.get("accepted", false)):
                _broadcast_offer_result(int(offer.get("sender", -1)), recipient, tx_id, false, "SEND_IT_OFFER_DECLINED")
                return
        var sender = int(offer.get("sender", -1))
        var locator = offer.get("locator", {})
        # Re-validate at commit time: the recipient's purse, weapon slots and the
        # offer itself may all have changed while the dialog was open.
        var reason = RunData.send_it_shop_offer_reason(locator, sender, recipient)
        if reason != "":
                _broadcast_offer_result(sender, recipient, tx_id, false, reason)
                return
        if not RunData.send_it_commit_shop_offer(locator, sender, recipient):
                _broadcast_offer_result(sender, recipient, tx_id, false, "SEND_IT_REJECTED")
                return
        _debug("offer: committed tx=%s sender=%d recipient=%d" % [tx_id, sender, recipient])
        # The item is in the recipient's inventory on every peer by the time this
        # result lands, so the success result doubles as the commit notice.
        _broadcast_offer_result(sender, recipient, tx_id, true, "SEND_IT_SUCCESS", offer.get("identity", {}))
        _force_brotato_online_resync(sender, recipient)


func _broadcast_offer_result(sender: int, recipient: int, tx_id: String, success: bool, reason: String, identity: Dictionary = {}) -> void:
        if not _is_live(_api) or not _api.has_method("broadcast"):
                return
        _pending_requests.erase(tx_id)
        _api.broadcast(MOD_ID, ROUTE_OFFER_RESULT, {
                "tx_id": tx_id, "sender": sender, "recipient": recipient,
                "success": success, "reason": reason,
                "identity": identity.duplicate(true)
        }, {"reliable": true, "scope": "menu"})


func _handle_offer_result(payload: Dictionary) -> void:
        var tx_id = str(payload.get("tx_id", ""))
        var sender = int(payload.get("sender", -1))
        var recipient = int(payload.get("recipient", -1))
        var success = bool(payload.get("success", false))
        _pending_requests.erase(tx_id)
        _debug("offer: result tx=%s success=%s reason=%s" % [tx_id, str(success), str(payload.get("reason", ""))])
        emit_signal("shop_offer_resolved", sender, recipient, success, str(payload.get("reason", "")))
        # Room-wide "P1 bought X for P2" notice. This runs on every peer for the
        # same authoritative broadcast, so each client announces only what it
        # itself applied -- the notice can never claim a delivery that did not
        # happen locally. Identity comes from the Host; a peer only renders it.
        if success:
                var identity = payload.get("identity", {})
                if typeof(identity) == TYPE_DICTIONARY:
                        emit_signal("shop_offer_committed", sender, recipient,
                                str(identity.get("name", "")),
                                bool(identity.get("is_weapon", false)),
                                int(identity.get("tier", 0)))


func _is_host() -> bool:
        _connect_api()
        return _is_live(_api) and _api.has_method("is_host") and bool(_api.is_host())


# A response is authentic when it comes from the invited player.
#
# Host-local players are delivered locally, and a self-delivered packet resolves
# `from_player_index` to the Host's *first* local slot, which need not be the
# invited one in local co-op. So local responders are accepted if the invited
# slot is among the Host's own local slots. For remote responders the network
# layer's observed sender must map exactly to the invited slot, which also blocks
# a third peer from answering on the recipient's behalf.
func _offer_response_is_authentic(recipient: int, meta: Dictionary) -> bool:
        if recipient < 0:
                return false
        if owns_player(recipient):
                return true
        return int(meta.get("from_player_index", -1)) == recipient


func _handle_host_request(payload: Dictionary, meta: Dictionary) -> void:
        if not _is_live(_api) or not _api.has_method("is_host") or not bool(_api.is_host()):
                _debug("host_request: dropped (not host)")
                return
        var tx_id = str(payload.get("tx_id", ""))
        if tx_id == "" or _processed_requests.has(tx_id):
                return
        _processed_requests[tx_id] = true
        _trim_seen(_processed_requests)
        var sender = int(payload.get("sender", -1))
        var recipient = int(payload.get("recipient", -1))
        var locator = payload.get("locator", {})
        var reason = _validate_request_source(sender, meta)
        _debug("host_request: validate_source(sender=%d, meta_player=%s, meta_role=%s) -> %s" % [sender, str(meta.get("from_player_index", "?")), str(meta.get("from_role", "?")), reason if reason != "" else "OK"])
        if reason == "":
                reason = RunData.send_it_reason_for_locator(locator, sender, recipient)
                _debug("host_request: validate_locator -> %s" % (reason if reason != "" else "OK"))
        if reason != "":
                _send_result(sender, recipient, tx_id, false, reason)
                return
        var commit = {"tx_id": tx_id, "sender": sender, "recipient": recipient, "locator": locator.duplicate(true)}
        # broadcast() delivers to Host-local listeners synchronously before it
        # relays the same reliable commit to remote peers. The Host therefore
        # remains the first and authoritative mutator without a second local call.
        if not bool(_api.broadcast(MOD_ID, ROUTE_COMMIT, commit, {"reliable": true, "scope": "menu"})):
                _debug("host_request: broadcast failed")
                _send_result(sender, recipient, tx_id, false, "SEND_IT_NETWORK_ERROR")
                return
        if not _applied_transactions.has(tx_id):
                _debug("host_request: commit not applied locally -> SEND_IT_REJECTED")
                _send_result(sender, recipient, tx_id, false, "SEND_IT_REJECTED")
                return
        _debug("host_request: committed tx=%s" % tx_id)
        _send_result(sender, recipient, tx_id, true, "SEND_IT_SUCCESS")
        _force_brotato_online_resync(sender, recipient)


func _validate_request_source(sender: int, meta: Dictionary) -> String:
        if sender < 0 or sender >= RunData.get_player_count():
                return "SEND_IT_INVALID_PLAYER"
        # Host-local players may author requests for their own slots directly.
        if owns_player(sender):
                return ""
        # Remote claim. meta.from_player_index is mapped by the API from the
        # transport-observed sender identity, which a client cannot forge, so a
        # peer may only author requests for a slot it actually controls.
        if int(meta.get("from_player_index", -1)) == sender:
                return ""
        return "SEND_IT_NOT_OWNER"


func _handle_commit(payload: Dictionary) -> void:
        var tx_id = str(payload.get("tx_id", ""))
        if tx_id == "" or _applied_transactions.has(tx_id):
                return
        if _commit_transaction(payload):
                _pending_requests.erase(tx_id)


func _commit_transaction(payload: Dictionary) -> bool:
        var tx_id = str(payload.get("tx_id", ""))
        if tx_id == "":
                return false
        if _applied_transactions.has(tx_id):
                return true
        var sender = int(payload.get("sender", -1))
        var recipient = int(payload.get("recipient", -1))
        var locator = payload.get("locator", {})
        if typeof(locator) != TYPE_DICTIONARY or not RunData.send_it_transfer_locator(locator, sender, recipient):
                _debug("commit: FAILED to apply locally tx=%s sender=%d recipient=%d" % [tx_id, sender, recipient])
                return false
        _debug("commit: applied locally tx=%s sender=%d recipient=%d" % [tx_id, sender, recipient])
        _applied_transactions[tx_id] = true
        _trim_seen(_applied_transactions)
        emit_signal("transfer_committed", sender, recipient, locator)
        return true


func _send_result(sender: int, recipient: int, tx_id: String, success: bool, reason: String) -> void:
        if not _is_live(_api) or sender < 0:
                return
        _api.send_to_player(sender, MOD_ID, ROUTE_RESULT, {
                "tx_id": tx_id, "sender": sender, "recipient": recipient,
                "success": success, "reason": reason
        }, {"reliable": true, "scope": "menu"})


func _handle_result(payload: Dictionary) -> void:
        var tx_id = str(payload.get("tx_id", ""))
        var sender = int(payload.get("sender", -1))
        var recipient = int(payload.get("recipient", -1))
        _pending_requests.erase(tx_id)
        if not bool(payload.get("success", false)):
                emit_signal("transfer_rejected", sender, recipient, str(payload.get("reason", "SEND_IT_REJECTED")))




func notify_material_recovery_changed() -> void:
        if _applying_material_recovery_state:
                return
        # Send and receive share this one switch on purpose. A peer that published
        # while ignoring the Host's packets (or vice versa) would hold a different
        # recovery count than the rest of the room, and nothing else resyncs that
        # counter -- so a half-on state must be impossible.
        if not BO_SETTINGS.gate(self, "ENABLE_MATERIAL_RECOVERY_SYNC"):
                return
        _connect_api()
        if not _is_live(_api) or not _api.has_method("is_online") or not bool(_api.is_online()):
                return
        # Client pickups are local visuals. Only the Host may author and publish
        # the shared end-of-wave recovery pool.
        if not _api.has_method("is_host") or not bool(_api.is_host()):
                return
        _material_recovery_revision += 1
        var payload = {
                "wave": int(RunData.current_wave),
                "revision": _material_recovery_revision,
                "bonus_gold": int(RunData.bonus_gold),
                "total_bonus_gold": int(RunData.total_bonus_gold)
        }
        _api.broadcast(MOD_ID, ROUTE_MATERIAL_RECOVERY, payload, {"reliable": true, "scope": "battle"})


func _handle_material_recovery_state(payload: Dictionary, meta: Dictionary) -> void:
        # Same switch as the send side; see notify_material_recovery_changed().
        if not BO_SETTINGS.gate(self, "ENABLE_MATERIAL_RECOVERY_SYNC"):
                return
        _connect_api()
        if not _is_live(_api) or not _api.has_method("is_online") or not bool(_api.is_online()):
                return
        # Host-local delivery is the authoritative mutation that caused this
        # packet; never apply the packet back into Host RunData.
        if _api.has_method("is_host") and bool(_api.is_host()):
                return
        if str(meta.get("from_role", "")) != "host":
                return
        var wave = int(payload.get("wave", -1))
        var revision = int(payload.get("revision", -1))
        if wave < 0 or revision < 0 or wave != int(RunData.current_wave):
                return
        if wave < _last_applied_material_recovery_wave:
                return
        if wave == _last_applied_material_recovery_wave and revision <= _last_applied_material_recovery_revision:
                return
        _last_applied_material_recovery_wave = wave
        _last_applied_material_recovery_revision = revision
        _applying_material_recovery_state = true
        # Use vanilla setters for bonus_gold's normal UI signal, while assigning
        # total_bonus_gold because vanilla exposes no setter for that accumulator.
        RunData.set_bonus_gold(max(0, int(payload.get("bonus_gold", 0))))
        RunData.total_bonus_gold = max(0, int(payload.get("total_bonus_gold", RunData.total_bonus_gold)))
        _applying_material_recovery_state = false


# Locate the base mod's menu sync manager.
#
# It is NOT a child of /root. ModLoader mounts each mod's main under
# /root/ModLoader, and the base mod's mod_main then add_child()s its managers
# under *itself*, so the real path is
# /root/ModLoader/six666-BrotatoOnline/BrotatoOnlineMenuSyncManager. The base mod
# resolves it through a sibling of its own API node (see brotato_online_api.gd's
# _get_menu_sync_manager), which is also how the rest of this mod finds it.
#
# A direct /root lookup returns null, and because the caller guards every call
# with has_method() the whole resync degraded to a silent no-op: after a shop
# offer (or a gift) committed, the Host never pushed authoritative shop state, so
# a client kept whatever its local RunData already had -- the sold item stayed in
# the sender's shop row and never appeared in the recipient's inventory until some
# unrelated sync happened to correct it. This is the "客机更新不及时" defect.
func _get_menu_sync_manager():
        _connect_api()
        if _is_live(_api):
                var parent = _api.get_parent()
                if _is_live(parent):
                        var sibling = parent.get_node_or_null(MENU_SYNC_NODE_NAME)
                        if _is_live(sibling):
                                return sibling
        # Fallbacks: the explicit ModLoader path, then the legacy /root guess, so a
        # future ModLoader that mounts mods directly under /root keeps working.
        var tree = get_tree()
        if tree == null or tree.root == null:
                return null
        var loader = tree.root.get_node_or_null("ModLoader")
        if _is_live(loader):
                var mod_main = loader.get_node_or_null(BASE_MOD_ID)
                if _is_live(mod_main):
                        var manager = mod_main.get_node_or_null(MENU_SYNC_NODE_NAME)
                        if _is_live(manager):
                                return manager
        return tree.root.get_node_or_null(MENU_SYNC_NODE_NAME)


func _force_brotato_online_resync(sender: int, recipient: int) -> void:
        if not _is_live(_api) or not _api.has_method("is_host") or not bool(_api.is_host()):
                return
        var manager = _get_menu_sync_manager()
        if not _is_live(manager):
                _debug("resync: menu sync manager not found; clients keep stale shop state")
                return
        if manager.has_method("_mark_host_shop_run_data_dirty"):
                manager._mark_host_shop_run_data_dirty(sender)
                manager._mark_host_shop_run_data_dirty(recipient)
        if manager.has_method("_build_all_shop_player_states") and manager.has_method("_queue_local_run_page_action"):
                var states = manager._build_all_shop_player_states(true)
                manager._queue_local_run_page_action({
                        "msg_type": "run_page_action_sync", "action_type": "shop_state", "screen": "shop",
                        "host_states_after": states, "host_shop_states_after": states
                })
                _debug("resync: queued %d shop player state(s) for sender=%d recipient=%d" % [states.size(), sender, recipient])


func _trim_seen(values: Dictionary) -> void:
        if values.size() <= SEEN_LIMIT:
                return
        var keys = values.keys()
        for index in range(values.size() - SEEN_LIMIT):
                values.erase(keys[index])


func _is_live(value) -> bool:
        return value != null and typeof(value) == TYPE_OBJECT and is_instance_valid(value) and not value.is_queued_for_deletion()
