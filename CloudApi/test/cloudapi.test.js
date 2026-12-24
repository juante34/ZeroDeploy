import assert from "node:assert/strict";
import test from "node:test";

import { createApp } from "../src/app.js";
import { verifyManifest } from "../src/crypto.js";
import { MemoryArtifacts, MemoryStore } from "../src/store-memory.js";

const ADMIN_TOKEN = "token-admin-ficticio-solo-tests";
const ENGINE_SHA256 = "a".repeat(64);

function makeApp(envOverrides = {}) {
  let current = new Date("2026-01-01T10:00:00.000Z");
  const store = new MemoryStore();
  const app = createApp({
    store,
    artifacts: new MemoryArtifacts(
      new Map([["engine/ZeroDeploy.Staging.exe", { sizeBytes: 123456, sha256: ENGINE_SHA256 }]]),
    ),
    env: { ADMIN_TOKEN, ENVIRONMENT: "test", ...envOverrides },
    now: () => current,
  });
  return {
    app,
    store,
    advanceMinutes(minutes) {
      current = new Date(current.getTime() + minutes * 60000);
    },
  };
}

async function call(app, method, path, { body, headers = {} } = {}) {
  const response = await app.fetch(
    new Request(`http://local.test${path}`, {
      method,
      headers: { "content-type": "application/json", ...headers },
      body: body === undefined ? undefined : JSON.stringify(body),
    }),
  );
  return { status: response.status, headers: response.headers, body: await response.json() };
}

async function bootstrap(app, credits = 3) {
  const res = await call(app, "POST", "/v1/admin/bootstrap", {
    headers: { authorization: `Bearer ${ADMIN_TOKEN}` },
    body: {
      tenantName: "MSP Ficticio de Tests",
      credits,
      profile: { name: "Perfil test", config: { apps: ["ejemplo"], joinDomain: false } },
      engine: {
        version: "0.1.0",
        r2Key: "engine/ZeroDeploy.Staging.exe",
        sizeBytes: 123456,
        sha256: ENGINE_SHA256,
      },
    },
  });
  assert.equal(res.status, 201, JSON.stringify(res.body));
  return res.body;
}

function auth(apiKey) {
  return { authorization: `Bearer ${apiKey}` };
}

async function activate(app, tenant) {
  const res = await call(app, "POST", "/v1/licenses/activate", {
    headers: auth(tenant.apiKey),
    body: { licenseKey: tenant.licenseKey, machineLabel: "PC-TALLER-01" },
  });
  assert.equal(res.status, 200, JSON.stringify(res.body));
  return res.body;
}

test("health y clave pública de firma", async () => {
  const { app } = makeApp();
  const health = await call(app, "GET", "/health");
  assert.equal(health.status, 200);
  assert.equal(health.body.ok, true);

  const key = await call(app, "GET", "/v1/manifests/public-key");
  assert.equal(key.status, 200);
  assert.equal(key.body.alg, "ECDSA_P256_SHA256");
  assert.equal(key.body.publicKeyJwk.crv, "P-256");
  assert.equal(key.body.publicKeyJwk.d, undefined, "nunca exponer la clave privada");
});

