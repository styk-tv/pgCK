from __future__ import annotations

from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[1]


def _read(relative_path: str) -> str:
    return (REPO_ROOT / relative_path).read_text(encoding="utf-8")


def test_browser_app_connects_without_raw_nats_credentials() -> None:
    app_js = _read("web/static/app.js")

    assert "nats_user" not in app_js
    assert "nats_password" not in app_js
    assert "connectPayload.user" not in app_js
    assert "connectPayload.pass" not in app_js
