import assert from "node:assert/strict";
import http from "node:http";
import { after, before, test } from "node:test";
import { createInspectorServer, readConfig } from "./dev-server.mjs";

let upstream;
let upstreamBase;
let redirectTarget;
let redirectRequests = 0;
let inspector;
let inspectorBase;
const upstreamRequests = [];

function rawRequest(port, path) {
  return new Promise((resolve, reject) => {
    const request = http.request({ host: "127.0.0.1", port, path, method: "GET" }, (response) => {
      response.resume();
      response.on("end", () => resolve(response.statusCode));
    });
    request.on("error", reject);
    request.end();
  });
}

before(async () => {
  redirectTarget = http.createServer((_request, response) => {
    redirectRequests += 1;
    response.writeHead(200, { "content-type": "text/plain" });
    response.end("unexpected redirect target");
  });
  await new Promise((resolve) => redirectTarget.listen(0, "127.0.0.1", resolve));

  upstream = http.createServer((request, response) => {
    upstreamRequests.push({ method: request.method, url: request.url, host: request.headers.host });
    if (request.url === "/v1/sessions/task-missing") {
      response.writeHead(404, { "content-type": "application/json" });
      response.end(JSON.stringify({ error: { code: "session_not_found", message: "session not found" } }));
      return;
    }
    if (request.url === "/v1/sessions/task-redirect") {
      response.writeHead(302, { location: `http://127.0.0.1:${redirectTarget.address().port}/target` });
      response.end();
      return;
    }
    response.writeHead(200, { "content-type": "application/json" });
    response.end(JSON.stringify({ task_id: "task-ok" }));
  });
  await new Promise((resolve) => upstream.listen(0, "127.0.0.1", resolve));
  upstreamBase = new URL(`http://127.0.0.1:${upstream.address().port}`);

  inspector = createInspectorServer({ apiBase: upstreamBase });
  await new Promise((resolve) => inspector.listen(0, "127.0.0.1", resolve));
  inspectorBase = `http://127.0.0.1:${inspector.address().port}`;
});

after(async () => {
  await new Promise((resolve) => inspector.close(resolve));
  await new Promise((resolve) => upstream.close(resolve));
  await new Promise((resolve) => redirectTarget.close(resolve));
});

test("forwards one validated session detail read", async () => {
  const response = await fetch(`${inspectorBase}/api/v1/sessions/task-ok`);

  assert.equal(response.status, 200);
  assert.equal(await response.json().then((body) => body.task_id), "task-ok");
  assert.deepEqual(upstreamRequests, [
    {
      method: "GET",
      url: "/v1/sessions/task-ok",
      host: `127.0.0.1:${upstream.address().port}`,
    },
  ]);
});

test("rejects unrelated API paths without contacting upstream", async () => {
  const before = upstreamRequests.length;
  const response = await fetch(`${inspectorBase}/api/v1/tasks/task-ok`);

  assert.equal(response.status, 404);
  assert.equal(upstreamRequests.length, before);
});

test("rejects invalid task IDs without contacting upstream", async () => {
  const before = upstreamRequests.length;
  for (const path of ["/api/v1/sessions/..", "/api/v1/sessions/a%2Fb", "/api/v1/sessions/"]) {
    const response = await fetch(`${inspectorBase}${path}`);
    assert.equal(response.status, 404);
  }
  const rawStatus = await rawRequest(inspector.address().port, "/api/v1/sessions/..");
  assert.equal(rawStatus, 404);
  assert.equal(upstreamRequests.length, before);
});

test("keeps an upstream not-found response as not found", async () => {
  const before = upstreamRequests.length;
  const response = await fetch(`${inspectorBase}/api/v1/sessions/task-missing`);

  assert.equal(response.status, 404);
  assert.equal(upstreamRequests.length, before + 1);
  assert.equal(upstreamRequests[before].url, "/v1/sessions/task-missing");
});

test("returns 502 when the upstream drops the connection", async () => {
  const dropping = http.createServer((request) => {
    request.socket.destroy();
  });
  await new Promise((resolve) => dropping.listen(0, "127.0.0.1", resolve));
  const isolated = createInspectorServer({ apiBase: new URL(`http://127.0.0.1:${dropping.address().port}`) });
  await new Promise((resolve) => isolated.listen(0, "127.0.0.1", resolve));
  try {
    const response = await fetch(`http://127.0.0.1:${isolated.address().port}/api/v1/sessions/task-ok`);
    assert.equal(response.status, 502);
  } finally {
    await new Promise((resolve) => isolated.close(resolve));
    await new Promise((resolve) => dropping.close(resolve));
  }
});

test("rejects malformed static targets and remains available", async () => {
  assert.equal(await rawRequest(inspector.address().port, "//["), 400);

  const response = await fetch(`${inspectorBase}/`);
  assert.equal(response.status, 200);
});

test("rejects a non-loopback development listener", () => {
  assert.throws(
    () => readConfig({ INNER_LOOP_WEB_HOST: "0.0.0.0" }),
    /must be a loopback address/,
  );
  assert.equal(readConfig({}).host, "127.0.0.1");
  assert.equal(readConfig({ INNER_LOOP_WEB_HOST: "localhost" }).host, "127.0.0.1");
});

test("does not follow upstream redirects", async () => {
  const response = await fetch(`${inspectorBase}/api/v1/sessions/task-redirect`, { redirect: "manual" });

  assert.equal(response.status, 302);
  assert.equal(response.headers.get("location"), null);
  assert.equal(redirectRequests, 0);
});

test("rejects non-GET requests without contacting upstream", async () => {
  const before = upstreamRequests.length;
  const response = await fetch(`${inspectorBase}/api/v1/sessions/task-ok`, { method: "POST" });

  assert.equal(response.status, 405);
  assert.equal(upstreamRequests.length, before);
});
