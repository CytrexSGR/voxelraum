#!/usr/bin/env python3
"""Small stdlib-only client of the voxelraum seat port (docs/plan-mp-stage1.md 3.6), for humans and shell checks.

  tools/seatport_client.py --port 47900 --token-file ~/.local/share/godot/app_userdata/voxelraum/seatport.json observe
  tools/seatport_client.py --port 47900 --token-file t.json 'command={"name":"status","args":{}}' ping

Each positional argument is an op, optionally `op={"json": "fields"}` (or with single quotes: `op={'a': 1}`). Sends hello first, then the ops in order, then
bye; prints one JSON line per reply (the hello reply first). `--raw` prints the frames unparsed. Exit code 0 when every
reply was received and none was an `error`, 1 on an error frame, 2 on a connection or usage problem.
The token comes from --token, --token-file (a seatport.json: the first seat, or --seat <id>; or a plain token
file) or the env var VOXELRAUM_SEAT_TOKEN, never from the network.
"""
import argparse
import ast
import base64
import json
import os
import socket
import struct
import sys


def parse_fields(text):
    """JSON, or a Python literal with single quotes (shells and some launchers eat double quotes)."""
    if not text:
        return {}
    try:
        value = json.loads(text)
    except ValueError:
        value = ast.literal_eval(text)
    if not isinstance(value, dict):
        raise SystemExit("seatport_client: fields must be an object: %s" % text)
    return value


def read_token(args):
    if args.token:
        return args.token
    if args.token_file:
        text = open(os.path.expanduser(args.token_file), encoding="utf-8").read().strip()
        try:
            data = json.loads(text)
        except ValueError:
            return text
        seats = data.get("seats", [])
        for row in seats:
            if not args.seat or row.get("seat") == args.seat:
                return row["token"]
        raise SystemExit("seatport_client: no matching seat in %s" % args.token_file)
    env = os.environ.get("VOXELRAUM_SEAT_TOKEN", "")
    if env:
        return env
    raise SystemExit("seatport_client: give --token, --token-file or VOXELRAUM_SEAT_TOKEN")


class Ws:
    """Just enough RFC 6455 for one JSON text frame per message (client frames are masked)."""

    def __init__(self, host, port, timeout):
        self.s = socket.create_connection((host, port), timeout=timeout)
        key = base64.b64encode(os.urandom(16)).decode()
        req = ("GET / HTTP/1.1\r\nHost: %s:%d\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
               "Sec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n\r\n" % (host, port, key))
        self.s.sendall(req.encode())
        head = b""
        while b"\r\n\r\n" not in head:
            chunk = self.s.recv(1)
            if not chunk:
                raise ConnectionError("closed during the handshake")
            head += chunk
        if b" 101 " not in head.split(b"\r\n")[0]:
            raise ConnectionError("handshake refused: " + head.split(b"\r\n")[0].decode(errors="replace"))

    def _read(self, n):
        buf = b""
        while len(buf) < n:
            chunk = self.s.recv(n - len(buf))
            if not chunk:
                raise ConnectionError("connection closed")
            buf += chunk
        return buf

    def send(self, text):
        data = text.encode()
        head = bytearray([0x81])
        n = len(data)
        if n < 126:
            head.append(0x80 | n)
        elif n < 65536:
            head.append(0x80 | 126)
            head += struct.pack(">H", n)
        else:
            head.append(0x80 | 127)
            head += struct.pack(">Q", n)
        mask = os.urandom(4)
        head += mask
        self.s.sendall(bytes(head) + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

    def recv(self):
        """The next text message, or None when the peer closed."""
        msg = b""
        while True:
            b0, b1 = self._read(2)
            op = b0 & 0x0F
            n = b1 & 0x7F
            if n == 126:
                n = struct.unpack(">H", self._read(2))[0]
            elif n == 127:
                n = struct.unpack(">Q", self._read(8))[0]
            payload = self._read(n)
            if op == 8:
                return None
            if op == 9:   # ping: answer with a masked pong
                mask = os.urandom(4)
                self.s.sendall(bytes([0x8A, 0x80 | len(payload)]) + mask +
                               bytes(b ^ mask[i % 4] for i, b in enumerate(payload)))
                continue
            msg += payload
            if b0 & 0x80:
                return msg.decode()

    def close(self):
        try:
            self.s.close()
        except OSError:
            pass


def main():
    ap = argparse.ArgumentParser(description="voxelraum seat port client")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=47900)
    ap.add_argument("--token")
    ap.add_argument("--token-file")
    ap.add_argument("--seat", help="seat id to pick from the token file")
    ap.add_argument("--timeout", type=float, default=30.0, help="seconds to wait for each reply")
    ap.add_argument("--raw", action="store_true")
    ap.add_argument("ops", nargs="*", help="op or op={json fields}")
    args = ap.parse_args()
    token = read_token(args)
    try:
        ws = Ws(args.host, args.port, args.timeout)
    except (OSError, ConnectionError) as e:
        print("seatport_client: %s" % e, file=sys.stderr)
        return 2
    rc = 0
    seq = 0
    todo = [("hello", {"v": 1, "token": token, "client": "seatport_client.py"})]
    for o in args.ops:
        name, _, rest = o.partition("=")
        todo.append((name, parse_fields(rest)))
    try:
        for name, fields in todo:
            seq += 1
            msg = dict(fields)
            msg["op"] = name
            msg["id"] = seq
            ws.send(json.dumps(msg))
            while True:
                text = ws.recv()
                if text is None:
                    print("seatport_client: the host closed the connection", file=sys.stderr)
                    return 2
                frame = json.loads(text)
                if frame.get("id") == seq:
                    break
                print(text if args.raw else json.dumps(frame))   # pushed frame
            print(text if args.raw else json.dumps(frame))
            if frame.get("type") == "error":
                rc = 1
                if name == "hello":
                    break
        if name != "bye":
            ws.send(json.dumps({"op": "bye", "id": seq + 1}))
    except (OSError, ConnectionError, socket.timeout) as e:
        print("seatport_client: %s" % e, file=sys.stderr)
        return 2
    finally:
        ws.close()
    return rc


if __name__ == "__main__":
    sys.exit(main())
