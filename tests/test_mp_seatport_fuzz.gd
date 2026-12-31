extends SceneTree
## Multiplayer stage 1, package 1.8: the seat port decoder under fuzz (docs/plan-mp-stage1.md 3.6, K9).
## 20,000 generated frames go through `SeatPortCodec.parse`: no script error, every verdict is an ok-frame with a known
## op or an error with a known code. The frames the codec refuses (up to 3,000) then go through a real port connection:
## each gets exactly one valid `error` reply and the game state checksum (credits, cargo, ship position, seats) is the
## same afterwards.
## Run: XDG_DATA_HOME=<scratch> tools/slot_godot.sh --headless --fixed-fps 60 --path . -s tests/test_mp_seatport_fuzz.gd

const TOKEN := "fuzz-token-0123456789-abcdefghij"
const N_FRAMES := 20000
const N_LIVE := 3000
const BATCH := 50
const CODES: Array[String] = ["bad_frame", "bad_op", "too_big"]
const ERROR_CODES: Array[String] = ["bad_frame", "bad_op", "auth", "rate_limited", "too_big", "internal"]

var _failed := 0
var _rng := RandomNumberGenerator.new()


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
	_rng.seed = 20261207   # a test generator, fixed so a failure repeats
	var frames := _generate(N_FRAMES)
	var ok_n := 0
	var err_n := 0
	var bad_verdict := 0
	var refused: Array[Dictionary] = []
	var t0 := Time.get_ticks_msec()
	for fr in frames:
		var text := fr["text"] as String
		var v := SeatPortCodec.parse(text, fr["bytes"] as int)
		if v.get("ok", false) as bool:
			ok_n += 1
			if not SeatPortCodec.OPS.has(v.get("op", "") as String) or not (v.get("fields") is Dictionary):
				bad_verdict += 1
		else:
			err_n += 1
			if not CODES.has(v.get("code", "") as String) or not (v.get("reason") is String) or (v["reason"] as String) == "":
				bad_verdict += 1
			var enc := SeatPortCodec.encode_error(v.get("id", -1) as int, v["code"] as String, v["reason"] as String)
			if not SeatPortCodec.is_valid_reply(enc):
				bad_verdict += 1
			if refused.size() < N_LIVE and v["code"] != "too_big" and text != "":   # an empty message never reaches a WebSocket peer
				refused.append(fr)
	var ms := Time.get_ticks_msec() - t0
	print("codec: %d frames in %d ms, %d accepted, %d refused" % [frames.size(), ms, ok_n, err_n])
	_check("fuzz: 20,000 frames reach a verdict", ok_n + err_n == N_FRAMES and frames.size() == N_FRAMES)
	_check("fuzz: every verdict is a known op or a known error code with a reason", bad_verdict == 0, "%d odd verdicts" % bad_verdict)
	_check("fuzz: the generator produced both kinds", ok_n > 500 and err_n > 5000, "%d ok, %d refused" % [ok_n, err_n])
	_check("fuzz: at least 1,000 refused frames for the live pass", refused.size() >= 1000, "%d" % refused.size())
	await _live(refused)
	print("failed: ", _failed)
	quit(1 if _failed > 0 else 0)


# --- generation -----------------------------------------------------------------------------------

func _pick(a: Array) -> Variant:
	return a[_rng.randi() % a.size()]


func _rand_string(max_len: int) -> String:
	var kind := _rng.randi() % 5
	var n := _rng.randi_range(0, max_len)
	var s := ""
	for i in n:
		match kind:
			0:
				s += char(_rng.randi_range(32, 126))
			1:
				s += char(_rng.randi_range(0x80, 0x2FFF))   # unicode
			2:
				s += char(_rng.randi_range(1, 31))          # control characters
			3:
				s += char(_rng.randi_range(0x1F300, 0x1F64F))   # emoji, outside the BMP
			_:
				s += _pick(["{", "}", "[", "]", "\"", ":", ",", "\\", "null", "true", "1e999"]) as String
	return s


