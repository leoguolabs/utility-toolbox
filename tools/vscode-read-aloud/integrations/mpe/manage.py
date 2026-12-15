"""Install/remove the read-aloud controls for the verified macOS desktop build of MPE."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
from string import Template
import tempfile

ASSETS = Path(__file__).resolve().parent
EXTENSION_ID = "shd101wyy.markdown-preview-enhanced"
EXTENSIONS = Path.home() / ".vscode/extensions"
BACKUP = Path.home() / "Library/Application Support/Utility Toolbox/MPE Chapter Reader"

# These bundles are minified. Each verified build needs its own anchors and names.
BUILDS = {
    "0.8.41": {
        "hashes": {
            "out/native/extension.js": "a970998c6dae11d0b12dfe28642738438832e2a3c835c9e39d7dd2a703dc00ae",
            "crossnote/webview/preview.js": "6822f2e7c08be6b9235865c4f9ccdcbf806862faeef144be86737920bbcb8ce4",
            "crossnote/webview/preview.css": "e4216b93d610882f601bd753b9a20092035489563124a06fd6c2c6df5224aed6",
        },
        "host": b"function LFr(e,t){",
        "chapter": b"Oo=(0,q1.useCallback)(()=>{if(!A.current)return;",
        "selection": b"Jo=(0,q1.useCallback)(f1=>{",
        "menu": b'className:k?"native-vscode-menu":void 0},',
        "names": {
            "preview": "A.current", "desktop": "eo && Ji && !bs", "source": "n.current",
            "menuEvent": "f1", "menuItem": "Se", "menuIcon": "gr.default", "post": "ii",
        },
    },
    "0.8.42": {
        "hashes": {
            "out/native/extension.js": "452b580a99fda866c1c85264622760e548c94e5f7ed8c6a253df750b954e3644",
            "crossnote/webview/preview.js": "7ffc7f581a09fd7893eccaf8f88105475384351aab90e46fc9dd48764b4ef860",
            "crossnote/webview/preview.css": "e1af79861f2867587cb35727f7d358c9865670c6347c6664f6a20e6844f96da5",
        },
        "host": b"function l7r(e,t){",
        "chapter": b"st=(0,B1.useCallback)(()=>{if(!R.current)return;",
        "selection": b"Li=(0,B1.useCallback)(l1=>{",
        "menu": b'{"native-vscode-menu":D,"contexify-no-animation":!O})},',
        "names": {
            "preview": "R.current", "desktop": "It && wn && !Fo", "source": "n.current",
            "menuEvent": "l1", "menuItem": "_e", "menuIcon": "pr.default", "post": "jt",
        },
    },
}
# Known 1.3.1 and 1.4.0 files can be upgraded in place without accepting unrelated changes.
PREVIOUS = {
    "out/native/extension.js": {"96be59ecb263baeb7715d7a5cc54309426515651b85ea62ce2b7df651de617be"},
    "crossnote/webview/preview.js": {
        "b4b1911374686f67aa509a14b593a6be5d18276c9841a448e1334fe1c610f38b",
        "290d1d02944ec9096a9b8f3822708f92a9650a09b7397fc37a8285d831758c62",
    },
    "crossnote/webview/preview.css": {"8e6e13517317f114160685214e79d4d382574e4a2772c33ce866736cc4b7e4c1"},
}


def installed_mpe():
    # The registry points to the active version even if an old folder is still present.
    registry = json.loads((EXTENSIONS / "extensions.json").read_text())
    for extension in registry:
        if extension["identifier"]["id"] == EXTENSION_ID:
            return EXTENSIONS / extension["relativeLocation"]
    raise ValueError("未找到已安装的 Markdown Preview Enhanced。")


def digest(data):
    return hashlib.sha256(data).hexdigest()


def insert_after(data, anchor, code):
    if data.count(anchor) != 1:
        raise ValueError("找不到唯一的预览接入点。")
    return data.replace(anchor, anchor + code)


def patch(name, original, build):
    if name.endswith(".css"):
        return original + b"\n" + (ASSETS / "buttons.css").read_bytes()
    if name == "out/native/extension.js":
        return insert_after(original, build["host"], (ASSETS / "host.js").read_bytes())
    # MPE calls this callback after each render, including live document edits.
    buttons = (ASSETS / "buttons.js").read_bytes()
    names = build["names"]
    selection = Template((ASSETS / "menu-selection.js").read_text()).substitute(names).encode()
    menu = insert_after(original, build["selection"], selection)
    # A direct child of this menu receives react-contexify's per-open props.
    item = Template((ASSETS / "menu-item.js").read_text()).substitute(names).encode()
    menu = insert_after(menu, build["menu"], item)
    chapter = Template("""
    if ($desktop) attachChapterButtons($preview, text => {
        $post("leoReadAloudSection", [$source, text]);
    });
    """).substitute(names).encode()
    return insert_after(menu, build["chapter"], b"\n" + buttons + chapter)


def write_atomic(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        tmp = Path(f.name)
        f.write(data)
    try:
        if path.exists():
            shutil.copymode(path, tmp)
        tmp.replace(path)
    finally:
        tmp.unlink(missing_ok=True)


def main(action, directory):
    manifest = json.loads((directory / "package.json").read_text())
    version = manifest["version"]
    if f"{manifest['publisher']}.{manifest['name']}" != EXTENSION_ID or version not in BUILDS:
        raise ValueError(f"适配器仅支持 Markdown Preview Enhanced {', '.join(BUILDS)}。")
    build = BUILDS[version]
    changes = []
    for name, expected in build["hashes"].items():
        path, backup = directory / name, BACKUP / version / name
        current = path.read_bytes()
        original = backup.read_bytes() if backup.exists() else current
        if digest(original) != expected:
            raise ValueError(f"原始文件校验失败：{name}")
        modified = patch(name, original, build)
        previous = PREVIOUS.get(name, ()) if version == "0.8.41" else ()
        if current not in (original, modified) and digest(current) not in previous:
            raise ValueError(f"发现其他改动，已保留：{name}")
        target = modified if action == "install" else original
        if current != target:
            changes.append((path, current, target, backup, original))
    written = []
    try:
        for path, current, target, backup, original in changes:
            if action == "install" and not backup.exists():
                write_atomic(backup, original)
            write_atomic(path, target)
            written.append((path, current))
    except OSError:
        for path, previous in reversed(written):
            write_atomic(path, previous)
        raise
    print(f"Markdown Preview Enhanced {version} · {action} · 更新 {len(changes)} 个文件")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["install", "remove"])
    parser.add_argument("--extension-dir", type=Path)
    args = parser.parse_args()
    try:
        main(args.action, args.extension_dir or installed_mpe())
    except (ValueError, OSError) as error:
        parser.exit(1, f"{error}\n")