test("flujo completo: activar, créditos, token, manifiesto firmado y resultado", async () => {
  const { app, store } = makeApp();
  const tenant = await bootstrap(app, 3);

  const activation = await activate(app, tenant);
  assert.equal(activation.license.status, "active");
  assert.equal(activation.credits, 3);

  const credits = await call(app, "GET", "/v1/credits", { headers: auth(tenant.apiKey) });
  assert.equal(credits.body.balance, 3);
  assert.equal(credits.body.recentLedger[0].reason, "admin_grant");

  const tokenRes = await call(app, "POST", "/v1/deployment-tokens", {
    headers: { ...auth(tenant.apiKey), "idempotency-key": "token-1" },
    body: { profileId: tenant.profileId },
  });
  assert.equal(tokenRes.status, 201, JSON.stringify(tokenRes.body));
  assert.match(tokenRes.body.token, /^zdt_/);
  assert.equal(tokenRes.body.creditsRemaining, 2);

  const redeem = await call(app, "POST", "/v1/manifests/redeem", {
    body: { token: tokenRes.body.token },
  });
  assert.equal(redeem.status, 200, JSON.stringify(redeem.body));
  const { manifest, envelope, signature, resultToken } = redeem.body;
  assert.equal(manifest.engine.version, "0.1.0");
  assert.equal(manifest.engine.artifact.key, "engine/ZeroDeploy.Staging.exe");
  assert.equal(manifest.engine.artifact.sizeBytes, 123456);
  assert.equal(manifest.engine.artifact.sha256, ENGINE_SHA256);
  assert.equal(manifest.profile.config.joinDomain, false);
  assert.equal(manifest.profileId, tenant.profileId);
  assert.equal(manifest.engineVersion, "0.1.0");
  assert.equal(manifest.artifacts[0].kind, "staging");
  assert.equal(manifest.artifacts[0].name, "ZeroDeploy.Staging.exe");
  assert.equal(envelope.algorithm, "ES256");
  assert.deepEqual(JSON.parse(Buffer.from(envelope.payload, "base64").toString("utf8")), manifest);
  assert.equal(Buffer.from(envelope.signature, "base64").length, 64);

  // Firma ECDSA válida sobre el manifiesto exacto; manipulada = inválida.
  assert.equal(await verifyManifest(manifest, signature.value, signature.publicKeyJwk), true);
  const tampered = { ...manifest, tenantId: "ten_otro" };
  assert.equal(await verifyManifest(tampered, signature.value, signature.publicKeyJwk), false);

  const result = await call(app, "POST", manifest.resultEndpoint, {
    headers: { "x-result-token": resultToken },
    body: { status: "success", durationSeconds: 742 },
  });
  assert.equal(result.status, 200, JSON.stringify(result.body));
  assert.equal(result.body.deployment.status, "success");
  assert.equal(result.body.deployment.durationSeconds, 742);

  const after = await call(app, "GET", "/v1/credits", { headers: auth(tenant.apiKey) });
  assert.equal(after.body.balance, 2);
  assert.equal(after.body.recentLedger[0].delta, -1);
  assert.equal(after.body.recentLedger[0].reason, "deployment_token");

  // Auditoría registrada y sin hashes filtrados en respuestas.
  const actions = store.auditLog.map((event) => event.action);
  assert.ok(actions.includes("license.activated"));
  assert.ok(actions.includes("manifest.issued"));
  assert.ok(actions.includes("deployment.result"));
  const serialized = JSON.stringify([tenant, activation, tokenRes.body, redeem.body, result.body]);
  for (const hash of store.apiKeysByHash.keys()) assert.ok(!serialized.includes(hash));
  for (const hash of store.tokensByHash.keys()) assert.ok(!serialized.includes(hash));
});

test("auth fallida: API key y admin incorrectos", async () => {
  const { app } = makeApp();
  const noKey = await call(app, "GET", "/v1/credits");
  assert.equal(noKey.status, 401);
  const badKey = await call(app, "GET", "/v1/credits", { headers: auth("zd_live_inventada") });
  assert.equal(badKey.status, 401);
  const badAdmin = await call(app, "POST", "/v1/admin/bootstrap", {
    headers: { authorization: "Bearer incorrecto" },
    body: { tenantName: "X" },
  });
  assert.equal(badAdmin.status, 401);
});

test("sin licencia activa no hay token; sin créditos, 402", async () => {
  const { app } = makeApp();
  const tenant = await bootstrap(app, 1);

  const beforeActivation = await call(app, "POST", "/v1/deployment-tokens", {
    headers: auth(tenant.apiKey),
    body: { profileId: tenant.profileId },
  });
  assert.equal(beforeActivation.status, 403);
  assert.equal(beforeActivation.body.error.code, "license_not_active");

  await activate(app, tenant);
  const first = await call(app, "POST", "/v1/deployment-tokens", {
    headers: auth(tenant.apiKey),
    body: { profileId: tenant.profileId },
  });
  assert.equal(first.status, 201);
  assert.equal(first.body.creditsRemaining, 0);

  const second = await call(app, "POST", "/v1/deployment-tokens", {
    headers: auth(tenant.apiKey),
    body: { profileId: tenant.profileId },
  });
  assert.equal(second.status, 402);
  assert.equal(second.body.error.code, "insufficient_credits");
});

test("token de un solo uso, desconocido y caducado", async () => {
  const { app, advanceMinutes } = makeApp();
  const tenant = await bootstrap(app, 5);
  await activate(app, tenant);

  const unknown = await call(app, "POST", "/v1/manifests/redeem", { body: { token: "zdt_no_existe" } });
  assert.equal(unknown.status, 401);

  const tokenRes = await call(app, "POST", "/v1/deployment-tokens", {
    headers: auth(tenant.apiKey),
    body: { profileId: tenant.profileId },
  });
  const first = await call(app, "POST", "/v1/manifests/redeem", { body: { token: tokenRes.body.token } });
  assert.equal(first.status, 200);
  const reuse = await call(app, "POST", "/v1/manifests/redeem", { body: { token: tokenRes.body.token } });
  assert.equal(reuse.status, 409);
  assert.equal(reuse.body.error.code, "token_already_used");

  const expiring = await call(app, "POST", "/v1/deployment-tokens", {
    headers: auth(tenant.apiKey),
    body: { profileId: tenant.profileId },
  });
  advanceMinutes(16); // TTL por defecto: 15 minutos
  const expired = await call(app, "POST", "/v1/manifests/redeem", { body: { token: expiring.body.token } });
  assert.equal(expired.status, 410);
  assert.equal(expired.body.error.code, "token_expired");
});

