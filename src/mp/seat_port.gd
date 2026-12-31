class_name SeatPort
extends Node
## The seat port (Main child "SeatPort", docs/plan-mp-stage1.md 3.6): a WebSocket server through which an agent outside
## the game process reaches its seat. Off by default; on with the user arg `--seatport` (or `--seatport-lan`) or
## `Tuning.mp_seatport_enabled`. Binds 127.0.0.1 unless LAN is asked for; the token of `SeatTokens` is the only guard.
## It never touches the scene tree except through `Commands` (MP3) and `Observer` (MP9). PROCESS_MODE_ALWAYS: it
## answers while the tree is paused (observe works, commands get `paused` from `Commands`).

signal seat_connected(seat: PlayerSession)
## reason: "bye" | "closed" | "replaced" | "auth" | "error"
signal seat_disconnected(seat_id: String, reason: String)

const MAX_CONNS := 16
const MAX_PENDING_WAITS := 4
const HELLO_TIMEOUT_MS := 10000
const CLOSE_GRACE_MS := 3000
const PAUSED_WAIT_CAP_MS := 60000
const BURST_FACTOR := 2.0
## A connection that keeps flooding after the cap is cut off.
const MAX_STRIKES := 100
const OUT_BUFFER := 262144
const IN_BUFFER := 524288
## Event kinds the port pushes on its own when no wait_for is pending.
const PUSH_KINDS: Array[String] = ["under_fire", "hull_low", "disabled", "stuck", "parked", "intent_done", "intent_failed", "heard", "duel", "base_hit"]

var main: Main
var tokens: SeatTokens

var _server: TCPServer
var _port := 0
var _lan := false
var _conns: Array[Conn] = []
var _by_seat: Dictionary = {}     # seat id -> Conn
var _linger: Dictionary = {}      # seat id -> host tick at which a disconnected seat is removed
var _spoke: Dictionary = {}       # seat id -> host tick of its last words the others heard


class Conn extends RefCounted:
	var peer: WebSocketPeer
	var authed := false
	var dead := false           # close sent or the peer is gone; only waits for the peer to finish
	var closing: Array = []     # [code, text, reason]: close in the next frame, so the error frame arrives before it
	var seat_id := ""
	var born_ms := 0
	var dead_ms := 0
	var bucket := 0.0
	var bucket_ms := 0
	var strikes := 0
	var waits: Array[Dictionary] = []   # {id, kinds, since, deadline_tick, paused_ms}
	var sub_ticks := 0                  # 0 = no subscription
	var sub_next := 0


static func of(m: Main) -> SeatPort:
	return m.mp_node("SeatPort") as SeatPort


## {"enabled", "lan", "port", "tokens"} from the user args and the tuning.
static func args_config() -> Dictionary:
	var cfg := {"enabled": Tuning.g().mp_seatport_enabled, "lan": false, "port": Tuning.g().mp_seatport_port, "tokens": ""}
	for a in OS.get_cmdline_user_args():
		if a == "--seatport":
			cfg["enabled"] = true
		elif a == "--seatport-lan":
			cfg["enabled"] = true
			cfg["lan"] = true
		elif a.begins_with("--seatport-port=") and a.substr(16).is_valid_int():
			cfg["port"] = a.substr(16).to_int()
		elif a.begins_with("--seat-tokens="):
			cfg["tokens"] = a.substr(14)
	return cfg


func setup(m: Main) -> void:
	main = m
	process_mode = Node.PROCESS_MODE_ALWAYS
	var cmds := Commands.of(m)
	if cmds != null:
		cmds.register("say", {"level": "meta", "rate": "free",
			"summary": "Say something: kept as your thought; loud: the owner sees it and the other players hear it.",
			"args": {"text": {"type": "string", "required": true}, "loud": {"type": "bool", "required": false}}},
			Callable(), _x_say)
	var obs := Observer.of(m)
	if obs != null:
		obs.event_added.connect(_on_event_added)
	if Main.observer:
		return
	var cfg := args_config()
	if cfg["enabled"] as bool:
		start(cfg["port"] as int, cfg["lan"] as bool, cfg["tokens"] as String)


