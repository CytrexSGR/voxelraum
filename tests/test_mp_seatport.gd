extends SceneTree
## Multiplayer stage 1, package 1.8: the seat port (docs/plan-mp-stage1.md 3.6), driven by an in-process client over
## 127.0.0.1. Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_mp_seatport.gd
## Optional: -- --only=<name>   (off auth welcome observe command wait subscribe rate big replaced bind paused linger
## push pull say)

const TOKEN := "test-token-0123456789-abcdefghij"
const TOKEN2 := "test-token-2-0123456789-abcdefgh"

var _failed := 0
var _main: Main
var _port: SeatPort
var _scratch := ""
var _tokens_path := ""


func _check(name: String, ok: Variant, reason := "") -> void:
	if ok as bool:
		print("PASS ", name)
	else:
		print("FAIL ", name, ": ", reason)
		_failed += 1


func _initialize() -> void:
	AudioServer.set_bus_mute(0, true)
	_run.call_deferred()


func _run() -> void:
	await process_frame
	_scratch = OS.get_user_data_dir().path_join("mp_seatport_saves")
	DirAccess.make_dir_recursive_absolute(_scratch)
	_tokens_path = _scratch.path_join("tokens.json")
	var f := FileAccess.open(_tokens_path, FileAccess.WRITE)
	f.store_string(JSON.stringify({"seats": [
		{"token": TOKEN, "seat": "agent:t1", "kind": "agent", "name": "Tee", "role": "pilot"},
		{"token": TOKEN2, "seat": "bot:t2", "kind": "bot", "name": "Bee", "role": "wingman"},
		{"token": "short", "seat": "agent:short"}]}))
	f.close()
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
	await _boot()
	for name: String in ["off", "auth", "welcome", "observe", "command", "wait", "subscribe", "rate", "big", "replaced", "bind",
			"paused", "linger", "push", "pull", "say"]:
		if only == "" or only == name:
			_port.stop()
			var err := _port.start(0, false, _tokens_path)
			_check("setup: port opens for %s" % name, err == OK, "error %d" % err)
			await call("_t_" + name)
	await MpBoot.free_main(_main)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


func _boot() -> void:
	_main = await MpBoot.boot(self, 1, "home", _scratch)
	_port = SeatPort.of(_main)


func _client(token := TOKEN) -> MpPortClient:
	var c := MpPortClient.new()
	c.connect_to(_port.port())
	var w := await c.hello(token)
	if w.get("type", "") != "welcome":
		push_warning("hello failed: %s" % str(w))
	return c


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _t_off() -> void:
	# This boot has no --seatport flag and the tuning is off: nothing listens. Proof: the default port is free to bind.
	var fresh := SeatPort.new()   # never added to the tree: only its flag logic is looked at
	_check("off: the user args do not enable the port", not (SeatPort.args_config()["enabled"] as bool))
	fresh.free()
	_port.stop()
	_check("off: stopped port does not listen", not _port.listening() and _port.port() == 0)
	var srv := TCPServer.new()
	var err := srv.listen(47900, "127.0.0.1")
	_check("off: the default port 47900 is not taken by the game", err == OK or err == ERR_ALREADY_IN_USE,
		"listen error %d" % err)
	if err == OK:
		srv.stop()
	else:
		print("NOTE port 47900 is held by another process (an owner game?); listening() above is the proof")
	_check("off: the SeatPort node exists but is idle", _port != null and _port.connected_seats().is_empty())


func _t_auth() -> void:
	var c := MpPortClient.new()
	c.connect_to(_port.port())
	var r := await c.hello("wrong-token-wrong-token-wrong")
	_check("auth: bad token gets error auth", r.get("type") == "error" and r.get("code") == "auth", str(r))
	var code := await c.wait_closed()
	_check("auth: and the connection is closed", code != -1, "close code %d" % code)
	_check("auth: no seat was added", _main.seats.get_seat("agent:t1") == null)
	var c2 := MpPortClient.new()
	c2.connect_to(_port.port())
	await c2.wait_open()
	var r2 := await c2.request("observe")
	_check("auth: any op before hello gets error auth", r2.get("code") == "auth", str(r2))
	_check("auth: short tokens in the file are ignored", _port.tokens.find("short").is_empty() and _port.tokens.entries.size() == 2)


