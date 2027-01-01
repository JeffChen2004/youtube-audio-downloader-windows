"""Native framing and filesystem contracts on a disposable Windows root."""
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import time


host, root, fake_yt_dlp = map(Path, sys.argv[1:])
root.mkdir()
auth = root / "data" / "auth"
auth.mkdir(parents=True)
local = root / "local"
local.mkdir()
origin = "chrome-extension://fijankghajiibgecbhcplneaebaijgma/"
cookie = auth / "youtube.cookies.txt"
request = auth / "cookie-export-request.json"
diagnostic = root / "data" / "bridge-diagnostic" / "request.json"
env = dict(os.environ, COOKIE_BRIDGE_ROOT=str(root), LOCALAPPDATA=str(local), TEMP=str(root), TMP=str(root))
(auth / "cookie-bridge-config.json").write_text(json.dumps({"extensionId": origin.split("/")[2]}), encoding="utf-8")
cookie.write_bytes(b"# Netscape HTTP Cookie File\r\n.youtube.com\tTRUE\t/\tTRUE\t0\tFIXTURE\tSYNTHETIC\r\n")
request.write_text('{"fixture":"untouched"}', encoding="utf-8")
before = [file.read_bytes() for file in (cookie, request)]


def run(*args):
    return subprocess.run([str(host), *args], env=env, capture_output=True, text=True, timeout=15)


