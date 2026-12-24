// Contrato comercial USB Free/Pro (y MSP) sobre la API existente (v5.2).
//
// Dos entitlements JWT ES256 (typ zd-entitlement, exp 72 h, jti registrado
// y revocable), distinguidos por el claim `scope`:
// - scope=builder: el Builder activa la licencia una vez (licenseKey +
//   deviceIdHash) y queda ligado a ese equipo (deviceBinding=deviceIdHash).
//   Solo este scope puede refrescar, pedir el entitlement USB y preemitir.
// - scope=usb: POST /v1/licenses/usb-entitlement con Bearer Builder
//   {profileHash, usbIdHash, mode, features, maxInstallations?} emite el
//   entitlement que viaja en el pendrive (entitlement.jwt), ligado a
//   deviceBinding={profileHash, usbIdHash, mode}. profileHash es el SHA256
//   de los bytes exactos de usb-profile.json (única fuente, igual en
//   Builder, Sync/Create y WinPE). Un entitlement USB NUNCA puede
//   refrescarse para obtener uno Builder ni preemitir tokens.
// Cada despliegue online reserva un token JWT ES256 de 15 min y un solo
// uso ligado a licencia/perfil/USB/equipo destino/modo, consumiendo cuota
// mensual incluida o 1 crédito de forma atómica (fail-closed: si algo
// falla tras consumir, se devuelve). Reserve acepta scope=usb (WinPE, con
// binding coincidente) o scope=builder; preissue solo scope=builder y
// modos supplier/enduser (máx. por plan, exp <= 72 h). Los tokens quedan
// registrados por hash/jti y se cierran con /complete al volver la red.
//
// Nada de esto confía en el cliente: plan/features/límites se releen de
// BD en cada operación, la revocación se comprueba siempre y los JWT se
// verifican contra la clave pública del kid (vigente o retirada).

import { JwtError, newId, randomToken, sha256Hex, signJwt, timingSafeEqual, verifyJwt } from "./crypto.js";
import { ALL_FEATURES, MODE_FEATURE, OFFLINE_GRACE, USB_MODES, planEntitlement } from "./plans.js";

const SHA256_RE = /^[0-9a-f]{64}$/i;
const MODES = USB_MODES;
const ABSOLUTE_MAX_PREISSUE = 50;
// /complete puede llegar tras el exp del token (el despliegue dura más que
// la ventana de arranque); se acepta hasta 72 h después del exp, siempre
// contra el registro en BD y de un solo uso.
const COMPLETE_GRACE_MS = 72 * 3600 * 1000;

function isHash(value) {
  return typeof value === "string" && SHA256_RE.test(value);
}
function isNonEmptyString(value, max = 200) {
  return typeof value === "string" && value.trim().length > 0 && value.length <= max;
}
function periodKey(date) {
  return date.toISOString().slice(0, 7); // YYYY-MM (UTC)
}

