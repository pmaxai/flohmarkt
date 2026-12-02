"""Private Supabase Storage for the flohmarkt.at dataset.

The dataset is personal-use only and is never published: it lives in the
private `private` bucket, readable only by the admin account in the app.

Usage (env SUPABASE_URL, SUPABASE_SECRET_KEY):
    python -m flohmarkt_scraper.storage download DIR
    python -m flohmarkt_scraper.storage upload DIR
"""

from __future__ import annotations

import argparse
import logging
import os
import sys
from pathlib import Path

import httpx

log = logging.getLogger(__name__)

BUCKET = "private"
PREFIX = "flohmarkt-at"
FILES = ("events.json", "geocode-cache.json")


class StorageError(RuntimeError):
    pass


def auth_headers(key: str) -> dict[str, str]:
    """New-style keys (sb_...) go in `apikey` only; legacy JWT keys also as Bearer."""
    headers = {"apikey": key}
    if not key.startswith("sb_"):
        headers["Authorization"] = f"Bearer {key}"
    return headers


class SupabaseStorage:
    def __init__(
        self, url: str, key: str, *, bucket: str = BUCKET, client: httpx.Client | None = None
    ) -> None:
        if not url or not key:
            raise StorageError("SUPABASE_URL and SUPABASE_SECRET_KEY are required")
        self.bucket = bucket
        self.client = client or httpx.Client(timeout=120)
        self.client.base_url = url.rstrip("/") + "/storage/v1"
        self.client.headers.update(auth_headers(key))

    def download(self, path: str) -> bytes | None:
        resp = self.client.get(f"/object/authenticated/{self.bucket}/{path}")
        if resp.status_code == 200:
            return resp.content
        not_found = resp.status_code == 404 or (
            resp.status_code == 400 and "not_found" in resp.text.replace(" ", "_").lower()
        )
        if not_found:
            return None
        raise StorageError(f"download {path}: HTTP {resp.status_code}: {resp.text[:300]}")

    def upload(self, path: str, data: bytes, content_type: str = "application/json") -> None:
        resp = self.client.post(
            f"/object/{self.bucket}/{path}",
            content=data,
            headers={"Content-Type": content_type, "x-upsert": "true", "Cache-Control": "no-cache"},
        )
        if resp.status_code >= 400:
            raise StorageError(f"upload {path}: HTTP {resp.status_code}: {resp.text[:300]}")


def download_all(storage: SupabaseStorage, directory: Path) -> list[str]:
    directory.mkdir(parents=True, exist_ok=True)
    found = []
    for name in FILES:
        data = storage.download(f"{PREFIX}/{name}")
        if data is not None:
            (directory / name).write_bytes(data)
            found.append(name)
    return found


def upload_all(storage: SupabaseStorage, directory: Path) -> list[str]:
    sent = []
    for name in FILES:
        path = directory / name
        if path.exists():
            storage.upload(f"{PREFIX}/{name}", path.read_bytes())
            sent.append(name)
    return sent


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("command", choices=["download", "upload"])
    ap.add_argument("directory", type=Path)
    args = ap.parse_args(argv)
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    storage = SupabaseStorage(
        os.environ.get("SUPABASE_URL", ""), os.environ.get("SUPABASE_SECRET_KEY", "")
    )
    if args.command == "download":
        found = download_all(storage, args.directory)
        log.info("downloaded: %s", ", ".join(found) or "nothing yet (first run)")
    else:
        sent = upload_all(storage, args.directory)
        log.info("uploaded: %s", ", ".join(sent))
    return 0


if __name__ == "__main__":
    sys.exit(main())
