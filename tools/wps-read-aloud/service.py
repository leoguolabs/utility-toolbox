"""Serve the WPS add-in and accept playback commands on loopback."""

from functools import partial
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import secrets
import signal
import tempfile
import threading

import azure_speech
from keychain import KEY_FORMAT
from speech import FrontierSpeech, MAX_SELECTION, PLAYER, Reader, SpeechError
from volcengine import CREDENTIAL as VOLCENGINE_CREDENTIAL, volcengine_speech


HOST = "127.0.0.1"
PORT = 13861
AUTHORITY = f"{HOST}:{PORT}"
ORIGIN = f"http://{AUTHORITY}"
ROOT = Path(__file__).resolve().parent
PROVIDERS = {
    "openai": {
        "label": "OpenAI",
        "voices": {name.lower(): name for name in (
            "Cedar", "Marin", "Alloy", "Ash", "Ballad", "Coral", "Echo", "Sage", "Shimmer", "Verse",
        )},
        "speed_range": (0.25, 1.5),
    },
    "volcengine": {
        "label": "火山引擎 · 豆包语音 2.0",
        "voices": {
            "zh_male_jieshuoxiaoming_uranus_bigtts": "解说小明 2.0 · 中文男声",
            "zh_female_liuchangnv_uranus_bigtts": "流畅女声 2.0 · 中文女声",
            "en_male_tim_uranus_bigtts": "Tim · 美式英语男声",
            "en_female_dacey_uranus_bigtts": "Dacey · 美式英语女声",
        },
        "speed_range": (0.5, 2.0),
    },
    "azure": {
        "label": "微软 Azure Speech",
        "voices": {
            azure_speech.YUNQI: "Yunqi Dragon HD Omni",
            "zh-CN-Xiaoyue:DragonHDOmniLatestNeural": "Xiaoyue Dragon HD Omni",
            "en-US-Andrew:DragonHDOmniLatestNeural": "Andrew Dragon HD Omni",
        },
        "speed_range": (1.0, 2.0),
    },
}
ASSETS = {
    "/": ("index.html", "text/html"),
    "/index.html": ("index.html", "text/html"),
    "/main.js": ("main.js", "application/javascript"),
    "/client.js": ("client.js", "application/javascript"),
    "/ribbon.xml": ("ribbon.xml", "text/xml"),
    "/settings.html": ("settings.html", "text/html"),
    "/pane.css": ("pane.css", "text/css"),
    "/settings.js": ("settings.js", "application/javascript"),
    "/progress.html": ("progress.html", "text/html"),
    "/progress.js": ("progress.js", "application/javascript"),
}


def validated_settings(values):
    def speed(value, minimum, maximum):
        if type(value) not in (int, float) or not minimum <= value <= maximum:
            raise ValueError("语速超出可用范围。")
        return float(value)

    provider = values.get("provider")
    if not isinstance(provider, str) or provider not in PROVIDERS:
        raise ValueError("请选择可用的语音平台。")
    selected_voices = values.get("voices")
    selected_speeds = values.get("tts_speeds")
    if not isinstance(selected_voices, dict) or not isinstance(selected_speeds, dict):
        raise ValueError("朗读设置格式错误。")
    voices = {}
    speeds = {}
    for name, details in PROVIDERS.items():
        voice = selected_voices.get(name)
        if not isinstance(voice, str) or voice not in details["voices"]:
            raise ValueError("请选择该平台可用的音色。")
        voices[name] = voice
        speeds[name] = speed(selected_speeds.get(name), *details["speed_range"])
    return {
        "provider": provider, "voices": voices, "tts_speeds": speeds,
        "playback_speed": speed(values.get("playback_speed"), 0.5, 2.0),
    }


def merged_settings(current, changes):
    values = {**current, **changes}
    for field in ("voices", "tts_speeds"):
        if isinstance(values[field], dict):
            values[field] = {**current[field], **values[field]}
    return validated_settings(values)