func _rand_value(depth: int) -> Variant:
	var r := _rng.randi() % 9
	if depth > 3:
		r = _rng.randi() % 5
	match r:
		0:
			return null
		1:
			return _rng.randi() % 2 == 0
		2:
			return _rng.randi_range(-100, 100000)
		3:
			return _rng.randf_range(-1.0e6, 1.0e6)
		4:
			return _rand_string(30)
		5:
			var a: Array = []
			for i in _rng.randi_range(0, 6):
				a.append(_rand_value(depth + 1))
			return a
		6:
			var d := {}
			for i in _rng.randi_range(0, 5):
				d[_rand_string(8)] = _rand_value(depth + 1)
			return d
		7:
			return _pick([0, -1, 2147483648, 9007199254740993.0, 1.5, -0.0, 1.0e300])
		_:
			return _pick(["", "x", "agent:claude-1", "home", "status", "dock"])


## A valid example frame of each op, to mutate.
func _template(op: String) -> Dictionary:
	match op:
		"hello":
			return {"op": op, "id": 1, "v": 1, "token": TOKEN, "client": "fuzz"}
		"command":
			return {"op": op, "id": 2, "name": "status", "args": {}}
		"wait_for":
			return {"op": op, "id": 3, "events": ["hit_taken"], "seconds": 1.0, "since_seq": 0}
		"market":
			return {"op": op, "id": 4, "station": "home"}
		"econ_station":
			return {"op": op, "id": 9, "station": "home"}
		"econ_base":
			return {"op": op, "id": 10, "base": "home"}
		"econ_prices":
			return {"op": op, "id": 11, "item": "iron"}
		"econ_best_runs":
			return {"op": op, "id": 12}
		"say":
			return {"op": op, "id": 5, "text": "hi", "loud": false}
		"subscribe":
			return {"op": op, "id": 6, "hz": 1.0}
		"budget":
			return {"op": op, "id": 7, "state": "ok", "used": 1, "limit": 2, "window": "hour"}
	return {"op": op, "id": 8}


func _frame(text: String) -> Dictionary:
	return {"text": text, "bytes": text.to_utf8_buffer().size()}


func _nested(depth: int, array: bool) -> String:
	return ("[".repeat(depth) + "]".repeat(depth)) if array else ("{\"a\":".repeat(depth) + "1" + "}".repeat(depth))


