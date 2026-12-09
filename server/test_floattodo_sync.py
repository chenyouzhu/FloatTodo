#!/usr/bin/env python3
"""同步服务的测试：在本机随便一个端口起一个真的服务，用临时文件夹，跑完就删。

    python3 -I server/test_floattodo_sync.py
"""

import base64
import json
import os
import shutil
import sqlite3
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import floattodo_sync as fs  # noqa: E402


def blob(text):
    return base64.b64encode(text.encode("utf-8")).decode("ascii")


class ServerTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="ftsync-test-")
        self.store = fs.Store(os.path.join(self.dir, "data"))
        self.httpd = fs.make_server(self.store, "127.0.0.1", 0, quiet=True)
        self.base = "http://127.0.0.1:%d" % self.httpd.server_address[1]
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.httpd.shutdown()
        self.httpd.server_close()
        self.store.close()
        shutil.rmtree(self.dir, ignore_errors=True)

    def call(self, method, path, body=None, token=None, raw=None):
        data = raw if raw is not None else (json.dumps(body).encode() if body is not None else None)
        if data is None and method in ("POST", "PUT", "DELETE"):
            data = b"{}"
        req = urllib.request.Request(self.base + path, data=data, method=method)
        req.add_header("Content-Type", "application/json")
        if token:
            req.add_header("Authorization", "Bearer " + token)
        try:
            with urllib.request.urlopen(req, timeout=40) as resp:
                return resp.status, json.loads(resp.read().decode())
        except urllib.error.HTTPError as err:
            return err.code, json.loads(err.read().decode())

    def open_space(self, name="Mac"):
        self.store.set_config("max_spaces", 1)
        status, result = self.call("POST", "/v1/spaces", {"name": "我的待办", "device_name": name})
        self.assertEqual(status, 201, result)
        return result

    def pair(self, token, name="iPhone"):
        status, started = self.call("POST", "/v1/pairings", {}, token)
        self.assertEqual(status, 201, started)
        status, claimed = self.call("POST", "/v1/pairings/claim", {"code": started["code"], "device_name": name})
        self.assertEqual(status, 201, claimed)
        return claimed

    # ---- 空间

    def test_health_and_root(self):
        status, result = self.call("GET", "/")
        self.assertEqual((status, result["service"]), (200, "floattodo-sync"))
        status, result = self.call("GET", "/v1/health")
        self.assertEqual(status, 200)
        self.assertEqual(result, {"ok": True, "protocol": 1, "open": False})

    def test_spaces_closed_by_default_and_after_first(self):
        status, result = self.call("POST", "/v1/spaces", {"name": "x"})
        self.assertEqual((status, result["error"]), (403, "closed"))
        first = self.open_space()
        self.assertTrue(first["token"].startswith("ft1_"))
        self.assertEqual(self.call("GET", "/v1/health")[1]["open"], False)
        status, result = self.call("POST", "/v1/spaces", {"name": "y"})
        self.assertEqual((status, result["error"]), (403, "closed"))

    def test_tokens_are_hashed(self):
        first = self.open_space()
        con = sqlite3.connect(self.store.path)
        stored = [r[0] for r in con.execute("SELECT token_hash FROM devices")]
        con.close()
        self.assertEqual(len(stored), 1)
        self.assertNotIn(first["token"], stored[0])
        self.assertEqual(stored[0], fs.digest(first["token"]))
        mode = os.stat(self.store.data_dir).st_mode & 0o777
        self.assertEqual(mode, 0o700)
        self.assertEqual(os.stat(self.store.path).st_mode & 0o777, 0o600)

    def test_auth_required(self):
        self.assertEqual(self.call("GET", "/v1/batches")[0], 401)
        self.assertEqual(self.call("GET", "/v1/batches", token="ft1_nope")[0], 401)
        first = self.open_space()
        self.assertEqual(self.call("GET", "/v1/me", token=first["token"])[1],
                         {"device": first["device"], "space": first["space"]})

    # ---- 改动包

    def test_push_and_pull(self):
        mac = self.open_space()
        phone = self.pair(mac["token"])
        self.assertEqual(phone["space"], mac["space"])
        s1 = self.call("POST", "/v1/batches", {"blob": blob("one")}, mac["token"])[1]["seq"]
        s2 = self.call("POST", "/v1/batches", {"blob": blob("two")}, phone["token"])[1]["seq"]
        self.assertLess(s1, s2)
        status, result = self.call("GET", "/v1/batches?after=0", token=phone["token"])
        self.assertEqual(status, 200)
        self.assertEqual([b["seq"] for b in result["batches"]], [s1, s2])
        self.assertEqual(result["batches"][0]["device"], mac["device"])
        self.assertEqual(base64.b64decode(result["batches"][1]["blob"]).decode(), "two")
        self.assertEqual((result["latest"], result["more"], result["reset"]), (s2, False, False))
        result = self.call("GET", "/v1/batches?after=%d" % s1, token=mac["token"])[1]
        self.assertEqual([b["seq"] for b in result["batches"]], [s2])
        result = self.call("GET", "/v1/batches?after=0&limit=1", token=mac["token"])[1]
        self.assertEqual(([b["seq"] for b in result["batches"]], result["more"]), ([s1], True))

    def test_bad_blobs(self):
        mac = self.open_space()
        for bad in [None, "", "不是base64!!", 5, "a" * (fs.MAX_BATCH + 4)]:
            status, result = self.call("POST", "/v1/batches", {"blob": bad}, mac["token"])
            self.assertEqual((status, result["error"]), (400, "bad_blob"), repr(bad)[:40])
        status, result = self.call("POST", "/v1/batches", raw=b"{oops", token=mac["token"])
        self.assertEqual((status, result["error"]), (400, "bad_json"))
        status, result = self.call("POST", "/v1/batches", raw=b"[1]", token=mac["token"])
        self.assertEqual((status, result["error"]), (400, "bad_json"))
        status, result = self.call("GET", "/v1/batches?after=abc", token=mac["token"])
        self.assertEqual((status, result["error"]), (400, "bad_after"))

    def test_spaces_are_separate(self):
        self.store.set_config("max_spaces", 2)
        a = self.call("POST", "/v1/spaces", {"name": "a"})[1]
        b = self.call("POST", "/v1/spaces", {"name": "b"})[1]
        self.call("POST", "/v1/batches", {"blob": blob("secret")}, a["token"])
        self.assertEqual(self.call("GET", "/v1/batches?after=0", token=b["token"])[1]["batches"], [])
        self.assertEqual(self.call("DELETE", "/v1/devices/" + a["device"], token=b["token"])[0], 404)

    def test_long_poll_wakes_up(self):
        mac = self.open_space()
        phone = self.pair(mac["token"])
        results = {}

        def wait():
            start = time.time()
            results["reply"] = self.call("GET", "/v1/batches?after=0&wait=20", token=phone["token"])[1]
            results["took"] = time.time() - start

        t = threading.Thread(target=wait)
        t.start()
        time.sleep(0.5)
        self.call("POST", "/v1/batches", {"blob": blob("hi")}, mac["token"])
        t.join(10)
        self.assertEqual(len(results["reply"]["batches"]), 1)
        self.assertLess(results["took"], 3)
        start = time.time()
        reply = self.call("GET", "/v1/batches?after=%d&wait=1" % results["reply"]["latest"], token=mac["token"])[1]
        self.assertEqual(reply["batches"], [])
        self.assertGreaterEqual(time.time() - start, 0.9)

    # ---- 快照

    def test_snapshot_prunes_and_resets(self):
        mac = self.open_space()
        phone = self.pair(mac["token"])
        seqs = [self.call("POST", "/v1/batches", {"blob": blob(str(i))}, mac["token"])[1]["seq"] for i in range(5)]
        self.assertEqual(self.call("GET", "/v1/snapshot", token=mac["token"])[1], {"upto": 0, "blob": None})
        status, result = self.call("PUT", "/v1/snapshot", {"upto": seqs[-1] + 10, "blob": blob("s")}, mac["token"])
        self.assertEqual((status, result["error"]), (400, "bad_upto"))
        status, result = self.call("PUT", "/v1/snapshot", {"upto": seqs[2], "blob": blob("snap")}, mac["token"])
        self.assertEqual((status, result), (200, {"ok": True, "upto": seqs[2]}))
        # 旧的快照不覆盖新的
        result = self.call("PUT", "/v1/snapshot", {"upto": seqs[1], "blob": blob("old")}, phone["token"])[1]
        self.assertEqual(result, {"ok": False, "upto": seqs[2]})
        reply = self.call("GET", "/v1/batches?after=0", token=phone["token"])[1]
        self.assertEqual((reply["reset"], reply["snapshot_upto"]), (True, seqs[2]))
        snap = self.call("GET", "/v1/snapshot", token=phone["token"])[1]
        self.assertEqual((snap["upto"], base64.b64decode(snap["blob"]).decode()), (seqs[2], "snap"))
        reply = self.call("GET", "/v1/batches?after=%d" % seqs[2], token=phone["token"])[1]
        self.assertEqual([b["seq"] for b in reply["batches"]], seqs[3:])
        # 都删掉以后 latest 还是对的
        self.call("PUT", "/v1/snapshot", {"upto": seqs[-1], "blob": blob("all")}, mac["token"])
        reply = self.call("GET", "/v1/batches?after=%d" % seqs[-1], token=phone["token"])[1]
        self.assertEqual((reply["batches"], reply["latest"], reply["reset"]), ([], seqs[-1], False))

    def test_compact_hint(self):
        mac = self.open_space()
        old = fs.COMPACT_HINT
        fs.COMPACT_HINT = 3
        try:
            for i in range(3):
                self.call("POST", "/v1/batches", {"blob": blob(str(i))}, mac["token"])
            self.assertTrue(self.call("GET", "/v1/batches?after=0", token=mac["token"])[1]["compact"])
        finally:
            fs.COMPACT_HINT = old

    # ---- 配对和设备

    def test_pairing_is_single_use(self):
        mac = self.open_space()
        code = self.call("POST", "/v1/pairings", {}, mac["token"])[1]["code"]
        self.assertEqual(len(code), fs.PAIR_LENGTH)
        # 小写、带空格和横线也认
        messy = code[:5].lower() + " - " + code[5:]
        status, first = self.call("POST", "/v1/pairings/claim", {"code": messy, "device_name": "iPhone"})
        self.assertEqual(status, 201)
        status, again = self.call("POST", "/v1/pairings/claim", {"code": code})
        self.assertEqual((status, again["error"]), (404, "bad_code"))
        devices = self.call("GET", "/v1/devices", token=first["token"])[1]["devices"]
        self.assertEqual([d["name"] for d in devices], ["Mac", "iPhone"])
        self.assertEqual([d["current"] for d in devices], [False, True])

    def test_pairing_expires(self):
        mac = self.open_space()
        code = self.call("POST", "/v1/pairings", {}, mac["token"])[1]["code"]
        with self.store.lock:
            self.store.db.execute("UPDATE pairings SET expires=?", (time.time() - 1,))
        self.assertEqual(self.call("POST", "/v1/pairings/claim", {"code": code})[0], 404)

    def test_too_many_wrong_codes(self):
        self.open_space()
        for _ in range(fs.CLAIM_FAILURES):
            self.assertEqual(self.call("POST", "/v1/pairings/claim", {"code": "AAAAAAAAAA"})[0], 404)
        status, result = self.call("POST", "/v1/pairings/claim", {"code": "AAAAAAAAAA"})
        self.assertEqual((status, result["error"]), (429, "slow_down"))

    def test_revoke(self):
        mac = self.open_space()
        phone = self.pair(mac["token"])
        self.assertEqual(self.call("DELETE", "/v1/devices/" + phone["device"], token=mac["token"])[0], 200)
        self.assertEqual(self.call("GET", "/v1/batches", token=phone["token"])[0], 401)
        self.assertEqual(self.call("DELETE", "/v1/devices/" + phone["device"], token=mac["token"])[0], 404)
        self.assertEqual(len(self.call("GET", "/v1/devices", token=mac["token"])[1]["devices"]), 1)

    def test_unknown_routes(self):
        mac = self.open_space()
        self.assertEqual(self.call("GET", "/v2/x")[0], 404)
        self.assertEqual(self.call("GET", "/v1/nothing", token=mac["token"])[0], 404)
        self.assertEqual(self.call("PUT", "/v1/batches", {}, mac["token"])[0], 404)

    # ---- 维护

    def test_backup_and_status(self):
        mac = self.open_space()
        self.call("POST", "/v1/batches", {"blob": blob("x")}, mac["token"])
        target = self.store.backup()
        self.assertTrue(os.path.exists(target))
        self.assertIsNone(self.store.backup())  # 一天一份
        con = sqlite3.connect(target)
        self.assertEqual(con.execute("SELECT COUNT(*) FROM batches").fetchone()[0], 1)
        con.close()
        status = self.store.status()
        self.assertEqual((status["spaces"], status["devices"], status["batches"]), (1, 1, 1))
        self.assertNotIn("token", json.dumps(status))

    def test_cli(self):
        data = os.path.join(self.dir, "cli")
        self.assertEqual(fs.main(["allow-spaces", "--data", data, "2"]), 0)
        store = fs.Store(data)
        self.assertEqual(store.max_spaces(), 2)
        store.close()


if __name__ == "__main__":
    unittest.main(verbosity=1)