## Opens the listener. `bind_port` 0 = any free port (tests). Not while `Main.observer`. `tokens_path` "" = default file.
func start(bind_port: int, lan := false, tokens_path := "") -> Error:
	stop()
	if Main.observer:
		return ERR_UNAVAILABLE
	tokens = SeatTokens.load_file(tokens_path)
	if tokens.error != "":
		push_warning("seatport: %s" % tokens.error)
		return ERR_FILE_NOT_FOUND
	var srv := TCPServer.new()
	var err := srv.listen(bind_port, "*" if lan else "127.0.0.1")
	if err != OK:
		push_warning("seatport: cannot listen on port %d (error %d)" % [bind_port, err])
		return err
	_server = srv
	_port = srv.get_local_port()
	_lan = lan
	if lan:
		push_warning("seatport: LAN mode, listening on all interfaces, port %d; the token is the only guard." % _port)
	print("seatport: listening on %s:%d, tokens in %s" % ["0.0.0.0" if lan else "127.0.0.1", _port, tokens.global_path()])
	return OK


func stop() -> void:
	for c: Conn in _conns:
		c.peer.close(1001, "going away")
	_conns.clear()
	if main != null and is_instance_valid(main) and main.seats != null and is_instance_valid(main.seats):
		for id: String in _by_seat:
			var seat := main.seats.get_seat(id)
			if seat != null:
				seat.connected = false
	_by_seat.clear()
	_linger.clear()
	if _server != null:
		_server.stop()
	_server = null
	_port = 0


func _exit_tree() -> void:
	stop()


func listening() -> bool:
	return _server != null and _server.is_listening()


func port() -> int:
	return _port


func lan() -> bool:
	return _lan


## The token file in use (for logs and harnesses; the file is never sent anywhere).
func tokens_path() -> String:
	return tokens.global_path() if tokens != null else ""


func connected_seats() -> PackedStringArray:
	var out := PackedStringArray()
	for id: String in _by_seat:
		out.append(id)
	return out


## An `event` frame to a connected seat (1.9 uses it for `handover`).
func push_event(seat_id: String, ev: Dictionary) -> void:
	var c := _by_seat.get(seat_id) as Conn
	if c != null and not c.dead:
		_send(c, SeatPortCodec.encode("event", -1, {"event": Observer.json_safe(ev)}))


# --- budget (1.13 fills the body between the markers) ---
func handle_budget(seat: PlayerSession, fields: Dictionary) -> Dictionary:
	var wd := SeatWatchdog.of(main)
	if wd == null or Main.observer:
		return {"ok": true}
	return wd.on_budget(seat, fields)
# --- end budget ---


# --- main loop ---------------------------------------------------------------------------------

func _process(delta: float) -> void:
	if _server != null:
		while _server.is_connection_available():
			var stream := _server.take_connection()
			if _conns.size() >= MAX_CONNS:
				stream.disconnect_from_host()
				continue
			var c := Conn.new()
			c.peer = WebSocketPeer.new()
			c.peer.inbound_buffer_size = IN_BUFFER
			c.peer.outbound_buffer_size = OUT_BUFFER
			c.peer.max_queued_packets = 256
			c.born_ms = Time.get_ticks_msec()
			c.bucket = _burst()
			c.bucket_ms = c.born_ms
			if c.peer.accept_stream(stream) == OK:
				_conns.append(c)
	var now := Time.get_ticks_msec()
	for c: Conn in _conns.duplicate():
		c.peer.poll()
		var st := c.peer.get_ready_state()
		if c.dead:
			if st == WebSocketPeer.STATE_CLOSED or now - c.dead_ms > CLOSE_GRACE_MS:
				_conns.erase(c)
			continue
		if st == WebSocketPeer.STATE_CLOSED:
			_close(c, 0, "", "closed")
			continue
		if not c.closing.is_empty():
			_close(c, c.closing[0] as int, c.closing[1] as String, c.closing[2] as String)
			continue
		if st != WebSocketPeer.STATE_OPEN:
			if now - c.born_ms > HELLO_TIMEOUT_MS:
				_close(c, 1008, "no hello", "auth")
			continue
		if not c.authed and now - c.born_ms > HELLO_TIMEOUT_MS:
			_close(c, 1008, "no hello", "auth")
			continue
		var n := 0
		while not c.dead and c.closing.is_empty() and c.peer.get_available_packet_count() > 0 and n < 128:
			n += 1
			_on_packet(c, c.peer.get_packet(), c.peer.was_string_packet())
	_service_waits(delta)
	_service_subs()


