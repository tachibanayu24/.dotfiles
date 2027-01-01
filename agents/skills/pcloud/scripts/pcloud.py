#!/usr/bin/env python3
"""本人の pCloud の、アプリ専用のフォルダにファイルを送る。標準ライブラリだけで動く。

    pcloud.py ls [<フォルダ>]
    pcloud.py put --to <フォルダ> [--replace] <ファイル> ...

トークンと API のホストは ~/.config/pcloud/env（PCLOUD_ENV で変更できる）から読み、画面には出さない。
"""
import argparse
import http.client
import json
import os
import secrets
import ssl
import sys
import urllib.parse
import urllib.request
from pathlib import Path

HOSTS = ("api.pcloud.com", "eapi.pcloud.com")  # 米国と欧州
FOLDER_URL = "https://my.pcloud.com/#page=filemanager&folder={}"
TIMEOUT = 600  # 秒。全体ではなく、通信が止まっている時間の上限
CHUNK = 1024 * 1024
NOT_FOUND = 2005


class PCloudError(Exception):
    def __init__(self, message, code=None):
        super().__init__(message)
        self.code = code


def ssl_context():
    ctx = ssl.create_default_context()
    if not ctx.get_ca_certs() and Path("/etc/ssl/cert.pem").exists():
        ctx = ssl.create_default_context(cafile="/etc/ssl/cert.pem")  # python.org 版の Python は証明書を持たない
    return ctx


def parts(path):
    """/ 区切りの相対パスを分ける。専用フォルダの外へ出る形と、名前に使えない文字はエラーにする"""
    names = path.strip("/").split("/")
    if any(n in ("", ".", "..") or any(c in '\\"\r\n\0' for c in n) for n in names):
        raise PCloudError(f"フォルダかファイルの名前に使えない: {path!r}")
    return names


class PCloud:
    def __init__(self, token, base):
        self.token, self.base = token, base

    def call(self, method, body, headers=None):
        req = urllib.request.Request(f"{self.base}/{method}", data=body, headers=headers or {}, method="POST")
        try:
            with urllib.request.urlopen(req, timeout=TIMEOUT, context=ssl_context()) as res:
                got = json.loads(res.read())
        except (OSError, http.client.HTTPException, ValueError) as e:
            raise PCloudError(f"pCloud の {method} に失敗した: {e}") from None
        if got.get("result") != 0:
            raise PCloudError(f"pCloud の {method} に失敗した: {got.get('result')} {got.get('error')}", got.get("result"))
        return got

    def api(self, method, **params):
        return self.call(method, urllib.parse.urlencode({"access_token": self.token, **params}).encode())

    def list(self, folder):
        return self.api("listfolder", folderid=folder)["metadata"]["contents"]

    def find(self, names):
        """フォルダの ID。無ければ PCloudError（code は NOT_FOUND）"""
        folder = 0
        for name in names:
            hit = [x for x in self.list(folder) if x["isfolder"] and x["name"] == name]
            if not hit:
                raise PCloudError(f"フォルダが無い: {'/'.join(names)}", NOT_FOUND)
            folder = hit[0]["folderid"]
        return folder

    def make(self, names):
        folder = 0
        for name in names:
            folder = self.api("createfolderifnotexists", folderid=folder, name=name)["metadata"]["folderid"]
        return folder

    def upload(self, file, folder, replace):
        mark = secrets.token_hex(16)
        size = file.stat().st_size
        # パラメーターはファイルより前に置く（uploadfile の仕様）
        head = "".join(f'--{mark}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n'
                       for k, v in (("access_token", self.token), ("folderid", folder), ("nopartial", 1),
                                    *(() if replace else (("renameifexists", 1),))))
        head += (f'--{mark}\r\nContent-Disposition: form-data; name="file"; filename="{file.name}"\r\n'
                 "Content-Type: application/octet-stream\r\n\r\n")
        first, last = head.encode(), f"\r\n--{mark}--\r\n".encode()

        def body():
            yield first
            with file.open("rb") as f:
                while True:
                    block = f.read(CHUNK)
                    if not block:
                        break
                    yield block
            yield last

        got = self.call("uploadfile", body(), {
            "Content-Type": f"multipart/form-data; boundary={mark}",
            "Content-Length": str(len(first) + size + len(last))})["metadata"][0]
        if got["size"] != size:
            raise PCloudError(f"大きさが一致しない: {file.name}（手元 {size}、pCloud {got['size']}）")
        if got["name"] != file.name:  # 事前の確認のあとに、ほかから同じ名前で送られた
            raise PCloudError(f"同じ名前のファイルができていたので、上書きせずに {got['name']} として送った: {file.name}")


def connect():
    path = Path(os.environ.get("PCLOUD_ENV") or Path.home() / ".config/pcloud/env")
    env = {}
    if path.is_file():
        for line in path.read_text().splitlines():
            key, sep, value = line.partition("=")
            if sep:
                env[key.strip()] = value.strip()
    token, host = env.get("PCLOUD_ACCESS_TOKEN"), env.get("PCLOUD_HOST")
    if not token or host not in HOSTS:
        raise PCloudError(f"{path} に PCLOUD_ACCESS_TOKEN と PCLOUD_HOST（{' か '.join(HOSTS)}）が必要")
    return PCloud(token, f"https://{host}")


def ls(cloud, path):
    folder = cloud.find(parts(path) if path.strip("/") else [])
    for x in sorted(cloud.list(folder), key=lambda x: (not x["isfolder"], x["name"])):
        print(f"{x['name']}/" if x["isfolder"] else f"{x['name']}\t{x['size']}")
    print(FOLDER_URL.format(folder))


def put(cloud, to, files, replace):
    names = parts(to)
    for f in files:
        parts(f.name)
        if not f.is_file() or not f.stat().st_size:
            raise PCloudError(f"ファイルが無いか、空: {f}")
    if len({f.name for f in files}) != len(files):
        raise PCloudError("同じ名前のファイルを一度に送れない")
    if not replace:
        try:
            there = {x["name"] for x in cloud.list(cloud.find(names))}
        except PCloudError as e:
            if e.code != NOT_FOUND:
                raise
            there = set()
        same = [f.name for f in files if f.name in there]
        if same:
            raise PCloudError(f"{to} に同じ名前のファイルがある: {'、'.join(same)}（上書きするなら --replace）")
    folder = cloud.make(names)
    for f in files:
        cloud.upload(f, folder, replace)
        print(f"送信済み: {'/'.join(names)}/{f.name}", flush=True)
    print(FOLDER_URL.format(folder))


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("ls", help="フォルダの中を一覧表示する")
    a.add_argument("folder", nargs="?", default="")
    a = sub.add_parser("put", help="ファイルを送る")
    a.add_argument("--to", required=True, metavar="<フォルダ>")
    a.add_argument("--replace", action="store_true", help="同じ名前のファイルを上書きする")
    a.add_argument("files", nargs="+", type=Path, metavar="<ファイル>")
    a = ap.parse_args(argv)
    try:
        if a.cmd == "ls":
            ls(connect(), a.folder)
        else:
            put(connect(), a.to, a.files, a.replace)
    except PCloudError as e:
        sys.exit(str(e))


if __name__ == "__main__":
    main()