func _t_welcome() -> void:
	var seen: Array[PlayerSession] = []
	_port.seat_connected.connect(func(s: PlayerSession) -> void: seen.append(s))
	var c := await _client()
	var w := await c.request("ping")
	_check("welcome: ping answers pong with the tick", w.get("type") == "pong" and (w.get("tick") as float) > 0.0, str(w))
	var seat := _main.seats.get_seat("agent:t1")
	_check("welcome: the seat was added with role pilot, connected", seat != null and seat.role == "pilot" and seat.connected)
	_check("welcome: kind agent, name Tee", seat != null and seat.kind == PlayerSession.Kind.AGENT and seat.display_name == "Tee")
	_check("welcome: seat_connected fired once with that seat", seen.size() == 1 and seen[0] == seat)
	_check("welcome: connected_seats lists it", _port.connected_seats() == PackedStringArray(["agent:t1"]))
	var c2 := await _client(TOKEN2)
	var s2 := _main.seats.get_seat("bot:t2")
	_check("welcome: a bot token makes a BOT seat with role wingman", s2 != null and s2.kind == PlayerSession.Kind.BOT and s2.role == "wingman")
	c.close()
	c2.close()
	await _frames(5)
	# the welcome frame itself
	var c3 := MpPortClient.new()
	c3.connect_to(_port.port())
	var wf := await c3.hello(TOKEN)
	_check("welcome: frame has v, proto, seat, game, limits",
		wf.get("type") == "welcome" and wf.get("v") == 1.0 and wf.get("proto") == 1.0 and (wf.get("seat") as Dictionary).get("id") == "agent:t1"
		and (wf.get("game") as Dictionary).has("version") and (wf.get("limits") as Dictionary).get("max_frame_bytes") == 65536.0, str(wf))
	c3.close()


func _t_observe() -> void:
	var c := await _client()
	var r := await c.request("observe")
	var o := r.get("obs", {}) as Dictionary
	_check("observe: obs frame carries schema v1 for the seat", r.get("type") == "obs" and o.get("v") == 1.0
		and (o.get("seat") as Dictionary).get("id") == "agent:t1", str(r).left(200))
	var d := await c.request("observe_dense")
	var data := d.get("data", []) as Array
	_check("observe_dense: header of 18 values, version 1", d.get("type") == "obs_dense" and data.size() >= 18 and data[0] == 1.0,
		"size %d" % data.size())
	c.close()


func _t_command() -> void:
	var c := await _client()
	var r := await c.request("command", {"name": "status", "args": {}})
	var res := r.get("result", {}) as Dictionary
	_check("command: status is ok", r.get("type") == "result" and res.get("ok") == true and res.get("code") == "ok", str(r))
	var bad := await c.request("command", {"name": "dock", "args": {}})
	_check("command: dock without a station is bad_args", (bad.get("result", {}) as Dictionary).get("code") == "bad_args", str(bad))
	var bad2 := await c.request("command", {"name": "status", "args": {"x": 1}})
	_check("command: unknown argument is bad_args", (bad2.get("result", {}) as Dictionary).get("code") == "bad_args", str(bad2))
	var unk := await c.request("command", {"name": "no_such_thing", "args": {}})
	_check("command: unknown command", (unk.get("result", {}) as Dictionary).get("code") == "unknown_command", str(unk))
	var ex := await c.request("command", {"name": "eject", "args": {}})
	_check("command: eject by an agent seat is not_allowed", (ex.get("result", {}) as Dictionary).get("code") == "not_allowed", str(ex))
	var recent := Commands.of(_main).recent(10)
	_check("command: it went through Commands.submit as origin seat (recent holds it)", recent.size() >= 1 and recent[0]["seat"] == "agent:t1")
	var bo := await c.request("nonsense_op")
	_check("command: unknown op is bad_op and the connection stays", bo.get("code") == "bad_op" and c.is_open(), str(bo))
	var bf := await c.request("command", {"name": 5})
	_check("command: wrong field type is bad_frame", bf.get("code") == "bad_frame", str(bf))
	c.close()


