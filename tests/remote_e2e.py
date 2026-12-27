"""End-to-end tests of remote sessions (Windows), with a local Brynify server.

FastChat runs as a separate copy (its own FASTCHAT_DATA_DIR, so it starts beside a FastChat already running) and
this script is the account's other computer:

  host       FastChat shares its conversations; this script lists them, watches one, sends messages, sees the
             response stream in, answers a command approval, fetches a long message whole, and stops a response.
  controller this script shares a made-up conversation; FastChat opens it from Remote sessions, shows it, sends a
             message, answers an approval, and closes an approval that was answered "on the host".

Windows are driven with Win32 messages only (no keystrokes or clicks). The model is a small mock served here.

    python tests/remote_e2e.py --exe build/codex-ninja-vs18/FastChat.exe --tests build/codex-ninja-vs18/fastchat_tests.exe
        (--info FILE: a running tests/brynify_local.py's info file; otherwise --brynify-src and --brynify-python start one)
"""

import argparse
import base64
import ctypes
import ctypes.wintypes as wt
import hashlib
import http.server
import json
import os
import shutil
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request

FAILURES = []


def check(cond, what):
    print(("  ok    " if cond else "  FAIL  ") + what, flush=True)
    if not cond:
        FAILURES.append(what)
    return cond


def wait_for(fn, timeout=30, step=0.2):
    end = time.time() + timeout
    while time.time() < end:
        v = fn()
        if v:
            return v
        time.sleep(step)
    return None


# ---------------------------------------------------------------------------------------------------------------
# A mock model (OpenAI-style chat completions, streamed)
# ---------------------------------------------------------------------------------------------------------------

LONG_TEXT = "".join("Line %d of a long answer.\n" % i for i in range(1, 1400))  # about 34 KB


