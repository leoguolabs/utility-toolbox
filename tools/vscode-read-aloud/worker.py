"""Play one VS Code reading. EOF on the private pipe stops the player."""
import json
import os
from pathlib import Path
import sys
import threading
from functools import partial

RUNTIME = Path(__file__).resolve().parent / "build" / "runtime"
sys.path[:0] = [str(RUNTIME), str(next(RUNTIME.glob("websockets-*.whl")))]
from speech import FrontierSpeech, MAX_SELECTION, PLAYER, Reader


def report(state):
    print(json.dumps(state), flush=True)


def report_progress(reader, closing):
    previous = None
    while not closing.is_set():
        state = reader.status()
        if state != previous:
            report(state)
            previous = state
        if state["phase"] in ("completed", "error", "stopped"):
            return
        closing.wait(0.2)


def main():
    first = sys.stdin.readline()
    if not first:
        return
    request = json.loads(first)
    if not 0 < len(request["text"].strip()) <= MAX_SELECTION:
        raise ValueError("invalid text length")
    # This adapter accepts an explicit credential via the worker's environment.
    # The extension delivers it over stdin and the player receives a filtered env.
    os.environ["OPENAI_API_KEY"] = request.pop("key")
    speech = FrontierSpeech(RUNTIME, use_keychain=False)
    synthesize = partial(speech, voice=request["voice"], speed=request["synthesisSpeed"])
    reader = Reader(RUNTIME / PLAYER, request["playbackSpeed"])
    closing = threading.Event()
    try:
        reader.start(request["text"], synthesize)
        del first, request
        reporter = threading.Thread(target=report_progress, args=(reader, closing), daemon=True)
        reporter.start()
        for line in sys.stdin:
            command = json.loads(line)
            if isinstance(command.get("paused"), bool):
                reader.set_paused(command["paused"])
            speed = command.get("playbackSpeed")
            if isinstance(speed, (int, float)) and 0.5 <= speed <= 2:
                reader.set_playback_speed(speed)
    finally:
        closing.set()
        reader.stop()
        os.environ.pop("OPENAI_API_KEY", None)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        report({"phase": "error", "error": "无法启动本机朗读。请检查安装包和 Python 3 环境。"})
        sys.exit(1)
