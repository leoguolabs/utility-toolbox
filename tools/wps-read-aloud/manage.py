"""Install or remove the WPS Read Aloud add-in for the current macOS user."""

import argparse
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time
from urllib.request import urlopen
import xml.etree.ElementTree as ET

from service import ORIGIN, ROOT
from speech import ADAPTER, PLAYER, PROFILE


LABEL = "com.leoguo.utility.wps-read-aloud"
ADDIN = "utility-wps-read-aloud"
HOME = Path.home()
APP = Path("/Applications/wpsoffice.app")
DATA = HOME / "Library/Application Support/Utility Toolbox/WPS Read Aloud"
PLIST = HOME / "Library/LaunchAgents" / (LABEL + ".plist")
PUBLISH = HOME / (
    "Library/Containers/com.kingsoft.wpsoffice.mac/Data/.kingsoft/wps/jsaddons/publish.xml"
)
DOMAIN = f"gui/{os.getuid()}"
JOB = f"{DOMAIN}/{LABEL}"
DEFAULT_FRONTIER = ROOT / "../../../../IslaProject/FrontierTechSN"


def launchctl(*args, check=True):
    return subprocess.run(["/bin/launchctl", *args], check=check, capture_output=True, text=True)


def update_registration(enable):
    if not enable and not PUBLISH.exists():
        return
    root = ET.Element("jsplugins")
    if PUBLISH.exists():
        parser = ET.XMLParser(target=ET.TreeBuilder(insert_comments=True, insert_pis=True))
        root = ET.parse(PUBLISH, parser=parser).getroot()
        if root.tag != "jsplugins":
            raise ValueError(f"WPS 加载项配置格式无法识别，文件位于 {PUBLISH}")
    for item in list(root):
        if item.tag == "jspluginonline" and item.get("name") == ADDIN:
            root.remove(item)
    if enable:
        ET.SubElement(root, "jspluginonline", {
            "name": ADDIN, "type": "wps", "url": ORIGIN + "/",
            "enable": "enable_dev", "install": "null",
        })
    ET.indent(root, space="  ")
    PUBLISH.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=PUBLISH.parent, delete=False) as temporary:
        path = Path(temporary.name)
        ET.ElementTree(root).write(temporary, encoding="utf-8", xml_declaration=True)
    try:
        path.replace(PUBLISH)
    finally:
        path.unlink(missing_ok=True)


def stop_job():
    if launchctl("print", JOB, check=False).returncode == 0:
        launchctl("bootout", JOB)
        for _ in range(40):
            if launchctl("print", JOB, check=False).returncode != 0:
                return
            time.sleep(0.1)
        raise ValueError("上一次运行的本机朗读服务仍在退出，请稍后重试。")


def install(frontier):
    if not APP.is_dir():
        raise ValueError(f"安装脚本在 {APP} 查找 WPS Office。")
    if not all((frontier / name).is_file() for name in (ADAPTER, PROFILE)):
        raise ValueError("找不到 FrontierTechSN 的语音脚本或 Cedar 配置，请用 --frontier 指定仓库路径。")
    python = frontier / ".venv/bin/python"
    if not python.is_file():
        raise ValueError("找不到 FrontierTechSN 的 .venv/bin/python。")
    probe = subprocess.run([str(python), "-B", "-c", "from websockets.sync.client import connect"],
                           capture_output=True)
    if probe.returncode != 0:
        raise ValueError("FrontierTechSN 的 Python 环境缺少可用的 websockets。")
    DATA.mkdir(parents=True, exist_ok=True, mode=0o700)
    with tempfile.TemporaryDirectory(dir=DATA) as directory:
        player = Path(directory) / PLAYER
        build = subprocess.run(
            ["/usr/bin/swiftc", "-O", str(ROOT / "player.swift"), "-o", str(player)],
            capture_output=True, text=True,
        )
        if build.returncode != 0:
            raise ValueError(f"编译 Mac 音频播放器失败。\n{build.stderr.strip()}")
        stop_job()
        player.replace(DATA / PLAYER)
    for name in ("service.py", "speech.py", "azure_speech.py", "volcengine.py", "keychain.py"):
        shutil.copyfile(ROOT / name, DATA / name)
    shutil.copytree(ROOT / "addin", DATA / "addin", dirs_exist_ok=True)
    PLIST.parent.mkdir(parents=True, exist_ok=True)
    with PLIST.open("wb") as handle:
        plistlib.dump({
            "Label": LABEL,
            "ProgramArguments": [str(python), "-B", str(DATA / "service.py")],
            "EnvironmentVariables": {"WPS_READ_ALOUD_FRONTIER": str(frontier)},
            "RunAtLoad": True,
            "KeepAlive": True,
            "StandardOutPath": str(DATA / "service.log"),
            "StandardErrorPath": str(DATA / "service.log"),
        }, handle)
    launchctl("bootstrap", DOMAIN, str(PLIST))
    for _ in range(20):
        try:
            with urlopen(ORIGIN + "/health", timeout=1) as response:
                if response.read() == b'{"service":"wps-read-aloud"}':
                    update_registration(True)
                    print("已安装。请完全退出并重新打开 WPS，在文字文档中打开「朗读」。")
                    return
        except OSError:
            time.sleep(0.25)
    raise ValueError(f"本机朗读服务未启动，请查看 {DATA / 'service.log'}")


def uninstall():
    update_registration(False)
    stop_job()
    PLIST.unlink(missing_ok=True)
    print("已移除加载项并关闭本机服务。重新打开 WPS 后生效。")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("install", "uninstall"))
    parser.add_argument("--frontier", type=Path, default=DEFAULT_FRONTIER)
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("此安装脚本用于 macOS。")
    try:
        if args.action == "install":
            install(args.frontier.expanduser().resolve())
        else:
            uninstall()
    except subprocess.CalledProcessError as error:
        parser.exit(1, f"launchctl 操作失败。{error.stderr.strip()}\n")
    except (OSError, ValueError, ET.ParseError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
