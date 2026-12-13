import asyncio
import hashlib
import hmac
import json
import logging
import os
import re
import secrets
import sqlite3
import subprocess
import time
from collections import defaultdict
from datetime import datetime
from urllib.parse import unquote
from uuid import UUID

import segno
from aiohttp import web

from voice import ROOT, Recorder, extract

WEB = ROOT / "web"
PREFIX = "/voice-list/"
COOKIE = "voice_session"
LIFETIME = 180 * 86400
routes = web.RouteTableDef()


def reply(data, status=200):
    return web.json_response(data, status=status)


def sign(key, expiry):
    return hmac.digest(key, expiry.encode(), "sha256").hex()


def logged_in(request):
    # Older clients have expiry.mac. New logins include a per-device nonce.
    payload, _, mac = request.cookies.get(COOKIE, "").rpartition(".")
    expiry = payload.partition(".")[0]
    return (expiry.isdecimal() and len(expiry) <= 11 and int(expiry) > time.time()
            and hmac.compare_digest(sign(request.app["secret"], payload), mac))


@web.middleware
async def private(request, handler):
    if request.path.startswith("/api/"):
        if request.method != "GET" and request.headers.get("X-Voice-List") != "1":
            return reply({"error": "无效的请求来源"}, 403)
        if request.path != "/api/login" and not logged_in(request):
            return reply({"error": "请连接设备"}, 401)
    try:
        response = await handler(request)
    except (ValueError, KeyError, TypeError) as error:
        logging.warning("input error %s", type(error).__name__)
        return reply({"error": "请检查任务内容和日期"}, 400)
    response.headers["Cache-Control"] = "no-store"
    response.headers["Referrer-Policy"] = "no-referrer"
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Content-Security-Policy"] = (
        "default-src 'self'; base-uri 'none'; frame-ancestors 'none'; object-src 'none'; "
        "img-src 'self' data:; form-action 'self'"
    )
    return response


@routes.post("/api/login")
async def login(request):
    now = time.time()
    state = request.app["access"]
    address = request.headers.get("X-Real-IP", request.remote)
    attempts = state["attempts"]
    attempts[address] = [t for t in attempts[address] if now - t < 60]
    if len(attempts[address]) >= 8:
        return reply({"error": "尝试次数过多，请一分钟后再试"}, 429)
    key = (await request.text()).strip()
    master = hmac.compare_digest(hashlib.sha256(key.encode()).hexdigest(), request.app["owner"])
    if not master:
        if not state["code"] or now >= state["until"] or not hmac.compare_digest(key.encode(), state["code"].encode()):
            attempts[address].append(now)
            return reply({"error": "连接码无效或已过期，请在已登录设备上重新生成"}, 401)
        state.update(code="", download="", until=0, paired_until=now+180)
    payload = str(int(now) + LIFETIME) + "." + secrets.token_hex(12)
    response = reply({"ok": True})
    response.set_cookie(COOKIE, payload + "." + sign(request.app["secret"], payload),
                        path=PREFIX, secure=True, httponly=True, samesite="Strict", max_age=LIFETIME)
    return response


@routes.post("/api/pair")
async def pair(request):
    code = f"{secrets.randbelow(100000000):08d}"
    receipt = secrets.token_urlsafe(20)
    request.app["access"].update(code=code, until=time.time() + 300, download="", paired_until=0,
                                 receipt=receipt, issuer=session_id(request))
    installer = request.query.get("install") == "android" and (ROOT / "suikouji.apk").is_file()
    if installer:
        ticket = secrets.token_urlsafe(24)
        request.app["access"]["download"] = ticket
        link = f"install/{ticket}/suikouji.apk"
    else:
        link = "#pair=" + code
    qr = segno.make(request.app["origin"] + PREFIX + link, error="M")
    return reply({"code": code, "image": qr.png_data_uri(scale=6), "receipt":receipt, "installer":installer})


@routes.get("/api/pair-status")
async def pair_status(request):
    state = request.app["access"]
    issuer = session_id(request)
    status = "expired"
    if (issuer == state.get("issuer")
            and hmac.compare_digest(state["receipt"],request.headers.get("X-Voice-Receipt",""))):
        if time.time() < state["paired_until"]:
            status = "paired"
        elif time.time() < state["until"]:
            status = "pending"
    return reply({"status":status})


@routes.get("/install/{ticket}/suikouji.apk")
async def android_installer(request):
    state = request.app["access"]
    if time.time() > state["until"] or not hmac.compare_digest(
            state["download"].encode(), request.match_info["ticket"].encode()):
        raise web.HTTPNotFound()
    return apk_file()


def apk_file():
    return web.FileResponse(ROOT / "suikouji.apk", headers={
        "Content-Type": "application/vnd.android.package-archive",
        "Content-Disposition": 'attachment; filename="suikouji.apk"',
    })


