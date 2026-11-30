class_name Wallet
extends RefCounted
## Credits PER PLAYER (network peer: 1 = solo / host). The host owns every wallet; each
## client gets its own amount (PlayerController._net_credits) for its HUD and shop menu.
##
##   Wallet.get_credits(peer)     Wallet.add(peer, amount)     Wallet.set_credits(peer, v)
##   Wallet.mine()                this machine's player's credits (host / solo / client)
## A new player starts with starting_credits (set by PlayerController).
## When a played character dies, its credits drop as a MONEY item (PlayerController).

static var starting_credits := 4000.0
static var _by_peer := {}                    # host / solo: peer -> credits
static var _mine := 0.0                      # client: our credits, sent by the host
## The node that sends a client its credits (the PlayerController, same path everywhere).
static var net_node: Node = null


static func get_credits(peer: int) -> float:
	if not _by_peer.has(peer):
		_by_peer[peer] = starting_credits
	return _by_peer[peer]


static func set_credits(peer: int, value: float) -> void:
	_by_peer[peer] = maxf(value, 0.0)
	_send(peer)


static func add(peer: int, amount: float) -> void:
	set_credits(peer, get_credits(peer) + amount)


## This machine's player's credits.
static func mine() -> float:
	if _is_client():
		return _mine
	return get_credits(_local_peer())


# --- Bank: credits kept safe (never dropped at death), one account per player ---------

static var _bank_by_peer := {}               # host / solo: peer -> credits in the bank
static var _mine_bank := 0.0                 # client: ours, sent by the bank


static func get_bank(peer: int) -> float:
	return _bank_by_peer.get(peer, 0.0)


static func set_bank(peer: int, value: float) -> void:
	_bank_by_peer[peer] = maxf(value, 0.0)


## This machine's player's bank account.
static func mine_bank() -> float:
	return _mine_bank if _is_client() else get_bank(_local_peer())


static func receive_bank(value: float) -> void:
	_mine_bank = value


## Wallet -> bank (amount > 0) or bank -> wallet (amount < 0), never more than is there
## (INF / -INF: everything). Returns what was moved.
static func transfer(peer: int, amount: float) -> float:
	if amount > 0.0:
		amount = minf(amount, get_credits(peer))
	else:
		amount = -minf(-amount, get_bank(peer))
	if amount == 0.0:
		return 0.0
	set_bank(peer, get_bank(peer) + amount)
	set_credits(peer, get_credits(peer) - amount)   # (sends the wallet to that client)
	return amount


## Client: our amount, from the host.
static func receive(value: float) -> void:
	_mine = value


## Host: a client's new amount goes to that client (and only to it).
static func _send(peer: int) -> void:
	if net_node == null or not is_instance_valid(net_node) or peer == _local_peer():
		return
	var mp := net_node.multiplayer
	if not mp.has_multiplayer_peer() or mp.multiplayer_peer is OfflineMultiplayerPeer \
			or not mp.is_server() or not (peer in mp.get_peers()):
		return
	net_node._net_credits.rpc_id(peer, _by_peer[peer])


static func _local_peer() -> int:
	return net_node.multiplayer.get_unique_id() if net_node != null and is_instance_valid(net_node) else 1


static func _is_client() -> bool:
	if net_node == null or not is_instance_valid(net_node):
		return false
	var mp := net_node.multiplayer
	return mp.has_multiplayer_peer() and not (mp.multiplayer_peer is OfflineMultiplayerPeer) \
			and not mp.is_server()