test("idempotencia: reintento no descuenta otro crédito; conflicto si cambia el cuerpo", async () => {
  const { app } = makeApp();
  const tenant = await bootstrap(app, 2);
  await activate(app, tenant);

  const request = {
    headers: { ...auth(tenant.apiKey), "idempotency-key": "misma-clave" },
    body: { profileId: tenant.profileId },
  };
  const first = await call(app, "POST", "/v1/deployment-tokens", request);
  const replay = await call(app, "POST", "/v1/deployment-tokens", request);
  assert.equal(first.status, 201);
  assert.equal(replay.status, 201);
  assert.equal(replay.body.token, first.body.token);
  assert.equal(replay.headers.get("idempotency-replayed"), "true");

  const credits = await call(app, "GET", "/v1/credits", { headers: auth(tenant.apiKey) });
  assert.equal(credits.body.balance, 1, "solo un descuento pese al reintento");

  const conflict = await call(app, "POST", "/v1/deployment-tokens", {
    headers: { ...auth(tenant.apiKey), "idempotency-key": "misma-clave" },
    body: { profileId: "prf_otro" },
  });
  assert.equal(conflict.status, 409);
  assert.equal(conflict.body.error.code, "idempotency_conflict");
});

test("resultado: token incorrecto, repetición idéntica y resultado distinto", async () => {
  const { app } = makeApp();
  const tenant = await bootstrap(app, 1);
  await activate(app, tenant);
  const tokenRes = await call(app, "POST", "/v1/deployment-tokens", {
    headers: auth(tenant.apiKey),
    body: { profileId: tenant.profileId },
  });
  const redeem = await call(app, "POST", "/v1/manifests/redeem", { body: { token: tokenRes.body.token } });
  const endpoint = redeem.body.manifest.resultEndpoint;

  const wrong = await call(app, "POST", endpoint, {
    headers: { "x-result-token": "zdr_incorrecto" },
    body: { status: "success" },
  });
  assert.equal(wrong.status, 401);

  const ok = await call(app, "POST", endpoint, {
    headers: { "x-result-token": redeem.body.resultToken },
    body: { status: "failed", errorCode: "DRIVER_EXPORT", message: "Fallo ficticio de test" },
  });
  assert.equal(ok.status, 200);
  assert.equal(ok.body.deployment.errorCode, "DRIVER_EXPORT");

  const repeat = await call(app, "POST", endpoint, {
    headers: { "x-result-token": redeem.body.resultToken },
    body: { status: "failed" },
  });
  assert.equal(repeat.status, 200);
  assert.equal(repeat.body.alreadyRecorded, true);

  const different = await call(app, "POST", endpoint, {
    headers: { "x-result-token": redeem.body.resultToken },
    body: { status: "success" },
  });
  assert.equal(different.status, 409);
});

test("rate limiting básico por IP", async () => {
  const { app } = makeApp({ RATE_LIMIT_PER_MINUTE: "3" });
  for (let i = 0; i < 3; i += 1) {
    const res = await call(app, "GET", "/v1/credits");
    assert.equal(res.status, 401);
  }
  const limited = await call(app, "GET", "/v1/credits");
  assert.equal(limited.status, 429);
  assert.equal(limited.body.error.code, "rate_limited");
  assert.equal(limited.headers.get("retry-after"), "60");
  // Health queda fuera del límite (para monitorización).
  const health = await call(app, "GET", "/health");
  assert.equal(health.status, 200);
});

test("validación de entradas", async () => {
  const { app } = makeApp();
  const tenant = await bootstrap(app, 1);
  const missingProfile = await call(app, "POST", "/v1/deployment-tokens", {
    headers: auth(tenant.apiKey),
    body: {},
  });
  assert.equal(missingProfile.status, 400);
  const badStatus = await call(app, "POST", "/v1/deployments/dep_x/result", {
    body: { status: "casi" },
  });
  assert.equal(badStatus.status, 400);
  const notFound = await call(app, "GET", "/v1/no-existe", { headers: auth(tenant.apiKey) });
  assert.equal(notFound.status, 404);
});