func _physics_process(_delta: float) -> void:
	if _linger.is_empty():
		return
	var tick := main.host_tick()
	for id: String in _linger.keys():
		if tick >= (_linger[id] as int):
			_linger.erase(id)
			var seat := main.seats.get_seat(id)
			if seat != null and not seat.connected:
				main.seats.remove_seat(id)


func _burst() -> float:
	return Tuning.g().mp_port_msgs_per_s * BURST_FACTOR


## Ends a connection: sends the close frame (`code` 0 = the peer is already gone) and does the seat bookkeeping once.
func _close(c: Conn, code: int, text: String, reason: String) -> void:
	if c.dead:
		return
	c.dead = true
	c.dead_ms = Time.get_ticks_msec()
	if code != 0:
		c.peer.close(code, text)
	if not c.authed or c.seat_id == "":
		return
	if _by_seat.get(c.seat_id) == c:
		_by_seat.erase(c.seat_id)
		var seat := main.seats.get_seat(c.seat_id)
		if seat != null and reason != "replaced":
			seat.connected = false
			_linger[c.seat_id] = main.host_tick() + int(Tuning.g().mp_seat_linger_s * Engine.physics_ticks_per_second)
	seat_disconnected.emit(c.seat_id, reason)


## Sends nothing more to read: the close frame goes out in the next frame, after the error frame has been flushed
## (a peer that polls once sees both at once and some clients then drop the error).
func _close_later(c: Conn, code: int, text: String, reason: String) -> void:
	c.closing = [code, text, reason]


func _send(c: Conn, text: String) -> void:
	if not c.dead and c.peer.get_ready_state() == WebSocketPeer.STATE_OPEN:
		c.peer.send_text(text)


func _reply(c: Conn, type: String, id: int, fields := {}) -> void:
	_send(c, SeatPortCodec.encode(type, id, fields))


func _error(c: Conn, id: int, code: String, reason: String) -> void:
	_send(c, SeatPortCodec.encode_error(id, code, reason))


func _on_packet(c: Conn, pkt: PackedByteArray, is_text: bool) -> void:
	# Rate cap first: a flood costs one token compare, not a parse.
	var now := Time.get_ticks_msec()
	var rate := Tuning.g().mp_port_msgs_per_s
	c.bucket = minf(_burst(), c.bucket + float(now - c.bucket_ms) * 0.001 * rate)
	c.bucket_ms = now
	if pkt.size() > SeatPortCodec.MAX_FRAME_BYTES:
		_error(c, -1, "too_big", "Frame is larger than %d bytes." % SeatPortCodec.MAX_FRAME_BYTES)
		_close_later(c, 1009, "frame too big", "error")
		return
	if c.bucket < 1.0:
		c.strikes += 1
		var rid := -1
		if pkt.size() <= 512 and is_text:
			var p := SeatPortCodec.parse(pkt.get_string_from_utf8(), pkt.size())
			rid = p.get("id", -1) as int
		_error(c, rid, "rate_limited", "Too many messages; slow down.")
		if c.strikes >= MAX_STRIKES:
			_close_later(c, 1008, "flooding", "error")
		return
	c.bucket -= 1.0
	c.strikes = 0
	if not is_text:
		_error(c, -1, "bad_frame", "Frames must be text.")
		return
	var msg := SeatPortCodec.parse(pkt.get_string_from_utf8(), pkt.size())
	var id := msg.get("id", -1) as int
	if not (msg["ok"] as bool):
		_error(c, id, msg["code"] as String, msg["reason"] as String)
		if not c.authed:
			_close_later(c, 1008, "bad hello", "auth")
		return
	var op := msg["op"] as String
	var fields := msg["fields"] as Dictionary
	if not c.authed:
		if op != "hello":
			_error(c, id, "auth", "Say hello first.")
			_close_later(c, 1008, "no hello", "auth")
			return
		_hello(c, id, fields)
		return
	_dispatch(c, op, id, fields)


