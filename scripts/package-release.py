#!/usr/bin/env python3
"""Package an already signed Mac 工具集.app. No upload or key export.

python3 scripts/package-release.py "Mac 工具集.app" --notes-file changes.txt
https://sparkle-project.org/documentation/publishing/
https://sparkle-project.org/documentation/customization/
"""

import argparse
from email.utils import formatdate
from hashlib import sha256
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[1]
BUNDLE_ID = "local.chen.mactoolkit"
ACCOUNT = BUNDLE_ID + ".v2"
# Legacy installations require the untouched 1.3.5 feed at the original URL.
LEGACY_SHA256 = "6c44a1afb0d5161dbc3a9076f00b7ae24128f876bfc3ed5571d9f7511087c204"
REPO = "https://github.com/ZijianChenArt/MacToolkit"
FEED = REPO + "/releases/latest/download/appcast-v2.xml"
SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE)
S = "{" + SPARKLE + "}"


def run(*argv, cwd=None):
    return subprocess.check_output(argv, cwd=cwd, text=True).strip()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def file_sha256(path):
    h = sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1_048_576), b""):
            h.update(chunk)
    return h.hexdigest()


def check_app(app, allow_adhoc=False):
    require(app.is_dir() and app.suffix == ".app", "请指定已签名的 .app")
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
    if not allow_adhoc:
        sig_info = subprocess.check_output(
            ["/usr/bin/codesign", "--display", "--verbose=2", app],
            stderr=subprocess.STDOUT, text=True
        )
        require("Authority=Developer ID Application:" in sig_info, "应用未使用 Developer ID Application 证书签名（本地测试可加 --allow-adhoc）")
        require("runtime" in sig_info, "应用未开启 Hardened Runtime")
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == BUNDLE_ID, "应用标识不匹配")
    require(info.get("SUFeedURL") == FEED, f"应用的 SUFeedURL 应为 {FEED}")
    for key in ("SUVerifyUpdateBeforeExtraction", "SURequireSignedFeed",
                "SURequireFeedBundleIdentifier"):
        require(info.get(key) is True, f"应用未开启 {key}")
    for key in ("SUEnableAutomaticChecks", "SUAutomaticallyUpdate"):
        require(info.get(key) is False, f"首次安装应默认关闭 {key}")
    for key in ("CFBundleShortVersionString", "CFBundleVersion", "LSMinimumSystemVersion"):
        val = info[key]
        require(isinstance(val, str) and re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", val), f"无效的 {key}")
    require((app / "Contents/Frameworks/Sparkle.framework/Sparkle").is_file(), "缺少 Sparkle")
    duo_license = "Contents/Resources/Duo-LICENSE.txt"
    require((app / duo_license).is_file() and not (app / duo_license).is_symlink()
            and (app / duo_license).read_bytes() == (ROOT / "Resources/Duo-LICENSE.txt").read_bytes(),
            "缺少开合动效许可文本或内容不匹配")
    # Only this project's runtime files and the signed upstream framework belong in the ZIP.
    files = {"Contents/Info.plist", "Contents/MacOS/MacToolkit", "Contents/_CodeSignature/CodeResources",
             "Contents/Resources/AppIcon.icns", "Contents/Resources/Assets.car",
             "Contents/Resources/Case.svg", "Contents/Resources/Sparkle-LICENSE.txt", duo_license}
    for path in app.rglob("*"):
        if path.is_symlink():
            require(not path.readlink().is_absolute() and path.resolve(strict=True).is_relative_to(app),
                    "应用含有指向外部的链接")
        if path.is_symlink() or not path.is_dir():
            name = path.relative_to(app).as_posix()
            require(name in files or name.startswith("Contents/Frameworks/Sparkle.framework/"),
                    f"应用内存在额外文件 {name}")
    return info


def appcast(info, notes, archive, signature, built):
    version = info["CFBundleShortVersionString"]
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "Mac 工具集"
    ET.SubElement(channel, "link").text = REPO
    ET.SubElement(channel, "description").text = "Mac 工具集版本更新"
    ET.SubElement(channel, "language").text = "zh-CN"
    ET.SubElement(channel, S + "bundleIdentifier").text = info["CFBundleIdentifier"]
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = "Mac 工具集 " + version
    ET.SubElement(item, "pubDate").text = formatdate(built, usegmt=True)
    ET.SubElement(item, S + "version").text = info["CFBundleVersion"]
    ET.SubElement(item, S + "shortVersionString").text = version
    ET.SubElement(item, S + "minimumSystemVersion").text = info["LSMinimumSystemVersion"]
    ET.SubElement(item, "description", {S + "format": "plain-text"}).text = notes
    ET.SubElement(item, "enclosure", {
        "url": f"{REPO}/releases/download/v{version}/{archive.name}",
        "length": str(archive.stat().st_size), "type": "application/octet-stream",
        S + "edSignature": signature,
    })
    ET.indent(rss)
    return ET.tostring(rss, encoding="utf-8", xml_declaration=True) + b"\n"


def main():
    parser = argparse.ArgumentParser(description="在本机打包并验证 Sparkle 更新")
    parser.add_argument("app", type=Path, help="已签名的应用路径")
    parser.add_argument("-o", "--output", type=Path, help="输出目录，默认为 work/release/<version>")
    parser.add_argument("--allow-adhoc", action="store_true", help="允许临时/开发证书签名（仅限本地测试）")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--notes", help="公开的纯文本更新说明")
    group.add_argument("--notes-file", type=Path, help="公开更新说明的 UTF-8 文本文件")
    args = parser.parse_args()
    notes = (args.notes_file.read_text("utf-8-sig") if args.notes_file else args.notes).strip()
    require(notes and not re.search(r"/Users/|file://|BEGIN [^\n]*PRIVATE KEY", notes, re.I),
            "请提供可公开的纯文本更新说明，移除本机路径和密钥")
    app = args.app.resolve()
    info = check_app(app, allow_adhoc=args.allow_adhoc)
    version = info["CFBundleShortVersionString"]
    out = (args.output or ROOT / "work/release" / version).resolve()
    require(not out.is_relative_to(app), "输出目录不能在应用内")
    tools = Path(run("/bin/bash", ROOT / "scripts/sparkle.sh", "--tools"))
    public = run(tools / "generate_keys", "--account", ACCOUNT, "-p")
    require(public and public == info["SUPublicEDKey"], "应用公钥与本机签名账户不匹配")
    signer = (tools / "sign_update", "--account", ACCOUNT)

    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".package-", dir=out) as tmp:
        stage = Path(tmp)
        archive = stage / f"MacToolkit-{version}.zip"
        feed = stage / "appcast-v2.xml"
        legacy = stage / "appcast.xml"
        legacy.write_bytes((ROOT / "scripts/appcast-1.3.5.xml").read_bytes())
        require(file_sha256(legacy) == LEGACY_SHA256, "旧版更新清单必须保留原签名和内容")
        checksums = stage / "SHA256SUMS.txt"
        # Keep framework symlinks. Omit local metadata, quarantine and ACLs.
        run("/usr/bin/ditto", "-c", "-k", "--keepParent", "--norsrc", "--noextattr",
            "--noqtn", "--noacl", app, archive)
        extracted = stage / "extracted"
        run("/usr/bin/ditto", "-x", "-k", archive, extracted)
        require(list(extracted.iterdir()) == [extracted / app.name], "ZIP 需要仅包含一个应用")
        require(check_app(extracted / app.name, allow_adhoc=args.allow_adhoc) == info, "ZIP 内的应用信息不匹配")

        signature = run(*signer, "-p", archive)
        built = (app / "Contents/MacOS/MacToolkit").stat().st_mtime
        feed.write_bytes(appcast(info, notes, archive, signature, built))
        expected = ET.parse(feed).getroot()
        run(*signer, feed)
        run(*signer, "--verify", feed)
        signed = ET.parse(feed).getroot()
        require(ET.tostring(signed) == ET.tostring(expected), "签名后的更新源内容不匹配")
        enclosure = signed.find("channel/item/enclosure")
        run(*signer, "--verify", archive, enclosure.attrib[S + "edSignature"])
        checksums.write_text("".join(f"{file_sha256(p)}  {p.name}\n"
                                     for p in (archive, feed, legacy)), encoding="ascii")
        run("/usr/bin/shasum", "-a", "256", "-c", checksums.name, cwd=stage)
        for asset in (archive, feed, legacy, checksums):
            asset.replace(out / asset.name)
    print(out)


if __name__ == "__main__":
    try:
        main()
    except (OSError, KeyError, TypeError, ValueError, ET.ParseError, plistlib.InvalidFileException,
            subprocess.CalledProcessError) as error:
        sys.exit(f"打包失败，{error}")