def spawn(*args):
    return subprocess.Popen([str(host), *args], env=env, stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def send(process, message):
    encoded = json.dumps(message).encode()
    process.stdin.write(struct.pack("<I", len(encoded)) + encoded)
    process.stdin.flush()


def receive(process):
    data = process.stdout.read(4)
    assert len(data) == 4
    return json.loads(process.stdout.read(struct.unpack("<I", data)[0]))


def wait_file(path):
    deadline = time.monotonic() + 5
    while not path.is_file():
        if time.monotonic() >= deadline:
            raise AssertionError(f"no request created: {path.name}")
        time.sleep(.025)


def finish(process):
    process.stdin.close()
    process.stdin = None
    output, _ = process.communicate(timeout=12)
    return process.returncode, output.decode("ascii", errors="replace").strip()


assert run("management-probe").stdout.strip() == "cookie-bridge-management-v1"
malformed = b'{"type":"hello","cookies": SYNTHETIC_PRIVATE}'
with spawn(origin) as process:
    out, err = process.communicate(struct.pack("<I", len(malformed)) + malformed, timeout=5)
    assert process.returncode != 0 and b"SYNTHETIC_PRIVATE" not in out + err
print("PASS malformed native input is not echoed")
with spawn("diagnose", "--timeout", "7") as controller:
    wait_file(diagnostic)
    with spawn("chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/") as process:
        assert receive(process)["success"] is False
        assert finish(process)[0] == 5
    with spawn(origin) as process:
        send(process, {"type": "hello", "version": 1, "diagnosticVersion": 1})
        challenge = receive(process)
        assert challenge["type"] == "diagnostic_request" and re.fullmatch("[a-f0-9]{64}", challenge["nonce"])
        send(process, {"type": "diagnostic_ack", "nonce": "0" * 64})
        assert finish(process)[0] != 0
    assert controller.poll() is None
    with spawn(origin) as process:
        send(process, {"type": "hello", "version": 1, "diagnosticVersion": 1})
        send(process, {"type": "diagnostic_ack", "nonce": receive(process)["nonce"]})
        assert receive(process) == {"type": "diagnostic_result", "success": True}
        assert finish(process)[0] == 0
    assert finish(controller) == (0, "diagnostic-connected")
print("PASS diagnostic rejects wrong origin and nonce, succeeds with matching framed exchange")
assert run("diagnose", "--timeout", "1").returncode == 8
assert not diagnostic.exists()
with spawn("diagnose", "--timeout", "3") as controller:
    wait_file(diagnostic)
    with spawn(origin) as process:
        send(process, {"type": "hello", "version": 1})
        assert receive(process) == {"type": "no_request"}
        assert finish(process)[0] == 0
    assert finish(controller) == (9, "diagnostic-extension-too-old")
assert before == [file.read_bytes() for file in (cookie, request)]
assert not any(diagnostic.parent.iterdir())
print("PASS timeout and legacy detection leave synthetic Cookie and export request byte-identical")

# An active diagnostic serializes command entry without making an export request.
with spawn("diagnose", "--timeout", "2") as controller:
    wait_file(diagnostic)
    assert run("export", "--timeout", "10").returncode == 1
    blocked_install = run("install", "--extension-id", "invalid-test-id")
    assert blocked_install.returncode == 1 and "coordination lock" in blocked_install.stderr
    assert finish(controller)[0] == 8
assert before == [file.read_bytes() for file in (cookie, request)]
print("PASS active Bridge operation blocks export and install before writes")

# A standalone export must leave an existing file untouched.
assert run("export", "--timeout", "10").returncode != 0
assert cookie.read_bytes() == before[0]
cookie.unlink()  # this fixture owns the sentinel
print("PASS standalone export protects unknown file")

# A late native reply must not publish into the next request.
request.unlink()
with spawn("export", "--timeout", "10") as expired, spawn(origin) as late:
    wait_file(request)
    send(late, {"type": "hello", "version": 1})
    stale = receive(late)["requestId"]
    _, timeout_error = expired.communicate(timeout=15)
    assert expired.returncode == 2 and b"timed out" in timeout_error, (expired.returncode, timeout_error)
    with spawn("export", "--timeout", "10") as newer:
        wait_file(request)
        with spawn(origin) as current:
            send(current, {"type": "hello", "version": 1})
            fresh = receive(current)["requestId"]
            assert fresh != stale
            send(late, {"type": "cookie_export", "requestId": stale, "cookies": [
                {"domain": ".youtube.com", "name": "OLD", "value": "SYNTHETIC", "path": "/"}]})
            assert finish(late)[0] == 6 and not cookie.exists()
            send(current, {"type": "cookie_export", "requestId": fresh, "cookies": [
                {"domain": ".youtube.com", "name": "NEW", "value": "SYNTHETIC", "path": "/"}]})
            assert receive(current)["cookieCount"] == 1
            assert finish(current)[0] == 0
        assert finish(newer)[0] == 0 and b"OLD" not in cookie.read_bytes()
print("PASS expired response cannot overwrite a newer claim")

cookie.unlink()  # release the explicitly requested fixture output
# Production export framing still accepts a legacy hello.
with spawn("export", "--timeout", "10") as controller:
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        try:
            if json.loads(request.read_text(encoding="utf-8")).get("requestId"):
                break
        except (FileNotFoundError, PermissionError, json.JSONDecodeError):
            pass
        time.sleep(.025)
    else:
        raise AssertionError("no export request")
    with spawn(origin) as process:
        send(process, {"type": "hello", "version": 1})
        challenge = receive(process)
        assert challenge["type"] == "export_request"
        send(process, {"type": "cookie_export", "requestId": challenge["requestId"], "cookies": [
            {"domain": ".youtube.com", "name": "FIXTURE", "value": "SYNTHETIC", "path": "/"},
            {"domain": "example.com", "name": "REJECTED", "value": "SYNTHETIC", "path": "/"}
        ]})
        assert receive(process)["cookieCount"] == 1
        assert finish(process)[0] == 0
    assert finish(controller)[0] == 0
assert b"REJECTED" not in cookie.read_bytes()
target = "https://www.youtube.com/watch?v=FIXTURE0001"
result = run("validate", "--url", target, "--yt-dlp", str(fake_yt_dlp), "--require-premium")
assert result.returncode == 0 and "Premium validation successful" in result.stdout
assert result.stderr == "" and "SYNTHETIC" not in result.stdout
assert not list(fake_yt_dlp.parent.glob(fake_yt_dlp.name + ".management/use-*.pending"))
print("PASS legacy export framing, domain filter, Premium validation, redaction and yt-dlp lease cleanup")
failure = run("validate", "--url", "fixture:unauthenticated", "--yt-dlp", str(fake_yt_dlp), "--require-premium")
assert failure.returncode != 0 and "Authentication validation successful" not in failure.stdout
print("PASS validation fails closed for fixture with no login signals")
env["FIXTURE_MODE"] = "optional"
assert run("validate", "--url", target, "--yt-dlp", str(fake_yt_dlp), "--require-premium").returncode == 0
for mode in ("metadata", "log", "extra", "local", "invalid", "failure", "wrong-id"):
    env["FIXTURE_MODE"] = mode
    rejected = run("validate", "--url", target, "--yt-dlp", str(fake_yt_dlp))
    assert rejected.returncode == 4 and "successful" not in rejected.stdout, mode
    if mode == "invalid":
        assert rejected.stderr.strip() == "cookie-bridge-account-cookies-invalid"
    assert "SYNTHETIC" not in rejected.stdout + rejected.stderr
del env["FIXTURE_MODE"]
print("PASS untrusted metadata, logs, extra output, local-only, invalid and nonzero")

# Use the real installer writer with an injected publisher; no registry hive is opened.
for outcome, code in (("success", 0), ("fail", 3)):
    install_root = root / ("install-" + outcome)
    installed = subprocess.run([str(fake_yt_dlp), "install-fixture", str(host), outcome],
                               env=dict(env, COOKIE_BRIDGE_ROOT=str(install_root)),
                               capture_output=True, timeout=15)
    assert installed.returncode == code
    pointer = install_root / "simulated-registry.txt"
    if not code:
        manifest = json.loads(Path(pointer.read_text()).read_text(encoding="utf-8"))
        assert manifest["name"] == "com.youtube_audio_downloader.cookie_bridge"
        assert manifest["type"] == "stdio" and manifest["allowed_origins"] == [origin]
        assert Path(manifest["path"]) == fake_yt_dlp
    else:
        assert not pointer.exists()
print("PASS actual manifest writer and simulated registry publication/failure")
