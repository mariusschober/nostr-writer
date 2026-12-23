#!/usr/bin/env python3
"""Write what a release has to say about other people's code.

Produces the text of the About window (license notices) and a CycloneDX
inventory from the reviewed dependency list. With --check it only compares.
"""
import json
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
inventory = json.loads((root / "ThirdParty/dependencies.json").read_text())["dependencies"]
fonts = json.loads((root / "ThirdParty/fonts.json").read_text())["fonts"]
credits_path = root / "NostrWriter/Resources/Credits.rtf"
sbom_path = root.parent / "product/mac/evidence/SBOM.json"
# Compiled into swift-secp256k1. Its Wycheproof files are test data and don't ship.
vendored = [("libsecp256k1", "ThirdParty/swift-secp256k1/Vendor/secp256k1/COPYING"),
            ("swift-crypto (parts)", "ThirdParty/swift-secp256k1/Vendor/swift-crypto/LICENSE.txt")]


def rtf(text):
    out = []
    for char in text:
        if char in "\\{}":
            out.append("\\" + char)
        elif char == "\n":
            out.append("\\line\n")
        elif ord(char) < 128:
            out.append(char)
        else:
            units = char.encode("utf-16-le")
            out += ["\\u%d?" % int.from_bytes(units[i:i + 2], "little", signed=True) for i in range(0, len(units), 2)]
    return "".join(out)


parts = [(row["name"], row["url"].removesuffix(".git"), root / row["license_file"]) for row in inventory + fonts]
parts += [(name, "", root / path) for name, path in vendored]
body = [r"{\rtf1\ansi\deff0{\fonttbl{\f0\fnil HelveticaNeue;}{\f1\fnil Menlo-Regular;}}",
        r"\f0\fs22\qc " + rtf("Write what you think.\nYour words stay on your Mac until you decide otherwise.") + r"\par\par",
        r"\ql\fs20 " + rtf("Nostr Writer is built with the open-source work and set in the open typefaces below. Thank you.") + r"\par\par"]
for name, url, path in sorted(parts, key=lambda part: part[0].lower()):
    heading = r"\f0\b\fs22 " + rtf(name) + r"\b0" + (r"\fs18  " + rtf(url) if url else "") + r"\par"
    body.append(heading + "\n" + r"\f1\fs16 " + rtf(path.read_text().strip()) + r"\par\par")
credits = "\n".join(body) + "\n}\n"

sbom = json.dumps({
    "bomFormat": "CycloneDX", "specVersion": "1.5", "version": 1,
    "metadata": {"component": {"type": "application", "name": "Nostr Writer", "bom-ref": "nostr-writer"}},
    "components": [{
        "type": "library", "name": row["name"], "version": row["version"],
        "bom-ref": f"{row['name']}@{row['revision']}",
        "purl": "pkg:swift/" + row["url"].removeprefix("https://").removesuffix(".git") + "@" + row["version"],
        "licenses": [{"license": {"name": row["license"]}}],
        "externalReferences": [{"type": "vcs", "url": row["url"]}],
        "properties": [{"name": "git:revision", "value": row["revision"]}, {"name": "purpose", "value": row["purpose"]}],
    } for row in inventory] + [{
        "type": "file", "name": name, "version": row["version"],
        "bom-ref": f"{name}@{digest}",
        "hashes": [{"alg": "SHA-256", "content": digest}],
        "licenses": [{"license": {"name": row["license"]}}],
        "externalReferences": [{"type": "vcs", "url": row["url"]}],
        "properties": [{"name": "purpose", "value": row["purpose"]}],
    } for row in fonts for name, digest in row["files"].items()],
}, indent=2) + "\n"

changed = []
for path, text in [(credits_path, credits), (sbom_path, sbom)]:
    if "--check" in sys.argv:
        if not path.exists() or path.read_text() != text:
            changed.append(str(path.relative_to(root.parent)))
    else:
        path.write_text(text)
if changed:
    raise SystemExit("FAIL: run mac/scripts/notices.py to renew " + ", ".join(changed))
print(f"PASS: notices for {len(parts)} components")
