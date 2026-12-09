#!/usr/bin/env python3
"""浮窗待办的同步服务：只用 Python 自带的库，一个文件。

服务器只做中转和保存，看不到待办的内容：每台设备把改动加密以后才上传
（密钥只在自己的设备之间传，不经过这里）。这里存的是一串串加密好的「改动包」，
按到达的先后编号；设备拿着「上次看到第几号」来取新的。

    python3 floattodo_sync.py serve --data ~/floattodo-sync/data --port 8790
    python3 floattodo_sync.py allow-spaces --data DIR 1   # 允许新建几个同步空间（第一台设备连上来时建）
    python3 floattodo_sync.py status --data DIR           # 看有几个空间、几台设备（不显示任何密钥）
    python3 floattodo_sync.py revoke --data DIR DEVICE_ID # 收回一台设备的权限

只监听本机地址；对外由反向代理或隧道转进来（HTTPS 在那一层）。
"""

import argparse
import base64
import contextlib
import hashlib
import json
import os
import secrets
import sqlite3
import sys
import threading
import time
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

PROTOCOL = 1
MAX_BODY = 8 * 1024 * 1024          # 一次请求最多 8 MB（整份快照）
MAX_BATCH = 1024 * 1024             # 一个改动包最多 1 MB
MAX_WAIT = 30.0                     # 长轮询最多等 30 秒（隧道一般 100 秒超时）
PAGE = 500                          # 一次最多取多少个改动包
PAIR_TTL = 10 * 60                  # 配对码 10 分钟内有效
PAIR_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
PAIR_LENGTH = 10
CLAIM_FAILURES = 30                 # 10 分钟内配对码错这么多次，就暂停配对
COMPACT_HINT = 300                  # 快照之后攒了这么多改动包，就提醒设备上传一份新快照
BACKUP_KEEP = 7

SCHEMA = """
CREATE TABLE IF NOT EXISTS config(key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS spaces(
    id TEXT PRIMARY KEY, name TEXT NOT NULL, created REAL NOT NULL,
    snapshot_upto INTEGER NOT NULL DEFAULT 0, snapshot TEXT, snapshot_at REAL);
CREATE TABLE IF NOT EXISTS devices(
    id TEXT PRIMARY KEY, space TEXT NOT NULL, name TEXT NOT NULL, token_hash TEXT NOT NULL UNIQUE,
    created REAL NOT NULL, last_seen REAL NOT NULL, revoked INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS batches(
    seq INTEGER PRIMARY KEY AUTOINCREMENT, space TEXT NOT NULL, device TEXT NOT NULL,
    created REAL NOT NULL, blob TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS batches_space_seq ON batches(space, seq);
CREATE TABLE IF NOT EXISTS pairings(
    code_hash TEXT PRIMARY KEY, space TEXT NOT NULL, created_by TEXT NOT NULL, expires REAL NOT NULL);
"""


def now():
    return time.time()


