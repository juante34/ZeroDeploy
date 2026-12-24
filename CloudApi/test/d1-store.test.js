// Valida el adaptador D1 ejecutando su SQL real sobre SQLite en memoria
// (node:sqlite, Node >= 22.5). Si no está disponible, el test se omite:
// en Cloudflare el mismo SQL corre sobre D1.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

import { createApp } from "../src/app.js";
import { D1Store, R2Artifacts } from "../src/store-d1.js";

let DatabaseSync = null;
try {
  ({ DatabaseSync } = await import("node:sqlite"));
} catch {
  DatabaseSync = null;
}

/** Shim mínimo de la API de D1 (prepare/bind/first/run/all) sobre SQLite. */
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

test("adaptador D1: flujo completo sobre el schema.sql real", { skip: !DatabaseSync }, async () => {
  const db = new DatabaseSync(":memory:");
  db.exec(readFileSync(new URL("../schema.sql", import.meta.url), "utf8"));

  const app = createApp({
    store: new D1Store(new FakeD1(db)),
    artifacts: new R2Artifacts(null),
    env: { ADMIN_TOKEN: "token-admin-ficticio-solo-tests", ENVIRONMENT: "test" },
  });
  const call = async (method, path, { body, headers = {} } = {}) => {
    const response = await app.fetch(
      new Request(`http://local.test${path}`, {
        method,
        headers: { "content-type": "application/json", ...headers },
        body: body === undefined ? undefined : JSON.stringify(body),
      }),
    );
    return { status: response.status, body: await response.json() };
  };

  const bootstrap = await call("POST", "/v1/admin/bootstrap", {
    headers: { authorization: "Bearer token-admin-ficticio-solo-tests" },
    body: {
      tenantName: "MSP Ficticio D1",
      credits: 2,
      profile: { name: "Perfil D1", config: {} },
      engine: { version: "0.1.0", r2Key: "engine/ZeroDeploy.Staging.exe", sizeBytes: 10, sha256: "b".repeat(64) },
    },
  });
  assert.equal(bootstrap.status, 201, JSON.stringify(bootstrap.body));
  const tenant = bootstrap.body;
  const auth = { authorization: `Bearer ${tenant.apiKey}` };

  const activation = await call("POST", "/v1/licenses/activate", {
    headers: auth,
    body: { licenseKey: tenant.licenseKey },
  });
  assert.equal(activation.status, 200, JSON.stringify(activation.body));

  const token = await call("POST", "/v1/deployment-tokens", {
    headers: auth,
    body: { profileId: tenant.profileId },
  });
  assert.equal(token.status, 201, JSON.stringify(token.body));
  assert.equal(token.body.creditsRemaining, 1);

  const redeem = await call("POST", "/v1/manifests/redeem", { body: { token: token.body.token } });
  assert.equal(redeem.status, 200, JSON.stringify(redeem.body));
  assert.equal(redeem.body.manifest.engine.artifact.sha256, "b".repeat(64));

  const reuse = await call("POST", "/v1/manifests/redeem", { body: { token: token.body.token } });
  assert.equal(reuse.status, 409);

  const result = await call("POST", redeem.body.manifest.resultEndpoint, {
    headers: { "x-result-token": redeem.body.resultToken },
    body: { status: "success", durationSeconds: 60 },
  });
  assert.equal(result.status, 200, JSON.stringify(result.body));

  const credits = await call("GET", "/v1/credits", { headers: auth });
  assert.equal(credits.body.balance, 1);
  assert.equal(credits.body.recentLedger.length, 2);

  // En BD solo hay hashes: ninguna clave en claro.
  const stored = JSON.stringify(
    db.prepare("SELECT key_hash FROM api_keys UNION ALL SELECT token_hash FROM deployment_tokens").all(),
  );
  assert.ok(!stored.includes(tenant.apiKey));
  assert.ok(!stored.includes(token.body.token));
  db.close();
});