func _t_wait() -> void:
	var c := await _client()
	var obs := Observer.of(_main)
	obs.push_event("agent:t1", "contact_new", {"id": 1})
	var r := await c.request("wait_for", {"events": ["contact_new"], "seconds": 5.0, "since_seq": 0})
	_check("wait_for: matching events that exist are answered at once", r.get("type") == "waited" and r.get("timeout") == false
		and (r.get("events") as Array).size() == 1, str(r))
	var t0 := _main.host_tick()
	var r2 := await c.request("wait_for", {"events": ["nothing_like_this"], "seconds": 1.0})
	var dt := _main.host_tick() - t0
	_check("wait_for: times out after 1 game second (60 ticks)", r2.get("timeout") == true and r2.get("paused") == false and dt >= 60 and dt <= 75,
		"%s after %d ticks" % [str(r2), dt])
	var id := c.send("wait_for", {"events": ["late"], "seconds": 30.0})
	await _frames(5)
	obs.push_event("agent:t1", "late", {})
	var r3 := await c.reply_to(id)
	_check("wait_for: a pending wait is released by the event", r3.get("timeout") == false and (r3.get("events") as Array).size() == 1, str(r3))
	var r4 := await c.request("wait_for", {"events": ["contact_new"], "seconds": 0.0, "since_seq": 99})
	_check("wait_for: since_seq filters old events, seconds 0 answers at once with timeout", r4.get("timeout") == true, str(r4))
	c.close()


func _t_subscribe() -> void:
	var c := await _client()
	var r := await c.request("subscribe", {"hz": 2.0})
	_check("subscribe: result ok", (r.get("result", {}) as Dictionary).get("ok") == true, str(r))
	c.clear_pushed()
	await _frames(120)   # two game seconds
	c.poll()
	var n := 0
	for p in c.pushed():
		if p.get("type") == "obs":
			n += 1
	_check("subscribe: about 2 obs per game second (3..5 in 2 s)", n >= 3 and n <= 5, "%d frames" % n)
	await c.request("subscribe", {"hz": 0.0})
	c.clear_pushed()
	await _frames(70)
	c.poll()
	_check("subscribe: hz 0 stops it", c.pushed().is_empty(), "%d frames" % c.pushed().size())
	var hi := await c.request("subscribe", {"hz": 99.0})
	await c.request("subscribe", {"hz": 0.0})
	_check("subscribe: hz above the cap is clamped, not refused", (hi.get("result", {}) as Dictionary).get("ok") == true)
	c.close()


func _t_rate() -> void:
	var c := await _client()
	await _frames(70)   # let the bucket fill after hello
	var ids: Array[int] = []
	for i in 41:
		ids.append(c.send("ping"))
	var limited := 0
	var pongs := 0
	for id in ids:
		var r := await c.reply_to(id)
		if r.get("code") == "rate_limited":
			limited += 1
		elif r.get("type") == "pong":
			pongs += 1
	_check("rate: 41 messages in one burst give at least one rate_limited (with the request id)", limited >= 1 and pongs >= 38,
		"%d limited, %d pongs" % [limited, pongs])
	_check("rate: the connection survives a burst", c.is_open())
	c.close()


func _t_big() -> void:
	var c := await _client()
	c.send_raw_text("x".repeat(70 * 1024))
	var code := await c.wait_closed()
	_check("big: a 70 KB frame closes with 1009", code == 1009, "close code %d" % code)
	var c2 := await _client()
	var many := MpPortClient.new()
	many.connect_to(_port.port())
	await many.hello(TOKEN2)
	many.send_raw_text("[" + ",".repeat(5000) + "]")
	var r := await many.reply_to(0)   # no id: the error comes back without one
	await _frames(2)
	var errs := many.pushed()
	_check("big: an array root is bad_frame", not errs.is_empty() and errs[0].get("code") == "bad_frame", str(errs))
	c2.close()
	many.close()