export function createCommercialHandlers(deps) {
  const { store, env, now, audit, signingKeys, withIdempotency, readJsonBody, jsonResponse, errorResponse, isAdminRequest } = deps;

  const entitlementTtlHours = () => {
    const configured = Number(env.ENTITLEMENT_TTL_HOURS ?? 72);
    return Number.isFinite(configured) && configured > 0 ? Math.min(configured, 72) : 72;
  };

  async function issueEntitlement(license, tenant, deviceIdHash, builderVersion) {
    const keys = await signingKeys();
    const issuedAt = now();
    const iat = Math.floor(issuedAt.getTime() / 1000);
    const exp = iat + entitlementTtlHours() * 3600;
    const ent = planEntitlement(license.plan);
    const jti = newId("ent");
    const claims = {
      iss: "zerodeploy-cloudapi",
      sub: license.id,
      tenantId: tenant.id,
      scope: "builder",
      plan: ent.plan,
      features: ent.features,
      modes: ent.modes,
      limits: ent.limits,
      deviceBinding: deviceIdHash.toLowerCase(),
      builderVersion: builderVersion ?? null,
      jti,
      iat,
      exp,
    };
    // Registrar el jti antes de entregar el token: si la BD falla, no se
    // entrega nada (fail-closed) y el jti huérfano no autoriza nada.
    await store.recordEntitlement({
      jti,
      licenseId: license.id,
      tenantId: tenant.id,
      scope: "builder",
      profileHash: null,
      usbIdHash: null,
      mode: null,
      deviceIdHash: deviceIdHash.toLowerCase(),
      expiresAt: new Date(exp * 1000).toISOString(),
      createdAt: issuedAt.toISOString(),
    });
    const entitlement = await signJwt(claims, keys.privateKey, { kid: keys.kid, typ: "zd-entitlement" });
    return { entitlement, claims, expiresAt: new Date(exp * 1000).toISOString() };
  }

  /**
   * Entitlement USB (scope=usb) para un pendrive concreto. Solo planes Pro.
   * features = las que el perfil firmado realmente usa (subconjunto del
   * plan, con la feature del modo); limits estrechados a ese modo y con
   * offlineGrace solo en workshop (máx. 3, ventana 72 h).
   */
  async function issueUsbEntitlement(auth, { profileHash, usbIdHash, mode, features, maxInstallations }) {
    const keys = await signingKeys();
    const issuedAt = now();
    const iat = Math.floor(issuedAt.getTime() / 1000);
    const exp = iat + entitlementTtlHours() * 3600;
    const ent = auth.ent;
    const limits = {
      ...ent.limits,
      allowedUsbModes: [mode],
      modes: [mode],
      maxInstallationsPerUsb: maxInstallations ?? ent.limits.maxInstallationsPerUsb ?? null,
      offlineGrace: mode === "workshop"
        ? { ...OFFLINE_GRACE, modes: [...OFFLINE_GRACE.modes] }
        : null,
    };
    const jti = newId("ent");
    const claims = {
      iss: "zerodeploy-cloudapi",
      sub: auth.license.id,
      tenantId: auth.tenant.id,
      scope: "usb",
      plan: ent.plan,
      features,
      modes: [mode],
      limits,
      deviceBinding: {
        profileHash: profileHash.toLowerCase(),
        usbIdHash: usbIdHash.toLowerCase(),
        mode,
      },
      jti,
      iat,
      exp,
    };
    await store.recordEntitlement({
      jti,
      licenseId: auth.license.id,
      tenantId: auth.tenant.id,
      scope: "usb",
      profileHash: claims.deviceBinding.profileHash,
      usbIdHash: claims.deviceBinding.usbIdHash,
      mode,
      // Equipo Builder que lo pidió: trazabilidad y reset de dispositivos.
      deviceIdHash: auth.deviceIdHash,
      expiresAt: new Date(exp * 1000).toISOString(),
      createdAt: issuedAt.toISOString(),
    });
    const entitlement = await signJwt(claims, keys.privateKey, { kid: keys.kid, typ: "zd-entitlement" });
    return { entitlement, claims, expiresAt: new Date(exp * 1000).toISOString() };
  }

  function entitlementResponse(license, tenant, issued, status = 200) {
    const ent = planEntitlement(license.plan);
    return jsonResponse(status, {
      entitlement: issued.entitlement,
      tokenType: "zd-entitlement",
      scope: issued.claims.scope ?? "builder",
      expiresAt: issued.expiresAt,
      tenantId: tenant.id,
      license: {
        id: license.id,
        plan: ent.plan,
        status: license.status,
        expiresAt: license.expiresAt ?? null,
      },
      features: ent.features,
      modes: ent.modes,
      limits: ent.limits,
      deviceBinding: issued.claims.deviceBinding,
      credits: tenant.creditBalance ?? 0,
    });
  }

  function licenseStateError(license) {
    if (!license) return errorResponse(404, "license_not_found", "Licencia no encontrada");
    if (license.status === "revoked") return errorResponse(403, "license_revoked", "Licencia revocada");
    if (license.status !== "active" && license.status !== "pending") {
      return errorResponse(403, "license_not_active", "Licencia no activa");
    }
    if (license.expiresAt && license.expiresAt <= now().toISOString()) {
      return errorResponse(403, "license_expired", "Licencia caducada");
    }
    return null;
  }

  // POST /v1/licenses/activate { licenseKey, deviceIdHash, builderVersion }
  // Sin API key: la licenseKey es el secreto (en BD solo su hash). Si llega
  // una API key válida de otro tenant, se rechaza.
  async function handleActivate(request, auth) {
    const { body, error } = await readJsonBody(request);
    if (error) return error;
    if (!isNonEmptyString(body.licenseKey, 300)) {
      return errorResponse(400, "validation", "licenseKey es obligatorio");
    }
    if (!isHash(body.deviceIdHash)) {
      return errorResponse(400, "validation", "deviceIdHash debe ser SHA-256 hexadecimal");
    }
    if (!isNonEmptyString(body.builderVersion, 60)) {
      return errorResponse(400, "validation", "builderVersion es obligatorio");
    }
    const deviceIdHash = body.deviceIdHash.toLowerCase();
    return withIdempotency(request, `activate:${deviceIdHash}`, body, async () => {
      const license = await store.findLicenseByHash(await sha256Hex(body.licenseKey));
      if (!license || (auth && license.tenantId !== auth.tenant.id)) {
        await audit(auth?.tenant.id ?? null, "license_key", "license.activate_failed", null, {});
        return errorResponse(404, "license_not_found", "Licencia no encontrada");
      }
      const stateError = licenseStateError(license);
      if (stateError) return stateError;
      const tenant = await store.getTenant(license.tenantId);
      if (!tenant || tenant.status !== "active") {
        return errorResponse(403, "tenant_suspended", "Tenant suspendido");
      }
      const ent = planEntitlement(license.plan);
      const registered = await store.registerLicenseDevice(
        license.id, deviceIdHash, body.builderVersion, now().toISOString(), ent.limits.maxDevices,
      );
      if (!registered.ok) {
        await audit(tenant.id, "license_key", "license.device_limit", license.id, { plan: ent.plan });
        return errorResponse(
          403, "device_limit_reached",
          "La licencia ya está vinculada al máximo de dispositivos; pide un reset al proveedor",
        );
      }
      const updated = await store.updateLicense(license.id, {
        status: "active",
        activatedAt: license.activatedAt ?? now().toISOString(),
        activationCount: (license.activationCount ?? 0) + 1,
      });
      const issued = await issueEntitlement(updated, tenant, deviceIdHash, body.builderVersion);
      await audit(tenant.id, "license_key", "license.activated", license.id, {
        plan: ent.plan, builderVersion: body.builderVersion, newDevice: registered.isNew,
      });
      return entitlementResponse(updated, tenant, issued);
    });
  }

  /**
   * Autentica el entitlement Bearer y revalida contra BD: firma/kid/typ,
   * exp, jti registrado y no revocado, licencia activa y no caducada,
   * tenant activo y dispositivo aún vinculado. Devuelve { claims,
   * license, tenant, ent } o { error: Response }.
   */
  async function authenticateEntitlement(request, { scopes = ["builder"] } = {}) {
    const header = request.headers.get("authorization") ?? "";
    const presented = header.toLowerCase().startsWith("bearer ") ? header.slice(7).trim() : "";
    if (!presented) {
      return { error: errorResponse(401, "entitlement_required", "Falta el entitlement Bearer") };
    }
    const keys = await signingKeys();
    let payload;
    try {
      ({ payload } = await verifyJwt(presented, keys.verifyKeys, {
        typ: "zd-entitlement",
        nowSeconds: Math.floor(now().getTime() / 1000),
      }));
    } catch (err) {
      if (err instanceof JwtError && err.code === "jwt_expired") {
        return { error: errorResponse(401, "entitlement_expired", "Entitlement caducado; reactiva la licencia") };
      }
      return { error: errorResponse(401, "entitlement_invalid", "Entitlement no válido") };
    }
    const record = await store.getEntitlement(payload.jti);
    if (!record || record.revokedAt || record.licenseId !== payload.sub) {
      return { error: errorResponse(401, "entitlement_revoked", "Entitlement revocado o desconocido") };
    }
    // Scope: tokens antiguos sin claim scope y binding de equipo = builder.
    const scope = payload.scope
      ?? (typeof payload.deviceBinding === "string" ? "builder" : "usb");
    if ((record.scope ?? "builder") !== scope || !scopes.includes(scope)) {
      return {
        error: errorResponse(403, "entitlement_scope_not_allowed",
          scope === "usb"
            ? "Un entitlement USB no puede hacer esta operación; usa el Builder activado"
            : "Entitlement con scope no admitido para esta operación"),
      };
    }
    const license = await store.findLicenseById(payload.sub);
    const stateError = licenseStateError(license);
    if (stateError) return { error: stateError };
    if (license.status !== "active") {
      return { error: errorResponse(403, "license_not_active", "Licencia no activa") };
    }
    const tenant = await store.getTenant(license.tenantId);
    if (!tenant || tenant.status !== "active") {
      return { error: errorResponse(403, "tenant_suspended", "Tenant suspendido") };
    }
    if (scope === "builder") {
      const device = await store.findLicenseDevice(license.id, payload.deviceBinding);
      if (!device || record.deviceIdHash !== payload.deviceBinding) {
        return { error: errorResponse(403, "device_binding_mismatch", "Dispositivo no vinculado a la licencia") };
      }
      return {
        claims: payload, license, tenant, ent: planEntitlement(license.plan),
        scope, deviceIdHash: payload.deviceBinding,
      };
    }
    // scope=usb: el binding firmado debe coincidir con el jti registrado y
    // el equipo Builder que lo emitió debe seguir vinculado a la licencia.
    const binding = payload.deviceBinding ?? {};
    if (!isHash(binding.profileHash) || !isHash(binding.usbIdHash)
        || !MODES.includes(binding.mode)
        || record.profileHash !== binding.profileHash.toLowerCase()
        || record.usbIdHash !== binding.usbIdHash.toLowerCase()
        || record.mode !== binding.mode) {
      return { error: errorResponse(403, "device_binding_mismatch", "Entitlement USB no ligado a este perfil/pendrive/modo") };
    }
    const device = await store.findLicenseDevice(license.id, record.deviceIdHash);
    if (!device) {
      return { error: errorResponse(403, "device_binding_mismatch", "El equipo Builder que emitió este USB ya no está vinculado") };
    }
    return {
      claims: payload, license, tenant, ent: planEntitlement(license.plan),
      scope, deviceIdHash: record.deviceIdHash,
      binding: {
        profileHash: binding.profileHash.toLowerCase(),
        usbIdHash: binding.usbIdHash.toLowerCase(),
        mode: binding.mode,
      },
    };
  }

  // POST /v1/licenses/refresh  Bearer entitlement + { deviceIdHash }
  // Rota el jti: el entitlement anterior queda revocado.

  // POST /v1/licenses/usb-entitlement (Bearer Builder)
  // { profileHash, usbIdHash, mode, features, maxInstallations? }
  // Emite el entitlement USB (scope=usb, exp 72 h) que viaja en el
  // pendrive. Valida plan Pro, modo, features del plan y topes.
  async function handleUsbEntitlement(request) {
    const auth = await authenticateEntitlement(request, { scopes: ["builder"] });
    if (auth.error) return auth.error;
    const { body, error } = await readJsonBody(request);
    if (error) return error;
    if (!isHash(body.profileHash)) {
      return errorResponse(400, "validation", "profileHash debe ser SHA-256 hexadecimal (bytes exactos de usb-profile.json)");
    }
    if (!isHash(body.usbIdHash)) {
      return errorResponse(400, "validation", "usbIdHash debe ser SHA-256 hexadecimal");
    }
    if (!MODES.includes(body.mode)) {
      return errorResponse(400, "validation", `mode debe ser uno de: ${MODES.join(", ")}`);
    }
    if (auth.ent.plan === "free") {
      return errorResponse(403, "plan_not_pro",
        "Free es taller local sin entitlement USB; el entitlement USB es Pro (pro-tech/pro-msp)");
    }
    if (!auth.ent.modes.includes(body.mode)) {
      return errorResponse(403, "mode_not_in_plan", `El plan ${auth.ent.plan} no incluye el modo ${body.mode}`);
    }
    if (!Array.isArray(body.features) || body.features.length === 0
        || !body.features.every((f) => typeof f === "string")) {
      return errorResponse(400, "validation", "features debe ser una lista no vacía de funciones del perfil");
    }
    const features = [...new Set(body.features.map((f) => f.trim().toLowerCase()))];
    const unknown = features.filter((f) => !ALL_FEATURES.includes(f));
    if (unknown.length > 0) {
      return errorResponse(400, "validation", `features desconocidas: ${unknown.join(", ")}`);
    }
    const notInPlan = features.filter((f) => !auth.ent.features.includes(f));
    if (notInPlan.length > 0) {
      return errorResponse(403, "feature_not_in_plan",
        `El plan ${auth.ent.plan} no incluye: ${notInPlan.join(", ")}`);
    }
    if (!features.includes(MODE_FEATURE[body.mode])) {
      return errorResponse(403, "feature_not_in_plan",
        `El modo ${body.mode} exige la función ${MODE_FEATURE[body.mode]} en el perfil`);
    }
    let maxInstallations = null;
    if (body.maxInstallations !== undefined && body.maxInstallations !== null) {
      if (!Number.isInteger(body.maxInstallations) || body.maxInstallations < 1) {
        return errorResponse(400, "validation", "maxInstallations debe ser un entero >= 1 o null");
      }
      maxInstallations = body.maxInstallations;
      const cap = auth.ent.limits.maxInstallationsPerUsb;
      if (cap !== null && maxInstallations > cap) {
        return errorResponse(403, "installations_limit_exceeded",
          `El plan ${auth.ent.plan} permite como máximo ${cap} instalaciones por USB`);
      }
    }
    const maxProfiles = auth.ent.limits.maxProfiles;
    if (maxProfiles !== null) {
      const known = await store.countDistinctProfiles(auth.license.id);
      if (store.countDistinctEntitlementProfiles) {
        for (const hash of await store.countDistinctEntitlementProfiles(auth.license.id)) {
          known.add(hash);
        }
      }
      if (!known.has(body.profileHash.toLowerCase()) && known.size >= maxProfiles) {
        return errorResponse(403, "profile_limit_reached", "Límite de perfiles del plan alcanzado");
      }
    }
    const issued = await issueUsbEntitlement(auth, {
      profileHash: body.profileHash,
      usbIdHash: body.usbIdHash,
      mode: body.mode,
      features,
      maxInstallations,
    });
    await audit(auth.tenant.id, "entitlement", "license.usb_entitlement_issued", auth.license.id, {
      plan: auth.ent.plan, mode: body.mode, features,
    });
    return jsonResponse(201, {
      entitlement: issued.entitlement,
      tokenType: "zd-entitlement",
      scope: "usb",
      expiresAt: issued.expiresAt,
      plan: auth.ent.plan,
      features,
      modes: [body.mode],
      limits: issued.claims.limits,
      deviceBinding: issued.claims.deviceBinding,
      jti: issued.claims.jti,
    });
  }

  async function handleRefresh(request) {
    const auth = await authenticateEntitlement(request);
    if (auth.error) return auth.error;
    const { body, error } = await readJsonBody(request);
    if (error) return error;
    if (!isHash(body.deviceIdHash)) {
      return errorResponse(400, "validation", "deviceIdHash debe ser SHA-256 hexadecimal");
    }
    if (body.deviceIdHash.toLowerCase() !== auth.claims.deviceBinding) {
      await audit(auth.tenant.id, "entitlement", "license.refresh_device_mismatch", auth.license.id, {});
      return errorResponse(403, "device_binding_mismatch", "El dispositivo no coincide con el entitlement");
    }
    const builderVersion = isNonEmptyString(body.builderVersion, 60)
      ? body.builderVersion
      : auth.claims.builderVersion;
    const issued = await issueEntitlement(auth.license, auth.tenant, auth.claims.deviceBinding, builderVersion);
    await store.revokeEntitlement(auth.claims.jti, now().toISOString());
    await audit(auth.tenant.id, "entitlement", "license.refreshed", auth.license.id, { plan: auth.ent.plan });
    return entitlementResponse(auth.license, auth.tenant, issued);
  }

  /** Consume cuota mensual o 1 crédito. null si no hay ni cuota ni saldo. */
  async function consumeOne(auth, referenceId) {
    const period = periodKey(now());
    if (auth.license.deploymentQuota !== null && auth.license.deploymentQuota !== undefined) {
      const quota = await store.tryConsumeQuota(auth.license.id, period);
      if (quota.ok) return { source: "quota", period, quotaRemaining: quota.remaining };
    }
    const charged = await store.adjustCredits(
      auth.tenant.id, -1, "deployment_reserve", referenceId, now().toISOString(),
    );
    if (charged.ok) return { source: "credit", period, creditsRemaining: charged.balance };
    return null;
  }

  async function releaseOne(auth, consumption, referenceId) {
    if (!consumption) return;
    if (consumption.source === "quota") {
      await store.releaseQuota(auth.license.id, consumption.period);
    } else {
      await store.adjustCredits(auth.tenant.id, 1, "deployment_reserve_refund", referenceId, now().toISOString());
    }
  }

  function validateDeploymentShape(body, { targetRequired }) {
    if (!isHash(body.profileHash)) return "profileHash debe ser SHA-256 hexadecimal";
    if (!isHash(body.usbIdHash)) return "usbIdHash debe ser SHA-256 hexadecimal";
    if (targetRequired && !isHash(body.targetSerialHash)) {
      return "targetSerialHash debe ser SHA-256 hexadecimal";
    }
    if (!targetRequired && body.targetSerialHash != null && !isHash(body.targetSerialHash)) {
      return "targetSerialHash debe ser SHA-256 hexadecimal";
    }
    if (!MODES.includes(body.mode)) return `mode debe ser uno de: ${MODES.join(", ")}`;
    return null;
  }

  async function buildDeploymentToken(auth, { profileHash, usbIdHash, targetSerialHash, mode, ttlMs, status, consumptionSource, usbEntitlementJti = null }) {
    const keys = await signingKeys();
    const deploymentId = newId("dep");
    const jti = newId("dtj");
    const nonce = randomToken("", 16);
    const iat = Math.floor(now().getTime() / 1000);
    const exp = iat + Math.floor(ttlMs / 1000);
    const claims = {
      iss: "zerodeploy-cloudapi",
      sub: auth.license.id,
      tenantId: auth.tenant.id,
      plan: auth.ent.plan,
      deploymentId,
      profileHash: profileHash.toLowerCase(),
      usbIdHash: usbIdHash.toLowerCase(),
      targetSerialHash: targetSerialHash ? targetSerialHash.toLowerCase() : null,
      mode,
      // WinPE exige que, si viene, sea el jti de SU entitlement USB:
      // reserve scope=usb lo rellena solo; preissue lo pasa el Builder
      // tras emitir el entitlement USB. Nunca el jti Builder.
      entitlementJti: auth.scope === "usb" ? auth.claims.jti : usbEntitlementJti,
      preissued: status === "preissued",
      nonce,
      jti,
      iat,
      exp,
    };
    const token = await signJwt(claims, keys.privateKey, { kid: keys.kid, typ: "zd-deployment" });
    const record = {
      id: deploymentId,
      tenantId: auth.tenant.id,
      licenseId: auth.license.id,
      plan: auth.ent.plan,
      mode,
      profileHash: claims.profileHash,
      usbIdHash: claims.usbIdHash,
      targetSerialHash: claims.targetSerialHash,
      deviceIdHash: auth.deviceIdHash ?? null,
      jti,
      nonce,
      tokenHash: await sha256Hex(token),
      status,
      consumptionSource,
      createdAt: now().toISOString(),
      expiresAt: new Date(exp * 1000).toISOString(),
    };
    return { token, claims, record, expiresAt: record.expiresAt };
  }

  function requireIdempotencyKey(request) {
    const key = request.headers.get("idempotency-key")?.trim();
    if (!key) {
      return errorResponse(400, "missing_idempotency_key", "Idempotency-Key es obligatoria");
    }
    return null;
  }

  // POST /v1/deployments/reserve  Bearer entitlement + Idempotency-Key
  // { profileHash, usbIdHash, targetSerialHash, mode } -> token 15 min.
  async function handleReserve(request) {
    // WinPE reserva con el entitlement USB; el Builder también puede
    // reservar con el suyo. Con scope=usb el cuerpo debe coincidir con
    // el binding firmado (perfil/pendrive/modo), sin excepciones.
    const auth = await authenticateEntitlement(request, { scopes: ["builder", "usb"] });
    if (auth.error) return auth.error;
    const missingKey = requireIdempotencyKey(request);
    if (missingKey) return missingKey;
    const { body, error } = await readJsonBody(request);
    if (error) return error;
    const shapeError = validateDeploymentShape(body, { targetRequired: true });
    if (shapeError) return errorResponse(400, "validation", shapeError);
    if (!auth.ent.modes.includes(body.mode)) {
      return errorResponse(403, "mode_not_in_plan", `El plan ${auth.ent.plan} no incluye el modo ${body.mode}`);
    }
    if (auth.scope === "usb"
        && (auth.binding.profileHash !== body.profileHash.toLowerCase()
          || auth.binding.usbIdHash !== body.usbIdHash.toLowerCase()
          || auth.binding.mode !== body.mode)) {
      return errorResponse(403, "device_binding_mismatch",
        "La reserva no coincide con el entitlement USB (profileHash/usbIdHash/mode)");
    }
    if (auth.scope === "usb" && Array.isArray(auth.claims.features)
        && !auth.claims.features.includes(MODE_FEATURE[body.mode])) {
      return errorResponse(403, "feature_not_in_plan",
        `El entitlement USB no incluye ${MODE_FEATURE[body.mode]}`);
    }
    return withIdempotency(request, `${auth.license.id}:reserve`, body, async () => {
      // Pre-chequeo de perfiles para no consumir si ya se sabe que falla;
      // la guarda atómica real está en createDeploymentAuthorization.
      const maxProfiles = auth.ent.limits.maxProfiles;
      if (maxProfiles !== null) {
        const known = await store.countDistinctProfiles(auth.license.id);
        if (!known.has(body.profileHash.toLowerCase()) && known.size >= maxProfiles) {
          return errorResponse(403, "profile_limit_reached", "Límite de perfiles del plan alcanzado");
        }
      }
      const ttlMinutes = Math.min(
        Number(env.DEPLOYMENT_TOKEN_TTL_MINUTES ?? auth.ent.limits.deploymentTokenTtlMinutes) || 15,
        15,
      );
      const consumption = await consumeOne(auth, null);
      if (!consumption) {
        await audit(auth.tenant.id, "entitlement", "deployment.reserve_no_balance", auth.license.id, { plan: auth.ent.plan });
        return errorResponse(402, "insufficient_credits", "Sin cuota mensual ni créditos de despliegue");
      }
      try {
        const built = await buildDeploymentToken(auth, {
          ...body, ttlMs: ttlMinutes * 60000, status: "reserved", consumptionSource: consumption.source,
        });
        const inserted = await store.createDeploymentAuthorization(built.record, { maxProfiles });
        if (!inserted.ok) {
          await releaseOne(auth, consumption, built.record.id);
          return errorResponse(403, "profile_limit_reached", "Límite de perfiles del plan alcanzado");
        }
        await audit(auth.tenant.id, "entitlement", "deployment.reserved", built.record.id, {
          plan: auth.ent.plan, mode: body.mode, consumptionSource: consumption.source,
        });
        return jsonResponse(201, {
          deploymentId: built.record.id,
          deploymentToken: built.token,
          tokenType: "zd-deployment",
          expiresAt: built.expiresAt,
          mode: body.mode,
          profileHash: built.record.profileHash,
          usbIdHash: built.record.usbIdHash,
          targetSerialHash: built.record.targetSerialHash,
          consumption: {
            source: consumption.source,
            quotaRemaining: consumption.quotaRemaining ?? null,
            creditsRemaining: consumption.creditsRemaining ?? null,
          },
        });
      } catch (err) {
        await releaseOne(auth, consumption, null);
        throw err;
      }
    });
  }

  // POST /v1/deployments/preissue  Bearer entitlement + Idempotency-Key
  // { count, profileHash, usbIdHash, mode, targetSerialHash? |
  //   targetSerialHashes?, expiresInHours? } -> tokens offline <= 72 h.
  // Todo o nada: si no hay saldo/cuota para el lote entero, no se consume.
  async function handlePreissue(request) {
    // Solo Builder: un entitlement USB no puede acuñar tokens offline.
    const auth = await authenticateEntitlement(request, { scopes: ["builder"] });
    if (auth.error) return auth.error;
    const missingKey = requireIdempotencyKey(request);
    if (missingKey) return missingKey;
    const { body, error } = await readJsonBody(request);
    if (error) return error;
    if (!auth.ent.features.includes("offline-preissue")) {
      return errorResponse(403, "feature_not_in_plan", `El plan ${auth.ent.plan} no incluye preemisión offline`);
    }
    const shapeError = validateDeploymentShape(body, { targetRequired: false });
    if (shapeError) return errorResponse(400, "validation", shapeError);
    if (!auth.ent.modes.includes(body.mode)) {
      return errorResponse(403, "mode_not_in_plan", `El plan ${auth.ent.plan} no incluye el modo ${body.mode}`);
    }
    if (body.mode === "workshop") {
      return errorResponse(403, "mode_not_preissuable",
        "Taller no preemite: reserva online o gracia offline firmada del entitlement USB");
    }
    if (body.usbEntitlementJti !== undefined && body.usbEntitlementJti !== null
        && !isNonEmptyString(body.usbEntitlementJti, 200)) {
      return errorResponse(400, "validation", "usbEntitlementJti debe ser el jti del entitlement USB");
    }
    const maxBatch = Math.min(auth.ent.limits.maxPreissueBatch, ABSOLUTE_MAX_PREISSUE);
    if (!Number.isInteger(body.count) || body.count < 1 || body.count > maxBatch) {
      return errorResponse(400, "validation", `count debe ser un entero entre 1 y ${maxBatch}`);
    }
    const ttlHours = body.expiresInHours ?? auth.ent.limits.preissueMaxTtlHours;
    if (!Number.isFinite(ttlHours) || ttlHours < 1 || ttlHours > Math.min(72, auth.ent.limits.preissueMaxTtlHours)) {
      return errorResponse(400, "validation", "expiresInHours debe estar entre 1 y 72");
    }
    let serials = Array(body.count).fill(body.targetSerialHash ?? null);
    if (body.targetSerialHashes !== undefined) {
      if (!Array.isArray(body.targetSerialHashes) || body.targetSerialHashes.length !== body.count
          || !body.targetSerialHashes.every((value) => value === null || isHash(value))) {
        return errorResponse(400, "validation", "targetSerialHashes debe tener count hashes SHA-256 o null");
      }
      serials = body.targetSerialHashes;
    }
    return withIdempotency(request, `${auth.license.id}:preissue`, body, async () => {
      const maxProfiles = auth.ent.limits.maxProfiles;
      if (maxProfiles !== null) {
        const known = await store.countDistinctProfiles(auth.license.id);
        if (!known.has(body.profileHash.toLowerCase()) && known.size >= maxProfiles) {
          return errorResponse(403, "profile_limit_reached", "Límite de perfiles del plan alcanzado");
        }
      }
      const consumptions = [];
      const built = [];
      try {
        for (let i = 0; i < body.count; i += 1) {
          const consumption = await consumeOne(auth, null);
          if (!consumption) {
            for (const done of consumptions) await releaseOne(auth, done, null);
            await audit(auth.tenant.id, "entitlement", "deployment.preissue_no_balance", auth.license.id, {
              plan: auth.ent.plan, count: body.count,
            });
            return errorResponse(402, "insufficient_credits", "Sin cuota/créditos para el lote completo; no se ha consumido nada");
          }
          consumptions.push(consumption);
        }
        for (let i = 0; i < body.count; i += 1) {
          const item = await buildDeploymentToken(auth, {
            profileHash: body.profileHash,
            usbIdHash: body.usbIdHash,
            targetSerialHash: serials[i],
            mode: body.mode,
            ttlMs: ttlHours * 3600 * 1000,
            status: "preissued",
            consumptionSource: consumptions[i].source,
            usbEntitlementJti: body.usbEntitlementJti ?? null,
          });
          const inserted = await store.createDeploymentAuthorization(item.record, { maxProfiles });
          if (!inserted.ok) throw Object.assign(new Error("profile_limit_reached"), { code: "profile_limit_reached" });
          built.push(item);
        }
      } catch (err) {
        for (const item of built) await store.revokeDeploymentAuthorization(item.record.id, now().toISOString());
        for (const done of consumptions) await releaseOne(auth, done, null);
        if (err.code === "profile_limit_reached") {
          return errorResponse(403, "profile_limit_reached", "Límite de perfiles del plan alcanzado");
        }
        throw err;
      }
      await audit(auth.tenant.id, "entitlement", "deployment.preissued", auth.license.id, {
        plan: auth.ent.plan, mode: body.mode, count: body.count, ttlHours,
      });
      return jsonResponse(201, {
        count: built.length,
        tokens: built.map((item) => ({
          deploymentId: item.record.id,
          deploymentToken: item.token,
          tokenType: "zd-deployment",
          expiresAt: item.expiresAt,
          targetSerialHash: item.record.targetSerialHash,
        })),
      });
    });
  }

  // POST /v1/deployments/complete  Idempotency-Key
  // { deploymentToken, deploymentId?, result: { status, errorCode?,
  //   message?, durationSeconds? } }  (también acepta status en la raíz)
  // Anti-replay: un solo cierre; repetir el mismo resultado es inocuo,
  // uno distinto da 409.
  async function handleComplete(request) {
    const missingKey = requireIdempotencyKey(request);
    if (missingKey) return missingKey;
    const { body, error } = await readJsonBody(request);
    if (error) return error;
    if (!isNonEmptyString(body.deploymentToken, 4096)) {
      return errorResponse(400, "validation", "deploymentToken es obligatorio");
    }
    // Forma canónica {result:{status}} y forma WinPE {result:"phase1-*",
    // deploymentToken en el cuerpo}: ambas cierran el mismo registro.
    const winPeResult = typeof body.result === "string" ? body.result : null;
    const result = body.result && typeof body.result === "object" ? body.result : body;
    if (winPeResult) {
      result.status = winPeResult === "phase1-complete" ? "success"
        : winPeResult === "phase1-failed" ? "failed" : result.status;
    }
    if (!["success", "failed"].includes(result.status)) {
      return errorResponse(400, "validation", "result.status debe ser success o failed");
    }
    const keys = await signingKeys();
    let payload;
    try {
      ({ payload } = await verifyJwt(body.deploymentToken, keys.verifyKeys, {
        typ: "zd-deployment",
        nowSeconds: Math.floor(now().getTime() / 1000),
        ignoreExpiration: true,
      }));
    } catch {
      return errorResponse(401, "deployment_token_invalid", "Token de despliegue no válido");
    }
    const record = await store.getDeploymentAuthorizationByJti(payload.jti);
    if (!record || record.id !== payload.deploymentId
        || !timingSafeEqual(record.tokenHash, await sha256Hex(body.deploymentToken))) {
      await audit(null, "deployment_token", "deployment.complete_rejected", null, { reason: "unknown_token" });
      return errorResponse(401, "deployment_token_invalid", "Token de despliegue no válido");
    }
    if (body.deploymentId && body.deploymentId !== record.id) {
      return errorResponse(400, "validation", "deploymentId no coincide con el token");
    }
    if (now().getTime() > Date.parse(record.expiresAt) + COMPLETE_GRACE_MS) {
      return errorResponse(410, "deployment_token_expired", "Token caducado y fuera de la ventana de cierre");
    }
    return withIdempotency(request, `${record.licenseId}:complete:${record.id}`, body, async () => {
      const current = await store.getDeploymentAuthorization(record.id);
      if (current.status === "completed") {
        if (current.resultStatus === result.status) {
          return jsonResponse(200, { deploymentId: record.id, status: current.resultStatus, alreadyRecorded: true });
        }
        return errorResponse(409, "result_already_recorded", "Ya hay un resultado distinto registrado");
      }
      if (current.status === "revoked") {
        return errorResponse(409, "deployment_revoked", "Autorización revocada");
      }
      const closed = await store.completeDeploymentAuthorization(record.id, {
        status: "completed",
        resultStatus: result.status,
        errorCode: isNonEmptyString(result.errorCode, 80) ? result.errorCode : null,
        message: isNonEmptyString(result.message, 1000) ? result.message : null,
        durationSeconds: Number.isFinite(result.durationSeconds) && result.durationSeconds >= 0
          ? Math.round(result.durationSeconds) : null,
        completedAt: now().toISOString(),
      });
      if (!closed) {
        const raced = await store.getDeploymentAuthorization(record.id);
        if (raced?.status === "completed" && raced.resultStatus === result.status) {
          return jsonResponse(200, { deploymentId: record.id, status: raced.resultStatus, alreadyRecorded: true });
        }
        return errorResponse(409, "result_already_recorded", "Ya hay un resultado distinto registrado");
      }
      await audit(record.tenantId, "deployment_token", "deployment.completed", record.id, {
        status: result.status, mode: record.mode,
      });
      return jsonResponse(200, { deploymentId: record.id, status: result.status, alreadyRecorded: false });
    });
  }

  // --- Administración: revocación y reset de dispositivos (ADMIN_TOKEN) ---

  async function handleAdminRevokeLicense(request, licenseId) {
    if (!(await isAdminRequest(request))) {
      return errorResponse(401, "unauthorized", "Token de administración no válido");
    }
    const license = await store.findLicenseById(licenseId);
    if (!license) return errorResponse(404, "license_not_found", "Licencia no encontrada");
    await store.updateLicense(licenseId, { status: "revoked" });
    await store.revokeEntitlementsForLicense(licenseId, now().toISOString());
    await audit(license.tenantId, "admin", "license.revoked", licenseId, {});
    return jsonResponse(200, { licenseId, status: "revoked" });
  }

  async function handleAdminResetDevices(request, licenseId) {
    if (!(await isAdminRequest(request))) {
      return errorResponse(401, "unauthorized", "Token de administración no válido");
    }
    const license = await store.findLicenseById(licenseId);
    if (!license) return errorResponse(404, "license_not_found", "Licencia no encontrada");
    const count = await store.revokeLicenseDevices(licenseId, now().toISOString());
    await store.revokeEntitlementsForLicense(licenseId, now().toISOString());
    await audit(license.tenantId, "admin", "license.devices_reset", licenseId, { count });
    return jsonResponse(200, { licenseId, devicesRevoked: count });
  }

  return {
    handleActivate,
    handleUsbEntitlement,
    handleRefresh,
    handleReserve,
    handlePreissue,
    handleComplete,
    handleAdminRevokeLicense,
    handleAdminResetDevices,
  };
}