func _hello(c: Conn, id: int, fields: Dictionary) -> void:
	var entry := tokens.find(fields["token"] as String) if tokens != null else {}
	if entry.is_empty():
		_error(c, id, "auth", "Unknown token.")
		_close_later(c, 1008, "auth", "auth")
		return
	var sid := entry["seat"] as String
	var seat := main.seats.get_seat(sid)
	if seat == null:
		seat = main.seats.add_seat(sid, PlayerSession.Kind.BOT if entry["kind"] == "bot" else PlayerSession.Kind.AGENT,
			entry["name"] as String)
	if seat == null:
		_error(c, id, "internal", "No free seat.")
		_close_later(c, 1013, "no seat", "error")
		return
	var old := _by_seat.get(sid) as Conn
	if old != null:
		_close(old, 4000, "replaced", "replaced")
	seat.role = entry["role"] as String
	seat.connected = true
	_linger.erase(sid)
	c.authed = true
	c.seat_id = sid
	_by_seat[sid] = c
	var t := Tuning.g()
	_reply(c, "welcome", id, {"v": SeatPortCodec.PROTO, "proto": SeatPortCodec.PROTO, "seat": seat.to_dict(),
		"game": {"version": GameState.VERSION, "galaxy_seed": main.state.galaxy.seed},
		"limits": {"max_frame_bytes": SeatPortCodec.MAX_FRAME_BYTES, "msgs_per_s": t.mp_port_msgs_per_s,
			"burst": int(_burst()), "wait_for_max_s": int(SeatPortCodec.MAX_WAIT_S),
			"subscribe_max_hz": int(SeatPortCodec.MAX_SUB_HZ), "say_max_chars": SeatPortCodec.MAX_SAY}})
	seat_connected.emit(seat)