func _t_replaced() -> void:
	var gone: Array[String] = []
	_port.seat_disconnected.connect(func(id: String, reason: String) -> void: gone.append("%s:%s" % [id, reason]))
	var a := await _client()
	var b := await _client()
	var code := await a.wait_closed()
	_check("replaced: the first connection is closed when a second hello comes", code != -1, "close code %d" % code)
	_check("replaced: seat_disconnected says replaced, once", gone == ["agent:t1:replaced"], str(gone))
	var seat := _main.seats.get_seat("agent:t1")
	_check("replaced: the seat stays connected through the new connection", seat != null and seat.connected)
	var r := await b.request("ping")
	_check("replaced: the new connection works", r.get("type") == "pong")
	b.close()


func _t_bind() -> void:
	_check("bind: default mode is not LAN", not _port.lan())
	var lan_ip := ""
	for ip in IP.get_local_addresses():
		if ip.count(".") == 3 and not ip.begins_with("127.") and not ip.begins_with("169.254."):
			lan_ip = ip
			break
	if lan_ip == "":
		_check("bind: (no LAN address on this machine, nothing to connect to)", true)
		return
	var s := StreamPeerTCP.new()
	s.connect_to_host(lan_ip, _port.port())
	var connected := false
	for i in 120:
		s.poll()
		var st := s.get_status()
		if st == StreamPeerTCP.STATUS_CONNECTED:
			connected = true
			break
		if st == StreamPeerTCP.STATUS_ERROR or st == StreamPeerTCP.STATUS_NONE:
			break
		await process_frame
	_check("bind: connecting to the LAN address %s on the port fails" % lan_ip, not connected)
	s.disconnect_from_host()
	var c := MpPortClient.new()
	c.connect_to(_port.port())
	_check("bind: loopback works", await c.wait_open())
	c.close()


func _t_paused() -> void:
	var c := await _client()
	await _frames(2)
	paused = true
	var o := await c.request("observe")
	_check("paused: observe answers with paused true", (o.get("obs", {}) as Dictionary).get("paused") == true, str(o).left(120))
	var st := await c.request("command", {"name": "status", "args": {}})
	_check("paused: command status (a query) is ok", (st.get("result", {}) as Dictionary).get("ok") == true, str(st))
	var fl := await c.request("command", {"name": "fly_to", "args": {"pos": [0, 0, 100]}})
	_check("paused: command fly_to gets paused", (fl.get("result", {}) as Dictionary).get("code") == "paused", str(fl))
	var t0 := _main.host_tick()
	var id := c.send("wait_for", {"events": ["never"], "seconds": 1.0})
	await _frames(30)
	paused = false
	var w := await c.reply_to(id)
	_check("paused: wait_for holds while paused and counts game time afterwards", w.get("timeout") == true and _main.host_tick() - t0 >= 55,
		"%s ticks %d" % [str(w), _main.host_tick() - t0])
	c.close()


func _t_linger() -> void:
	var t := Tuning.g()
	var old := t.mp_seat_linger_s
	t.mp_seat_linger_s = 1.0
	var gone: Array[String] = []
	_port.seat_disconnected.connect(func(id: String, reason: String) -> void: gone.append("%s:%s" % [id, reason]))
	var c := await _client()
	var seat := _main.seats.get_seat("agent:t1")
	c.close()
	await _frames(10)
	_check("linger: seat_disconnected fired once (closed)", gone == ["agent:t1:closed"], str(gone))
	_check("linger: the seat is kept, connected false", _main.seats.get_seat("agent:t1") == seat and not seat.connected)
	var c2 := await _client()
	_check("linger: a reconnect takes the same seat back", _main.seats.get_seat("agent:t1") == seat and seat.connected)
	await _frames(70)
	_check("linger: and it is not removed afterwards while connected", _main.seats.get_seat("agent:t1") == seat)
	c2.close()
	await _frames(30)
	_check("linger: still there before the time is up", _main.seats.get_seat("agent:t1") == seat)
	await _frames(60)
	_check("linger: removed after mp_seat_linger_s game seconds", _main.seats.get_seat("agent:t1") == null)
	var c3 := await _client()
	await c3.request("bye")
	await _frames(5)
	_check("linger: bye -> seat_disconnected bye", gone.back() == "agent:t1:bye", str(gone))
	t.mp_seat_linger_s = old