class MockModel(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def do_GET(self):
        body = json.dumps({"data": [{"id": "mock-model"}]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        length = int(self.headers.get("Content-Length", 0))
        body = json.loads(self.rfile.read(length) or b"{}")
        if not self.path.endswith("/chat/completions"):
            return self.do_GET()
        msgs = body.get("messages", [])
        last_user = ""
        tool_after = None
        for m in msgs:
            if m.get("role") == "user":
                c = m.get("content")
                last_user = c if isinstance(c, str) else " ".join(p.get("text", "") for p in c if isinstance(p, dict))
                tool_after = None
            elif m.get("role") == "tool":
                tool_after = m.get("content")
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Transfer-Encoding", "chunked")  # so each piece arrives as it is sent
        self.end_headers()

        def raw(data):
            self.wfile.write(b"%x\r\n%s\r\n" % (len(data), data))
            self.wfile.flush()

        def chunk(delta, finish=None):
            data = {"id": "x", "object": "chat.completion.chunk", "model": "mock-model",
                    "choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}
            raw(("data: " + json.dumps(data) + "\n\n").encode())

        try:
            text = last_user.lower()
            if "run" in text and tool_after is None:
                chunk({"role": "assistant", "content": ""})
                chunk({"tool_calls": [{"index": 0, "id": "call_run", "type": "function",
                                       "function": {"name": "run_command",
                                                    "arguments": json.dumps({"command": "echo remote-ok"})}}]})
                chunk({}, "tool_calls")
            elif "run" in text:
                chunk({"role": "assistant", "content": "Ran it: " + ("remote-ok" if "remote-ok" in (tool_after or "") else "?")})
                chunk({}, "stop")
            elif "long" in text:
                for i in range(0, len(LONG_TEXT), 4000):
                    chunk({"content": LONG_TEXT[i:i + 4000]})
                chunk({}, "stop")
            elif "slow" in text:
                for i in range(60):
                    chunk({"content": "slow %d. " % i})
                    time.sleep(0.3)
                chunk({}, "stop")
            else:
                for i in range(8):
                    chunk({"content": "Hello from the mock, part %d. " % i})
                    time.sleep(0.25)
                chunk({}, "stop")
            raw(b"data: [DONE]\n\n")
            self.wfile.write(b"0\r\n\r\n")
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
            pass  # stopped


class ThreadingServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


# ---------------------------------------------------------------------------------------------------------------
# Brynify, as the account's other computer
# ---------------------------------------------------------------------------------------------------------------

class Brynify:
    def __init__(self, url, key, token="", device=""):
        self.url, self.key, self.token, self.device = url, key, token, device

    def call(self, method, path, body=None, timeout=40):
        headers = {"X-Game-Key": self.key, "Accept": "application/json"}
        if self.token:
            headers["X-Player-Token"] = self.token
        if self.device:
            headers["X-Device-Id"] = self.device
        data = None
        if body is not None:
            headers["Content-Type"] = "application/json"
            data = json.dumps(body).encode()
        req = urllib.request.Request(self.url + "/api/v1/game" + path, data=data, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.status, json.loads(r.read() or b"{}")
        except urllib.error.HTTPError as e:
            return e.code, json.loads(e.read() or b"{}")

    def login(self, user, password):
        s, d = self.call("POST", "/auth/login", {"username": user, "password": password})
        assert s == 200, d
        self.token = d["player_token"]
        return self.token

    def ask(self, to, action, data, timeout=30):
        s, d = self.call("POST", "/requests", {"to": to, "action": action, "data": data, "want_reply": True,
                                               "ttl": timeout + 10, "wait": min(timeout, 25)})
        if s >= 300:
            return False, d
        r = d["requests"][0]
        end = time.time() + timeout
        while r["status"] not in ("replied", "expired") and time.time() < end:
            s, r = self.call("GET", "/requests/%s?wait=%d" % (r["id"], max(1, min(25, int(end - time.time())))))
        if r.get("status") != "replied":
            return False, {"error": "no answer"}
        return r.get("ok", True), (r.get("reply") if r.get("ok", True) else {"error": r.get("error")})


class Watcher:
    """What a controller keeps of one conversation, as FastChat's does."""

    def __init__(self, bfy, device, conv):
        self.bfy, self.device, self.conv = bfy, device, conv
        self.messages, self.count, self.initial = [], 0, True
        self.turn, self.text, self.reasoning, self.rev = -1, "", "", ""
        self.running, self.prompt, self.outcome, self.saw_stream = False, None, "", False
        self.status = ""
        self.generation = -1

    def step(self, wait=20):
        data = {"conv": self.conv, "initial": self.initial, "count": self.count,
                "after": self.messages[-1]["id"] if self.messages and self.count else 0,
                "turn": self.turn, "text_len": len(self.text.encode()), "reasoning_len": len(self.reasoning.encode()),
                "rev": self.rev, "wait": wait, "generation": self.generation}
        ok, r = self.bfy.ask(self.device, "fastchat.watch", data, 30)
        if not ok:
            raise RuntimeError("watch failed: %s" % r)
        self.initial = False
        self.generation = r.get("generation", -1)
        if r.get("reset"):
            self.messages = list(r["messages"])
            self.count = r.get("omitted", 0) + len(self.messages)
        else:
            self.messages += r["messages"]
            self.count += len(r["messages"])
            if r["messages"] and any(m["role"] == "assistant" for m in r["messages"]):
                self.text = ""
        self.running = r["running"]
        self.status = r.get("status", "")
        s = r.get("stream")
        if s:
            if s["turn"] != self.turn:
                self.turn, self.text, self.reasoning = s["turn"], "", ""
            t = self.text.encode()[:s["text_from"]].decode("utf-8", "replace")
            self.text = t + s["text"]
            if s["text"]:
                self.saw_stream = True
        self.prompt = r.get("prompt")
        self.outcome = r.get("outcome", "")
        self.rev = "" if r.get("more") else r["rev"]
        return r

    def until(self, cond, timeout=60):
        end = time.time() + timeout
        while time.time() < end:
            self.step()
            if cond(self):
                return True
        return False


# ---------------------------------------------------------------------------------------------------------------
# Windows, through Win32 messages
# ---------------------------------------------------------------------------------------------------------------

user32 = ctypes.WinDLL("user32", use_last_error=True)
WNDENUMPROC = ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)
user32.SendMessageTimeoutW.argtypes = [wt.HWND, wt.UINT, wt.WPARAM, wt.LPARAM, wt.UINT, wt.UINT, ctypes.POINTER(ctypes.c_size_t)]
user32.PostMessageW.argtypes = [wt.HWND, wt.UINT, wt.WPARAM, wt.LPARAM]
user32.GetMenu.restype = wt.HMENU
user32.GetMenu.argtypes = [wt.HWND]
user32.GetSubMenu.restype = wt.HMENU
user32.GetSubMenu.argtypes = [wt.HMENU, ctypes.c_int]
user32.GetMenuItemCount.argtypes = [wt.HMENU]
user32.GetMenuStringW.argtypes = [wt.HMENU, wt.UINT, wt.LPWSTR, ctypes.c_int, wt.UINT]
WM_SETTEXT, WM_GETTEXT, WM_GETTEXTLENGTH, WM_CLOSE, WM_COMMAND = 0x0C, 0x0D, 0x0E, 0x10, 0x111
LB_GETTEXT, LB_GETTEXTLEN, LB_GETCOUNT, LB_SETCURSEL = 0x189, 0x18A, 0x18B, 0x186


def send(hwnd, msg, wparam=0, lparam=0):
    out = ctypes.c_size_t()
    user32.SendMessageTimeoutW(hwnd, msg, wparam, lparam, 0x0002, 5000, ctypes.byref(out))
    return out.value


def text_of(hwnd):
    n = send(hwnd, WM_GETTEXTLENGTH)
    buf = ctypes.create_unicode_buffer(n + 1)
    send(hwnd, WM_GETTEXT, n + 1, ctypes.addressof(buf))
    return buf.value


def class_of(hwnd):
    buf = ctypes.create_unicode_buffer(256)
    user32.GetClassNameW(hwnd, buf, 256)
    return buf.value


def windows_of(pid):
    found = []

    def cb(h, _):
        p = wt.DWORD()
        user32.GetWindowThreadProcessId(h, ctypes.byref(p))
        if p.value == pid and user32.IsWindowVisible(h):
            found.append(h)
        return True
    user32.EnumWindows(WNDENUMPROC(cb), 0)
    return found


def window_titled(pid, title, timeout=20, exact=False):
    return wait_for(lambda: next((h for h in windows_of(pid)
                                  if (text_of(h) == title if exact else title in text_of(h))), None), timeout)


def children(hwnd):
    found = []

    def cb(h, _):
        found.append(h)
        return True
    user32.EnumChildWindows(hwnd, WNDENUMPROC(cb), 0)
    return found


def child(hwnd, cls, text=None, index=0, visible=True):
    hits = [h for h in children(hwnd) if cls.lower() in class_of(h).lower() and (text is None or text_of(h) == text)
            and (not visible or user32.IsWindowVisible(h))]
    return hits[index] if len(hits) > index else None


def list_rows(lb):
    rows = []
    for i in range(send(lb, LB_GETCOUNT)):
        n = send(lb, LB_GETTEXTLEN, i)
        buf = ctypes.create_unicode_buffer(n + 2)
        send(lb, LB_GETTEXT, i, ctypes.addressof(buf))
        rows.append(buf.value)
    return rows


def click(button):
    """Press a button as the system does: WM_COMMAND BN_CLICKED to its parent (posted: it may open a dialog)."""
    ident = user32.GetDlgCtrlID(button)
    user32.PostMessageW(user32.GetParent(button), WM_COMMAND, ident & 0xFFFF, button)


def menu_command(frame, ident):
    """A command as an accelerator key sends it (no keys are pressed)."""
    user32.PostMessageW(frame, WM_COMMAND, (1 << 16) | ident, 0)


def menu_items(frame):
    """Every item in a window's menu bar, as "Menu > Item" (tabs and accelerators kept)."""
    items = []
    bar = user32.GetMenu(frame)
    for i in range(max(0, user32.GetMenuItemCount(bar))):
        top = ctypes.create_unicode_buffer(256)
        user32.GetMenuStringW(bar, i, top, 256, 0x400)
        sub = user32.GetSubMenu(bar, i)
        for j in range(max(0, user32.GetMenuItemCount(sub))):
            buf = ctypes.create_unicode_buffer(256)
            user32.GetMenuStringW(sub, j, buf, 256, 0x400)
            items.append(top.value + " > " + buf.value)
    return items


def set_text(hwnd, text):
    buf = ctypes.create_unicode_buffer(text)
    send(hwnd, WM_SETTEXT, 0, ctypes.addressof(buf))


# Command ids (wxID_HIGHEST is 6000 in the wxWidgets FastChat uses): src/ui/main_frame.cpp and
# src/ui/conversation_frame.cpp.
ID_REMOTE = 6015
ID_STOP = 6103
ID_REGENERATE = 6107
ID_RENAME = 6111
ID_NEXT_EFFORT = 6169
ID_MSG_VIEW = 6171
ID_MSG_DELETE = 6179


# ---------------------------------------------------------------------------------------------------------------
# FastChat, as a separate copy
# ---------------------------------------------------------------------------------------------------------------

def start_fastchat(exe, data_dir, brynify, token, device, host, mock_url):
    settings = {
        "general": {"defaultProviderId": "mock", "autoTitle": False, "commandApproval": "ask", "confirmDeletes": True},
        "speech": {"enabled": False},
        "sounds": {"enabled": False},
        "updates": {"checkAutomatically": False},
        "providers": [{"id": "mock", "kind": "openrouter", "name": "Mock", "baseUrl": mock_url + "/openai",
                       "apiKey": "mock-key", "defaultModel": "mock-model", "enabled": True}],
        "remote": {"username": "tess", "token": token, "deviceId": device, "deviceName": "E2E " + device,
                   "host": host},
    }
    with open(os.path.join(data_dir, "settings.json"), "w", encoding="utf-8") as f:
        json.dump(settings, f)
    env = dict(os.environ, FASTCHAT_DATA_DIR=data_dir, FASTCHAT_BRYNIFY_URL=brynify.url,
               FASTCHAT_BRYNIFY_KEY=brynify.key)
    return subprocess.Popen([exe], env=env)


def close_fastchat(proc):
    for h in windows_of(proc.pid):
        if text_of(h) == "FastChat":
            user32.PostMessageW(h, WM_CLOSE, 0, 0)
    try:
        proc.wait(20)
    except subprocess.TimeoutExpired:
        proc.kill()


# ---------------------------------------------------------------------------------------------------------------
# FastChat as the host
# ---------------------------------------------------------------------------------------------------------------

def test_host(args, info, mock_url, work):
    print("FastChat shares its conversations:")
    data = os.path.join(work, "host")
    os.makedirs(data)
    out = subprocess.run([args.tests, "--make-remote-db", data, "mock"], capture_output=True, text=True,
                         env=dict(os.environ, FASTCHAT_DATA_DIR=data))
    ids = out.stdout.split()
    chat_id, code_id = int(ids[1]), int(ids[3])
    host_token = Brynify(info["url"], info["key"]).login("tess", "password-tess")
    me = Brynify(info["url"], info["key"], device="py-controller")
    me.login("tess", "password-tess")
    proc = start_fastchat(args.exe, data, me, host_token, "e2e-host", True, mock_url)
    try:
        def online():
            s, d = me.call("GET", "/devices")
            return any(x["device_id"] == "e2e-host" and x["online"] for x in d.get("devices", []))
        if not check(wait_for(online, 40), "it says it is here, under its device id"):
            return
        ok, listed = me.ask("e2e-host", "fastchat.list", {})
        titles = {c["title"]: c for c in listed.get("conversations", [])} if ok else {}
        check(ok and "Remote chat test" in titles and "Remote code test" in titles, "lists its conversations")
        check(ok and titles.get("Remote chat test", {}).get("count") == 2, "with their message counts")
        check(ok and listed.get("device") == "E2E e2e-host", "and its name")

        w = Watcher(me, "e2e-host", chat_id)
        r = w.step()
        check(r.get("reset") and [m["content"] for m in w.messages] == ["An earlier question", "An earlier answer"],
              "watching a closed conversation brings its messages")
        check(r.get("model") == "mock-model" and r.get("provider") == "Mock", "and its model and provider")
        t0 = time.time()
        r = w.step(wait=2)
        check(time.time() - t0 >= 1.5 and not r["messages"], "a watch with nothing new waits, then says nothing new")

        ok, sent = me.ask("e2e-host", "fastchat.send", {"conv": chat_id, "text": "hello there"})
        check(ok and sent.get("sent") and not sent.get("queued"), "a message is sent there")
        done = w.until(lambda s: not s.running and s.messages and s.messages[-1]["role"] == "assistant"
                       and "Hello from the mock, part 7" in s.messages[-1]["content"], 60)
        check(done, "the response arrives")
        check(w.saw_stream, "streaming in as it is written")
        check(any(m["role"] == "user" and m["content"] == "hello there" for m in w.messages), "after the message sent")
        check(w.outcome == "done", "and it says it is done")
        check(w.messages[-1].get("name") == "mock-model", "with the model's name")

        ok, listed = me.ask("e2e-host", "fastchat.list", {})
        check(ok and any(c["id"] == chat_id and c["open"] for c in listed["conversations"]),
              "the conversation opened there to answer")

        # A command, approved from here
        c = Watcher(me, "e2e-host", code_id)
        c.step()
        me.ask("e2e-host", "fastchat.send", {"conv": code_id, "text": "please run it"})
        asked = c.until(lambda s: s.prompt is not None, 40)
        check(asked and c.prompt.get("kind") == "approve" and c.prompt.get("command")
              and "echo remote-ok" in c.prompt.get("what", ""), "a command waits for approval, and says which")
        if asked:
            ok, answer = me.ask("e2e-host", "fastchat.answer",
                                {"conv": code_id, "prompt": c.prompt["id"], "answer": {"allow": True}})
            check(ok and answer.get("answered"), "approving it from here counts")
            ok, again = me.ask("e2e-host", "fastchat.answer",
                               {"conv": code_id, "prompt": c.prompt["id"], "answer": {"allow": True}})
            check(not ok and "already" in (again or {}).get("error", ""), "a second answer is turned down")
            ran = c.until(lambda s: not s.running and s.messages and "Ran it: remote-ok" in s.messages[-1]["content"], 40)
            check(ran, "the command ran and the model saw its output")
            check(any(m["role"] == "tool" and "remote-ok" in m["content"] for m in c.messages), "its output is there too")
            check(c.prompt is None, "nothing waits any more")

        # A long response comes cut, and whole on asking
        me.ask("e2e-host", "fastchat.send", {"conv": chat_id, "text": "something long"})
        w.until(lambda s: not s.running and s.messages[-1]["role"] == "assistant" and s.messages[-1].get("cut"), 60)
        last = w.messages[-1]
        check(last.get("cut") and len(last["content"].encode()) <= 12 * 1024, "a long message comes cut short")
        whole, offset = "", 0
        for _ in range(20):
            ok, piece = me.ask("e2e-host", "fastchat.message", {"conv": chat_id, "id": last["id"], "offset": offset})
            if not ok:
                break
            whole += piece["text"]
            offset += len(piece["text"].encode())
            if piece["done"]:
                break
        full = json.loads(whole) if whole else {}
        check(full.get("content") == LONG_TEXT and not full.get("cut"), "and whole when asked for, a piece at a time")

        # Stopping
        me.ask("e2e-host", "fastchat.send", {"conv": chat_id, "text": "go slow"})
        check(w.until(lambda s: s.running and s.text, 30), "a slow response is under way")
        ok, _ = me.ask("e2e-host", "fastchat.stop", {"conv": chat_id})
        check(ok and w.until(lambda s: not s.running, 30) and w.outcome == "stopped", "stopping it from here stops it")

        ok, err = me.ask("e2e-host", "fastchat.watch", {"conv": 99999, "initial": True})
        check(not ok and "not on" in err.get("error", ""), "a conversation it does not have is refused")
        ok, err = me.ask("e2e-host", "fastchat.teleport", {})
        check(not ok and "does not know" in err.get("error", ""), "so is an action it does not know")

        # Its providers and models
        ok, models = me.ask("e2e-host", "fastchat.models", {})
        check(ok and any(p["id"] == "mock" for p in models.get("providers", [])), "it lists its providers")
        ok, pm = me.ask("e2e-host", "fastchat.models", {"provider": "mock"})
        check(ok and any(m["id"] == "mock-model" for m in pm.get("models", [])), "and a provider's models")

        # A new conversation, made from here
        folder = os.path.join(data, "made-here")
        ok, made = me.ask("e2e-host", "fastchat.new", {"title": "Made from afar", "type": "code", "folder": folder,
                                                       "provider": "mock", "model": "mock-model"})
        check(ok and made.get("conv") and os.path.isdir(folder), "a new code conversation is made there, with its folder")
        n = Watcher(me, "e2e-host", made.get("conv", 0))
        r = n.step()
        check(r.get("title") == "Made from afar" and r.get("type") == "code" and r.get("folder") == folder,
              "and is there to watch")
        perms = [p["key"] for p in r.get("details", {}).get("permissions", [])]
        check("auto" in perms and "ask" in perms, "with the permission modes it has")
        ok, err = me.ask("e2e-host", "fastchat.new", {"type": "code", "folder": ""})
        check(not ok and "folder" in err.get("error", ""), "a code conversation needs a folder")

        # Changing it
        ok, _ = me.ask("e2e-host", "fastchat.set", {"conv": made["conv"], "title": "Renamed from afar", "pinned": True,
                                                    "system_prompt": "Be brief.", "temperature": 0.5, "max_tokens": 100,
                                                    "web_tools": False, "permission": "auto"})
        r = n.step(wait=1)
        d = r.get("details", {})
        st = d.get("settings", {})
        check(ok and r.get("title") == "Renamed from afar" and d.get("pinned") and d.get("permission") == "auto",
              "renamed, pinned, and its mode changed")
        check(st.get("system_prompt") == "Be brief." and st.get("temperature") == 0.5 and st.get("max_tokens") == 100
              and st.get("web_tools") is False, "and its own settings set")
        ok, _ = me.ask("e2e-host", "fastchat.set", {"conv": made["conv"], "system_prompt": None, "temperature": None})
        r = n.step(wait=1)
        check(ok and r["details"]["settings"]["system_prompt"] is None and r["details"]["settings"]["temperature"] is None,
              "and back to the defaults")
        ok, err = me.ask("e2e-host", "fastchat.set", {"conv": made["conv"], "provider": "nope"})
        check(not ok and "provider" in err.get("error", ""), "a provider it does not have is refused")
        ok, err = me.ask("e2e-host", "fastchat.set", {"conv": made["conv"], "permission": "flying"})
        check(not ok, "so is a mode it does not have")

        # A file sent with a message, in pieces
        text = "remote attachment line\n" * 4000
        raw = text.encode()
        upload = "f" * 32
        for off in range(0, len(raw), 36 * 1024):
            ok, _ = me.ask("e2e-host", "fastchat.upload", {"upload": upload, "name": "notes.txt", "offset": off,
                                                           "data": base64.b64encode(raw[off:off + 36 * 1024]).decode()})
        ok, err = me.ask("e2e-host", "fastchat.upload", {"upload": "g" * 32, "name": "x.txt", "offset": 5, "data": ""})
        check(not ok, "a piece out of order is refused")
        ok, sent = me.ask("e2e-host", "fastchat.send", {"conv": chat_id, "text": "what does the file say",
                                                        "attachments": [{"upload": upload, "name": "notes.txt"}]})
        check(ok, "a message goes with a file sent in pieces")
        w.until(lambda s: not s.running and s.messages[-1]["role"] == "assistant", 40)
        mine = [m for m in w.messages if m["role"] == "user"][-1]
        check("notes.txt" in mine["content"] and "remote attachment line" in mine["content"], "and the file is in it there")
        ok, err = me.ask("e2e-host", "fastchat.send", {"conv": chat_id, "text": "again",
                                                       "attachments": [{"upload": upload, "name": "notes.txt"}]})
        check(not ok, "a file is used once")

        # Editing messages
        before = w.count
        last = w.messages[-1]
        ok, _ = me.ask("e2e-host", "fastchat.edit", {"conv": chat_id, "op": "delete", "id": last["id"]})
        w.step(wait=1)
        check(ok and w.count == before - 1 and w.messages[-1]["id"] != last["id"], "a message deleted from here goes")
        mine = [m for m in w.messages if m["role"] == "user"][-1]
        ok, _ = me.ask("e2e-host", "fastchat.edit", {"conv": chat_id, "op": "truncate_from", "id": mine["id"]})
        w.step(wait=1)
        check(ok and all(m["id"] != mine["id"] for m in w.messages), "edit and resend takes it and what follows")
        old = w.messages[-1]["content"] if w.messages else ""
        ok, _ = me.ask("e2e-host", "fastchat.edit", {"conv": chat_id, "op": "regenerate"})
        # (The new response can take the old one's id: the watcher must still see it is new.)
        check(ok and w.until(lambda s: not s.running and s.messages and s.messages[-1]["role"] == "assistant"
                             and s.messages[-1]["content"] != old, 40), "regenerating from here brings the new response over")
        ok, err = me.ask("e2e-host", "fastchat.edit", {"conv": made["conv"], "op": "compact"})
        check(not ok and "not enough" in err.get("error", ""), "compacting too little is refused")
        ok, err = me.ask("e2e-host", "fastchat.edit", {"conv": chat_id, "op": "delete", "id": 999999})
        check(not ok, "deleting a message that is not there is refused")
        ok, _ = me.ask("e2e-host", "fastchat.edit", {"conv": chat_id, "op": "clear"})
        w.step(wait=1)
        check(ok and w.count == 0, "clearing it from here clears it")

        ok, acct = me.ask("e2e-host", "fastchat.account", {"conv": chat_id})
        acct = acct or {}
        check((ok and acct.get("title") == "Account: Mock" and "text" in acct) or (not ok and "account details" in acct.get("error", "")),
              "its provider's account details come over (or why not)")

        ok, _ = me.ask("e2e-host", "fastchat.delete", {"conv": made["conv"]})
        ok2, listed = me.ask("e2e-host", "fastchat.list", {})
        check(ok and ok2 and all(c["id"] != made["conv"] for c in listed["conversations"]), "a conversation deleted from here goes")

        # Shared with another account: to watch, then to control
        owner = Brynify(info["url"], info["key"], token=host_token, device="e2e-host")
        s_, d_ = owner.call("POST", "/devices/e2e-host/shares", {"username": "other", "access": "view"})
        check(s_ == 201, "it is shared with another account")
        them = Brynify(info["url"], info["key"])
        them.login("other", "password-other")
        ok, listed = them.ask("e2e-host", "fastchat.list", {})
        check(ok and listed.get("access") == "view" and listed.get("conversations"), "who it is shared with sees its conversations")
        tw = Watcher(them, "e2e-host", chat_id)
        r = tw.step()
        check(r.get("access") == "view", "and may watch them")
        ok, err = them.ask("e2e-host", "fastchat.send", {"conv": chat_id, "text": "hello from them"})
        check(not ok and "watch only" in err.get("error", ""), "but not write in them")
        ok, err = them.ask("e2e-host", "fastchat.new", {"type": "chat"})
        check(not ok, "nor make new ones")
        owner.call("PATCH", "/devices/e2e-host/shares/other", {"access": "control"})
        ok, _ = them.ask("e2e-host", "fastchat.send", {"conv": chat_id, "text": "hello from them"})
        check(ok and tw.until(lambda s: not s.running and s.messages and s.messages[-1]["role"] == "assistant", 40),
              "with full control, they can write in them")
        owner.call("DELETE", "/devices/e2e-host/shares/other")
        ok, _ = them.ask("e2e-host", "fastchat.list", {}, timeout=5)
        check(not ok, "and once it is no longer shared, nothing")

        # Removed from another computer: FastChat signs out here, and does not come back by itself
        s_, _ = me.call("DELETE", "/devices/e2e-host?sign_out=true")
        time.sleep(8)
        s2, d2 = me.call("GET", "/devices")
        check(s_ == 200 and s2 == 200 and all(x["device_id"] != "e2e-host" for x in d2["devices"]),
              "removed from another computer, it stays off the list")
        with open(os.path.join(data, "settings.json"), encoding="utf-8") as f:
            check(not json.load(f)["remote"].get("token"), "and is signed out")
    finally:
        close_fastchat(proc)


# ---------------------------------------------------------------------------------------------------------------
# FastChat as the controller
# ---------------------------------------------------------------------------------------------------------------

class FakeHost:
    """This script sharing one made-up conversation, as FastChat on another computer would."""

    def __init__(self, info, user="tess", device="py-host", name="Python host", share_with=None):
        self.bfy = Brynify(info["url"], info["key"], device=device)
        self.bfy.login(user, "password-" + user)
        s, d = self.bfy.call("POST", "/devices", {"name": name, "platform": "linux", "app_version": "0.1.0"})
        assert s == 201, d
        if share_with:
            s, d = self.bfy.call("POST", "/devices/%s/shares" % device, {"username": share_with[0], "access": share_with[1]})
            assert s == 201, d
        self.sets, self.edits, self.news = [], [], []
        self.lock = threading.Condition()
        self.messages = [
            {"id": 1, "role": "user", "content": "Earlier fake question", "created": int(time.time()) - 60},
            {"id": 2, "role": "assistant", "content": "Earlier fake answer", "name": "Fake model",
             "created": int(time.time()) - 50},
            {"id": 3, "role": "assistant", "content": "Long one " + "x" * 12000, "name": "Fake model", "cut": True,
             "created": int(time.time()) - 40},
        ]
        self.full = {3: "Long one " + "x" * 50000}
        self.running, self.turn, self.text, self.prompt, self.outcome = False, 0, "", None, ""
        self.sent, self.answers, self.stops = [], [], 0
        self.stop_flag = False
        self.signed_out = False
        threading.Thread(target=self.listen, daemon=True).start()

    def rev(self):
        state = json.dumps([len(self.messages), self.running, self.turn, self.text, self.prompt, self.outcome])
        return hashlib.sha1(state.encode()).hexdigest()[:16]

    def changed(self):
        with self.lock:
            self.lock.notify_all()

    def listen(self):
        while not self.stop_flag:
            s, d = self.bfy.call("GET", "/inbox?wait=10")
            if s == 401:  # removed
                self.signed_out = True
                return
            for req in d.get("requests", []) if s == 200 else []:
                threading.Thread(target=self.handle, args=(req,), daemon=True).start()

    def reply(self, req, data, ok=True, error=""):
        self.bfy.call("POST", "/requests/%s/reply" % req["id"], {"data": data, "ok": ok, "error": error})

    def watch_reply(self, frm):
        with self.lock:
            have = frm.get("count", 0)
            reset = frm.get("initial", True) or have > len(self.messages)
            msgs = self.messages if reset else self.messages[have:]
            r = {"protocol": 1, "rev": self.rev(), "title": "Fake conversation", "type": "code", "folder": "/tmp/x",
                 "model": "Fake model", "provider": "Fake provider", "provider_kind": "openrouter",
                 "status_bar": ["Fake model on Fake provider", "Context 1K", "", ""], "running": self.running,
                 "status": "Responding" if self.running else "Ready", "running_tool": "", "outcome": self.outcome,
                 "error": "", "prompt": self.prompt, "count": len(self.messages), "messages": msgs, "more": False,
                 "details": {"effort": "", "effort_levels": ["low", "high"], "effort_default": "Medium",
                             "permission": "", "approval": "ask", "pinned": False,
                             "permissions": [{"key": "", "label": "&Default (Ask each time)"},
                                             {"key": "ask", "label": "Ask each time"},
                                             {"key": "auto", "label": "Run without asking"}],
                             "settings": {"system_prompt": None, "default_system_prompt": "", "temperature": None,
                                          "max_tokens": None, "web_tools": None, "default_web_tools": True}}}
            if reset:
                r["reset"], r["omitted"] = True, 0
            if self.running:
                same = not frm.get("initial") and frm.get("turn") == self.turn
                start = min(frm.get("text_len", 0), len(self.text.encode())) if same else 0
                r["stream"] = {"turn": self.turn, "name": "Fake model", "text_from": start,
                               "text": self.text.encode()[start:].decode(), "reasoning_from": 0, "reasoning": ""}
            return r

    def handle(self, req):
        action, data = req["action"], req.get("data") or {}
        if action == "fastchat.list":
            return self.reply(req, {"protocol": 1, "device": "Python host", "conversations": [
                {"id": 5, "title": "Fake conversation", "type": "code", "folder": "/tmp/x", "model": "Fake model",
                 "updated": int(time.time()), "count": len(self.messages), "pinned": False, "open": True,
                 "busy": self.running, "waiting": self.prompt is not None}]})
        if action == "fastchat.watch":
            with self.lock:
                if not data.get("initial", True) and data.get("rev") == self.rev():
                    self.lock.wait(min(15, data.get("wait", 15)))
            return self.reply(req, self.watch_reply(data))
        if action == "fastchat.send":
            self.sent.append(data.get("text"))
            self.reply(req, {"sent": True, "queued": False})
            threading.Thread(target=self.respond, args=(data.get("text"),), daemon=True).start()
            return
        if action == "fastchat.answer":
            self.answers.append(data)
            with self.lock:
                ok = self.prompt is not None and data.get("prompt") == self.prompt["id"]
                if ok:
                    self.prompt = None
                    self.lock.notify_all()
            return self.reply(req, {"answered": True} if ok else {}, ok, "" if ok else "That was already answered.")
        if action == "fastchat.stop":
            self.stops += 1
            return self.reply(req, {"stopping": True})
        if action == "fastchat.set":
            self.sets.append(data)
            return self.reply(req, {"changed": True})
        if action == "fastchat.edit":
            self.edits.append(data)
            with self.lock:
                if data.get("op") == "delete":
                    self.messages = [m for m in self.messages if m["id"] != data.get("id")]
                    self.lock.notify_all()
            return self.reply(req, {"done": True})
        if action == "fastchat.models":
            if data.get("provider"):
                return self.reply(req, {"models": [{"id": "fake-1", "name": "Fake One"}]})
            return self.reply(req, {"providers": [{"id": "fp", "name": "Fake provider", "kind": "openrouter",
                                                   "default_model": "Fake One"}],
                                    "default": "Fake One on Fake provider", "code_folder": ""})
        if action == "fastchat.new":
            self.news.append(data)
            return self.reply(req, {"conv": 6, "title": data.get("title") or "New", "type": data.get("type", "chat")})
        if action == "fastchat.message":
            text = json.dumps({"id": data["id"], "role": "assistant", "content": self.full.get(data["id"], ""),
                               "name": "Fake model"})
            raw = text.encode()
            off = data.get("offset", 0)
            piece = raw[off:off + 20000].decode("utf-8", "ignore")
            return self.reply(req, {"text": piece, "offset": off, "total": len(raw),
                                    "done": off + len(piece.encode()) >= len(raw)})
        self.reply(req, {}, False, "unknown")

    def respond(self, text):
        with self.lock:
            self.messages.append({"id": len(self.messages) + 1, "role": "user", "content": text,
                                  "created": int(time.time())})
            self.running, self.turn, self.text, self.outcome = True, self.turn + 1, "", ""
            self.lock.notify_all()
        for part in ["Fake reply ", "streaming ", "in parts."]:
            time.sleep(0.6)
            with self.lock:
                self.text += part
                self.lock.notify_all()
        with self.lock:
            self.messages.append({"id": len(self.messages) + 1, "role": "assistant", "content": self.text,
                                  "name": "Fake model", "created": int(time.time())})
            self.running, self.outcome, self.text = False, "done", ""
            self.lock.notify_all()

    def ask(self, pid, what):
        with self.lock:
            self.prompt = {"id": pid, "kind": "approve", "command": True, "title": "Run command",
                           "question": "Run this command?", "what": what, "yes": "&Run", "no": "&Don't run"}
            self.lock.notify_all()

    def withdraw(self):
        with self.lock:
            self.prompt = None
            self.lock.notify_all()


def test_controller(args, info, mock_url, work):
    print("FastChat reaches a conversation on another computer:")
    host = FakeHost(info)
    data = os.path.join(work, "controller")
    os.makedirs(data)
    token = Brynify(info["url"], info["key"]).login("tess", "password-tess")
    bfy = Brynify(info["url"], info["key"])
    proc = start_fastchat(args.exe, data, bfy, token, "e2e-controller", False, mock_url)
    try:
        main = window_titled(proc.pid, "FastChat", exact=True)
        if not check(main is not None, "FastChat starts"):
            return
        items = menu_items(main)
        check(any(i.startswith("&File > &Remote sessions...") and "Ctrl+Shift+D" in i for i in items),
              "the File menu has Remote sessions, with Ctrl+Shift+D")
        user32.PostMessageW(main, WM_COMMAND, ID_REMOTE, 0)  # as choosing File > Remote sessions does
        rw = window_titled(proc.pid, "Remote sessions - FastChat")
        if not check(rw is not None, "choosing it opens Remote sessions"):
            return
        devices = wait_for(lambda: child(rw, "ListBox", index=0))
        convs = child(rw, "ListBox", index=1)
        check(wait_for(lambda: any("Python host" in r and "online" in r for r in list_rows(devices)), 30),
              "it lists the other computer, online")
        # Choose it (another computer may still be listed from the host test).
        row = next(i for i, r in enumerate(list_rows(devices)) if r.startswith("Python host"))
        send(devices, LB_SETCURSEL, row)
        user32.PostMessageW(user32.GetParent(devices), WM_COMMAND, (1 << 16) | user32.GetDlgCtrlID(devices), devices)
        check(wait_for(lambda: any("Fake conversation" in r for r in list_rows(convs)), 30),
              "and that computer's conversations")
        if not any("Fake conversation" in r for r in list_rows(convs)):
            print("    computers:", list_rows(devices), "| conversations:", list_rows(convs))
        check(not any(r.startswith("E2E e2e-controller") for r in list_rows(devices)), "but not itself")
        click(child(rw, "Button", "&Open"))
        cw = window_titled(proc.pid, "Fake conversation on Python host - FastChat")
        if not check(cw is not None, "the conversation opens, named for where it is"):
            return
        msgs = child(cw, "ListBox", index=0)
        rows = wait_for(lambda: [r for r in list_rows(msgs) if "Earlier fake" in r] and list_rows(msgs), 20) or []
        check(any(r.startswith("You: Earlier fake question") for r in rows), "with its messages: yours")
        check(any(r.startswith("Fake model: Earlier fake answer") for r in rows), "and the model's, by its name")

        # The long message, whole
        long_row = next((i for i, r in enumerate(rows) if "Long one" in r), -1)
        send(msgs, LB_SETCURSEL, long_row)
        menu_command(cw, ID_MSG_VIEW)
        view = window_titled(proc.pid, "Fake model", 20, exact=True)
        box = view and child(view, "Edit")
        check(box is not None and len(text_of(box)) >= 50000, "viewing a cut message brings it over whole")
        if view:
            user32.PostMessageW(view, WM_CLOSE, 0, 0)
            wait_for(lambda: window_titled(proc.pid, "Fake model", 1, exact=True) is None, 10)

        # Writing in it
        edit = child(cw, "Edit", index=0)
        set_text(edit, "Hello from the controller")
        click(child(cw, "Button", "&Send"))
        check(wait_for(lambda: "Hello from the controller" in host.sent, 20), "a message written here is sent there")
        check(wait_for(lambda: any(r.startswith("Fake model: Fake reply streaming in parts.") for r in list_rows(msgs)), 30),
              "and the response appears here")
        check(text_of(edit) == "", "the box is empty again")

        # Stopping
        host.running = True
        host.changed()
        wait_for(lambda: any("Responding" in text_of(h) or "Fake model:" in text_of(h) for h in [cw]), 3)
        time.sleep(1.5)
        menu_command(cw, ID_STOP)
        check(wait_for(lambda: host.stops >= 1, 20), "stopping here asks there")
        with host.lock:
            host.running, host.outcome = False, "stopped"
            host.lock.notify_all()

        # An approval, answered here
        host.ask("p1", "echo fake")
        dlg = window_titled(proc.pid, "Run command", 30, exact=True)
        check(dlg is not None, "an approval there is asked here too")
        if dlg:
            box = child(dlg, "Edit")
            check(box is not None and "echo fake" in text_of(box), "showing the command")
            click(child(dlg, "Button", "&Run"))
            check(wait_for(lambda: any(a.get("prompt") == "p1" and a["answer"].get("allow") for a in host.answers), 20),
                  "and answering it here answers it there")
            check(wait_for(lambda: window_titled(proc.pid, "Run command", 1, exact=True) is None, 10), "the dialog closes")

        # Another, answered there first: it goes away here
        host.ask("p2", "echo second")
        dlg = window_titled(proc.pid, "Run command", 30, exact=True)
        check(dlg is not None, "a second approval is asked here")
        time.sleep(1)
        host.withdraw()
        check(wait_for(lambda: window_titled(proc.pid, "Run command", 1, exact=True) is None, 20),
              "answered there first, it closes here by itself")
        time.sleep(1)
        check(not any(a.get("prompt") == "p2" for a in host.answers), "without answering it again")

        # Changing it from here
        menu_command(cw, ID_NEXT_EFFORT)
        check(wait_for(lambda: any(x.get("effort") == "low" for x in host.sets), 20), "the next reasoning effort is set there")
        menu_command(cw, ID_REGENERATE)
        check(wait_for(lambda: any(x.get("op") == "regenerate" for x in host.edits), 20), "regenerating asks there")
        rows = list_rows(msgs)
        row = next((i for i, r in enumerate(rows) if r.startswith("Fake model: Earlier fake answer")), -1)
        send(msgs, LB_SETCURSEL, row)
        menu_command(cw, ID_MSG_DELETE)
        ask = window_titled(proc.pid, "Delete", 20, exact=True)
        if check(ask is not None, "deleting a message asks first"):
            click(child(ask, "Button", "&Yes"))
        check(wait_for(lambda: any(x.get("op") == "delete" and x.get("id") == 2 for x in host.edits), 20),
              "then deletes it there")
        check(wait_for(lambda: not any("Earlier fake answer" in r for r in list_rows(msgs)), 20), "and it goes from the list here")
        menu_command(cw, ID_RENAME)
        dlg = window_titled(proc.pid, "Rename conversation", 20, exact=True)
        if check(dlg is not None, "renaming asks for the name"):
            set_text(child(dlg, "Edit"), "Renamed here")
            click(child(dlg, "Button", "OK"))
        check(wait_for(lambda: any(x.get("title") == "Renamed here" for x in host.sets), 20), "and renames it there")

        # A new conversation on that computer, from Remote sessions
        click(child(rw, "Button", "Ne&w conversation..."))
        dlg = window_titled(proc.pid, "New conversation on Python host", 20, exact=True)
        if check(dlg is not None, "a new conversation can be started there"):
            set_text(child(dlg, "Edit"), "Started from here")
            click(child(dlg, "Button", "OK"))
        check(wait_for(lambda: any(x.get("title") == "Started from here" and x.get("type") == "chat" for x in host.news), 20),
              "it is made there")
        check(wait_for(lambda: len([h for h in windows_of(proc.pid) if "on Python host - FastChat" in text_of(h)]) >= 2, 20),
              "and opens here")

        # A computer another account shares with this one, to watch only
        viewer = FakeHost(info, user="other", device="py-viewer", name="Their computer", share_with=("tess", "view"))
        try:
            click(child(rw, "Button", "&Refresh"))
            check(wait_for(lambda: any(r.startswith("Their computer, other's, shared with you to watch") for r in list_rows(devices)), 30),
                  "a computer shared with you is listed, saying whose and how far")
            row = next(i for i, r in enumerate(list_rows(devices)) if r.startswith("Their computer"))
            send(devices, LB_SETCURSEL, row)
            user32.PostMessageW(user32.GetParent(devices), WM_COMMAND, (1 << 16) | user32.GetDlgCtrlID(devices), devices)
            check(wait_for(lambda: any("Fake conversation" in r for r in list_rows(convs)), 30), "its conversations are listed")
            click(child(rw, "Button", "&Open"))
            vw = window_titled(proc.pid, "Fake conversation on Their computer - FastChat")
            if check(vw is not None, "and open"):
                vmsgs = child(vw, "ListBox", index=0)
                check(wait_for(lambda: any("Earlier fake question" in r for r in list_rows(vmsgs)), 20), "to read")
                set_text(child(vw, "Edit", index=0), "Should not go")
                click(child(vw, "Button", "&Send"))
                time.sleep(3)
                check(not viewer.sent, "but what is written here does not go there")
                viewer.ask("pv", "echo watched")
                time.sleep(4)
                check(window_titled(proc.pid, "Run command", 1, exact=True) is None, "and approvals there are not asked here")
            click(child(rw, "Button", "Remove &that computer..."))
            box = window_titled(proc.pid, "Remove computer", 20, exact=True)
            if check(box is not None and child(box, "Button", "&Yes") is None, "it is its owner's to remove, and it says so"):
                user32.PostMessageW(box, WM_CLOSE, 0, 0)
                wait_for(lambda: window_titled(proc.pid, "Remove computer", 1, exact=True) is None, 10)
            check(not viewer.signed_out, "so it stays")
        finally:
            viewer.stop_flag = True

        # Removing one of the account's own computers
        row = next(i for i, r in enumerate(list_rows(devices)) if r.startswith("Python host"))
        send(devices, LB_SETCURSEL, row)
        click(child(rw, "Button", "Remove &that computer..."))
        ask = window_titled(proc.pid, "Remove computer", 20, exact=True)
        if check(ask is not None, "removing a computer asks first"):
            click(child(ask, "Button", "&Yes"))
        check(wait_for(lambda: not any(r.startswith("Python host") for r in list_rows(devices)), 20), "then it goes from the list")
        check(wait_for(lambda: host.signed_out, 20), "and is signed out there")
        check(wait_for(lambda: not any("on Python host - FastChat" in text_of(h) for h in windows_of(proc.pid)), 10),
              "its open conversations close here")
    finally:
        host.stop_flag = True
        close_fastchat(proc)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", required=True)
    ap.add_argument("--tests", required=True, help="fastchat_tests.exe (prepares the host's database)")
    ap.add_argument("--info", help="a running tests/brynify_local.py's info file")
    ap.add_argument("--brynify-src", help="to start one: the Brynify source folder")
    ap.add_argument("--brynify-python", default=sys.executable, help="a Python with the Brynify server's dependencies")
    ap.add_argument("--only", choices=["host", "controller"])
    args = ap.parse_args()
    args.exe, args.tests = os.path.abspath(args.exe), os.path.abspath(args.tests)
    work = tempfile.mkdtemp(prefix="fastchat-remote-")
    server = None
    try:
        if args.info:
            info = json.load(open(args.info, encoding="utf-8"))
        else:
            info_path = os.path.join(work, "brynify.json")
            server = subprocess.Popen([args.brynify_python, os.path.join(os.path.dirname(__file__), "brynify_local.py"),
                                       "--src", args.brynify_src, "--data", os.path.join(work, "brynify"),
                                       "--port", "8752", "--info", info_path])
            wait_for(lambda: os.path.exists(info_path), 30)
            time.sleep(1.5)
            info = json.load(open(info_path, encoding="utf-8"))
        mock = ThreadingServer(("127.0.0.1", 0), MockModel)
        threading.Thread(target=mock.serve_forever, daemon=True).start()
        mock_url = "http://127.0.0.1:%d" % mock.server_address[1]
        if args.only in (None, "host"):
            test_host(args, info, mock_url, work)
        if args.only in (None, "controller"):
            test_controller(args, info, mock_url, work)
    finally:
        if server:
            server.terminate()
        shutil.rmtree(work, ignore_errors=True)
    print("%d failed" % len(FAILURES) + ("" if not FAILURES else ": " + "; ".join(FAILURES)))
    return 1 if FAILURES else 0


if __name__ == "__main__":
    sys.exit(main())
