#!/usr/bin/env python3
"""pcloud スキルのスクリプトを、手元に立てた偽の API でテストする。

    python3 scripts/test-pcloud.py
"""
import contextlib
import importlib.util
import io
import json
import re
import tempfile
import threading
import unittest
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).resolve().parent.parent / "agents/skills/pcloud/scripts/pcloud.py"
spec = importlib.util.spec_from_file_location("pcloud", SCRIPT)
pcloud = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pcloud)


class Api(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        s, method = self.server, self.path[1:]
        body = self.rfile.read(int(self.headers["Content-Length"]))
        s.calls.append(method)
        out = {"result": 0}
        if method == "uploadfile":
            mark = self.headers["Content-Type"].split("boundary=")[1].encode()
            fields = {}
            for p in body.split(b"--" + mark)[1:-1]:
                head, data = p[2:-2].split(b"\r\n\r\n", 1)
                fields[re.search(rb' name="(\w+)"', head).group(1).decode()] = data
                name = re.search(rb'filename="(.+?)"', head)
            token, size = fields["access_token"].decode(), len(fields["file"]) - s.lost
            folder, name = int(fields["folderid"]), name.group(1).decode()
            if s.race:
                s.files[(folder, name)] = s.race
            if "renameifexists" in fields and (folder, name) in s.files:
                name = f"{name} (1)"
            s.files[(folder, name)] = fields["file"]
            out["metadata"] = [{"size": size, "name": name}]
        else:
            q = dict(urllib.parse.parse_qsl(body.decode()))
            token, folder = q["access_token"], int(q["folderid"])
            if method == "createfolderifnotexists":
                key = (folder, q["name"])
                s.folders.setdefault(key, len(s.folders) + 1)
                out["metadata"] = {"folderid": s.folders[key]}
            else:
                out["metadata"] = {"contents": [
                    {"isfolder": True, "name": n, "folderid": i} for (p, n), i in s.folders.items() if p == folder] + [
                    {"isfolder": False, "name": n, "size": len(d)} for (p, n), d in s.files.items() if p == folder]}
        if token != "secret-token":
            out = {"result": 2094, "error": "Invalid access token"}
        data = json.dumps(out).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


class PCloudTest(unittest.TestCase):
    def setUp(self):
        self.srv = HTTPServer(("127.0.0.1", 0), Api)
        self.srv.calls, self.srv.folders, self.srv.files, self.srv.lost, self.srv.race = [], {}, {}, 0, None
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.addCleanup(self.srv.server_close)
        self.addCleanup(self.srv.shutdown)
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.cloud = pcloud.PCloud("secret-token", f"http://127.0.0.1:{self.srv.server_port}")

    def file(self, name, data=b"data"):
        f = self.dir / name
        f.write_bytes(data)
        return f

    def run_main(self, *args):
        out = io.StringIO()
        with mock.patch.object(pcloud, "connect", lambda: self.cloud), contextlib.redirect_stdout(out):
            pcloud.main([str(a) for a in args])
        return out.getvalue()

    def test_put_makes_folders_and_sends_bytes(self):
        data = bytes(range(256)) * 5000 + b"\r\n--"
        out = self.run_main("put", "--to", "docs/2027", self.file("資料 1.pdf", data), self.file("b.txt"))
        self.assertEqual(self.srv.folders, {(0, "docs"): 1, (1, "2027"): 2})
        self.assertEqual(self.srv.files, {(2, "資料 1.pdf"): data, (2, "b.txt"): b"data"})
        self.assertIn("送信済み: docs/2027/資料 1.pdf", out)
        self.assertIn("folder=2", out)

    def test_same_name_sends_nothing_without_replace(self):
        self.run_main("put", "--to", "docs", self.file("a.txt", b"old"))
        new = self.file("a.txt", b"new")
        with self.assertRaisesRegex(SystemExit, "--replace"):
            self.run_main("put", "--to", "docs", self.file("b.txt"), new)
        self.assertEqual(self.srv.files, {(1, "a.txt"): b"old"})
        self.run_main("put", "--to", "docs", "--replace", new)
        self.assertEqual(self.srv.files, {(1, "a.txt"): b"new"})

    def test_file_created_after_check_is_not_overwritten(self):
        self.srv.race = b"other"
        with self.assertRaisesRegex(SystemExit, "上書きせずに"):
            self.run_main("put", "--to", "docs", self.file("a.txt", b"mine"))
        self.assertEqual(self.srv.files, {(1, "a.txt"): b"other", (1, "a.txt (1)"): b"mine"})

    def test_bad_input_never_reaches_api(self):
        ok = self.file("a.txt")
        (self.dir / "sub").mkdir()
        for args in ((("--to", "../x"), ok), (("--to", ""), ok), (("--to", "a//b"), ok),
                     (("--to", "docs"), self.file("empty", b"")), (("--to", "docs"), self.dir / "none"),
                     (("--to", "docs"), self.dir / "sub"), (("--to", "docs"), ok, ok)):
            with self.subTest(args=args), self.assertRaises(SystemExit):
                self.run_main("put", *args[0], *args[1:])
        self.assertEqual(self.srv.calls, [])

    def test_size_mismatch_is_an_error(self):
        self.srv.lost = 1
        with self.assertRaisesRegex(SystemExit, "大きさが一致しない"):
            self.run_main("put", "--to", "docs", self.file("a.txt"))

    def test_api_error_does_not_show_token(self):
        self.cloud.token = "wrong-token"
        with self.assertRaises(SystemExit) as e:
            self.run_main("put", "--to", "docs", self.file("a.txt"))
        self.assertIn("2094", str(e.exception))
        self.assertNotIn("wrong-token", str(e.exception))
        self.assertEqual(self.srv.files, {})

    def test_ls(self):
        self.run_main("put", "--to", "docs", self.file("a.txt"))
        self.assertIn("docs/\n", self.run_main("ls"))
        self.assertIn("a.txt\t4\n", self.run_main("ls", "docs"))
        with self.assertRaisesRegex(SystemExit, "フォルダが無い"):
            self.run_main("ls", "none")

    def test_connect_reads_env_file(self):
        env = self.file("env", b"PCLOUD_ACCESS_TOKEN=t\nPCLOUD_HOST=eapi.pcloud.com\n")
        with mock.patch.dict("os.environ", {"PCLOUD_ENV": str(env)}):
            c = pcloud.connect()
            self.assertEqual((c.token, c.base), ("t", "https://eapi.pcloud.com"))
            env.write_text("PCLOUD_ACCESS_TOKEN=t\nPCLOUD_HOST=example.com\n")
            with self.assertRaises(pcloud.PCloudError):
                pcloud.connect()


if __name__ == "__main__":
    unittest.main()