func _generate(n: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	while out.size() < n:
		var kind := _rng.randi() % 10
		var op := _pick(SeatPortCodec.OPS) as String
		var t := _template(op)
		match kind:
			0:   # random bytes read as UTF-8
				var b := PackedByteArray()
				for i in _rng.randi_range(0, 300):
					b.append(_rng.randi_range(1, 255))
				out.append(_frame(b.get_string_from_utf8()))
			1:   # truncated valid JSON
				var s := JSON.stringify(t)
				out.append(_frame(s.left(_rng.randi_range(0, maxi(s.length() - 1, 0)))))
			2:   # deep nesting
				var f := t.duplicate()
				f["args"] = JSON.parse_string(_nested(_rng.randi_range(2, 40), _rng.randi() % 2 == 0))
				out.append(_frame(JSON.stringify(f)))
			3:   # huge arrays and strings (rare: they are big)
				var f := t.duplicate()
				if _rng.randi() % 40 == 0:
					var big: Array = []
					big.resize(_rng.randi_range(4000, 6000))
					big.fill(1)
					f[_pick(["events", "args", "cells", "x"]) as String] = big
				else:
					f[_pick(["text", "token", "name", "station", "client"]) as String] = "q".repeat(_rng.randi_range(400, 6000))
				out.append(_frame(JSON.stringify(f)))
			4, 5, 6:   # wrong types for every field of the op
				var f := t.duplicate()
				for k: String in f.keys():
					if k != "op" and _rng.randi() % 2 == 0:
						f[k] = _rand_value(0)
				if _rng.randi() % 6 == 0:
					f.erase(_pick(f.keys()))
				out.append(_frame(JSON.stringify(f)))
			7:   # unicode everywhere
				var f := t.duplicate()
				f["op"] = op if _rng.randi() % 2 == 0 else _rand_string(10)
				for k: String in f.keys():
					if f[k] is String and _rng.randi() % 2 == 0:
						f[k] = _rand_string(40)
				out.append(_frame(JSON.stringify(f)))
			8:   # roots that are not objects, junk, and unknown ops
				out.append(_frame(JSON.stringify(_pick([null, 1, "hello", [], [t], true, 3.5, "{}"]))))
				out.append(_frame(_pick(["", " ", "{", "}", "{\"op\"", "{\"op\":null}", "{\"op\":\"nope\"}", "NaN", "\u0001"]) as String))
			_:   # valid frames (and light mutations of the id)
				var f := t.duplicate()
				if _rng.randi() % 3 == 0:
					f["id"] = _pick([-1, 1.5, "1", null, 2147483648, 0, 7]) as Variant
				out.append(_frame(JSON.stringify(f)))
	out.resize(n)
	return out


# --- live pass ------------------------------------------------------------------------------------

func _checksum(m: Main) -> String:
	var ship := m.player
	var cargo := str(ship.cargo) if ship != null else ""
	var pos := str(ship.global_position) if ship != null else ""
	return "%d|%s|%s|%d|%d" % [m.state.credits, cargo, pos, m.seats.all().size(), m.state.missions.size()]


func _live(refused: Array[Dictionary]) -> void:
	var scratch := OS.get_user_data_dir().path_join("mp_seatport_fuzz_saves")
	DirAccess.make_dir_recursive_absolute(scratch)
	var tokens := scratch.path_join("tokens.json")
	var f := FileAccess.open(tokens, FileAccess.WRITE)
	f.store_string(JSON.stringify({"seats": [{"token": TOKEN, "seat": "agent:fuzz", "kind": "agent", "name": "Fuzz", "role": "pilot"}]}))
	f.close()
	var m := await MpBoot.boot(self, 1, "home", scratch)
	var port := SeatPort.of(m)
	var tuning := Tuning.g()
	var old_rate := tuning.mp_port_msgs_per_s
	tuning.mp_port_msgs_per_s = 1.0e7   # the fuzz is not about the rate cap (tests/test_mp_seatport.gd covers it)
	var err := port.start(0, false, tokens)
	_check("live: the port opens", err == OK)
	var c := MpPortClient.new()
	c.timeout_frames = 600
	c.connect_to(port.port())
	var w := await c.hello(TOKEN)
	_check("live: hello works", w.get("type") == "welcome", str(w))
	var before := _checksum(m)
	var sent := 0
	var replies := 0
	var bad_reply := 0
	var i := 0
	while i < refused.size():
		var batch := mini(BATCH, refused.size() - i)
		for j in batch:
			var fr := refused[i + j]
			if (i + j) % 7 == 0:
				c.send_raw_bytes((fr["text"] as String).to_utf8_buffer())   # binary frames must be refused, too
			else:
				c.send_raw_text(fr["text"] as String)
			sent += 1
		i += batch
		# one error frame per refused frame
		var got := 0
		for k in 600:
			c.poll()
			got = c.all_frames().size() - 1   # minus the welcome
			if got >= sent or not c.is_open():
				break
			await process_frame
		if not c.is_open():
			break
	replies = c.all_frames().size() - 1
	for fr: Dictionary in c.all_frames().slice(1):
		if fr.get("type") != "error" or not ERROR_CODES.has(fr.get("code", "") as String) or str(fr.get("reason", "")) == "":
			bad_reply += 1
	_check("live: every refused frame got exactly one reply", replies == sent and sent == refused.size(), "%d sent, %d replies" % [sent, replies])
	_check("live: every reply is a valid error", bad_reply == 0, "%d odd replies" % bad_reply)
	c.forget_replies()
	var pong := await c.request("ping")
	_check("live: the connection is still open and answers ping", pong.get("type") == "pong", str(pong))
	_check("live: the game state checksum is unchanged", _checksum(m) == before, "%s -> %s" % [before, _checksum(m)])
	c.close()
	tuning.mp_port_msgs_per_s = old_rate
	await MpBoot.free_main(m)