# Update links are download-only. They cannot sign in or replace a pairing request.
@routes.post("/api/update")
async def android_update(request):
    expires = str(int(time.time())+300)
    ticket = expires + "." + sign(request.app["secret"],"apk:"+expires)
    return reply({"url":request.app["origin"] + PREFIX + f"update/{ticket}/suikouji.apk"})


@routes.get("/update/{ticket}/suikouji.apk")
async def download_update(request):
    expires, _, mac = request.match_info["ticket"].partition(".")
    if (not expires.isdecimal() or len(expires)>11 or int(expires)<=time.time()
            or not hmac.compare_digest(mac,sign(request.app["secret"],"apk:"+expires))):
        raise web.HTTPNotFound()
    return apk_file()


def session_id(request):
    return hashlib.sha256(request.cookies[COOKIE].encode()).digest()


def sync_devices(request):
    # Only the two clients of this single-owner list are displayed.
    db = request.app["db"]
    ua = request.headers.get("User-Agent", "")
    mac = request.headers.get("X-Voice-Mac")
    android = request.headers.get("X-Voice-Android")
    kind, model = "", ""
    if android or "Android" in ua:
        kind = "android"
        if android:
            model = unquote(android)
        else:
            # Installed Android clients before 1.3 only provided a WebView UA.
            match = re.search(r"Android [^;()]+;\s*([^;()]+?) Build/", ua)
            if match and match[1] not in ("K", "wv"):
                model = match[1]
    elif mac or "Macintosh" in ua:
        kind, model = "mac", unquote(mac or "")
    with db:
        db.execute("DELETE FROM devices WHERE expires<=?", (int(time.time()),))
        if kind:
            token = session_id(request)
            old = db.execute("SELECT model FROM devices WHERE session=?", (token,)).fetchone()
            model = " ".join(model.split())[:90]
            if not old or (model and old["model"] != model and (android or mac or not old["model"])):
                expires = int(request.cookies[COOKIE].partition(".")[0])
                db.execute("INSERT OR REPLACE INTO devices VALUES (?,?,?,?)", (token,kind,model,expires))
    devices = dict(db.execute("SELECT kind,model FROM devices ORDER BY model != '', expires"))
    # The WebView and the native client use different forms of the same public
    # model number. https://www.vivo.com.cn/vivo/param/x80
    if devices.get("android","").casefold() in ("v2183a", "vivo v2183a"):
        devices["android"] = "vivo X80（V2183A）"
    return devices


@routes.post("/api/logout")
async def logout(request):
    db = request.app["db"]
    with db:
        db.execute("DELETE FROM devices WHERE session=?", (session_id(request),))
    res = reply({"ok": True})
    res.del_cookie(COOKIE, path=PREFIX)
    return res


def check_task(item):
    title = item["title"].strip()
    due = item["due"] or None
    if not title or len(title) > 500:
        raise ValueError("title")
    if due:
        fmt = "%Y-%m-%d" if len(due) == 10 else "%Y-%m-%dT%H:%M"
        if datetime.strptime(due, fmt).strftime(fmt) != due:
            raise ValueError("date")
    return title, due, int(item["urgent"])


def list_items(db):
    return [dict(row) for row in db.execute(
        "SELECT id,title,due,urgent,done,updated FROM tasks ORDER BY id DESC")]


@routes.get("/api/tasks")
async def tasks(request):
    db = request.app["db"]
    devices = sync_devices(request)
    working = request.app["progress"]["working"]
    etag = f'"{request.app["run"]}-{db.total_changes}-{working}"'
    headers = {"X-Voice-Build":request.app["web_build"],"ETag":etag}
    if request.headers.get("If-None-Match") == etag:
        return web.Response(status=304,headers=headers)
    drafts = [dict(id=row["id"], text=row["text"], working=row["id"] == working)
              for row in db.execute("SELECT * FROM drafts ORDER BY rowid DESC")]
    res = reply({"items":list_items(db), "drafts":drafts, "android":request.app["android"], "devices":devices})
    res.headers.update(headers)
    return res


def already(db, batch):
    return db.execute("SELECT count FROM batches WHERE id=?", (batch,)).fetchone()


def record(db, batch, items):
    rows = [check_task(t) for t in items]
    with db:
        db.execute("DELETE FROM drafts WHERE id=?", (batch,))
        db.execute("INSERT INTO batches VALUES (?,?)", (batch, len(rows)))
        db.executemany("INSERT INTO tasks(title,due,urgent) VALUES (?,?,?)", reversed(rows))
    return reply({"count": len(rows)})