func _dispatch(c: Conn, op: String, id: int, f: Dictionary) -> void:
	var seat := main.seats.get_seat(c.seat_id)
	var obs := Observer.of(main)
	if seat == null or obs == null:
		_error(c, id, "internal", "The seat is gone.")
		return
	var closed := WorldGate.port_refusal(main, seat, op)
	if closed != "":
		if op == "say":
			_reply(c, "result", id, {"result": CmdResult.fail("not_allowed", closed).to_dict()})
		else:
			_error(c, id, "not_allowed", closed)
		return
	match op:
		"hello":
			_error(c, id, "bad_op", "Already said hello.")
		"observe":
			_reply(c, "obs", id, {"obs": obs.observe(seat.id)})
		"observe_dense":
			var dense := obs.observe_dense(seat.id)
			var data: Array = []
			for v in dense:
				data.append(snappedf(v, 0.001))
			_reply(c, "obs_dense", id, {"data": data})
		"command":
			var cmds := Commands.of(main)
			if cmds == null:
				_error(c, id, "internal", "No command layer.")
				return
			var cname := f["name"] as String
			# While paused Commands refuses every origin but "ui". Read-only queries (status, catalog) are answered anyway
			# (plan 3.6 paused_answers), so they go in as "ui": they change nothing and skip only gates and rate limits.
			var origin := "ui" if get_tree().paused and _is_query(cmds, cname) else "seat"
			var res := cmds.submit(seat.id, cname, f["args"] as Dictionary, origin)
			_reply(c, "result", id, {"result": Observer.json_safe(res.to_dict())})
		"wait_for":
			_start_wait(c, seat, id, f, obs)
		"map":
			_reply(c, "map", id, obs.map(seat.id))
		"catalog":
			_reply(c, "catalog", id, obs.catalog(seat.id))
		"missions":
			_reply(c, "missions", id, obs.missions(seat.id))
		"market":
			_reply(c, "market", id, obs.market(seat.id, f["station"] as String))
		"econ_station":
			_reply(c, "econ_station", id, {"data": obs.econ_station(seat.id, f["station"] as String)})
		"econ_base":
			_reply(c, "econ_base", id, {"data": obs.econ_base(seat.id, f["base"] as String)})
		"econ_prices":
			_reply(c, "econ_prices", id, {"data": obs.econ_known_prices(seat.id, f["item"] as String)})
		"econ_best_runs":
			_reply(c, "econ_best_runs", id, {"data": obs.econ_best_runs(seat.id)})
		"say":
			var r := say_for(seat, f["text"] as String, f["loud"] as bool)
			_reply(c, "result", id, {"result": Observer.json_safe(r.to_dict())})
		"subscribe":
			var hz := f["hz"] as float
			c.sub_ticks = 0 if hz <= 0.0 else maxi(1, roundi(float(Engine.physics_ticks_per_second) / hz))
			c.sub_next = main.host_tick() + c.sub_ticks
			_reply(c, "result", id, {"result": CmdResult.success({"hz": hz}).to_dict()})
		"budget":
			var b := handle_budget(seat, f)
			var ok := b.get("ok", false) as bool
			var rest := b.duplicate()
			rest.erase("ok")
			var br := CmdResult.success(rest) if ok else CmdResult.fail("refused", str(b.get("reason", "Budget refused.")))
			_reply(c, "result", id, {"result": Observer.json_safe(br.to_dict())})
		"ping":
			_reply(c, "pong", id, {"tick": main.host_tick()})
		"bye":
			_close(c, 1000, "bye", "bye")


func _is_query(cmds: Commands, cname: String) -> bool:
	for row in cmds.catalog():
		if row["name"] == cname:
			return row["level"] == "query"
	return false


# --- say ---------------------------------------------------------------------------------------

## Keeps `text` as the seat's thought (a `said` event for SeatLog and the inspector) and, when `loud`, shows it on the
## HUD and lets the other players hear it (a `heard` event: untrusted words of another player, short, not too often).
## Used by the op `say` (<= 500 chars) and the command `say` (Commands caps strings at 256).
func say_for(seat: PlayerSession, text: String, loud: bool) -> CmdResult:
	var obs := Observer.of(main)
	if obs == null:
		return CmdResult.fail("internal", "No observer.")
	var clean := Observer.clean(text, SeatPortCodec.MAX_SAY)
	var said := {"from": seat.id, "text": clean, "untrusted": true}
	if loud:
		said["loud"] = true
	obs.push_event(seat.id, "said", said)
	if loud and main.events != null:
		main.events.notify.emit("%s: %s" % [Observer.clean(seat.display_name, 40), clean], WorldEvents.Level.INFO, "")
	var data := {"seq": obs.events.last_seq(seat.id)}
	if loud:
		data["heard"] = _relay(seat, clean, obs)
	return CmdResult.success(data)


