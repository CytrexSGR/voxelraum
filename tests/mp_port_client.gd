class_name MpPortClient
extends RefCounted
## In-process client of the seat port (docs/plan-mp-stage1.md 3.6), for tests of 1.8, 1.9, 1.11 and 1.13: a
## WebSocketPeer polled from `process_frame`. Every awaitable gives up after `timeout_frames` frames and then answers
## `{"type": "timeout"}` (no hang, no wall clock). Frames without an `id` are pushed (events, subscribed obs).

var peer := WebSocketPeer.new()
var timeout_frames := 1200
var _next_id := 1
var _replies: Dictionary = {}       # id -> Dictionary
var _pushed: Array[Dictionary] = []
var _all: Array[Dictionary] = []    # every frame, in arrival order
var _tree: SceneTree


func _init() -> void:
	_tree = Engine.get_main_loop() as SceneTree
	peer.outbound_buffer_size = 262144
	peer.inbound_buffer_size = 524288
	peer.max_queued_packets = 512


func connect_to(port: int) -> Error:
	return peer.connect_to_url("ws://127.0.0.1:%d" % port)


## Waits until the socket is open (or closed/timeout); true when open.
func wait_open() -> bool:
	for i in timeout_frames:
		poll()
		var st := peer.get_ready_state()
		if st == WebSocketPeer.STATE_OPEN:
			return true
		if st == WebSocketPeer.STATE_CLOSED:
			return false
		await _tree.process_frame
	return false


func hello(token: String) -> Dictionary:
	if not await wait_open():
		return {"type": "closed", "code": peer.get_close_code()}
	return await request("hello", {"v": 1, "token": token, "client": "mp_port_client"})


func request(op: String, fields := {}) -> Dictionary:
	var id := send(op, fields)
	return await reply_to(id)


## Sends a request without waiting; returns its id.
func send(op: String, fields := {}) -> int:
	var id := _next_id
	_next_id += 1
	var d := fields.duplicate()
	d["op"] = op
	d["id"] = id
	peer.send_text(JSON.stringify(d))
	return id


func send_raw_text(text: String) -> void:
	peer.send_text(text)


func send_raw_bytes(bytes: PackedByteArray) -> void:
	peer.put_packet(bytes)


func reply_to(id: int) -> Dictionary:
	for i in timeout_frames:
		poll()
		if _replies.has(id):
			var r := _replies[id] as Dictionary
			_replies.erase(id)
			return r
		if peer.get_ready_state() == WebSocketPeer.STATE_CLOSED:
			return {"type": "closed", "code": peer.get_close_code(), "reason": peer.get_close_reason()}
		await _tree.process_frame
	return {"type": "timeout"}


## Frames without an id (events, subscribed observations), oldest first; the list is a copy.
func pushed() -> Array[Dictionary]:
	return _pushed.duplicate()


func clear_pushed() -> void:
	_pushed.clear()


## Drops stored replies (a test that sent raw frames with ids of its own).
func forget_replies() -> void:
	_replies.clear()


func all_frames() -> Array[Dictionary]:
	return _all.duplicate()


## Reads what arrived. The awaits call it from `process_frame`; a test may call it too.
func poll() -> void:
	peer.poll()
	while peer.get_available_packet_count() > 0:
		var text := peer.get_packet().get_string_from_utf8()
		var v: Variant = JSON.parse_string(text)
		if typeof(v) != TYPE_DICTIONARY:
			continue
		var d := v as Dictionary
		_all.append(d)
		if d.has("id"):
			_replies[int(d["id"] as float)] = d
		else:
			_pushed.append(d)


func is_open() -> bool:
	peer.poll()
	return peer.get_ready_state() == WebSocketPeer.STATE_OPEN


## Waits until the peer is closed; returns the close code (-1 when it never closed).
func wait_closed() -> int:
	for i in timeout_frames:
		poll()
		if peer.get_ready_state() == WebSocketPeer.STATE_CLOSED:
			return peer.get_close_code()
		await _tree.process_frame
	return -1


func close() -> void:
	peer.close(1000, "bye")
	peer.poll()