def digest(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def new_token():
    return "ft1_" + base64.urlsafe_b64encode(secrets.token_bytes(32)).decode("ascii").rstrip("=")


def new_pair_code():
    return "".join(secrets.choice(PAIR_ALPHABET) for _ in range(PAIR_LENGTH))


def normalize_code(code):
    return "".join(ch for ch in str(code).upper() if ch in PAIR_ALPHABET)


def clean_name(value, fallback):
    text = " ".join(str(value or "").split())[:40]
    return text or fallback


def valid_blob(value, limit):
    """改动包是一段 base64 文本（加密后的），这里只检查格式和大小，不解开。"""
    if not isinstance(value, str) or not value or len(value) > limit:
        return False
    try:
        base64.b64decode(value, validate=True)
    except (ValueError, TypeError):
        return False
    return True


class ApiError(Exception):
    def __init__(self, status, code, message=""):
        super().__init__(message or code)
        self.status = status
        self.code = code
        self.message = message or code


class Store:
    """所有数据都在一个 SQLite 文件里。一把锁管所有读写（请求量很小，够用）。"""

    def __init__(self, data_dir):
        self.data_dir = os.path.abspath(os.path.expanduser(data_dir))
        os.makedirs(self.data_dir, mode=0o700, exist_ok=True)
        os.chmod(self.data_dir, 0o700)
        self.path = os.path.join(self.data_dir, "sync.db")
        self.lock = threading.Lock()
        self.changed = threading.Condition(threading.Lock())
        self.version = 0  # 每来一个改动包加一，长轮询靠它知道有没有新东西
        self.db = sqlite3.connect(self.path, check_same_thread=False, isolation_level=None)
        os.chmod(self.path, 0o600)
        self.db.execute("PRAGMA journal_mode=WAL")
        self.db.execute("PRAGMA foreign_keys=ON")
        self.db.executescript(SCHEMA)
        self.claim_failures = []

    def close(self):
        with self.lock:
            self.db.close()

    @contextlib.contextmanager
    def transaction(self):
        """调用时已经拿着锁。出错就整个撤销。"""
        self.db.execute("BEGIN")
        try:
            yield
        except BaseException:
            self.db.execute("ROLLBACK")
            raise
        self.db.execute("COMMIT")

    # ---- 配置

    def config(self, key, default=None):
        with self.lock:
            row = self.db.execute("SELECT value FROM config WHERE key=?", (key,)).fetchone()
        return row[0] if row else default

    def set_config(self, key, value):
        with self.lock:
            self.db.execute("INSERT INTO config(key, value) VALUES(?, ?) "
                            "ON CONFLICT(key) DO UPDATE SET value=excluded.value", (key, str(value)))

    def max_spaces(self):
        try:
            return int(self.config("max_spaces", "0"))
        except ValueError:
            return 0

    # ---- 空间和设备

    def create_space(self, space_name, device_name):
        token = new_token()
        space = secrets.token_hex(8)
        device = secrets.token_hex(6)
        t = now()
        with self.lock:
            count = self.db.execute("SELECT COUNT(*) FROM spaces").fetchone()[0]
            if count >= self.max_spaces_locked():
                raise ApiError(HTTPStatus.FORBIDDEN, "closed", "这台服务器现在不允许新建同步空间")
            with self.transaction():
                self.db.execute("INSERT INTO spaces(id, name, created) VALUES(?, ?, ?)",
                                (space, clean_name(space_name, "待办"), t))
                self.db.execute("INSERT INTO devices(id, space, name, token_hash, created, last_seen) "
                                "VALUES(?, ?, ?, ?, ?, ?)",
                                (device, space, clean_name(device_name, "设备"), digest(token), t, t))
        return {"space": space, "device": device, "token": token}

    def max_spaces_locked(self):
        row = self.db.execute("SELECT value FROM config WHERE key='max_spaces'").fetchone()
        try:
            return int(row[0]) if row else 0
        except ValueError:
            return 0

    def authenticate(self, token):
        if not token:
            raise ApiError(HTTPStatus.UNAUTHORIZED, "unauthorized", "缺少设备凭证")
        with self.lock:
            row = self.db.execute("SELECT id, space, revoked FROM devices WHERE token_hash=?",
                                  (digest(token),)).fetchone()
            if not row or row[2]:
                raise ApiError(HTTPStatus.UNAUTHORIZED, "unauthorized", "设备凭证无效或已被收回")
            self.db.execute("UPDATE devices SET last_seen=? WHERE id=?", (now(), row[0]))
        return {"device": row[0], "space": row[1]}

    def devices(self, space):
        with self.lock:
            rows = self.db.execute("SELECT id, name, created, last_seen FROM devices "
                                   "WHERE space=? AND revoked=0 ORDER BY created", (space,)).fetchall()
        return [{"id": r[0], "name": r[1], "created": r[2], "last_seen": r[3]} for r in rows]

    def revoke(self, space, device):
        with self.lock:
            if space is None:
                cur = self.db.execute("UPDATE devices SET revoked=1 WHERE id=? AND revoked=0", (device,))
            else:
                cur = self.db.execute("UPDATE devices SET revoked=1 WHERE id=? AND space=? AND revoked=0",
                                      (device, space))
        return cur.rowcount > 0

    # ---- 配对

    def start_pairing(self, auth):
        code = new_pair_code()
        expires = now() + PAIR_TTL
        with self.lock:
            self.db.execute("DELETE FROM pairings WHERE expires<?", (now(),))
            self.db.execute("INSERT INTO pairings(code_hash, space, created_by, expires) VALUES(?, ?, ?, ?)",
                            (digest(code), auth["space"], auth["device"], expires))
        return {"code": code, "expires": expires}

    def claim_pairing(self, code, device_name):
        t = now()
        with self.lock:
            self.claim_failures = [x for x in self.claim_failures if x > t - PAIR_TTL]
            if len(self.claim_failures) >= CLAIM_FAILURES:
                raise ApiError(HTTPStatus.TOO_MANY_REQUESTS, "slow_down", "配对码错太多次，过几分钟再试")
            self.db.execute("DELETE FROM pairings WHERE expires<?", (t,))
            key = digest(normalize_code(code))
            row = self.db.execute("SELECT space FROM pairings WHERE code_hash=?", (key,)).fetchone()
            if not row:
                self.claim_failures.append(t)
                raise ApiError(HTTPStatus.NOT_FOUND, "bad_code", "配对码不对或已经过期")
            token = new_token()
            device = secrets.token_hex(6)
            with self.transaction():
                self.db.execute("DELETE FROM pairings WHERE code_hash=?", (key,))
                self.db.execute("INSERT INTO devices(id, space, name, token_hash, created, last_seen) "
                                "VALUES(?, ?, ?, ?, ?, ?)",
                                (device, row[0], clean_name(device_name, "设备"), digest(token), t, t))
        return {"space": row[0], "device": device, "token": token}

    # ---- 改动包和快照

    def append(self, auth, blob):
        with self.lock:
            cur = self.db.execute("INSERT INTO batches(space, device, created, blob) VALUES(?, ?, ?, ?)",
                                  (auth["space"], auth["device"], now(), blob))
            seq = cur.lastrowid
        with self.changed:
            self.version += 1
            self.changed.notify_all()
        return seq

    def latest(self, space):
        row = self.db.execute("SELECT MAX(seq) FROM batches WHERE space=?", (space,)).fetchone()
        floor = self.db.execute("SELECT snapshot_upto FROM spaces WHERE id=?", (space,)).fetchone()
        return max(row[0] or 0, floor[0] if floor else 0)

    def read(self, space, after, limit):
        with self.lock:
            upto = self.db.execute("SELECT snapshot_upto FROM spaces WHERE id=?", (space,)).fetchone()[0]
            latest = self.latest(space)
            if after < upto:
                return {"reset": True, "snapshot_upto": upto, "latest": latest, "batches": [], "more": False}
            rows = self.db.execute("SELECT seq, device, blob FROM batches WHERE space=? AND seq>? "
                                   "ORDER BY seq LIMIT ?", (space, after, limit + 1)).fetchall()
            backlog = self.db.execute("SELECT COUNT(*) FROM batches WHERE space=?", (space,)).fetchone()[0]
        more = len(rows) > limit
        rows = rows[:limit]
        return {"reset": False, "snapshot_upto": upto, "latest": latest, "more": more,
                "compact": backlog >= COMPACT_HINT,
                "batches": [{"seq": r[0], "device": r[1], "blob": r[2]} for r in rows]}

    def wait_read(self, space, after, limit, wait):
        deadline = now() + max(0.0, min(wait, MAX_WAIT))
        while True:
            with self.changed:
                seen = self.version
            result = self.read(space, after, limit)
            remaining = deadline - now()
            if result["reset"] or result["batches"] or remaining <= 0:
                return result
            with self.changed:
                if self.version == seen:
                    self.changed.wait(timeout=min(remaining, 5.0))

    def snapshot(self, space):
        with self.lock:
            row = self.db.execute("SELECT snapshot_upto, snapshot FROM spaces WHERE id=?", (space,)).fetchone()
        return {"upto": row[0], "blob": row[1]}

    def put_snapshot(self, auth, upto, blob):
        space = auth["space"]
        with self.lock:
            current = self.db.execute("SELECT snapshot_upto FROM spaces WHERE id=?", (space,)).fetchone()[0]
            latest = self.latest(space)
            if upto <= current:
                return {"ok": False, "upto": current}
            if upto > latest:
                raise ApiError(HTTPStatus.BAD_REQUEST, "bad_upto", "快照的编号比服务器上的还新")
            with self.transaction():
                self.db.execute("UPDATE spaces SET snapshot_upto=?, snapshot=?, snapshot_at=? WHERE id=?",
                                (upto, blob, now(), space))
                # 快照里已经包含这些改动（合并规则保证可以重复、乱序地合并），旧的改动包可以删掉。
                self.db.execute("DELETE FROM batches WHERE space=? AND seq<=?", (space, upto))
        return {"ok": True, "upto": upto}

    # ---- 维护

    def is_open(self):
        with self.lock:
            count = self.db.execute("SELECT COUNT(*) FROM spaces").fetchone()[0]
            return count < self.max_spaces_locked()

    def status(self):
        with self.lock:
            spaces = self.db.execute("SELECT COUNT(*) FROM spaces").fetchone()[0]
            devices = self.db.execute("SELECT COUNT(*) FROM devices WHERE revoked=0").fetchone()[0]
            batches = self.db.execute("SELECT COUNT(*) FROM batches").fetchone()[0]
            rows = self.db.execute("SELECT id, space, name, last_seen FROM devices WHERE revoked=0 "
                                   "ORDER BY space, created").fetchall()
        return {"spaces": spaces, "max_spaces": self.max_spaces(), "devices": devices, "batches": batches,
                "device_list": [{"id": r[0], "space": r[1], "name": r[2], "last_seen": r[3]} for r in rows]}

    def backup(self):
        """每天备份一份数据库（里面都是加密过的内容），留最近 7 份。"""
        folder = os.path.join(self.data_dir, "backups")
        os.makedirs(folder, mode=0o700, exist_ok=True)
        target = os.path.join(folder, time.strftime("sync-%Y%m%d.db"))
        if os.path.exists(target):
            return None
        dest = sqlite3.connect(target)
        try:
            with self.lock:
                self.db.backup(dest)
        finally:
            dest.close()
        os.chmod(target, 0o600)
        old = sorted(f for f in os.listdir(folder) if f.startswith("sync-") and f.endswith(".db"))
        for name in old[:-BACKUP_KEEP]:
            os.remove(os.path.join(folder, name))
        return target


class Handler(BaseHTTPRequestHandler):
    server_version = "FloatTodoSync/1"
    protocol_version = "HTTP/1.1"
    store = None  # 由 make_server 设置
    quiet = False

    # ---- 工具

    def log_message(self, fmt, *args):
        if not self.quiet:
            sys.stderr.write("%s %s\n" % (time.strftime("%Y-%m-%d %H:%M:%S"), fmt % args))

    def send_json(self, status, payload):
        body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def read_json(self):
        length = self.headers.get("Content-Length")
        if length is None:
            raise ApiError(HTTPStatus.LENGTH_REQUIRED, "length_required")
        try:
            size = int(length)
        except ValueError:
            raise ApiError(HTTPStatus.BAD_REQUEST, "bad_length")
        if size < 0 or size > MAX_BODY:
            raise ApiError(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, "too_large", "内容太大")
        raw = self.rfile.read(size) if size else b"{}"
        try:
            data = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, ValueError):
            raise ApiError(HTTPStatus.BAD_REQUEST, "bad_json", "看不懂的请求内容")
        if not isinstance(data, dict):
            raise ApiError(HTTPStatus.BAD_REQUEST, "bad_json", "看不懂的请求内容")
        return data

    def auth(self):
        header = self.headers.get("Authorization", "")
        token = header[7:].strip() if header.lower().startswith("bearer ") else ""
        return self.store.authenticate(token)

    def dispatch(self, method):
        url = urlparse(self.path)
        parts = [p for p in url.path.split("/") if p]
        query = parse_qs(url.query)
        try:
            if method in ("POST", "PUT", "DELETE"):
                body = self.read_json()
            else:
                body = {}
            status, payload = self.route(method, parts, query, body)
        except ApiError as err:
            status, payload = err.status, {"error": err.code, "message": err.message}
        except Exception as err:  # 不让一个请求出错把服务带崩
            self.log_message("内部错误：%r", err)
            status, payload = HTTPStatus.INTERNAL_SERVER_ERROR, {"error": "internal"}
        self.send_json(status, payload)

    def do_GET(self):
        self.dispatch("GET")

    def do_POST(self):
        self.dispatch("POST")

    def do_PUT(self):
        self.dispatch("PUT")

    def do_DELETE(self):
        self.dispatch("DELETE")

    # ---- 路由

    def route(self, method, parts, query, body):
        if parts == [] and method == "GET":
            return HTTPStatus.OK, {"service": "floattodo-sync", "protocol": PROTOCOL}
        if not parts or parts[0] != "v1":
            raise ApiError(HTTPStatus.NOT_FOUND, "not_found")
        path = parts[1:]
        store = self.store

        if path == ["health"] and method == "GET":
            return HTTPStatus.OK, {"ok": True, "protocol": PROTOCOL, "open": store.is_open()}

        if path == ["spaces"] and method == "POST":
            return HTTPStatus.CREATED, store.create_space(body.get("name"), body.get("device_name"))

        if path == ["pairings", "claim"] and method == "POST":
            return HTTPStatus.CREATED, store.claim_pairing(body.get("code", ""), body.get("device_name"))

        auth = self.auth()

        if path == ["me"] and method == "GET":
            return HTTPStatus.OK, auth

        if path == ["batches"] and method == "POST":
            blob = body.get("blob")
            if not valid_blob(blob, MAX_BATCH):
                raise ApiError(HTTPStatus.BAD_REQUEST, "bad_blob", "改动包格式不对或太大")
            return HTTPStatus.CREATED, {"seq": store.append(auth, blob)}

        if path == ["batches"] and method == "GET":
            after = self.int_arg(query, "after", 0)
            limit = max(1, min(PAGE, self.int_arg(query, "limit", PAGE)))
            wait = float(self.int_arg(query, "wait", 0))
            return HTTPStatus.OK, store.wait_read(auth["space"], after, limit, wait)

        if path == ["snapshot"] and method == "GET":
            return HTTPStatus.OK, store.snapshot(auth["space"])

        if path == ["snapshot"] and method == "PUT":
            blob = body.get("blob")
            upto = body.get("upto")
            if not isinstance(upto, int) or isinstance(upto, bool) or upto <= 0:
                raise ApiError(HTTPStatus.BAD_REQUEST, "bad_upto")
            if not valid_blob(blob, MAX_BODY):
                raise ApiError(HTTPStatus.BAD_REQUEST, "bad_blob", "快照格式不对或太大")
            return HTTPStatus.OK, store.put_snapshot(auth, upto, blob)

        if path == ["pairings"] and method == "POST":
            return HTTPStatus.CREATED, store.start_pairing(auth)

        if path == ["devices"] and method == "GET":
            devices = store.devices(auth["space"])
            for d in devices:
                d["current"] = d["id"] == auth["device"]
            return HTTPStatus.OK, {"devices": devices}

        if len(path) == 2 and path[0] == "devices" and method == "DELETE":
            if not store.revoke(auth["space"], path[1]):
                raise ApiError(HTTPStatus.NOT_FOUND, "not_found", "没有这台设备")
            return HTTPStatus.OK, {"ok": True}

        raise ApiError(HTTPStatus.NOT_FOUND, "not_found")

    @staticmethod
    def int_arg(query, name, default):
        try:
            return max(0, int(query.get(name, [default])[0]))
        except (TypeError, ValueError):
            raise ApiError(HTTPStatus.BAD_REQUEST, "bad_" + name)


