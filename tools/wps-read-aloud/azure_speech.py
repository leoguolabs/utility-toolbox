"""Read documents through the Azure Speech REST API used by FrontierTechSN."""

from getpass import getuser
from http.client import HTTPException
import json
import os
import re
from urllib.error import HTTPError
from urllib.request import Request, urlopen
from xml.sax.saxutils import escape, quoteattr

from keychain import KEY_FORMAT, KeychainItem
from speech import MAX_PCM_BYTES, SAMPLE_RATE, SpeechError, pcm_frames


YUNQI = "zh-CN-Yunqi:DragonHDOmniLatestNeural"
DEFAULT_PACE = 1.4
REGION_FORMAT = re.compile(r"[a-z][a-z0-9]{0,62}")
CREDENTIAL = KeychainItem("com.leoguolabs.goo.azure-speech", account=getuser())
INVALID_XML = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\ufffe\uffff]")


def credentials():
    saved = CREDENTIAL.read()
    if saved:
        try:
            record = json.loads(saved)
            region = record["region"].strip().lower()
            key = record["key"].strip()
            if valid_credentials(region, key):
                return region, key
        except (ValueError, KeyError, TypeError, AttributeError):
            pass
    region = os.environ.get("AZURE_SPEECH_REGION", "").strip().lower()
    key = os.environ.get("AZURE_SPEECH_KEY", "").strip()
    return (region, key) if valid_credentials(region, key) else ("", "")


def valid_credentials(region, key):
    return (
        isinstance(region, str) and REGION_FORMAT.fullmatch(region) is not None
        and isinstance(key, str) and KEY_FORMAT.fullmatch(key) is not None
    )


def save_credentials(region, key):
    CREDENTIAL.save(json.dumps({"key": key, "region": region}, separators=(",", ":")))


def azure_speech(text, *, voice, speed):
    region, key = credentials()
    if not region:
        raise SpeechError("请在「朗读设置」中填写并保存 Azure Speech 的资源区域和密钥。")
    text = INVALID_XML.sub("", text)
    if not text.strip():
        raise SpeechError("选区不包含 Azure Speech 可朗读的文字。")
    locale = "-".join(voice.split("-", 2)[:2])
    # Dragon HD Omni uses cfg_scale as a pacing control, not a playback multiplier.
    pace = "" if speed == DEFAULT_PACE else f' parameters="cfg_scale={speed:g}"'
    ssml = (
        f'<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang={quoteattr(locale)}>'
        f'<voice name={quoteattr(voice)}{pace}>{escape(text)}</voice></speak>'
    )
    request = Request(
        f"https://{region}.tts.speech.microsoft.com/cognitiveservices/v1",
        data=ssml.encode("utf-8"),
        headers={
            "Content-Type": "application/ssml+xml",
            "X-Microsoft-OutputFormat": f"riff-{SAMPLE_RATE // 1000}khz-16bit-mono-pcm",
            "User-Agent": "WPS-Read-Aloud",
        },
    )
    request.add_unredirected_header("Ocp-Apim-Subscription-Key", key)
    try:
        with urlopen(request, timeout=60) as response:
            limit = MAX_PCM_BYTES + 4096  # Allow space for RIFF headers.
            audio = response.read(limit + 1)
    except HTTPError as error:
        error.close()
        message = {
            400: "Azure Speech 拒绝了朗读请求，请检查音色在该资源区域是否可用。",
            401: "Azure Speech 鉴权失败，请核对资源密钥和区域。",
            403: "Azure Speech 无法访问，请检查资源权限、服务层级和计费状态。",
            429: "Azure Speech 请求过多或额度不足，请稍后重试。",
        }.get(error.code, "Azure Speech 暂时无法合成，请稍后重试。")
        raise SpeechError(message) from None
    except (OSError, HTTPException):
        raise SpeechError("无法连接 Azure Speech，请检查网络后重试。") from None
    if len(audio) > limit:
        raise SpeechError("Azure Speech 返回的单段音频太长，请缩短选区。")
    return pcm_frames(audio, "Azure Speech")
