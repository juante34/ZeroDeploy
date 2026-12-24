// Contrato comercial USB Free/Pro: activación con entitlement JWT ES256,
// refresh con rotación, reserva/consumo atómico, complete anti-replay,
// preemisión offline, límites por plan, revocación y firma.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

import { createApp } from "../src/app.js";
import { decodeJwtUnsafe, sha256Hex, verifyJwt } from "../src/crypto.js";
import { D1Store, R2Artifacts } from "../src/store-d1.js";
import { MemoryArtifacts, MemoryStore } from "../src/store-memory.js";

const ADMIN_TOKEN = "token-admin-ficticio-solo-tests";
const hash = (ch) => ch.repeat(64);
const DEVICE = hash("d");
const DEVICE2 = hash("e");
const PROFILE = hash("a");
const PROFILE2 = hash("b");
const USB = hash("c");
const SERIAL = hash("f");

function makeApp(envOverrides = {}, store = new MemoryStore()) {
  let current = new Date("2026-01-01T10:00:00.000Z");
  const app = createApp({
    store,
    artifacts: new MemoryArtifacts(),
    env: { ADMIN_TOKEN, ENVIRONMENT: "test", ...envOverrides },
    now: () => current,
  });
  return {
    app,
    store,
    advanceHours(hours) {
      current = new Date(current.getTime() + hours * 3600 * 1000);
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

async function bootstrap(app, { plan = "pro-tech", credits = 0, ...rest } = {}) {
  const res = await call(app, "POST", "/v1/admin/bootstrap", {
    headers: { authorization: `Bearer ${ADMIN_TOKEN}` },
    body: { tenantName: "Cliente Ficticio", plan, credits, ...rest },
  });
  assert.equal(res.status, 201, JSON.stringify(res.body));
  return res.body;
}

async function activate(app, tenant, deviceIdHash = DEVICE) {
  const res = await call(app, "POST", "/v1/licenses/activate", {
    body: { licenseKey: tenant.licenseKey, deviceIdHash, builderVersion: "5.1.0" },
  });
  assert.equal(res.status, 200, JSON.stringify(res.body));
  return res.body;
}

const bearer = (token) => ({ authorization: `Bearer ${token}` });
const reserveBody = (overrides = {}) => ({
  profileHash: PROFILE, usbIdHash: USB, targetSerialHash: SERIAL, mode: "workshop", ...overrides,
});

test("activación: entitlement JWT ES256 con claims del contrato, sin API key", async () => {
  const { app, store } = makeApp();
  const tenant = await bootstrap(app, { plan: "pro-tech" });
  const res = await activate(app, tenant);
  assert.equal(res.tokenType, "zd-entitlement");
  assert.equal(res.license.plan, "pro-tech");
  assert.ok(res.features.includes("offline-preissue"));
  assert.equal(res.limits.maxProfiles, 5);
  assert.deepEqual(res.modes, ["workshop", "supplier", "enduser"]);
  assert.equal(res.scope, "builder");

  const { header, payload } = decodeJwtUnsafe(res.entitlement);
  assert.equal(header.alg, "ES256");
  assert.equal(header.typ, "zd-entitlement");
  assert.ok(header.kid);
  assert.equal(payload.sub, tenant.licenseId);
  assert.equal(payload.tenantId, tenant.tenantId);
  assert.equal(payload.plan, "pro-tech");
  assert.equal(payload.deviceBinding, DEVICE);
  assert.ok(payload.jti);
  assert.equal(payload.exp - payload.iat, 72 * 3600);

  // Firma verificable con la clave pública publicada por kid.
  const jwks = await call(app, "GET", "/.well-known/jwks.json");
  const verifyKeys = new Map(jwks.body.keys.map((k) => [k.kid, k]));
  const verified = await verifyJwt(res.entitlement, verifyKeys, {
    typ: "zd-entitlement", nowSeconds: payload.iat + 10,
  });
  assert.equal(verified.payload.jti, payload.jti);

  // En BD solo el hash de la licenseKey.
  const stored = await store.findLicenseById(tenant.licenseId);
  assert.equal(stored.keyHash, await sha256Hex(tenant.licenseKey));
  assert.ok(!JSON.stringify(stored).includes(tenant.licenseKey));

  // Clave mala / campos inválidos.
  const bad = await call(app, "POST", "/v1/licenses/activate", {
    body: { licenseKey: "zd_lic_inventada", deviceIdHash: DEVICE, builderVersion: "5.1.0" },
  });
  assert.equal(bad.status, 404);
  assert.equal(bad.body.error.code, "license_not_found");
  const noDevice = await call(app, "POST", "/v1/licenses/activate", {
    body: { licenseKey: tenant.licenseKey, builderVersion: "5.1.0" },
  });
  assert.equal(noDevice.status, 400);
});

test("device binding: free solo 1 dispositivo; pro-tech admite 2", async () => {
  const { app } = makeApp();
  const free = await bootstrap(app, { plan: "free" });
  await activate(app, free, DEVICE);
  const second = await call(app, "POST", "/v1/licenses/activate", {
    body: { licenseKey: free.licenseKey, deviceIdHash: DEVICE2, builderVersion: "5.1.0" },
  });
  assert.equal(second.status, 403);
  assert.equal(second.body.error.code, "device_limit_reached");
  // Reactivar el mismo dispositivo sí vale (nuevo entitlement).
  await activate(app, free, DEVICE);

  const pro = await bootstrap(app, { plan: "pro-tech" });
  await activate(app, pro, DEVICE);
  await activate(app, pro, DEVICE2);
});

test("refresh: rota el jti, exige mismo dispositivo y entitlement vivo", async () => {
  const { app, advanceHours } = makeApp();
  const tenant = await bootstrap(app, { plan: "pro-tech" });
  const first = await activate(app, tenant);

  const wrongDevice = await call(app, "POST", "/v1/licenses/refresh", {
    headers: bearer(first.entitlement),
    body: { deviceIdHash: DEVICE2 },
  });
  assert.equal(wrongDevice.status, 403);
  assert.equal(wrongDevice.body.error.code, "device_binding_mismatch");

  const refreshed = await call(app, "POST", "/v1/licenses/refresh", {
    headers: bearer(first.entitlement),
    body: { deviceIdHash: DEVICE },
  });
  assert.equal(refreshed.status, 200, JSON.stringify(refreshed.body));
  assert.notEqual(
    decodeJwtUnsafe(refreshed.body.entitlement).payload.jti,
    decodeJwtUnsafe(first.entitlement).payload.jti,
  );

  // El entitlement anterior quedó revocado (rotación).
  const reuseOld = await call(app, "POST", "/v1/licenses/refresh", {
    headers: bearer(first.entitlement),
    body: { deviceIdHash: DEVICE },
  });
  assert.equal(reuseOld.status, 401);
  assert.equal(reuseOld.body.error.code, "entitlement_revoked");

  // Tras 72 h el entitlement caduca: hay que reactivar con la licenseKey.
  advanceHours(73);
  const expired = await call(app, "POST", "/v1/licenses/refresh", {
    headers: bearer(refreshed.body.entitlement),
    body: { deviceIdHash: DEVICE },
  });
  assert.equal(expired.status, 401);
  assert.equal(expired.body.error.code, "entitlement_expired");
  await activate(app, tenant);
});

test("reserve + complete: token 15 min ligado, cuota, idempotencia y anti-replay", async () => {
  const { app } = makeApp();
  const tenant = await bootstrap(app, { plan: "free" }); // cuota 3/mes
  const { entitlement } = await activate(app, tenant);

  const noKey = await call(app, "POST", "/v1/deployments/reserve", {
    headers: bearer(entitlement), body: reserveBody(),
  });
  assert.equal(noKey.status, 400);
  assert.equal(noKey.body.error.code, "missing_idempotency_key");

  const reserved = await call(app, "POST", "/v1/deployments/reserve", {
    headers: { ...bearer(entitlement), "idempotency-key": "res-1" },
    body: reserveBody(),
  });
  assert.equal(reserved.status, 201, JSON.stringify(reserved.body));
  assert.equal(reserved.body.consumption.source, "quota");
  assert.equal(reserved.body.consumption.quotaRemaining, 2);
  const { header, payload } = decodeJwtUnsafe(reserved.body.deploymentToken);
  assert.equal(header.typ, "zd-deployment");
  assert.equal(payload.exp - payload.iat, 15 * 60);
  assert.equal(payload.deploymentId, reserved.body.deploymentId);
  assert.equal(payload.profileHash, PROFILE);
  assert.equal(payload.usbIdHash, USB);
  assert.equal(payload.targetSerialHash, SERIAL);
  assert.equal(payload.mode, "workshop");
  assert.ok(payload.nonce && payload.jti);

  // Reintento idempotente: mismo token, sin consumir otra cuota.
  const retry = await call(app, "POST", "/v1/deployments/reserve", {
    headers: { ...bearer(entitlement), "idempotency-key": "res-1" },
    body: reserveBody(),
  });
  assert.equal(retry.status, 201);
  assert.equal(retry.body.deploymentToken, reserved.body.deploymentToken);
  assert.equal(retry.headers.get("idempotency-replayed"), "true");

  // Misma clave, otro cuerpo: conflicto.
  const conflict = await call(app, "POST", "/v1/deployments/reserve", {
    headers: { ...bearer(entitlement), "idempotency-key": "res-1" },
    body: reserveBody({ targetSerialHash: hash("1") }),
  });
  assert.equal(conflict.status, 409);
  assert.equal(conflict.body.error.code, "idempotency_conflict");

  // Modo supplier no incluido en free; perfil distinto supera maxProfiles=1.
  const supplier = await call(app, "POST", "/v1/deployments/reserve", {
    headers: { ...bearer(entitlement), "idempotency-key": "res-supplier" },
    body: reserveBody({ mode: "supplier" }),
  });
  assert.equal(supplier.status, 403);
  assert.equal(supplier.body.error.code, "mode_not_in_plan");
  const otherProfile = await call(app, "POST", "/v1/deployments/reserve", {
    headers: { ...bearer(entitlement), "idempotency-key": "res-p2" },
    body: reserveBody({ profileHash: PROFILE2 }),
  });
  assert.equal(otherProfile.status, 403);
  assert.equal(otherProfile.body.error.code, "profile_limit_reached");

  // Complete: un solo cierre, replay inocuo, resultado distinto 409.
  const complete = (key, status) => call(app, "POST", "/v1/deployments/complete", {
    headers: { "idempotency-key": key },
    body: {
      deploymentToken: reserved.body.deploymentToken,
      deploymentId: reserved.body.deploymentId,
      result: { status, durationSeconds: 600 },
    },
  });
  const done = await complete("cmp-1", "success");
  assert.equal(done.status, 200, JSON.stringify(done.body));
  assert.equal(done.body.alreadyRecorded, false);
  const replay = await complete("cmp-1", "success");
  assert.equal(replay.status, 200);
  const replayOtherKey = await complete("cmp-2", "success");
  assert.equal(replayOtherKey.status, 200);
  assert.equal(replayOtherKey.body.alreadyRecorded, true);
  const different = await complete("cmp-3", "failed");
  assert.equal(different.status, 409);
  assert.equal(different.body.error.code, "result_already_recorded");

  // Token manipulado no cierra nada.
  const tampered = `${reserved.body.deploymentToken.slice(0, -2)}xx`;
  const forged = await call(app, "POST", "/v1/deployments/complete", {
    headers: { "idempotency-key": "cmp-x" },
    body: { deploymentToken: tampered, result: { status: "success" } },
  });
  assert.equal(forged.status, 401);
});

test("límites: cuota agotada sin créditos = 402 sin consumir; con créditos sigue", async () => {
  const { app } = makeApp();
  const tenant = await bootstrap(app, { plan: "free", deploymentQuota: 1, credits: 1 });
  const { entitlement } = await activate(app, tenant);
  const reserve = (key) => call(app, "POST", "/v1/deployments/reserve", {
    headers: { ...bearer(entitlement), "idempotency-key": key },
    body: reserveBody(),
  });
  assert.equal((await reserve("q1")).body.consumption.source, "quota");
  const byCredit = await reserve("q2");
  assert.equal(byCredit.body.consumption.source, "credit");
  assert.equal(byCredit.body.consumption.creditsRemaining, 0);
  const empty = await reserve("q3");
  assert.equal(empty.status, 402);
  assert.equal(empty.body.error.code, "insufficient_credits");

  // pro-msp sin cuota: consume créditos; sin saldo, 402.
  const msp = await bootstrap(app, { plan: "pro-msp", credits: 0 });
  const mspEnt = (await activate(app, msp)).entitlement;
  const denied = await call(app, "POST", "/v1/deployments/reserve", {
    headers: { ...bearer(mspEnt), "idempotency-key": "m1" },
    body: reserveBody({ mode: "supplier" }),
  });
  assert.equal(denied.status, 402);
});

test("preissue: lote offline <=72 h todo o nada, límites y complete posterior", async () => {
  const { app, advanceHours } = makeApp();
  const free = await bootstrap(app, { plan: "free" });
  const freeEnt = (await activate(app, free)).entitlement;
  const denied = await call(app, "POST", "/v1/deployments/preissue", {
    headers: { ...bearer(freeEnt), "idempotency-key": "pre-free" },
    body: { count: 1, profileHash: PROFILE, usbIdHash: USB, mode: "supplier" },
  });
  assert.equal(denied.status, 403);
  assert.equal(denied.body.error.code, "feature_not_in_plan");

  const tenant = await bootstrap(app, { plan: "pro-tech", deploymentQuota: 2 });
  const { entitlement } = await activate(app, tenant);
  const preissue = (key, body) => call(app, "POST", "/v1/deployments/preissue", {
    headers: { ...bearer(entitlement), "idempotency-key": key },
    body: { profileHash: PROFILE, usbIdHash: USB, mode: "supplier", ...body },
  });

  const tooMany = await preissue("pre-big", { count: 11 });
  assert.equal(tooMany.status, 400);
  const tooLong = await preissue("pre-long", { count: 1, expiresInHours: 73 });
  assert.equal(tooLong.status, 400);

  // Lote mayor que la cuota (2) sin créditos: 402 y no consume nada.
  const noBalance = await preissue("pre-3", { count: 3 });
  assert.equal(noBalance.status, 402);
  const ok = await preissue("pre-2", {
    count: 2, expiresInHours: 72, targetSerialHashes: [SERIAL, null],
  });
  assert.equal(ok.status, 201, JSON.stringify(ok.body));
  assert.equal(ok.body.tokens.length, 2);
  const first = decodeJwtUnsafe(ok.body.tokens[0].deploymentToken);
  assert.equal(first.header.typ, "zd-deployment");
  assert.equal(first.payload.exp - first.payload.iat, 72 * 3600);
  assert.equal(first.payload.preissued, true);
  assert.equal(first.payload.targetSerialHash, SERIAL);
  assert.equal(decodeJwtUnsafe(ok.body.tokens[1].deploymentToken).payload.targetSerialHash, null);

  // Reintento idempotente devuelve el mismo lote sin consumir de nuevo.
  const retry = await preissue("pre-2", {
    count: 2, expiresInHours: 72, targetSerialHashes: [SERIAL, null],
  });
  assert.equal(retry.body.tokens[0].deploymentToken, ok.body.tokens[0].deploymentToken);

  // Complete offline al volver: incluso pasadas las 72 h del exp, dentro
  // de la ventana de cierre; la segunda vez es replay.
  advanceHours(80);
  const complete = await call(app, "POST", "/v1/deployments/complete", {
    headers: { "idempotency-key": "pre-cmp-1" },
    body: { deploymentToken: ok.body.tokens[0].deploymentToken, result: { status: "success" } },
  });
  assert.equal(complete.status, 200, JSON.stringify(complete.body));
});

test("revocación: licencia revocada corta refresh/reserve; reset de dispositivos", async () => {
  const { app } = makeApp();
  const tenant = await bootstrap(app, { plan: "pro-tech" });
  const { entitlement } = await activate(app, tenant);

  const badAdmin = await call(app, "POST", `/v1/admin/licenses/${tenant.licenseId}/revoke`, {
    headers: bearer("no-es-admin"),
  });
  assert.equal(badAdmin.status, 401);

  const revoked = await call(app, "POST", `/v1/admin/licenses/${tenant.licenseId}/revoke`, {
    headers: bearer(ADMIN_TOKEN),
  });
  assert.equal(revoked.status, 200);
  const refresh = await call(app, "POST", "/v1/licenses/refresh", {
    headers: bearer(entitlement), body: { deviceIdHash: DEVICE },
  });
  assert.ok([401, 403].includes(refresh.status));
  const reserve = await call(app, "POST", "/v1/deployments/reserve", {
    headers: { ...bearer(entitlement), "idempotency-key": "rev-1" },
    body: reserveBody(),
  });
  assert.ok([401, 403].includes(reserve.status));
  const reactivate = await call(app, "POST", "/v1/licenses/activate", {
    body: { licenseKey: tenant.licenseKey, deviceIdHash: DEVICE, builderVersion: "5.1.0" },
  });
  assert.equal(reactivate.status, 403);
  assert.equal(reactivate.body.error.code, "license_revoked");

  // Reset de dispositivos en otra licencia free: libera el vínculo.
  const free = await bootstrap(app, { plan: "free" });
  await activate(app, free, DEVICE);
  const reset = await call(app, "POST", `/v1/admin/licenses/${free.licenseId}/reset-devices`, {
    headers: bearer(ADMIN_TOKEN),
  });
  assert.equal(reset.body.devicesRevoked, 1);
  await activate(app, free, DEVICE2);
});

test("firma: token de otro kid/clave se rechaza; rotación con clave retirada verifica", async () => {
  const { app } = makeApp();
  const tenant = await bootstrap(app, { plan: "pro-tech" });
  const { entitlement } = await activate(app, tenant);
  const jwks = await call(app, "GET", "/v1/signing-keys");
  const verifyKeys = new Map(jwks.body.keys.map((k) => [k.kid, k]));
  const { payload } = decodeJwtUnsafe(entitlement);

  // Manipular el payload (plan) rompe la firma.
  const [head, , signature] = entitlement.split(".");
  const forgedPayload = Buffer.from(JSON.stringify({ ...payload, plan: "pro-msp" })).toString("base64url");
  await assert.rejects(
    verifyJwt(`${head}.${forgedPayload}.${signature}`, verifyKeys, {
      typ: "zd-entitlement", nowSeconds: payload.iat + 10,
    }),
    (err) => err.code === "jwt_bad_signature",
  );
  // typ equivocado también.
  await assert.rejects(
    verifyJwt(entitlement, verifyKeys, { typ: "zd-deployment", nowSeconds: payload.iat + 10 }),
    (err) => err.code === "jwt_wrong_typ",
  );

  // Rotación: app nueva con clave distinta pero la pública anterior como
  // retirada -> el entitlement viejo sigue verificando (y su jti existe
  // si comparten store).
  const sharedStore = new MemoryStore();
  const before = makeApp({ SIGNING_KEY_ID: "zd-2026-01" }, sharedStore);
  const tenant2 = await bootstrap(before.app, { plan: "pro-tech" });
  const old = await activate(before.app, tenant2);
  const oldJwks = await call(before.app, "GET", "/v1/signing-keys");
  const after = makeApp({
    SIGNING_KEY_ID: "zd-2026-02",
    SIGNING_RETIRED_PUBLIC_KEYS_JSON: JSON.stringify(oldJwks.body.keys),
  }, sharedStore);
  const refreshed = await call(after.app, "POST", "/v1/licenses/refresh", {
    headers: bearer(old.entitlement), body: { deviceIdHash: DEVICE },
  });
  assert.equal(refreshed.status, 200, JSON.stringify(refreshed.body));
  assert.equal(decodeJwtUnsafe(refreshed.body.entitlement).header.kid, "zd-2026-02");
  const keysNow = await call(after.app, "GET", "/v1/signing-keys");
  assert.deepEqual(keysNow.body.keys.map((k) => k.kid).sort(), ["zd-2026-01", "zd-2026-02"]);
});

test("rate limit de activación más estricto que el global", async () => {
  const { app } = makeApp({ ACTIVATION_RATE_LIMIT_PER_MINUTE: "3" });
  for (let i = 0; i < 3; i += 1) {
    const res = await call(app, "POST", "/v1/licenses/activate", {
      body: { licenseKey: `zd_lic_falsa_${i}`, deviceIdHash: DEVICE, builderVersion: "5.1.0" },
    });
    assert.equal(res.status, 404);
  }
  const limited = await call(app, "POST", "/v1/licenses/activate", {
    body: { licenseKey: "zd_lic_falsa_4", deviceIdHash: DEVICE, builderVersion: "5.1.0" },
  });
  assert.equal(limited.status, 429);
  assert.equal(limited.body.error.code, "rate_limited");
});

test("auditoría sin secretos", async () => {
  const { app, store } = makeApp();
  const tenant = await bootstrap(app, { plan: "pro-tech" });
  const { entitlement } = await activate(app, tenant);
  const reserved = await call(app, "POST", "/v1/deployments/reserve", {
    headers: { ...bearer(entitlement), "idempotency-key": "aud-1" },
    body: reserveBody(),
  });
  const auditJson = JSON.stringify(store.auditLog);
  for (const secret of [tenant.licenseKey, tenant.apiKey, entitlement, reserved.body.deploymentToken, DEVICE]) {
    assert.ok(!auditJson.includes(secret), "la auditoría no debe contener secretos ni hashes de dispositivo");
  }
  assert.ok(store.auditLog.some((e) => e.action === "deployment.reserved"));
});

// --- D1: mismo flujo comercial sobre el schema.sql real (SQLite) ---
let DatabaseSync = null;
try {
  ({ DatabaseSync } = await import("node:sqlite"));
} catch {
  DatabaseSync = null;
}

class FakeD1 {
  constructor(db) {
    this.db = db;
  }

  prepare(sql) {
    const db = this.db;
    const make = (params) => ({
      bind: (...next) => make(next),
      async first() {
        return db.prepare(sql).get(...params) ?? null;
      },
      async run() {
        const result = db.prepare(sql).run(...params);
        return { meta: { changes: Number(result.changes) } };
      },
      async all() {
        return { results: db.prepare(sql).all(...params) };
      },
    });
    return make([]);
  }
}

test("adaptador D1: flujo comercial completo sobre schema.sql", { skip: !DatabaseSync }, async () => {
  const db = new DatabaseSync(":memory:");
  db.exec(readFileSync(new URL("../schema.sql", import.meta.url), "utf8"));
  const { app } = makeApp({}, new D1Store(new FakeD1(db)));
  // makeApp monta MemoryArtifacts; el store es D1, que es lo que se prueba.
  void R2Artifacts;

  const tenant = await bootstrap(app, { plan: "pro-tech", deploymentQuota: 2 });
  const { entitlement } = await activate(app, tenant);

  const reserved = await call(app, "POST", "/v1/deployments/reserve", {
    headers: { ...bearer(entitlement), "idempotency-key": "d1-res-1" },
    body: reserveBody(),
  });
  assert.equal(reserved.status, 201, JSON.stringify(reserved.body));
  assert.equal(reserved.body.consumption.quotaRemaining, 1);

  const preissued = await call(app, "POST", "/v1/deployments/preissue", {
    headers: { ...bearer(entitlement), "idempotency-key": "d1-pre-1" },
    body: { count: 1, profileHash: PROFILE, usbIdHash: USB, mode: "supplier" },
  });
  assert.equal(preissued.status, 201, JSON.stringify(preissued.body));

  // Cuota agotada (2/2) y sin créditos: 402.
  const denied = await call(app, "POST", "/v1/deployments/reserve", {
    headers: { ...bearer(entitlement), "idempotency-key": "d1-res-2" },
    body: reserveBody(),
  });
  assert.equal(denied.status, 402);

  const complete = await call(app, "POST", "/v1/deployments/complete", {
    headers: { "idempotency-key": "d1-cmp-1" },
    body: { deploymentToken: reserved.body.deploymentToken, result: { status: "success" } },
  });
  assert.equal(complete.status, 200, JSON.stringify(complete.body));
  const replay = await call(app, "POST", "/v1/deployments/complete", {
    headers: { "idempotency-key": "d1-cmp-2" },
    body: { deploymentToken: reserved.body.deploymentToken, result: { status: "failed" } },
  });
  assert.equal(replay.status, 409);

  // Solo hashes en BD: ni licenseKey ni tokens en claro.
  const dump = JSON.stringify([
    ...db.prepare("SELECT key_hash FROM licenses").all(),
    ...db.prepare("SELECT token_hash, jti FROM deployment_authorizations").all(),
  ]);
  assert.ok(!dump.includes(tenant.licenseKey));
  assert.ok(!dump.includes(reserved.body.deploymentToken));
  db.close();
});

test("usb-entitlement v5.2: scope usb ligado, gracia solo workshop, sin refresh/preissue", async () => {
  const { app, store } = makeApp();
  const tenant = await bootstrap(app, { plan: "pro-tech" });
  const { entitlement } = await activate(app, tenant);
  const usbBody = (overrides = {}) => ({
    profileHash: PROFILE, usbIdHash: USB, mode: "workshop",
    features: ["usb-workshop", "winget-catalog", "backup-basic", "oem-drivers"],
    maxInstallations: 10, ...overrides,
  });

  const issued = await call(app, "POST", "/v1/licenses/usb-entitlement", {
    headers: bearer(entitlement), body: usbBody(),
  });
  assert.equal(issued.status, 201, JSON.stringify(issued.body));
  assert.equal(issued.body.scope, "usb");
  assert.equal(issued.body.plan, "pro-tech");
  const { header, payload } = decodeJwtUnsafe(issued.body.entitlement);
  assert.equal(header.typ, "zd-entitlement");
  assert.equal(payload.scope, "usb");
  assert.equal(payload.plan, "pro-tech");
  assert.deepEqual(payload.deviceBinding, { profileHash: PROFILE, usbIdHash: USB, mode: "workshop" });
  assert.deepEqual(payload.modes, ["workshop"]);
  assert.equal(payload.exp - payload.iat, 72 * 3600);
  assert.deepEqual(payload.limits.offlineGrace, { maxDeployments: 3, windowHours: 72, modes: ["workshop"] });
  assert.equal(payload.limits.maxInstallationsPerUsb, 10);
  // jti registrado y revocable.
  const record = await store.getEntitlement(payload.jti);
  assert.equal(record.scope, "usb");
  assert.equal(record.profileHash, PROFILE);

  // Supplier: sin gracia offline.
  const supplier = await call(app, "POST", "/v1/licenses/usb-entitlement", {
    headers: bearer(entitlement),
    body: usbBody({ mode: "supplier", features: ["usb-supplier", "offline-preissue"] }),
  });
  assert.equal(supplier.status, 201, JSON.stringify(supplier.body));
  assert.equal(decodeJwtUnsafe(supplier.body.entitlement).payload.limits.offlineGrace, null);

  // Validaciones: feature fuera de plan/desconocida, sin feature del modo,
  // tope de instalaciones del plan (50) y modo inválido.
  for (const [body, status, code] of [
    [usbBody({ features: ["usb-workshop", "multi-client-profiles"] }), 403, "feature_not_in_plan"],
    [usbBody({ features: ["usb-workshop", "inventada"] }), 400, "validation"],
    [usbBody({ features: ["winget-catalog"] }), 403, "feature_not_in_plan"],
    [usbBody({ maxInstallations: 51 }), 403, "installations_limit_exceeded"],
    [usbBody({ mode: "rmm" }), 400, "validation"],
  ]) {
    const res = await call(app, "POST", "/v1/licenses/usb-entitlement", {
      headers: bearer(entitlement), body,
    });
    assert.equal(res.status, status, JSON.stringify(res.body));
    assert.equal(res.body.error.code, code);
  }

  // Free no tiene entitlement USB.
  const free = await bootstrap(app, { plan: "free" });
  const freeEnt = (await activate(app, free)).entitlement;
  const freeUsb = await call(app, "POST", "/v1/licenses/usb-entitlement", {
    headers: bearer(freeEnt), body: usbBody(),
  });
  assert.equal(freeUsb.status, 403);
  assert.equal(freeUsb.body.error.code, "plan_not_pro");

  // El entitlement USB no refresca (no obtiene Builder) ni preemite ni
  // emite otro entitlement USB.
  const usbToken = issued.body.entitlement;
  for (const [path, body, headers] of [
    ["/v1/licenses/refresh", { deviceIdHash: DEVICE }, bearer(usbToken)],
    ["/v1/licenses/usb-entitlement", usbBody(), bearer(usbToken)],
    ["/v1/deployments/preissue",
      { count: 1, profileHash: PROFILE, usbIdHash: USB, mode: "supplier" },
      { ...bearer(usbToken), "idempotency-key": "usb-pre" }],
  ]) {
    const res = await call(app, "POST", path, { headers, body });
    assert.equal(res.status, 403, `${path} ${JSON.stringify(res.body)}`);
    assert.equal(res.body.error.code, "entitlement_scope_not_allowed");
  }

  // Reserve con entitlement USB: binding coincidente sí, distinto no.
  const reserved = await call(app, "POST", "/v1/deployments/reserve", {
    headers: { ...bearer(usbToken), "idempotency-key": "usb-res-1" },
    body: reserveBody(),
  });
  assert.equal(reserved.status, 201, JSON.stringify(reserved.body));
  const depPayload = decodeJwtUnsafe(reserved.body.deploymentToken).payload;
  assert.equal(depPayload.plan, "pro-tech");
  assert.equal(depPayload.mode, "workshop");
  assert.equal(depPayload.entitlementJti, payload.jti);
  const mismatch = await call(app, "POST", "/v1/deployments/reserve", {
    headers: { ...bearer(usbToken), "idempotency-key": "usb-res-2" },
    body: reserveBody({ usbIdHash: hash("9") }),
  });
  assert.equal(mismatch.status, 403);
  assert.equal(mismatch.body.error.code, "device_binding_mismatch");

  // Complete en la forma que envía WinPE (result string + token en cuerpo).
  const complete = await call(app, "POST", "/v1/deployments/complete", {
    headers: { ...bearer(reserved.body.deploymentToken), "idempotency-key": "usb-res-1" },
    body: {
      deploymentToken: reserved.body.deploymentToken,
      deploymentId: reserved.body.deploymentId,
      nonce: depPayload.nonce,
      result: "phase1-complete",
      profileHash: PROFILE, usbIdHash: USB, targetSerialHash: SERIAL, mode: "workshop",
    },
  });
  assert.equal(complete.status, 200, JSON.stringify(complete.body));
  assert.equal(complete.body.status, "success");
});

test("preissue v5.2: solo supplier/enduser, ligado al jti USB si se pasa", async () => {
  const { app } = makeApp();
  const tenant = await bootstrap(app, { plan: "pro-msp", credits: 5 });
  const { entitlement } = await activate(app, tenant);
  const workshop = await call(app, "POST", "/v1/deployments/preissue", {
    headers: { ...bearer(entitlement), "idempotency-key": "pre-ws" },
    body: { count: 1, profileHash: PROFILE, usbIdHash: USB, mode: "workshop" },
  });
  assert.equal(workshop.status, 403);
  assert.equal(workshop.body.error.code, "mode_not_preissuable");

  const ok = await call(app, "POST", "/v1/deployments/preissue", {
    headers: { ...bearer(entitlement), "idempotency-key": "pre-sup" },
    body: {
      count: 2, profileHash: PROFILE, usbIdHash: USB, mode: "enduser",
      expiresInHours: 72, usbEntitlementJti: "ent_usb_de_prueba",
    },
  });
  assert.equal(ok.status, 201, JSON.stringify(ok.body));
  const payload = decodeJwtUnsafe(ok.body.tokens[0].deploymentToken).payload;
  assert.equal(payload.mode, "enduser");
  assert.equal(payload.plan, "pro-msp");
  assert.equal(payload.entitlementJti, "ent_usb_de_prueba");
  assert.ok(payload.exp - payload.iat <= 72 * 3600);
});
