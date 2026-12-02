"""Demo API service used to exercise a Kubernetes GitOps pipeline."""

import asyncio
import hashlib
import json
import logging
import os
import random
import socket
import sys
import time
from datetime import datetime, timezone

import uvicorn
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse, PlainTextResponse, Response

APP_VERSION = os.getenv("APP_VERSION", "dev")
DB_USERNAME = os.getenv("DB_USERNAME", "")
DB_PASSWORD = os.getenv("DB_PASSWORD", "")

_EXTRA_LOG_FIELDS = ("method", "path", "status_code", "duration_ms", "client", "error")


def _parse_error_rate(raw: str | None) -> float:
    """Parse ERROR_RATE (0-100); missing or invalid values mean 0."""
    if raw is None or not raw.strip():
        return 0.0
    try:
        value = float(raw)
    except ValueError:
        return 0.0
    return min(max(value, 0.0), 100.0)


ERROR_RATE = _parse_error_rate(os.getenv("ERROR_RATE"))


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


logger = _configure_logging("api")

app = FastAPI(title="gitops-demo-api", version=APP_VERSION)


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


@app.get("/healthz", response_class=PlainTextResponse)
async def healthz() -> str:
    return "ok"


@app.get("/readyz", response_class=PlainTextResponse)
async def readyz() -> str:
    return "ok"


@app.get("/version")
async def version() -> dict[str, str]:
    return {"version": APP_VERSION}


@app.get("/config")
async def config() -> dict[str, str]:
    # Only the first 8 hex characters of the hash are exposed; the password
    # itself is never returned or logged.
    fingerprint = hashlib.sha256(DB_PASSWORD.encode("utf-8")).hexdigest()[:8]
    return {"db_username": DB_USERNAME, "db_password_fingerprint": fingerprint}


@app.get("/status/{code}")
async def status(code: int) -> Response:
    if not 200 <= code <= 599:
        raise HTTPException(status_code=400, detail="status code must be between 200 and 599")
    if code in (204, 205, 304):
        return Response(status_code=code)
    return JSONResponse(status_code=code, content={"status": code})


@app.get("/delay/{ms}")
async def delay(ms: int) -> dict[str, int]:
    capped_ms = min(max(ms, 0), 5000)
    await asyncio.sleep(capped_ms / 1000)
    return {"delayed_ms": capped_ms}


@app.get("/")
async def root() -> Response:
    if ERROR_RATE > 0 and random.random() < ERROR_RATE / 100:
        return JSONResponse(status_code=500, content={"error": "injected failure"})
    return JSONResponse(
        content={
            "version": APP_VERSION,
            "hostname": socket.gethostname(),
            "timestamp": datetime.now(timezone.utc).isoformat(),
        }
    )


if __name__ == "__main__":
    uvicorn.run(app, host="0.0.0.0", port=8080, log_config=None, access_log=False)
