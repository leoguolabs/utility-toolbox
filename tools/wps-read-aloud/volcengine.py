"""Doubao TTS 2.0 over Volcengine's HTTP streaming API."""

import base64
from http.client import HTTPException
import json
from time import monotonic
from urllib.error import HTTPError
from urllib.request import Request, urlopen
from uuid import uuid4

from keychain import KEY_FORMAT, KeychainItem
from speech import MAX_PCM_BYTES, SAMPLE_RATE, SpeechError


URL = "https://openspeech.bytedance.com/api/v3/tts/unidirectional"
CREDENTIAL = KeychainItem("com.leoguo.utility.wps-read-aloud.volcengine")
MAX_LINE = (MAX_PCM_BYTES * 4 // 3) + 8192
BAD_AUDIO = "火山引擎返回的音频不完整，请重试。"


def volcengine_speech(text, *, voice, speed):
    key = CREDENTIAL.read()
    if not KEY_FORMAT.fullmatch(key):
        raise SpeechError("请在「朗读设置」中填写并保存火山引擎的豆包语音 API Key。")
    body = {"req_params": {
        "text": text,
        "speaker": voice,
        "audio_params": {
            "format": "pcm",
            "sample_rate": SAMPLE_RATE,
            "speech_rate": round((speed - 1) * 100),
        },
    }}
    request = Request(URL, json.dumps(body, ensure_ascii=False).encode("utf-8"), headers={
        "Content-Type": "application/json",
        "X-Api-Resource-Id": "seed-tts-2.0",
        "X-Api-Request-Id": str(uuid4()),
    })
    request.add_unredirected_header("X-Api-Key", key)
    pcm = bytearray()
    deadline = monotonic() + 180
    try:
        with urlopen(request, timeout=30) as response:
            while line := response.readline(MAX_LINE + 1):
                if monotonic() > deadline:
                    raise TimeoutError
                if len(line) > MAX_LINE:
                    raise SpeechError(BAD_AUDIO)
                if not line.strip():
                    continue
                packet = json.loads(line)
                code = packet["code"]
                if code == 20000000:
                    break
                if code != 0:
                    if code == 45000000 and "permission denied" in str(packet.get("message", "")).lower():
                        raise SpeechError("火山引擎未授权使用这个音色，请检查音色权限。")
                    if "quota" in str(packet.get("message", "")).lower():
                        raise SpeechError("火山引擎额度不足或请求过多，请检查额度后重试。")
                    raise SpeechError("火山引擎合成失败，请检查豆包语音服务后重试。")
                if packet.get("data"):
                    pcm.extend(base64.b64decode(packet["data"], validate=True))
                    if len(pcm) > MAX_PCM_BYTES:
                        raise SpeechError(BAD_AUDIO)
    except HTTPError as error:
        error.close()
        if error.code in (401, 403):
            raise SpeechError("火山引擎鉴权失败，请检查 API Key 和豆包语音合成 2.0 的权限。") from None
        if error.code == 429:
            raise SpeechError("火山引擎额度不足或请求过多，请检查额度后重试。") from None
        raise SpeechError("火山引擎服务暂时无法合成，请稍后重试。") from None
    except (ValueError, KeyError, TypeError, HTTPException):
        raise SpeechError(BAD_AUDIO) from None
    except OSError:
        raise SpeechError("无法连接火山引擎，请检查网络后重试。") from None
    if not pcm or len(pcm) % 2:
        raise SpeechError(BAD_AUDIO)
    return bytes(pcm)
