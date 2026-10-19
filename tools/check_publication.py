"""Check the proposed public tree without printing any matched secret values."""
from pathlib import Path
import re
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
try:
    files = subprocess.check_output(
        ["git", "ls-files", "-z"], cwd=root, stderr=subprocess.DEVNULL
    ).decode().split("\0")
except subprocess.CalledProcessError:
    files = [str(p.relative_to(root)) for p in root.rglob("*") if p.is_file()]

rules = {
    "API credential": re.compile(r"sk-(?:proj-|svcacct-)?[A-Za-z0-9_-]{24,}"),
    "GitHub credential": re.compile(r"(?:gh[pousr]_[A-Za-z0-9]{24,}|github_pat_[A-Za-z0-9_]{30,})"),
    "private key": re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----"),
    "local absolute path": re.compile(r"/(?:Users|home)/[A-Za-z0-9_.-]+/"),
    "personal signing team": re.compile(r"DEVELOPMENT_TEAM\s*=\s*[A-Z0-9]{10}"),
    "device identifier": re.compile(r"\b00008[0-9A-F]{3}-[0-9A-F]{16}\b"),
}
forbidden_parts = {"xcuserdata", "VoiceAnswers", "Transfers", "RemoteResponses", "Photos", "DerivedData"}
forbidden_names = {"state.json", "stories.json", ".env", "AUDIT.md"}
forbidden_suffixes = {".p12", ".p8", ".pem", ".key", ".mobileprovision", ".m4a", ".ipa"}
problems = []
checked = 0
for name in files:
    if not name:
        continue
    path = Path(name)
    if ".git" in path.parts or "build" in path.parts:
        continue
    if forbidden_parts.intersection(path.parts) or path.name in forbidden_names or path.suffix in forbidden_suffixes:
        problems.append(f"{name}: private/runtime file")
        continue
    raw = (root / path).read_bytes()
    checked += 1
    if path.suffix in {".png", ".jpg", ".jpeg"}:
        continue
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        problems.append(f"{name}: unexpected binary file")
        continue
    for label, pattern in rules.items():
        if pattern.search(text):
            problems.append(f"{name}: {label}")
if problems:
    print("Publication check failed:\n" + "\n".join(problems))
    sys.exit(1)
print(f"PASS: {checked} public files checked; no matching credentials, signing identity or runtime data")
