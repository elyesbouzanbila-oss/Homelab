"""Demo web frontend for the GitOps pipeline test app."""

import html
import json
import logging
import os
import socket
import sys
import time
from datetime import datetime, timezone
from string import Template

import httpx
import uvicorn
from fastapi import FastAPI, Request
from fastapi.responses import HTMLResponse, PlainTextResponse

APP_VERSION = os.getenv("APP_VERSION", "dev")
API_URL = os.getenv("API_URL", "http://api")

_EXTRA_LOG_FIELDS = ("method", "path", "status_code", "duration_ms", "client", "error")


class JsonFormatter(logging.Formatter):
    """Render each log record as a single line of JSON."""

    def format(self, record: logging.LogRecord) -> str:
        entry: dict[str, object] = {
            "timestamp": datetime.now(timezone.utc).isoformat(timespec="milliseconds"),
            "level": record.levelname,
            "logger": record.name,
            "message": record.getMessage(),
        }
        for field in _EXTRA_LOG_FIELDS:
            value = getattr(record, field, None)
            if value is not None:
                entry[field] = value
        return json.dumps(entry, default=str)


def _configure_logging(name: str) -> logging.Logger:
    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(JsonFormatter())
    root = logging.getLogger()
    root.handlers.clear()
    root.addHandler(handler)
    root.setLevel(logging.INFO)
    return logging.getLogger(name)


logger = _configure_logging("web")

app = FastAPI(title="gitops-demo-web", version=APP_VERSION)


def _log_request(
    request: Request,
    status_code: int,
    started: float,
    error: str | None = None,
) -> None:
    logger.info(
        "request",
        extra={
            "method": request.method,
            "path": request.url.path,
            "status_code": status_code,
            "duration_ms": round((time.perf_counter() - started) * 1000, 2),
            "client": request.client.host if request.client else None,
            "error": error,
        },
    )


@app.middleware("http")
async def log_requests(request: Request, call_next):
    started = time.perf_counter()
    try:
        response = await call_next(request)
    except Exception as exc:
        _log_request(request, 500, started, error=f"{type(exc).__name__}: {exc}")
        raise
    _log_request(request, response.status_code, started)
    return response


_PAGE = Template(
    """<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>GitOps demo · web</title>
  <style>
    body {
      margin: 2rem auto;
      max-width: 760px;
      padding: 0 1rem 2rem;
      font-family: system-ui, -apple-system, "Segoe UI", sans-serif;
      color: #1f2933;
      background: #ffffff;
      line-height: 1.5;
    }
    h1 { font-size: 1.5rem; }
    h2 { font-size: 1.1rem; margin-top: 2rem; }
    table { border-collapse: collapse; width: 100%; }
    th, td { text-align: left; padding: 0.45rem 0.75rem; border-bottom: 1px solid #e4e7eb; }
    th { width: 11rem; color: #52606d; font-weight: 600; }
    code { background: #f0f4f8; border-radius: 4px; padding: 0.1rem 0.35rem; }
    pre {
      background: #f5f7fa;
      border: 1px solid #e4e7eb;
      border-radius: 8px;
      padding: 1rem;
      overflow-x: auto;
      font-size: 0.9rem;
    }
    .error {
      background: #fdecea;
      border: 1px solid #f5c2c0;
      border-radius: 8px;
      color: #b3261e;
      padding: 1rem;
    }
  </style>
</head>
<body>
  <h1>GitOps demo · web</h1>
  <table>
    <tr><th>Web version</th><td>$version</td></tr>
    <tr><th>Web hostname</th><td>$hostname</td></tr>
    <tr><th>API URL</th><td><code>$api_url</code></td></tr>
  </table>
  <h2>API response</h2>
  $api_block
</body>
</html>
"""
)


@app.get("/healthz", response_class=PlainTextResponse)
async def healthz() -> str:
    return "ok"


@app.get("/readyz", response_class=PlainTextResponse)
async def readyz() -> str:
    return "ok"


@app.get("/version")
async def version() -> dict[str, str]:
    return {"version": APP_VERSION}


@app.get("/", response_class=HTMLResponse)
async def index() -> str:
    api_payload: object = None
    api_error: str | None = None

    try:
        async with httpx.AsyncClient(timeout=5.0) as client:
            response = await client.get(API_URL)
        if response.status_code == 200:
            try:
                api_payload = response.json()
            except ValueError:
                api_error = f"API returned HTTP {response.status_code} with a non-JSON body"
        else:
            api_error = f"API returned HTTP {response.status_code}"
    except httpx.HTTPError as exc:
        api_error = f"could not reach {API_URL} ({type(exc).__name__}: {exc})"

    if api_payload is not None:
        api_block = f"<pre>{html.escape(json.dumps(api_payload, indent=2, sort_keys=True))}</pre>"
    else:
        message = api_error or "unknown error"
        api_block = f'<p class="error">API unavailable — {html.escape(message)}</p>'

    return _PAGE.substitute(
        version=html.escape(APP_VERSION),
        hostname=html.escape(socket.gethostname()),
        api_url=html.escape(API_URL),
        api_block=api_block,
    )


if __name__ == "__main__":
    uvicorn.run(app, host="0.0.0.0", port=8080, log_config=None, access_log=False)
