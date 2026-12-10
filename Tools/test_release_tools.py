"""Release command regression checks; no signing keys, network or user data."""
import base64
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parent.parent
OFFICIAL_FEED = "https://github.com/Wuyeh/Kinetic/releases/latest/download/appcast.xml"
SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"


def sparkle_bin():
    """Sparkle's command line tools from a resolved package, or KINETIC_SPARKLE_BIN."""
    configured = os.environ.get("KINETIC_SPARKLE_BIN")
    if configured:
        return Path(configured)
    for base in (ROOT / ".build", ROOT.parent):
        for tool in sorted(base.glob("*/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast")):
            return tool.parent
    return None


class ReleaseToolsTests(unittest.TestCase):
    def setUp(self):
        (ROOT / ".build").mkdir(exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(dir=ROOT / ".build", prefix="release-tools-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.tools = self.root / "Tools" / "UpdateRelease"
        self.tools.mkdir(parents=True)
        self.script = self.tools / "build_release.sh"
        shutil.copy2(ROOT / "Tools/UpdateRelease/build_release.sh", self.script)
        (self.root / "Kinetic.xcodeproj").mkdir()
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.record = self.root / "arguments.json"
        mock = self.bin / "xcodebuild"
        mock.write_text("#!/usr/bin/python3\nimport json,os,sys\n"
                        "with open(os.environ['KINETIC_QA_ARGUMENTS'], 'w') as f: json.dump(sys.argv[1:], f)\n"
                        "sys.exit(1)\n")
        mock.chmod(0o755)
        self.home = self.root / "home"  # No real signing key is ever read.
        self.home.mkdir()
        self.env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}", HOME=str(self.home),
                        KINETIC_QA_ARGUMENTS=str(self.record))

    def add_fake_key(self):
        key = self.home / "Library/Application Support/Kinetic Release/update_ed25519.key"
        key.parent.mkdir(parents=True)
        key.write_text("not a real key\n")

    def run_build(self, *arguments):
        return subprocess.run(["/bin/zsh", str(self.script), str(self.root / "output"), *arguments],
                              env=self.env, text=True, capture_output=True)

    def test_missing_option_values_are_rejected_before_build(self):
        for option in ("--feed", "--notary-profile", "--derived-data", "--download-prefix", "--release-notes"):
            with self.subTest(option=option):
                result = self.run_build(option)
                self.assertEqual(result.returncode, 64, result.stderr)
                self.assertFalse(self.record.exists())

    def test_invalid_feed_and_notary_without_developer_id_do_not_build(self):
        for arguments in (("--feed", "http://example.invalid/appcast.xml"),
                          ("--notary-profile", "test-profile"),
                          ("--download-prefix", "http://example.invalid/"),
                          ("--no-feed", "--download-prefix", "https://example.invalid/"),
                          ("--no-feed", "--release-notes", "notes.md")):
            with self.subTest(arguments=arguments):
                result = self.run_build(*arguments)
                self.assertEqual(result.returncode, 64, result.stderr)
                self.assertFalse(self.record.exists())

    def test_official_feed_is_the_default_and_needs_the_signing_key(self):
        result = self.run_build()
        self.assertEqual(result.returncode, 66, result.stderr)
        self.assertIn("--no-feed", result.stderr)
        self.assertFalse(self.record.exists())
        self.add_fake_key()
        result = self.run_build()
        self.assertEqual(result.returncode, 1)  # Deliberate mock failure must stop packaging.
        self.assertIn(f"KINETIC_UPDATE_FEED_URL={OFFICIAL_FEED}", json.loads(self.record.read_text()))

    def test_no_feed_builds_without_update_address(self):
        result = self.run_build("--no-feed")
        self.assertEqual(result.returncode, 1)
        self.assertIn("KINETIC_UPDATE_FEED_URL=", json.loads(self.record.read_text()))

    def test_checkout_project_is_used_without_private_workspace(self):
        result = self.run_build("--no-feed")
        self.assertEqual(result.returncode, 1)  # Deliberate mock failure must stop packaging.
        arguments = json.loads(self.record.read_text())
        self.assertEqual(arguments[arguments.index("-project") + 1], str(self.root / "Kinetic.xcodeproj"))
        self.assertNotIn("-workspace", arguments)
        self.assertEqual(arguments[arguments.index("-derivedDataPath") + 1],
                         str(self.root / ".build/DerivedData-Merged"))
        self.assertIn("ARCHS=arm64", arguments)
        self.assertIn("CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO", arguments)
        self.assertFalse((self.root / "output/Kinetic.app").exists())

    def test_explicit_cache_and_developer_id_are_passed_to_build(self):
        cache = self.root / "alternate-cache"
        result = self.run_build("--no-feed", "--derived-data", str(cache), "--developer-id")
        self.assertEqual(result.returncode, 1)
        arguments = json.loads(self.record.read_text())
        self.assertEqual(arguments[arguments.index("-derivedDataPath") + 1], str(cache))
        self.assertIn("CODE_SIGN_IDENTITY=Developer ID Application", arguments)
        self.assertIn("OTHER_CODE_SIGN_FLAGS=--timestamp", arguments)

    def test_release_check_without_app_has_clear_usage(self):
        result = subprocess.run(["/bin/zsh", str(ROOT / "Tools/release_check.sh")],
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 64)
        self.assertIn("用法", result.stderr)

    def test_dmg_style_places_app_and_applications_around_arrow(self):
        style = ROOT / "Tools/UpdateRelease/DMG"
        settings = {"defines": {"app": "/tmp/Kinetic.app", "background": str(style / "background.png")}}
        exec(compile((style / "dmg_settings.py").read_text(), "dmg_settings.py", "exec"), settings, settings)
        self.assertEqual(settings["files"], [("/tmp/Kinetic.app", "Kinetic.app")])
        self.assertEqual(settings["symlinks"], {"Applications": "/Applications"})
        app_x, app_y = settings["icon_locations"]["Kinetic.app"]
        apps_x, apps_y = settings["icon_locations"]["Applications"]
        self.assertEqual(app_y, apps_y)
        self.assertLess(app_x, apps_x)
        for option in ("show_toolbar", "show_sidebar", "show_pathbar", "show_status_bar", "show_tab_view"):
            self.assertFalse(settings[option], option)
        self.assertNotIn("Kinetic.app", settings.get("hide_extensions", []))  # Finder 属性会破坏 codesign --strict
        width, height = settings["window_rect"][1]  # 含标题栏（至少 28 pt），内容区不能比背景高
        background_width, background_height = self.png_size(style / "background.png")
        self.assertEqual(background_width, width)
        self.assertGreaterEqual(background_height, height - 28)
        self.assertEqual(self.png_size(style / "background@2x.png"), (background_width * 2, background_height * 2))
        self.assertIn("--hash=sha256:", (style / "requirements.txt").read_text())

    @staticmethod
    def png_size(path):
        header = path.read_bytes()[:24]
        return int.from_bytes(header[16:20], "big"), int.from_bytes(header[20:24], "big")


