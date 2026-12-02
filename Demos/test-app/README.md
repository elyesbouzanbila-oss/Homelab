# GitOps Test App

Small two-service app for exercising a Kubernetes GitOps pipeline: `web`
serves a page, `api` provides the endpoints the page consumes. Both services
are Python 3.12 + FastAPI, listen on `0.0.0.0:8080`, read all configuration
from environment variables, and write one JSON log line per request to stdout.

## Layout

```
test-app/
├── api/                 # FastAPI service, port 8080
│   ├── app/
│   │   ├── __init__.py
│   │   └── main.py
│   ├── .dockerignore
│   ├── Dockerfile
│   └── requirements.txt
├── web/                 # FastAPI frontend, port 8080
│   ├── app/
│   │   ├── __init__.py
│   │   └── main.py
│   ├── .dockerignore
│   ├── Dockerfile
│   └── requirements.txt
├── .gitignore
├── docker-compose.yml
└── README.md
```

## Configuration

| Variable | Used by | Default | Purpose |
| --- | --- | --- | --- |
| `APP_VERSION` | api, web | `dev` | Reported by `/version` and shown on the web page |
| `API_URL` | web | `http://api` | Base URL the web page calls |
| `DB_USERNAME` | api | *(empty)* | Returned by `/config` |
| `DB_PASSWORD` | api | *(empty)* | Hashed for `/config`; never returned or logged |
| `ERROR_RATE` | api | `0` | Percentage (0–100) of `GET /` requests answered with 500 |

## API endpoints (`api`, port 8080)

| Endpoint | Behaviour |
| --- | --- |
| `GET /healthz`, `GET /readyz` | `200` with body `ok` |
| `GET /version` | `{"version": "<APP_VERSION>"}` |
| `GET /config` | `{"db_username": "<DB_USERNAME>", "db_password_fingerprint": "<first 8 hex chars of sha256(DB_PASSWORD)>"}` |
| `GET /status/{code}` | Responds with the given HTTP status code (200–599) |
| `GET /delay/{ms}` | Sleeps `min(ms, 5000)` milliseconds, then `200` |
| `GET /` | `{"version", "hostname", "timestamp"}`; `500` for `ERROR_RATE`% of requests |

## Web endpoints (`web`, port 8080)

| Endpoint | Behaviour |
| --- | --- |
| `GET /healthz`, `GET /readyz` | `200` with body `ok` |
| `GET /version` | `{"version": "<APP_VERSION>"}` |
| `GET /` | HTML page with the web version, hostname and the JSON returned by `API_URL`; shows a clear error box when the API is unreachable |

## Run with Docker Compose

From this directory:

```bash
docker compose up --build
```

- Web UI: <http://localhost:8082>
- API: <http://localhost:8080>

Quick checks:

```bash
curl http://localhost:8080/healthz
curl http://localhost:8080/version
curl http://localhost:8080/config
curl -i http://localhost:8080/status/503
curl http://localhost:8080/delay/250
curl http://localhost:8080/
```

To see the web page's error handling, stop the API and reload the page:

```bash
docker compose stop api
```

Follow the JSON request logs with:

```bash
docker compose logs -f
```

## Build and run each service individually

```bash
docker build -t gitops-demo-api ./api
docker run --rm -p 8080:8080 \
  -e APP_VERSION=1.0.0 \
  -e DB_USERNAME=demo \
  -e DB_PASSWORD=change-me \
  -e ERROR_RATE=10 \
  gitops-demo-api

docker build -t gitops-demo-web ./web
docker run --rm -p 8082:8080 \
  -e APP_VERSION=1.0.0 \
  -e API_URL=http://host.docker.internal:8080 \
  gitops-demo-web
```

## Notes

- Both images are based on `python:3.12-slim`, run as a non-root user (uid
  `10001`) and install only the runtime dependencies pinned in
  `requirements.txt` — no dev/test tooling.
- Logs are one JSON object per line on stdout, for example:
  `{"timestamp": "2026-12-02T12:00:00.000+00:00", "level": "INFO", "logger": "api", "message": "request", "method": "GET", "path": "/healthz", "status_code": 200, "duration_ms": 0.6, "client": "172.18.0.1"}`
- The default `API_URL=http://api` matches a Kubernetes Service named `api`
  that exposes the pod's port 8080 on port 80. Docker Compose overrides it
  with `http://api:8080`.
