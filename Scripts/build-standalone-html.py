#!/usr/bin/env python3
"""Bundle docs/index.html + docs/assets/* into a single offline standalone HTML file."""

import base64
import mimetypes
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOCS_DIR = ROOT / "docs"
INPUT_HTML = DOCS_DIR / "index.html"
OUTPUT_HTML = ROOT / "release" / "launch-kit" / "NDBus-Showcase-Standalone.html"

ASSET_PATTERN = re.compile(r"assets/[A-Za-z0-9._-]+\.(?:png|jpe?g|gif|webp|svg)")
OG_IMAGE_META_PATTERN = re.compile(
    r'^[ \t]*<meta\s+(?:property="og:image"|name="twitter:image")[^>]*>\r?\n?',
    re.MULTILINE,
)
# Images with data-asset="..." are hydrated synchronously from the single inlined ASSETS map in JS,
# avoiding duplicating base64 payloads across HTML and JS.
HYDRATED_IMG_PATTERN = re.compile(
    r'(<img\b[^>]*\bdata-asset="[^"]+"[^>]*\bsrc=")assets/[^"]+(")'
)
TRANSPARENT_PIXEL = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"


def encode_asset(rel_path: str, cache: dict[str, str]) -> str:
    if rel_path in cache:
        return cache[rel_path]
    file_path = DOCS_DIR / rel_path
    if not file_path.is_file():
        raise FileNotFoundError(f"Referenced asset missing: {file_path}")
    mime, _ = mimetypes.guess_type(file_path.name)
    if not mime:
        ext = file_path.suffix.lower()
        mime = {
            ".png": "image/png",
            ".jpg": "image/jpeg",
            ".jpeg": "image/jpeg",
            ".gif": "image/gif",
            ".svg": "image/svg+xml",
            ".webp": "image/webp",
        }.get(ext, "application/octet-stream")
    encoded = base64.b64encode(file_path.read_bytes()).decode("ascii")
    data_uri = f"data:{mime};base64,{encoded}"
    cache[rel_path] = data_uri
    return data_uri


def main() -> int:
    if not INPUT_HTML.is_file():
        print(f"error: input HTML not found: {INPUT_HTML}", file=sys.stderr)
        return 1

    raw_html = INPUT_HTML.read_text(encoding="utf-8")

    # Verify all assets referenced by docs/index.html exist first (including og:image).
    all_refs = sorted(set(ASSET_PATTERN.findall(raw_html)))
    for rel in all_refs:
        asset_path = DOCS_DIR / rel
        if not asset_path.is_file():
            print(f"error: missing asset referenced in docs/index.html: {asset_path}", file=sys.stderr)
            return 1

    # Strip social crawler og:image/twitter:image meta tags in offline single-file bundle.
    bundled = OG_IMAGE_META_PATTERN.sub("", raw_html)

    # Deduplicate hydrated <img> tags so each binary asset is base64-encoded only once in JS.
    bundled = HYDRATED_IMG_PATTERN.sub(rf"\1{TRANSPARENT_PIXEL}\2", bundled)

    # Inline every remaining assets/... reference (favicon + JS SHARED_ASSETS / ASSETS literals).
    cache: dict[str, str] = {}
    bundled = ASSET_PATTERN.sub(lambda m: encode_asset(m.group(0), cache), bundled)

    # Strict verification: zero unresolved assets/ paths may remain.
    remaining = re.findall(r"assets/", bundled)
    if remaining:
        print(f"error: {len(remaining)} unresolved 'assets/' reference(s) remain", file=sys.stderr)
        return 1

    OUTPUT_HTML.parent.mkdir(parents=True, exist_ok=True)
    OUTPUT_HTML.write_text(bundled, encoding="utf-8")

    size_mb = OUTPUT_HTML.stat().st_size / (1024 * 1024)
    print(f"Bundled {len(cache)} unique assets into {OUTPUT_HTML}")
    print(f"Output size: {size_mb:.2f} MB ({OUTPUT_HTML.stat().st_size:,} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
