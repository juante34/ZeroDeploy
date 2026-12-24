// Lógica HTTP de ZeroDeploy CloudApi. Independiente del runtime:
// recibe un store (D1 o memoria), artefactos (R2 o memoria) y entorno.
// En Workers lo monta src/worker.js; en tests, test/cloudapi.test.js.

import {
  base64Encode,
  base64UrlDecode,
  canonicalJsonBytes,
  exportPublicJwk,
  generateSigningKeyPair,
  importSigningKeyPairFromJwk,
  newId,
  randomToken,
  sha256Hex,
  signManifest,
  timingSafeEqual,
} from "./crypto.js";
import { createCommercialHandlers } from "./commercial.js";
import { PLAN_NAMES, planEntitlement } from "./plans.js";

const MAX_BODY_BYTES = 64 * 1024;
const SHA256_RE = /^[0-9a-f]{64}$/i;

function jsonResponse(status, body, extraHeaders = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", ...extraHeaders },
  });
}

function errorResponse(status, code, message) {
  return jsonResponse(status, { error: { code, message } });
}

function isNonEmptyString(value, max = 200) {
  return typeof value === "string" && value.trim().length > 0 && value.length <= max;
}

export function createApp({ store, artifacts, env = {}, now = () => new Date() }) {
  const rateLimitPerMinute = Number(env.RATE_LIMIT_PER_MINUTE ?? 120);
  const tokenTtlMinutes = Number(env.DEPLOYMENT_TOKEN_TTL_MINUTES ?? 15);
  const rateBuckets = new Map(); // por instancia/isolate; ver límites en README
  let signingKeysPromise = null;

  /**
   * Clave de firma vigente (kid) + claves públicas retiradas para verificar
   * tokens emitidos antes de una rotación. La privada solo llega como
   * secreto del servidor (SIGNING_KEY_JWK; MANIFEST_SIGNING_KEY_JWK es el
   * nombre anterior y sigue aceptado). Rotación: generar par nuevo, poner
   * la privada nueva + kid nuevo, y dejar la pública anterior en
   * SIGNING_RETIRED_PUBLIC_KEYS_JSON hasta que caduquen sus tokens
   * (entitlement 72 h + ventana de cierre); luego retirarla.
   */
  async function signingKeys() {
    if (!signingKeysPromise) {
      signingKeysPromise = (async () => {
        const kid = String(env.SIGNING_KEY_ID ?? env.MANIFEST_SIGNING_KEY_ID ?? "zd-signing-1");
        const privateJwk = env.SIGNING_KEY_JWK ?? env.MANIFEST_SIGNING_KEY_JWK;
        let keys;
        if (privateJwk) {
          keys = { ...(await importSigningKeyPairFromJwk(privateJwk)), kid };
        } else if (env.ENVIRONMENT === "production") {
          throw new Error("Falta el secreto SIGNING_KEY_JWK");
        } else {
          // Solo desarrollo/tests: clave efímera que cambia en cada arranque.
          const pair = await generateSigningKeyPair();
          keys = { ...pair, publicJwk: await exportPublicJwk(pair.publicKey), kid };
        }
        const verifyKeys = new Map([[keys.kid, keys.publicJwk]]);
        if (env.SIGNING_RETIRED_PUBLIC_KEYS_JSON) {
          const retired = JSON.parse(env.SIGNING_RETIRED_PUBLIC_KEYS_JSON);
          for (const entry of Array.isArray(retired) ? retired : []) {
            const retiredKid = entry.kid;
            const jwk = entry.publicKeyJwk ?? entry;
            if (retiredKid && jwk?.x && jwk?.y && !verifyKeys.has(retiredKid)) {
              verifyKeys.set(retiredKid, { kty: "EC", crv: "P-256", x: jwk.x, y: jwk.y });
            }
          }
        }
        return { ...keys, verifyKeys };
      })();
    }
    return signingKeysPromise;
  }

  async function isAdminRequest(request) {
    if (!env.ADMIN_TOKEN) return false;
    const header = request.headers.get("authorization") ?? "";
    const presented = header.toLowerCase().startsWith("bearer ") ? header.slice(7).trim() : "";
    if (!presented) return false;
    const [presentedHash, expectedHash] = await Promise.all([
      sha256Hex(presented),
      sha256Hex(String(env.ADMIN_TOKEN)),
    ]);
    return timingSafeEqual(presentedHash, expectedHash);
  }

  async function audit(tenantId, actor, action, targetId, detail = {}) {
    try {
      await store.audit({
        id: newId("aud"),
        tenantId,
        actor,
        action,
        targetId,
        detail,
        createdAt: now().toISOString(),
      });
    } catch {
      // La auditoría no debe tumbar la petición principal en el prototipo.
    }
  }

  function checkRateLimit(request, bucket = "global", limit = rateLimitPerMinute) {
    const ip =
      request.headers.get("cf-connecting-ip") ??
      request.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ??
      "local";
    const windowStart = Math.floor(now().getTime() / 60000);
    const key = `${bucket}:${ip}:${windowStart}`;
    const count = (rateBuckets.get(key) ?? 0) + 1;
    rateBuckets.set(key, count);
    if (rateBuckets.size > 10000) rateBuckets.clear();
    return count <= limit;
  }

  async function readJsonBody(request) {
    const text = await request.text();
    if (text.length > MAX_BODY_BYTES) return { error: errorResponse(413, "body_too_large", "Cuerpo demasiado grande") };
    if (!text) return { body: {} };
    try {
      const body = JSON.parse(text);
      if (body === null || typeof body !== "object" || Array.isArray(body)) {
        return { error: errorResponse(400, "invalid_json", "Se esperaba un objeto JSON") };
      }
      return { body };
    } catch {
      return { error: errorResponse(400, "invalid_json", "JSON no válido") };
    }
  }

  /** API key del tenant (MSP): Authorization: Bearer <key> o X-API-Key. */
  async function authenticateTenant(request) {
    const header = request.headers.get("authorization") ?? "";
    const presented = header.toLowerCase().startsWith("bearer ")
      ? header.slice(7).trim()
      : request.headers.get("x-api-key")?.trim();
    if (!presented) return null;
    const keyHash = await sha256Hex(presented);
    const found = await store.findApiKeyByHash(keyHash);
    if (!found) return null;
    // Comparación segura adicional sobre el hash recuperado cuando existe.
    if (found.apiKey.keyHash && !timingSafeEqual(found.apiKey.keyHash, keyHash)) return null;
    return found;
  }

  /**
   * Idempotencia: si llega Idempotency-Key, la primera respuesta se guarda
   * (con hash de la petición) y los reintentos idénticos la reproducen sin
   * repetir efectos (p. ej. sin descontar otro crédito). Misma clave con
   * otro cuerpo = 409.
   */
  async function withIdempotency(request, scope, body, handler) {
    const idempotencyKey = request.headers.get("idempotency-key")?.trim();
    if (!idempotencyKey) return handler();
    if (idempotencyKey.length > 200) {
      return errorResponse(400, "invalid_idempotency_key", "Idempotency-Key demasiado larga");
    }
    const scopeKey = `${scope}:${await sha256Hex(idempotencyKey)}`;
    const requestHash = await sha256Hex(JSON.stringify(body));
    const existing = await store.getIdempotency(scopeKey);
    if (existing) {
      if (!timingSafeEqual(existing.requestHash, requestHash)) {
        return errorResponse(409, "idempotency_conflict", "Idempotency-Key reutilizada con otro cuerpo");
      }
      return jsonResponse(existing.status, existing.body, { "idempotency-replayed": "true" });
    }
    const response = await handler();
    if (response.status < 500) {
      const storedBody = await response.clone().json().catch(() => ({}));
      await store.saveIdempotency(scopeKey, {
        requestHash,
        status: response.status,
        body: storedBody,
        createdAt: now().toISOString(),
      });
    }
    return response;
  }

  function artifactUrl(key) {
    const base = String(env.ARTIFACT_BASE_URL ?? "").replace(/\/$/, "");
    return base ? `${base}/${key}` : `r2://${key}`;
  }

  async function describeArtifact(key, sizeBytes, sha256) {
    const described = await artifacts.describe(key, { sizeBytes, sha256 });
    return {
      key: described.key,
      url: artifactUrl(described.key),
      sizeBytes: described.sizeBytes,
      sha256: described.sha256,
    };
  }

  // --- Administración mínima (seed): solo si ADMIN_TOKEN está configurado ---

  async function handleAdminBootstrap(request) {
    if (!env.ADMIN_TOKEN) return errorResponse(404, "not_found", "Ruta no encontrada");
    if (!(await isAdminRequest(request))) {
      return errorResponse(401, "unauthorized", "Token de administración no válido");
    }
    const { body, error } = await readJsonBody(request);
    if (error) return error;
    if (!isNonEmptyString(body.tenantName, 120)) {
      return errorResponse(400, "validation", "tenantName es obligatorio");
    }
    // Plan comercial; por compatibilidad con el prototipo MSP, el alta
    // sin plan explícito crea pro-msp (por créditos).
    const plan = body.plan ?? "pro-msp";
    if (!PLAN_NAMES.includes(plan)) {
      return errorResponse(400, "validation", `plan debe ser uno de: ${PLAN_NAMES.join(", ")}`);
    }
    const planDef = planEntitlement(plan);
    let deploymentQuota = planDef.limits.deploymentQuota;
    if (body.deploymentQuota !== undefined) {
      if (body.deploymentQuota !== null
          && (!Number.isInteger(body.deploymentQuota) || body.deploymentQuota < 0)) {
        return errorResponse(400, "validation", "deploymentQuota debe ser null o un entero >= 0");
      }
      deploymentQuota = body.deploymentQuota;
    }
    const credits = body.credits ?? 0;
    if (!Number.isInteger(credits) || credits < 0 || credits > 1_000_000) {
      return errorResponse(400, "validation", "credits debe ser un entero >= 0");
    }
    const engineInput = body.engine ?? {};
    const engineSha256 = engineInput.sha256 ?? "0".repeat(64);
    if (!SHA256_RE.test(engineSha256)) {
      return errorResponse(400, "validation", "engine.sha256 debe ser SHA-256 hexadecimal");
    }
    const profileInput = body.profile ?? {};
    const createdAt = now().toISOString();

    const tenant = {
      id: newId("ten"),
      name: body.tenantName.trim(),
      status: "active",
      creditBalance: 0,
      createdAt,
    };
    await store.createTenant(tenant);

    // Las claves en claro se devuelven UNA vez; en BD solo va el hash.
    const apiKey = randomToken("zd_live_");
    await store.createApiKey({
      id: newId("key"),
      tenantId: tenant.id,
      keyHash: await sha256Hex(apiKey),
      label: "bootstrap",
      createdAt,
    });

    const licenseKey = randomToken("zd_lic_");
    const license = {
      id: newId("lic"),
      tenantId: tenant.id,
      keyHash: await sha256Hex(licenseKey),
      status: "pending",
      expiresAt: body.licenseExpiresAt ?? null,
      activatedAt: null,
      activationCount: 0,
      createdAt,
      plan,
      deploymentQuota,
      deploymentsUsed: 0,
      quotaPeriod: null,
    };
    await store.createLicense(license);

    const profile = {
      id: newId("prf"),
      tenantId: tenant.id,
      name: isNonEmptyString(profileInput.name, 120) ? profileInput.name : "Perfil por defecto",
      config: profileInput.config && typeof profileInput.config === "object" ? profileInput.config : {},
      artifactKey: profileInput.artifactKey ?? null,
      artifactSizeBytes: profileInput.artifactSizeBytes ?? null,
      artifactSha256: profileInput.artifactSha256 ?? null,
      createdAt,
    };
    await store.createProfile(profile);

    const engine = {
      id: newId("eng"),
      version: isNonEmptyString(engineInput.version, 60) ? engineInput.version : "0.1.0-prototype",
      status: "active",
      artifactKey: engineInput.r2Key ?? "engine/ZeroDeploy.Staging.exe",
      artifactSizeBytes: Number.isInteger(engineInput.sizeBytes) ? engineInput.sizeBytes : 0,
      artifactSha256: engineSha256.toLowerCase(),
      createdAt,
    };
    await store.createEngineVersion(engine);

    let balance = 0;
    if (credits > 0) {
      const adjusted = await store.adjustCredits(tenant.id, credits, "admin_grant", license.id, createdAt);
      balance = adjusted.balance;
    }
    await audit(tenant.id, "admin", "tenant.bootstrap", tenant.id, { credits });

    return jsonResponse(201, {
      tenantId: tenant.id,
      apiKey,
      licenseId: license.id,
      licenseKey,
      profileId: profile.id,
      engineVersionId: engine.id,
      credits: balance,
      plan,
      features: planDef.features,
      modes: planDef.modes,
      limits: { ...planDef.limits, deploymentQuota },
      warning: "Guarda apiKey y licenseKey ahora: no se vuelven a mostrar.",
    });
  }

  // --- Endpoints del tenant / motor ---

  async function handleActivateLicense(request, auth) {
    const { body, error } = await readJsonBody(request);
    if (error) return error;
    if (!isNonEmptyString(body.licenseKey, 300)) {
      return errorResponse(400, "validation", "licenseKey es obligatorio");
    }
    return withIdempotency(request, `${auth.tenant.id}:activate`, body, async () => {
      const license = await store.findLicenseByHash(await sha256Hex(body.licenseKey));
      if (!license || license.tenantId !== auth.tenant.id) {
        await audit(auth.tenant.id, "api_key", "license.activate_failed", null, {});
        return errorResponse(404, "license_not_found", "Licencia no encontrada para este tenant");
      }
      if (license.status === "revoked") {
        return errorResponse(403, "license_revoked", "Licencia revocada");
      }
      if (license.expiresAt && license.expiresAt <= now().toISOString()) {
        return errorResponse(403, "license_expired", "Licencia caducada");
      }
      const updated = await store.updateLicense(license.id, {
        status: "active",
        activatedAt: license.activatedAt ?? now().toISOString(),
        activationCount: (license.activationCount ?? 0) + 1,
      });
      await audit(auth.tenant.id, "api_key", "license.activated", license.id, {
        machineLabel: isNonEmptyString(body.machineLabel, 120) ? body.machineLabel : null,
      });
      const tenant = await store.getTenant(auth.tenant.id);
      return jsonResponse(200, {
        license: {
          id: updated.id,
          status: updated.status,
          expiresAt: updated.expiresAt,
          activatedAt: updated.activatedAt,
          activationCount: updated.activationCount,
        },
        credits: tenant?.creditBalance ?? 0,
      });
    });
  }

  async function handleCredits(auth) {
    const tenant = await store.getTenant(auth.tenant.id);
    const ledger = await store.listLedger(auth.tenant.id, 20);
    return jsonResponse(200, {
      tenantId: auth.tenant.id,
      balance: tenant?.creditBalance ?? 0,
      unit: "deployment_credits",
      recentLedger: ledger.map((entry) => ({
        delta: entry.delta,
        balanceAfter: entry.balanceAfter,
        reason: entry.reason,
        referenceId: entry.referenceId,
        createdAt: entry.createdAt,
      })),
    });
  }

  async function handleCreateDeploymentToken(request, auth) {
    const { body, error } = await readJsonBody(request);
    if (error) return error;
    if (!isNonEmptyString(body.profileId, 120)) {
      return errorResponse(400, "validation", "profileId es obligatorio");
    }
    return withIdempotency(request, `${auth.tenant.id}:deployment-token`, body, async () => {
      const profile = await store.getProfile(body.profileId);
      if (!profile || profile.tenantId !== auth.tenant.id) {
        return errorResponse(404, "profile_not_found", "Perfil no encontrado para este tenant");
      }
      let license = null;
      if (body.licenseId) {
        license = await store.findLicenseById(body.licenseId);
        if (!license || license.tenantId !== auth.tenant.id) {
          return errorResponse(404, "license_not_found", "Licencia no encontrada para este tenant");
        }
      } else {
        license = await store.findActiveLicense(auth.tenant.id);
      }
      if (!license || license.status !== "active") {
        return errorResponse(403, "license_not_active", "No hay una licencia activa");
      }
      if (license.expiresAt && license.expiresAt <= now().toISOString()) {
        return errorResponse(403, "license_expired", "Licencia caducada");
      }
      const engine = await store.getLatestEngineVersion();
      if (!engine) return errorResponse(503, "engine_unavailable", "No hay versión de motor activa");

      const tokenId = newId("dtk");
      const createdAt = now().toISOString();
      // 1 despliegue = 1 crédito, descontado al crear el token.
      const charged = await store.adjustCredits(auth.tenant.id, -1, "deployment_token", tokenId, createdAt);
      if (!charged.ok) {
        return errorResponse(402, "insufficient_credits", "Sin créditos de despliegue");
      }
      const token = randomToken("zdt_");
      const expiresAt = new Date(now().getTime() + tokenTtlMinutes * 60000).toISOString();
      try {
        await store.createDeploymentToken({
          id: tokenId,
          tenantId: auth.tenant.id,
          licenseId: license.id,
          profileId: profile.id,
          tokenHash: await sha256Hex(token),
          expiresAt,
          createdAt,
        });
      } catch (err) {
        await store.adjustCredits(auth.tenant.id, 1, "deployment_token_refund", tokenId, now().toISOString());
        throw err;
      }
      await audit(auth.tenant.id, "api_key", "deployment_token.created", tokenId, { profileId: profile.id });
      return jsonResponse(201, {
        deploymentTokenId: tokenId,
        token,
        expiresAt,
        profileId: profile.id,
        creditsRemaining: charged.balance,
      });
    });
  }

  async function handleRedeemManifest(request) {
    const { body, error } = await readJsonBody(request);
    if (error) return error;
    if (!isNonEmptyString(body.token, 300)) {
      return errorResponse(400, "validation", "token es obligatorio");
    }
    const tokenHash = await sha256Hex(body.token);
    const record = await store.findTokenByHash(tokenHash);
    if (!record) {
      await audit(null, "deployment_token", "manifest.redeem_failed", null, { reason: "unknown_token" });
      return errorResponse(401, "invalid_token", "Token de despliegue no válido");
    }
    if (record.usedAt) {
      return errorResponse(409, "token_already_used", "Token ya utilizado (un solo uso)");
    }
    if (record.expiresAt <= now().toISOString()) {
      return errorResponse(410, "token_expired", "Token caducado");
    }
    const consumed = await store.consumeToken(tokenHash, now().toISOString());
    if (!consumed) {
      return errorResponse(409, "token_already_used", "Token ya utilizado (un solo uso)");
    }

    const [profile, engine] = await Promise.all([
      store.getProfile(record.profileId),
      store.getLatestEngineVersion(),
    ]);
    if (!profile || !engine) {
      return errorResponse(503, "manifest_unavailable", "Perfil o motor no disponible");
    }

    const deploymentId = newId("dep");
    const resultToken = randomToken("zdr_");
    const issuedAt = now().toISOString();
    await store.createDeployment({
      id: deploymentId,
      tenantId: record.tenantId,
      licenseId: record.licenseId,
      profileId: record.profileId,
      engineVersionId: engine.id,
      deploymentTokenId: record.id,
      resultTokenHash: await sha256Hex(resultToken),
      status: "manifest_issued",
      createdAt: issuedAt,
    });

    const expiresAt = new Date(now().getTime() + 60 * 60000).toISOString();
    const engineArtifact = await describeArtifact(
      engine.artifactKey,
      engine.artifactSizeBytes,
      engine.artifactSha256,
    );
    const profileArtifact = profile.artifactKey
      ? await describeArtifact(profile.artifactKey, profile.artifactSizeBytes, profile.artifactSha256)
      : null;
    const artifactName = (key, fallback) => {
      const name = String(key ?? "").split("/").filter(Boolean).at(-1);
      return /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/.test(name ?? "") ? name : fallback;
    };
    const artifactsForBootstrap = [
      {
        name: artifactName(engineArtifact.key, "ZeroDeploy.Staging.exe"),
        kind: "staging",
        url: engineArtifact.url,
        size: engineArtifact.sizeBytes,
        sizeBytes: engineArtifact.sizeBytes,
        sha256: engineArtifact.sha256,
      },
    ];
    if (profileArtifact) {
      artifactsForBootstrap.push({
        name: artifactName(profileArtifact.key, "profile.json"),
        kind: "profile",
        url: profileArtifact.url,
        size: profileArtifact.sizeBytes,
        sizeBytes: profileArtifact.sizeBytes,
        sha256: profileArtifact.sha256,
      });
    }
    const manifest = {
      manifestVersion: 1,
      deploymentId,
      tenantId: record.tenantId,
      profileId: profile.id,
      engineVersion: engine.version,
      issuedAt,
      expiresAt,
      expiresAtUtc: expiresAt,
      engine: {
        version: engine.version,
        artifact: engineArtifact,
      },
      profile: {
        id: profile.id,
        name: profile.name,
        config: profile.config ?? {},
        artifact: profileArtifact,
      },
      artifacts: artifactsForBootstrap,
      resultEndpoint: `/v1/deployments/${deploymentId}/result`,
    };
    const keys = await signingKeys();
    const signature = await signManifest(manifest, keys.privateKey);
    // Sobre compatible con RmmBootstrap: payload = JSON canónico firmado,
    // en base64 estándar para que PowerShell verifique los bytes exactos.
    const envelope = {
      algorithm: "ES256",
      keyId: keys.kid,
      payload: base64Encode(canonicalJsonBytes(manifest)),
      signature: base64Encode(base64UrlDecode(signature)),
    };
    await audit(record.tenantId, "deployment_token", "manifest.issued", deploymentId, {
      profileId: profile.id,
      engineVersion: engine.version,
    });

    return jsonResponse(200, {
      manifest,
      envelope,
      signature: {
        alg: "ECDSA_P256_SHA256",
        value: signature,
        // En producción el motor debe fijar (pin) esta clave pública en el
        // binario y no confiar en la que venga en la respuesta.
        publicKeyJwk: keys.publicJwk,
      },
      resultToken,
    });
  }

  async function handleDeploymentResult(request, deploymentId) {
    const { body, error } = await readJsonBody(request);
    if (error) return error;
    if (!["success", "failed"].includes(body.status)) {
      return errorResponse(400, "validation", "status debe ser success o failed");
    }
    const deployment = await store.getDeployment(deploymentId);
    if (!deployment) return errorResponse(404, "deployment_not_found", "Despliegue no encontrado");

    // Autorización: resultToken de un solo despliegue, o API key del tenant.
    let authorized = false;
    const presentedResultToken = request.headers.get("x-result-token")?.trim();
    if (presentedResultToken && deployment.resultTokenHash) {
      authorized = timingSafeEqual(await sha256Hex(presentedResultToken), deployment.resultTokenHash);
    }
    if (!authorized) {
      const auth = await authenticateTenant(request);
      authorized = Boolean(auth && auth.tenant.id === deployment.tenantId);
    }
    if (!authorized) {
      await audit(deployment.tenantId, "unknown", "deployment.result_rejected", deploymentId, {});
      return errorResponse(401, "unauthorized", "Credenciales no válidas para este despliegue");
    }

    return withIdempotency(request, `${deployment.tenantId}:result:${deploymentId}`, body, async () => {
      const current = await store.getDeployment(deploymentId);
      if (["success", "failed"].includes(current.status)) {
        if (current.status === body.status) {
          return jsonResponse(200, { deployment: publicDeployment(current), alreadyRecorded: true });
        }
        return errorResponse(409, "result_already_recorded", "Ya hay un resultado distinto registrado");
      }
      const updated = await store.updateDeployment(deploymentId, {
        status: body.status,
        errorCode: isNonEmptyString(body.errorCode, 80) ? body.errorCode : null,
        message: isNonEmptyString(body.message, 1000) ? body.message : null,
        durationSeconds:
          Number.isFinite(body.durationSeconds) && body.durationSeconds >= 0
            ? Math.round(body.durationSeconds)
            : null,
        completedAt: now().toISOString(),
      });
      await audit(deployment.tenantId, "result_token", "deployment.result", deploymentId, {
        status: body.status,
      });
      return jsonResponse(200, { deployment: publicDeployment(updated) });
    });
  }

  function publicDeployment(deployment) {
    return {
      id: deployment.id,
      tenantId: deployment.tenantId,
      profileId: deployment.profileId,
      status: deployment.status,
      errorCode: deployment.errorCode ?? null,
      message: deployment.message ?? null,
      durationSeconds: deployment.durationSeconds ?? null,
      createdAt: deployment.createdAt,
      completedAt: deployment.completedAt ?? null,
    };
  }

  const commercial = createCommercialHandlers({
    store, env, now, audit, signingKeys, withIdempotency, readJsonBody,
    jsonResponse, errorResponse, isAdminRequest,
  });

  /**
   * Activación: con deviceIdHash es el flujo comercial USB (sin API key,
   * devuelve entitlement); sin él y con API key válida es el flujo MSP
   * anterior. Una API key presente pero inválida se rechaza siempre.
   */
  async function handleActivateDispatch(request) {
    const hasApiKey = Boolean(request.headers.get("authorization") || request.headers.get("x-api-key"));
    const auth = hasApiKey ? await authenticateTenant(request) : null;
    if (hasApiKey && !auth) {
      return errorResponse(401, "unauthorized", "API key no válida");
    }
    let peek = {};
    try {
      peek = await request.clone().json();
    } catch {
      peek = {};
    }
    if (peek && typeof peek === "object" && peek.deviceIdHash) {
      return commercial.handleActivate(request, auth);
    }
    if (auth) return handleActivateLicense(request, auth);
    return commercial.handleActivate(request, null);
  }

  async function fetch(request) {
    const url = new URL(request.url);
    const path = url.pathname.replace(/\/$/, "") || "/";
    try {
      if (request.method === "GET" && path === "/health") {
        return jsonResponse(200, {
          ok: true,
          service: "zerodeploy-cloudapi",
          version: "0.1.0-prototype",
          time: now().toISOString(),
        });
      }
      if (!checkRateLimit(request)) {
        return jsonResponse(
          429,
          { error: { code: "rate_limited", message: "Demasiadas peticiones" } },
          { "retry-after": "60" },
        );
      }
      if (request.method === "GET" && path === "/v1/manifests/public-key") {
        const keys = await signingKeys();
        return jsonResponse(200, { alg: "ECDSA_P256_SHA256", kid: keys.kid, publicKeyJwk: keys.publicJwk });
      }
      // Claves públicas de firma (vigente + retiradas en rotación). Los
      // clientes deben fijar (pin) la suya en el binario; esto es para
      // diagnóstico y para preparar la rotación, no una fuente de confianza.
      if (request.method === "GET" && (path === "/v1/signing-keys" || path === "/.well-known/jwks.json")) {
        const keys = await signingKeys();
        return jsonResponse(200, {
          keys: [...keys.verifyKeys.entries()].map(([kid, jwk]) => ({
            kid, alg: "ES256", use: "sig", kty: jwk.kty, crv: jwk.crv, x: jwk.x, y: jwk.y,
          })),
        });
      }
      if (request.method === "POST" && path === "/v1/licenses/activate") {
        // Límite más estricto: es el endpoint que prueba claves de licencia.
        const activationLimit = Number(env.ACTIVATION_RATE_LIMIT_PER_MINUTE ?? 10);
        if (!checkRateLimit(request, "activate", activationLimit)) {
          return jsonResponse(
            429,
            { error: { code: "rate_limited", message: "Demasiados intentos de activación" } },
            { "retry-after": "60" },
          );
        }
        return handleActivateDispatch(request);
      }
      if (request.method === "POST" && path === "/v1/licenses/usb-entitlement") {
        return commercial.handleUsbEntitlement(request);
      }
      if (request.method === "POST" && path === "/v1/licenses/refresh") {
        return commercial.handleRefresh(request);
      }
      if (request.method === "POST" && path === "/v1/deployments/reserve") {
        return commercial.handleReserve(request);
      }
      if (request.method === "POST" && path === "/v1/deployments/preissue") {
        return commercial.handlePreissue(request);
      }
      if (request.method === "POST" && path === "/v1/deployments/complete") {
        return commercial.handleComplete(request);
      }
      const adminLicenseMatch = path.match(/^\/v1\/admin\/licenses\/([^/]+)\/(revoke|reset-devices)$/);
      if (request.method === "POST" && adminLicenseMatch) {
        if (!env.ADMIN_TOKEN) return errorResponse(404, "not_found", "Ruta no encontrada");
        const licenseId = decodeURIComponent(adminLicenseMatch[1]);
        return adminLicenseMatch[2] === "revoke"
          ? commercial.handleAdminRevokeLicense(request, licenseId)
          : commercial.handleAdminResetDevices(request, licenseId);
      }
      if (request.method === "POST" && path === "/v1/admin/bootstrap") {
        return handleAdminBootstrap(request);
      }
      if (request.method === "POST" && path === "/v1/manifests/redeem") {
        return handleRedeemManifest(request);
      }
      const resultMatch = path.match(/^\/v1\/deployments\/([^/]+)\/result$/);
      if (request.method === "POST" && resultMatch) {
        return handleDeploymentResult(request, decodeURIComponent(resultMatch[1]));
      }

      // Resto: requieren API key del tenant.
      const tenantRoutes = [
        ["GET", "/v1/credits"],
        ["POST", "/v1/deployment-tokens"],
      ];
      if (tenantRoutes.some(([method, route]) => method === request.method && route === path)) {
        const auth = await authenticateTenant(request);
        if (!auth) {
          await audit(null, "unknown", "auth.failed", null, { path });
          return errorResponse(401, "unauthorized", "API key no válida");
        }
        if (path === "/v1/credits") return handleCredits(auth);
        return handleCreateDeploymentToken(request, auth);
      }
      return errorResponse(404, "not_found", "Ruta no encontrada");
    } catch (err) {
      // Sin filtrar detalles internos ni secretos en la respuesta.
      console.error("cloudapi error", err?.message ?? err);
      return errorResponse(500, "internal_error", "Error interno");
    }
  }

  return { fetch };
}