func _t_push() -> void:
	var c := await _client()
	_port.push_event("agent:t1", {"k": "handover", "on": true})
	await _frames(3)
	c.poll()
	var got := c.pushed()
	_check("push: push_event sends an event frame", got.size() == 1 and got[0].get("type") == "event"
		and (got[0].get("event") as Dictionary).get("k") == "handover", str(got))
	c.clear_pushed()
	Observer.of(_main).push_event("agent:t1", "under_fire", {"from": 7})
	await _frames(3)
	c.poll()
	got = c.pushed()
	_check("push: an Observer alert (under_fire) is pushed by the port itself", got.size() == 1 and (got[0].get("event") as Dictionary).get("k") == "under_fire", str(got))
	c.clear_pushed()
	Observer.of(_main).push_event("agent:t1", "traded", {})
	await _frames(3)
	c.poll()
	_check("push: other event kinds are not pushed", c.pushed().is_empty())
	c.close()


func _t_pull() -> void:
	var c := await _client()
	for op: String in ["map", "catalog", "missions"]:
		var r := await c.request(op)
		_check("pull: %s answers type %s" % [op, op], r.get("type") == op and r.get("v") == 1.0, str(r).left(100))
	var m := await c.request("market", {"station": "no_such_station"})
	_check("pull: market of an unknown station is {known: false}", m.get("type") == "market" and m.get("known") == false, str(m))
	var mb := await c.request("market", {})
	_check("pull: market without a station is bad_frame", mb.get("code") == "bad_frame")
	var b := await c.request("budget", {"state": "warn", "used": 80, "limit": 100, "window": "hour"})
	_check("pull: budget goes to the stub and answers ok", (b.get("result", {}) as Dictionary).get("ok") == true, str(b))
	var bb := await c.request("budget", {"state": "melted"})
	_check("pull: budget with a bad state is bad_frame", bb.get("code") == "bad_frame")
	c.close()


func _t_say() -> void:
	var c := await _client()
	var r := await c.request("say", {"text": "hello\nworld"})
	var res := r.get("result", {}) as Dictionary
	_check("say: result ok with the event seq", res.get("ok") == true and (res.get("data") as Dictionary).has("seq"), str(r))
	var evs := Observer.of(_main).events_since("agent:t1", 0)
	var said := evs.filter(func(e: Dictionary) -> bool: return e["k"] == "said")
	_check("say: a said event with untrusted true and the control char cleaned", said.size() == 1
		and (said[0] as Dictionary).get("untrusted") == true and (said[0] as Dictionary).get("text") == "hello world", str(said))
	var long := await c.request("say", {"text": "y".repeat(500)})
	_check("say: 500 characters are fine (the command layer alone caps at 256)", (long.get("result", {}) as Dictionary).get("ok") == true)
	var too := await c.request("say", {"text": "y".repeat(501)})
	_check("say: 501 characters are bad_frame", too.get("code") == "bad_frame")
	var cmd := await c.request("command", {"name": "say", "args": {"text": "via command", "loud": true}})
	_check("say: the registered command works too", (cmd.get("result", {}) as Dictionary).get("ok") == true, str(cmd))
	var shown := false
	for it in _main.notifications.items():
		shown = shown or (it["text"] as String) == "Tee: via command"
	_check("say: loud puts '<name>: <text>' on the HUD notices", shown)
	var quiet := await c.request("say", {"text": "quietly"})
	var n_before := _main.notifications.items().size()
	_check("say: not loud adds no notice", (quiet.get("result", {}) as Dictionary).get("ok") == true and _main.notifications.items().size() == n_before)
	c.close()
