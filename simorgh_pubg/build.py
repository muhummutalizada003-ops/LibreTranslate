#!/usr/bin/env python3
"""Packs module/ into out/simorgh_pubg-<version>.zip for AxManager."""
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
SRC = ROOT / "module"
props = dict(l.split("=", 1) for l in (SRC / "module.prop").read_text("utf-8").splitlines() if "=" in l)
out = ROOT / "out" / f"{props['id']}-{props['version']}.zip"
out.parent.mkdir(exist_ok=True)
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for f in sorted(p for p in SRC.rglob("*") if p.is_file() and "run" not in p.relative_to(SRC).parts):
        info = zipfile.ZipInfo(f.relative_to(SRC).as_posix(), (2026, 1, 1, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.external_attr = (0o755 if f.suffix == ".sh" else 0o644) << 16
        z.writestr(info, f.read_bytes().replace(b"\r\n", b"\n"))
print(out)