@routes.post("/api/capture/{batch}")
async def capture(request):
    batch = str(UUID(request.match_info["batch"]))
    db = request.app["db"]
    if saved := already(db, batch):
        return reply(dict(saved))
    if request.content_type == "application/json":
        if request.app["progress"]["working"] == batch:
            return reply({"error": "这一段正在整理"}, 409)
        return record(db, batch, [await request.json()])
    body = await request.read()
    async with request.app["lock"]:
        if saved := already(db, batch):
            return reply(dict(saved))
        if request.content_type == "text/plain":
            text = body.decode().strip()
        else:
            try:
                text = await asyncio.to_thread(request.app["recorder"].transcribe, body)
            except (subprocess.SubprocessError, RuntimeError, FileNotFoundError):
                return reply({"error": "录音无法识别，请重新录一段或直接打字"}, 422)
        if not text or len(text) > 2500:
            return reply({"error": "没听清，请靠近麦克风再说一次，或改用文字"}, 422)
        # 只有转写已入库，另一台设备才显示“已收到”。提取成功后在同一事务里替换成独立任务。
        with db:
            db.execute("INSERT OR REPLACE INTO drafts VALUES (?,?)", (batch, text))
        request.app["progress"]["working"] = batch
        try:
            items = await request.app["extract"](text)
            if items:
                return record(db, batch, items)
        except (TimeoutError, RuntimeError, ValueError, KeyError, TypeError, FileNotFoundError) as error:
            logging.error("extract error %s", type(error).__name__)
            return reply({"error": "整理失败，已保留原文，可以重试或直接记下", "text": text}, 503)
        finally:
            request.app["progress"]["working"] = ""
        return reply({"error": "没听到明确的待办，改一下再试", "text": text}, 422)


@routes.delete("/api/drafts/{batch}")
async def discard_draft(request):
    batch = str(UUID(request.match_info["batch"]))
    if request.app["progress"]["working"] == batch:
        return reply({"error": "这一段正在整理"}, 409)
    db = request.app["db"]
    with db:
        db.execute("DELETE FROM drafts WHERE id=?", (batch,))
    return reply({"ok": True})


@routes.patch("/api/tasks/{id}")
async def update(request):
    data = await request.json()
    if "done" in data:
        fields, values = "done=?", (int(data["done"]),)
    else:
        fields, values = "title=?,due=?,urgent=?", check_task(data)
    db = request.app["db"]
    with db:
        cursor = db.execute(f"UPDATE tasks SET {fields}, updated=updated+1 WHERE id=? AND updated=?",
                            (*values, int(request.match_info["id"]), data["updated"]))
    if not cursor.rowcount:
        return reply({"error": "另一台设备已更新，请刷新后再改"}, 409)
    return reply({"ok": True})


@routes.delete("/api/tasks/{id}")
async def delete(request):
    db = request.app["db"]
    with db:
        cursor = db.execute("DELETE FROM tasks WHERE id=? AND updated=?",
                            (int(request.match_info["id"]), int(request.query["updated"])))
    if not cursor.rowcount:
        return reply({"error": "任务已变更，请重新查看"}, 409)
    return reply({"ok": True})


@routes.get("/{page:.*}")
async def page(request):
    page = request.match_info["page"] or "index.html"
    if page not in {"index.html", "style.css", "app.js", "icon.svg", "icon-192.png", "icon-512.png",
                    "manifest.webmanifest", "sw.js"}:
        raise web.HTTPNotFound()
    if page == "index.html":
        html = (WEB / page).read_text().replace("__WEB_BUILD__",request.app["web_build"])
        return web.Response(text=html,content_type="text/html")
    return web.FileResponse(WEB / page)


def create(dbfile, recorder, extractor=extract):
    app = web.Application(middlewares=[private], client_max_size=6 * 1024 * 1024)
    db = sqlite3.connect(dbfile)
    db.row_factory = sqlite3.Row
    db.executescript("""
        CREATE TABLE IF NOT EXISTS tasks (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL, due TEXT, urgent INTEGER NOT NULL,
            done INTEGER NOT NULL DEFAULT 0, updated INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS drafts (id TEXT PRIMARY KEY, text TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS batches (id TEXT PRIMARY KEY, count INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS devices (
            session BLOB PRIMARY KEY, kind TEXT NOT NULL, model TEXT NOT NULL, expires INTEGER NOT NULL
        );
    """)
    assets = b"".join((WEB / n).read_bytes() for n in ("index.html","style.css","app.js","sw.js"))
    manifest = ROOT / "latest.json"
    android = json.loads(manifest.read_text()) if manifest.exists() else None
    if android and hashlib.sha256((ROOT / "suikouji.apk").read_bytes()).hexdigest() != android["sha256"]:
        raise ValueError("Android release checksum mismatch")
    app.update(web_build=hashlib.sha256(assets).hexdigest()[:16], android=android, db=db, progress={"working":""}, recorder=recorder, extract=extractor, lock=asyncio.Lock(),
               secret=os.environ["SESSION_SECRET"].encode(), owner=os.environ["OWNER_HASH"],
               origin=os.environ["ORIGIN"], run=secrets.token_hex(6),
               access={"code": "", "until": 0, "attempts": defaultdict(list)})
    app.add_routes(routes)
    async def close(app):
        db.close()
    app.on_cleanup.append(close)
    return app


if __name__ == "__main__":
    os.umask(0o077)
    web.run_app(create(ROOT / "data/tasks.sqlite3", Recorder()), host="127.0.0.1",
                port=39176, access_log=None)