class Preferences:
    def __init__(self, path, openai_profile):
        self.path = path
        self.lock = threading.Lock()
        self.values = validated_settings({
            "provider": "openai",
            "voices": {
                "openai": openai_profile["voice"],
                "volcengine": next(iter(PROVIDERS["volcengine"]["voices"])),
                "azure": azure_speech.YUNQI,
            },
            "tts_speeds": {
                "openai": openai_profile["speed"], "volcengine": 1.0, "azure": azure_speech.DEFAULT_PACE,
            },
            "playback_speed": 1.0,
        })
        try:
            saved = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(saved, dict):
                if "tts_speed" in saved and "tts_speeds" not in saved:
                    saved["tts_speeds"] = {"openai": saved["tts_speed"]}
                self.values = merged_settings(self.values, saved)
        except FileNotFoundError:
            pass
        except (OSError, ValueError):
            print("Could not read saved speech settings; using defaults", flush=True)

    def save(self, values):
        temporary_path = None
        try:
            with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=self.path.parent,
                                             delete=False) as temporary:
                temporary_path = Path(temporary.name)
                json.dump(values, temporary)
            temporary_path.replace(self.path)
            self.values = values
        finally:
            if temporary_path is not None:
                temporary_path.unlink(missing_ok=True)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, status, body=b"", content_type="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", f"{content_type}; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Cross-Origin-Resource-Policy", "same-origin")
        self.end_headers()
        if self.command != "HEAD":
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def error(self, status, message):
        self.json_reply(status, {"error": message})

    def json_reply(self, status, data):
        self.reply(status, json.dumps(data, ensure_ascii=False).encode("utf-8"))

    def local_request(self):
        return (
            self.headers.get("Host") == AUTHORITY
            and self.headers.get("Origin") in (None, ORIGIN)
            and self.headers.get("Sec-Fetch-Site") != "cross-site"
        )

    def authorized(self):
        return hmac.compare_digest(self.headers.get("X-WPS-Read-Aloud", "").encode(),
                                   self.server.token.encode())

    def do_GET(self):
        if not self.local_request():
            self.error(403, "本机朗读服务拒绝了此请求。")
            return
        if self.path == "/health":
            self.reply(200, b'{"service":"wps-read-aloud"}')
            return
        if self.path in ("/status", "/settings"):
            if not self.authorized():
                self.error(403, "本机朗读服务拒绝了此请求。")
                return
            if self.path == "/status":
                self.json_reply(200, self.server.reader.status())
            else:
                with self.server.preferences.lock:
                    values = self.server.preferences.values
                azure_region, _ = azure_speech.credentials()
                self.json_reply(200, {
                    **values, "providers": PROVIDERS, "azure_region": azure_region,
                    "volcengine_key_saved": VOLCENGINE_CREDENTIAL.exists(),
                })
            return
        asset = ASSETS.get(self.path)
        if asset is None:
            self.reply(404)
            return
        name, content_type = asset
        data = (ROOT / "addin" / name).read_bytes()
        if name == "client.js":
            data = data.replace(b"__LOCAL_READ_ALOUD_TOKEN__", self.server.token.encode("ascii"))
        self.reply(200, data, content_type)

    do_HEAD = do_GET

    def do_POST(self):
        if not self.local_request() or not self.authorized():
            self.error(403, "本机朗读服务拒绝了此请求。")
            return
        if self.path not in ("/speak", "/stop", "/settings", "/volcengine-key", "/azure-credentials"):
            self.reply(404)
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= MAX_SELECTION * 12 + 128:
                raise ValueError
            payload = json.loads(self.rfile.read(length))
            if not isinstance(payload, dict):
                raise ValueError
        except (ValueError, OSError):
            self.error(400, "朗读请求格式错误或选区过长。")
            return
        if self.path == "/stop":
            self.server.reader.stop()
            print("Playback stopped", flush=True)
            self.reply(204)
            return
        if self.path == "/settings":
            self.save_settings(payload)
            return
        if self.path == "/volcengine-key":
            self.save_volcengine_key(payload.get("api_key"))
            return
        if self.path == "/azure-credentials":
            self.save_azure_credentials(payload)
            return
        text = payload.get("text")
        if not isinstance(text, str) or not text.strip():
            self.error(400, "请先在文档中选中要朗读的文字。")
            return
        try:
            text.encode("utf-8")
        except UnicodeError:
            self.error(400, "选区包含无法朗读的字符。")
            return
        if len(text) > MAX_SELECTION:
            self.error(413, "每次最多朗读 20,000 个字符，请缩短选区。")
            return
        with self.server.preferences.lock:
            values = self.server.preferences.values
            provider = values["provider"]
            synthesize = partial(self.server.synthesizers[provider],
                                 voice=values["voices"][provider], speed=values["tts_speeds"][provider])
            self.server.reader.start(text.strip(), synthesize)
        self.reply(202)

    def save_settings(self, payload):
        try:
            with self.server.preferences.lock:
                current = self.server.preferences.values
                values = merged_settings(current, payload)
                if values != current:
                    self.server.preferences.save(values)
                    self.server.reader.set_playback_speed(values["playback_speed"])
        except ValueError as error:
            self.error(400, str(error))
            return
        except OSError:
            self.error(500, "无法保存朗读设置。")
            return
        self.json_reply(200, values)

    def save_volcengine_key(self, value):
        if not isinstance(value, str) or not KEY_FORMAT.fullmatch(value):
            self.error(400, "请输入有效的豆包语音 API Key。")
            return
        try:
            with self.server.keychain_lock:
                VOLCENGINE_CREDENTIAL.save(value)
        except SpeechError as error:
            self.error(500, str(error))
            return
        self.reply(204)

    def save_azure_credentials(self, payload):
        region = payload.get("region")
        if not isinstance(region, str) or not azure_speech.REGION_FORMAT.fullmatch(region):
            self.error(400, "请输入 Azure 资源区域代码，例如 southeastasia。")
            return
        key = payload.get("api_key")
        try:
            with self.server.keychain_lock:
                if key == "":
                    _, key = azure_speech.credentials()
                if not azure_speech.valid_credentials(region, key):
                    self.error(400, "请输入 Azure Speech 的资源密钥。")
                    return
                azure_speech.save_credentials(region, key)
        except SpeechError as error:
            self.error(500, str(error))
            return
        self.reply(204)


def load_token():
    path = ROOT / "token"
    try:
        with open(path, "x", encoding="ascii",
                  opener=lambda name, flags: os.open(name, flags, 0o600)) as handle:
            handle.write(secrets.token_hex(32))
    except FileExistsError:
        pass
    return path.read_text(encoding="ascii").strip()


if __name__ == "__main__":
    frontier = FrontierSpeech(Path(os.environ["WPS_READ_ALOUD_FRONTIER"]))
    with ThreadingHTTPServer((HOST, PORT), Handler) as server:
        server.token = load_token()
        server.preferences = Preferences(ROOT / "settings.json", frontier.request)
        server.synthesizers = {
            "openai": frontier, "volcengine": volcengine_speech, "azure": azure_speech.azure_speech,
        }
        server.keychain_lock = threading.Lock()
        server.reader = Reader(ROOT / PLAYER, server.preferences.values["playback_speed"])

        def terminate(_signal, _frame):
            server.reader.stop()
            raise SystemExit

        signal.signal(signal.SIGTERM, terminate)
        print(f"WPS read-aloud listening on {ORIGIN}", flush=True)
        server.serve_forever()