class Server(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def make_server(store, host="127.0.0.1", port=8790, quiet=False):
    handler = type("BoundHandler", (Handler,), {"store": store, "quiet": quiet})
    return Server((host, port), handler)


def backup_loop(store, stop):
    """启动时和之后每小时看一眼：今天还没备份就备份一份。"""
    while True:
        try:
            store.backup()
        except Exception as err:
            sys.stderr.write("备份失败：%r\n" % (err,))
        if stop.wait(3600):
            return


def main(argv=None):
    parser = argparse.ArgumentParser(description="浮窗待办同步服务")
    sub = parser.add_subparsers(dest="command", required=True)
    serve = sub.add_parser("serve", help="启动服务")
    serve.add_argument("--data", required=True)
    serve.add_argument("--host", default="127.0.0.1")
    serve.add_argument("--port", type=int, default=8790)
    allow = sub.add_parser("allow-spaces", help="允许一共建几个同步空间")
    allow.add_argument("--data", required=True)
    allow.add_argument("count", type=int)
    status = sub.add_parser("status", help="看看现在的情况（不显示密钥）")
    status.add_argument("--data", required=True)
    revoke = sub.add_parser("revoke", help="收回一台设备的权限")
    revoke.add_argument("--data", required=True)
    revoke.add_argument("device")
    args = parser.parse_args(argv)

    store = Store(args.data)
    if args.command == "allow-spaces":
        store.set_config("max_spaces", max(0, args.count))
        print("允许的同步空间数：%d（现有 %d 个）" % (store.max_spaces(), store.status()["spaces"]))
        return 0
    if args.command == "status":
        print(json.dumps(store.status(), ensure_ascii=False, indent=2))
        return 0
    if args.command == "revoke":
        print("已收回" if store.revoke(None, args.device) else "没有这台设备（或早就收回了）")
        return 0

    httpd = make_server(store, args.host, args.port)
    stop = threading.Event()
    threading.Thread(target=backup_loop, args=(store, stop), daemon=True).start()
    sys.stderr.write("浮窗待办同步服务：http://%s:%d（数据在 %s）\n" % (args.host, args.port, store.data_dir))
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        stop.set()
        httpd.server_close()
        store.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