@unittest.skipUnless(sparkle_bin(), "Sparkle tools not resolved; build Kinetic once or set KINETIC_SPARKLE_BIN")
class UpdateFeedTests(unittest.TestCase):
    """make_update_release.sh with Sparkle's real generate_appcast, a throwaway key and an ad-hoc signed stub app."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="kinetic-feed-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.key = self.write_key("update.key")

    def write_key(self, name):
        path = self.root / name
        path.write_text(base64.b64encode(os.urandom(32)).decode() + "\n")
        path.chmod(0o600)
        return path

    def public_key(self, key):
        script = self.root / "public_key.swift"
        script.write_text("import CryptoKit\nimport Foundation\n"
                          "let raw = try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)"
                          ".trimmingCharacters(in: .whitespacesAndNewlines)\n"
                          "print(try! Curve25519.Signing.PrivateKey(rawRepresentation: Data(base64Encoded: raw)!)"
                          ".publicKey.rawRepresentation.base64EncodedString())\n")
        return subprocess.run(["xcrun", "swift", str(script), str(key)], check=True, text=True,
                              capture_output=True).stdout.strip()

    def make_app(self, folder, build, key):
        app = self.root / folder / "Kinetic.app"
        (app / "Contents/MacOS").mkdir(parents=True)
        executable = app / "Contents/MacOS/Kinetic"
        executable.write_text("#!/bin/sh\nexit 0\n")
        executable.chmod(0o755)
        info = {"CFBundleIdentifier": "test.kinetic.feed", "CFBundleExecutable": "Kinetic", "CFBundleName": "Kinetic",
                "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "9.9.9", "CFBundleVersion": build,
                "LSMinimumSystemVersion": "13.0", "SUPublicEDKey": self.public_key(key)}
        (app / "Contents/Info.plist").write_text(json.dumps(info))
        subprocess.run(["plutil", "-convert", "xml1", str(app / "Contents/Info.plist")], check=True)
        subprocess.run(["codesign", "-s", "-", "--force", str(app)], check=True, capture_output=True)
        return app

    def make_feed(self, app, out, *options, key=None):
        return subprocess.run(["/bin/zsh", str(ROOT / "Tools/UpdateRelease/make_update_release.sh"),
                               "--sparkle-bin", str(sparkle_bin()), *options, str(app), str(self.root / out),
                               "https://github.com/Wuyeh/Kinetic/releases/download/v9.9.9", str(key or self.key)],
                              text=True, capture_output=True)

    def test_feed_has_only_this_release_with_a_per_release_url_and_valid_signature(self):
        app = self.make_app("new", "209901010001", self.key)
        out = self.root / "feed"
        out.mkdir()
        (out / "Kinetic-9.9.9-209901010000.zip").write_bytes(b"older release left in the folder")
        notes = self.root / "notes.md"
        notes.write_text("## 9.9.9\n\n- 更新说明\n")
        result = self.make_feed(app, "feed", "--release-notes", str(notes),
                                "--full-release-notes-url", "https://github.com/Wuyeh/Kinetic/releases/tag/v9.9.9")
        self.assertEqual(result.returncode, 0, result.stderr)
        items = ET.parse(out / "appcast.xml").getroot().findall("./channel/item")
        self.assertEqual(len(items), 1, "旧版本不进 appcast")
        enclosure = items[0].find("enclosure")
        archive = out / "Kinetic-9.9.9-209901010001.zip"
        self.assertEqual(enclosure.get("url"),
                         "https://github.com/Wuyeh/Kinetic/releases/download/v9.9.9/Kinetic-9.9.9-209901010001.zip")
        self.assertEqual(int(enclosure.get("length")), archive.stat().st_size)
        self.assertEqual(items[0].findtext(f"{{{SPARKLE}}}version"), "209901010001")
        self.assertIn("更新说明", items[0].findtext("description"))
        self.assertEqual(items[0].findtext(f"{{{SPARKLE}}}fullReleaseNotesLink"),
                         "https://github.com/Wuyeh/Kinetic/releases/tag/v9.9.9")
        signature = enclosure.get(f"{{{SPARKLE}}}edSignature")
        verify = subprocess.run([str(sparkle_bin() / "sign_update"), "--verify", "--ed-key-file", str(self.key),
                                 str(archive), signature], capture_output=True, text=True)
        self.assertEqual(verify.returncode, 0, verify.stderr)

    def test_given_archive_is_signed_as_is_and_must_match_the_app(self):
        app = self.make_app("new", "209901010001", self.key)
        archive = self.root / "Kinetic-9.9.9-209901010001.zip"
        subprocess.run(["ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(app), str(archive)], check=True)
        result = self.make_feed(app, "feed", "--archive", str(archive))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.root / "feed" / archive.name).read_bytes(), archive.read_bytes())
        other = self.make_app("other", "209901010002", self.key)
        result = self.make_feed(other, "feed-other", "--archive", str(archive))
        self.assertEqual(result.returncode, 65, result.stderr)
        self.assertFalse((self.root / "feed-other").exists())

    def test_key_that_does_not_match_the_app_publishes_nothing(self):
        app = self.make_app("new", "209901010001", self.write_key("other.key"))
        result = self.make_feed(app, "feed")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SUPublicEDKey", result.stderr)
        self.assertFalse((self.root / "feed").exists())


if __name__ == "__main__":
    unittest.main()
