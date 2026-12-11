#!/usr/bin/env python3
"""Run after build.sh. Use a disposable bundle ID, Ed25519 key, home and loopback feed."""
import base64
import functools
import http.server
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import threading
import uuid


def call(*args):
    return subprocess.check_output(args)


def test_update(root, feed, url):
    key = root / "fixture.pem"
    call("openssl", "genpkey", "-algorithm", "Ed25519", "-out", key)
    public = call("openssl", "pkey", "-in", key, "-pubout", "-outform", "DER")[-32:]
    identifier = "org.example.ebtest.t" + uuid.uuid4().hex

    def fixture(build):
        app = root / str(build) / "EnclosureBar.app"
        call("ditto", Path(__file__).resolve().parents[1] / app.name, app)
        info = app / "Contents/Info.plist"
        data = plistlib.loads(info.read_bytes())
        data.update(CFBundleIdentifier=identifier, CFBundleVersion=str(build), CFBundleName="EB Update Fixture",
                    CFBundleShortVersionString=f"0.{build}", SUEnableAutomaticChecks=False,
                    SUFeedURL=url + "/appcast.xml", SUPublicEDKey=base64.b64encode(public).decode(),
                    NSAppTransportSecurity={"NSAllowsLocalNetworking": True})
        info.write_bytes(plistlib.dumps(data))
        # Sparkle's installer checks that its caller has a matching team ID.
        # Keep ad hoc builds ad hoc and use the build identity for signed copies.
        identity = os.environ.get("SIGN_IDENTITY")
        if not identity:
            signing = subprocess.run(["codesign", "-dv", "--verbose=2", app], check=True,
                                     capture_output=True, text=True).stderr
            identity = next((line.split("=", 1)[1] for line in signing.splitlines()
                             if line.startswith("Authority=")), "-")
        options = ["--options", "runtime"] if identity != "-" else []
        call("codesign", "--force", "-s", identity, *options, "--timestamp=none", app)
        call("codesign", "--verify", "--strict", "--deep", app)
        return app

    app = fixture(1)
    archive = feed / "fixture.zip"
    call("ditto", "-c", "-k", "--keepParent", fixture(2), archive)
    signature = call("openssl", "pkeyutl", "-sign", "-inkey", key, "-rawin", "-in", archive)
    (feed / "appcast.xml").write_text(f"""<?xml version="1.0" standalone="yes"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
<channel><title>Fixture</title><item><title>0.2</title>
<sparkle:version>2</sparkle:version><sparkle:shortVersionString>0.2</sparkle:shortVersionString>
<enclosure url="{url}/fixture.zip" length="{archive.stat().st_size}" type="application/octet-stream"
           sparkle:edSignature="{base64.b64encode(signature).decode()}"/>
</item></channel></rss>""")

    home = root / "home"
    alias = root / "enclosurebar"
    alias.symlink_to(app / "Contents/MacOS/enclosure-bar")

    def run(*flags, expected=0):
        result = subprocess.run([alias, "update", "--json", *flags], capture_output=True, text=True, timeout=90,
                                env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)))
        print(result.stdout.strip(), flush=True)
        assert result.returncode == expected, result.stderr
        return json.loads(result.stdout)

    session = home / "Library/Application Support/Enclosure Bar/test-session.json"
    session.parent.mkdir(parents=True)
    session.write_text("{}")
    assert "test session" in run(expected=1)["error"]
    assert run("--check")["status"] == "available"
    session.unlink()
    info = app / "Contents/Info.plist"
    assert plistlib.loads(info.read_bytes())["CFBundleVersion"] == "1"
    assert run()["status"] == "updated"
    assert plistlib.loads(info.read_bytes())["CFBundleVersion"] == "2"
    assert run()["status"] == "up_to_date"


with tempfile.TemporaryDirectory(prefix="eb-cli-") as directory:
    root = Path(directory).resolve()
    feed = root / "public"
    feed.mkdir()
    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=feed)
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            test_update(root, feed, f"http://127.0.0.1:{server.server_port}")
        finally:
            server.shutdown()
    print("Isolated Sparkle upgrade passed.")