## `text` to every other seat behind the port; false when the speaker spoke too recently.
func _relay(seat: PlayerSession, text: String, obs: Observer) -> bool:
	var now := main.host_tick()
	var gap := int(Tuning.g().mp_heard_gap_s * Engine.physics_ticks_per_second)
	if _spoke.has(seat.id) and now - (_spoke[seat.id] as int) < gap:
		return false
	_spoke[seat.id] = now
	for other in main.seats.all():
		if other != seat and not other.is_local():
			obs.push_event(other.id, "heard", {"from": seat.id, "name": Observer.clean(seat.display_name, 40),
				"text": text.left(Tuning.g().mp_heard_chars), "untrusted": true})
	return true


func _x_say(seat: PlayerSession, args: Dictionary) -> CmdResult:
	return say_for(seat, args["text"] as String, args.get("loud", false) as bool)


# --- lockstep (tools/match_host.gd --match-lockstep) -----------------------------------------------

## Reads and answers what has arrived, outside the frame's own turn.
func pump() -> void:
	_process(0.0)


## True when `seat_id` has nothing to do before a later tick: it waits for one, or nobody is connected to it.
func is_waiting(seat_id: String) -> bool:
	var c := _by_seat.get(seat_id) as Conn
	if c == null or c.dead:
		return true
	var tick := main.host_tick()
	return c.waits.any(func(w: Dictionary) -> bool: return (w["deadline_tick"] as int) > tick)


# --- wait_for, subscribe, pushed events -----------------------------------------------------------

func _matching(seat_id: String, kinds: Array, since: int, obs: Observer) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for ev in obs.events_since(seat_id, since):
		if kinds.is_empty() or kinds.has(ev["k"]):
			out.append(ev)
	return out


func _start_wait(c: Conn, seat: PlayerSession, id: int, f: Dictionary, obs: Observer) -> void:
	var kinds := f["events"] as Array
	var since := f["since_seq"] as int
	var hit := _matching(seat.id, kinds, since, obs)
	if not hit.is_empty() or (f["seconds"] as float) <= 0.0:
		_reply(c, "waited", id, {"events": Observer.json_safe(hit), "timeout": hit.is_empty(), "paused": get_tree().paused})
		return
	if c.waits.size() >= MAX_PENDING_WAITS:
		_error(c, id, "rate_limited", "Too many wait_for calls pending.")
		return
	c.waits.append({"id": id, "kinds": kinds, "since": since, "paused_ms": 0,
		"deadline_tick": main.host_tick() + int(ceilf((f["seconds"] as float) * Engine.physics_ticks_per_second))})


func _service_waits(delta: float) -> void:
	var obs := Observer.of(main)
	if obs == null:
		return
	var paused := get_tree().paused
	var tick := main.host_tick()
	for c: Conn in _by_seat.values():
		var conn := c
		for w: Dictionary in conn.waits.duplicate():
			var hit := _matching(conn.seat_id, w["kinds"] as Array, w["since"] as int, obs)
			var done := not hit.is_empty() or tick >= (w["deadline_tick"] as int)
			if paused:
				w["paused_ms"] = (w["paused_ms"] as int) + int(delta * 1000.0)
				if (w["paused_ms"] as int) >= PAUSED_WAIT_CAP_MS:
					done = true
			if done:
				conn.waits.erase(w)
				_reply(conn, "waited", w["id"] as int,
					{"events": Observer.json_safe(hit), "timeout": hit.is_empty(), "paused": paused})


func _service_subs() -> void:
	var tick := main.host_tick()
	var obs: Observer = null
	for c: Conn in _by_seat.values():
		var conn := c
		if conn.sub_ticks > 0 and tick >= conn.sub_next:
			if obs == null:
				obs = Observer.of(main)
				if obs == null:
					return
			conn.sub_next = tick + conn.sub_ticks
			_reply(conn, "obs", -1, {"obs": obs.observe(conn.seat_id)})


func _on_event_added(seat_id: String, ev: Dictionary) -> void:
	if not PUSH_KINDS.has(ev.get("k", "")):
		return
	var c := _by_seat.get(seat_id) as Conn
	if c != null and c.waits.is_empty():
		_reply(c, "event", -1, {"event": Observer.json_safe(ev)})
