# inner-loop task inspector

Development-only, read-only Elm client for persisted tasks. It lists recent
sessions from `GET /v1/sessions`, loads more with the API cursor, and shows a
selected task's current state, attempt history, changed files, and log cursor
from `GET /v1/sessions/{task_id}`. Logs are loaded on demand from
`GET /v1/tasks/{task_id}/logs`; the page never creates, cancels, or resumes a task.

The page is deliberately not a production listener. It has no authentication,
creation form, log streaming, or additional-instruction control. Those remain
M6 work. Run it on loopback while the API is running:

```sh
nix develop
cd web
./build.sh
node dev-server.mjs
```

Open `http://127.0.0.1:8081/` and select a session or paste a task ID. The dev
server serves the static files and proxies the validated GET routes listed
below to `INNER_LOOP_API_URL` (default `http://127.0.0.1:8080`); it refuses
other methods. Configure it with:

- `INNER_LOOP_API_URL`
- `INNER_LOOP_WEB_HOST` (default `127.0.0.1`; only a loopback host is accepted)
- `INNER_LOOP_WEB_PORT` (default `8081`)

Run the decoder and validation tests with:

```sh
cd web
elm-test
node --test dev-server.test.mjs
```

The proxy accepts only validated `GET /api/v1/sessions` list queries,
`GET /api/v1/sessions/<task-id>`, and `GET /api/v1/tasks/<task-id>/logs`.
Other API paths and methods are rejected before any upstream request. Requests whose Host authority
is not `127.0.0.1`, `localhost`, or `[::1]` on the listener port are rejected.

The API must allow the Host header used by the proxy. With the default API
settings, the proxy sends `Host: 127.0.0.1:8080` and works on loopback.
