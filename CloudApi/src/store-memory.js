// Adaptador en memoria con la misma interfaz que el adaptador D1.
// Sirve para tests locales y para probar sin Cloudflare. No persiste.

export class MemoryStore {
  constructor() {
    this.tenants = new Map();
    this.apiKeysByHash = new Map();
    this.licenses = new Map();
    this.licensesByHash = new Map();
    this.profiles = new Map();
    this.engineVersions = new Map();
    this.tokensByHash = new Map();
    this.deployments = new Map();
    this.ledger = [];
    this.auditLog = [];
    this.idempotency = new Map();
    this.licenseDevices = new Map(); // `${licenseId}:${deviceIdHash}` -> record
    this.entitlements = new Map(); // jti -> record
    this.deploymentAuthorizations = new Map(); // id -> record
    this.authorizationsByJti = new Map();
  }

  async createTenant(tenant) {
    this.tenants.set(tenant.id, { ...tenant });
    return tenant;
  }

  async getTenant(id) {
    return this.tenants.get(id) ?? null;
  }

  async createApiKey(record) {
    this.apiKeysByHash.set(record.keyHash, { ...record, revokedAt: null });
  }

  async findApiKeyByHash(keyHash) {
    const apiKey = this.apiKeysByHash.get(keyHash);
    if (!apiKey || apiKey.revokedAt) return null;
    const tenant = this.tenants.get(apiKey.tenantId);
    if (!tenant || tenant.status !== "active") return null;
    return { apiKey, tenant };
  }

  async createLicense(license) {
    this.licenses.set(license.id, {
      plan: "pro-msp",
      deploymentQuota: null,
      deploymentsUsed: 0,
      quotaPeriod: null,
      ...license,
    });
    this.licensesByHash.set(license.keyHash, license.id);
  }

  async findLicenseByHash(keyHash) {
    const id = this.licensesByHash.get(keyHash);
    return id ? this.licenses.get(id) : null;
  }

  async findLicenseById(id) {
    return this.licenses.get(id) ?? null;
  }

  async findActiveLicense(tenantId) {
    return (
      [...this.licenses.values()].find(
        (license) => license.tenantId === tenantId && license.status === "active",
      ) ?? null
    );
  }

  async updateLicense(id, patch) {
    const license = this.licenses.get(id);
    if (!license) return null;
    Object.assign(license, patch);
    return license;
  }

  async createProfile(profile) {
    this.profiles.set(profile.id, { ...profile });
  }

  async getProfile(id) {
    return this.profiles.get(id) ?? null;
  }

  async createEngineVersion(version) {
    this.engineVersions.set(version.id, { ...version });
  }

  async getLatestEngineVersion() {
    const versions = [...this.engineVersions.values()].filter((v) => v.status === "active");
    versions.sort((a, b) => String(b.createdAt).localeCompare(String(a.createdAt)));
    return versions[0] ?? null;
  }

  /**
   * Ajuste atómico de créditos (en memoria es síncrono dentro del método):
   * nunca deja el saldo negativo y deja asiento en el ledger.
   */
  async adjustCredits(tenantId, delta, reason, referenceId, createdAt) {
    const tenant = this.tenants.get(tenantId);
    if (!tenant) return { ok: false, balance: 0 };
    const balance = tenant.creditBalance + delta;
    if (balance < 0) return { ok: false, balance: tenant.creditBalance };
    tenant.creditBalance = balance;
    this.ledger.push({
      id: `led_${this.ledger.length + 1}`,
      tenantId,
      delta,
      balanceAfter: balance,
      reason,
      referenceId: referenceId ?? null,
      createdAt,
    });
    return { ok: true, balance };
  }

  async listLedger(tenantId, limit = 20) {
    return this.ledger.filter((entry) => entry.tenantId === tenantId).slice(-limit).reverse();
  }

  async createDeploymentToken(record) {
    this.tokensByHash.set(record.tokenHash, { ...record, usedAt: null });
  }

  async findTokenByHash(tokenHash) {
    return this.tokensByHash.get(tokenHash) ?? null;
  }

  /** Consumo de un solo uso: solo el primer llamante gana. */
  async consumeToken(tokenHash, usedAtIso) {
    const token = this.tokensByHash.get(tokenHash);
    if (!token || token.usedAt || token.expiresAt <= usedAtIso) return false;
    token.usedAt = usedAtIso;
    return true;
  }

  async createDeployment(deployment) {
    this.deployments.set(deployment.id, { ...deployment });
  }

  async getDeployment(id) {
    return this.deployments.get(id) ?? null;
  }

  async updateDeployment(id, patch) {
    const deployment = this.deployments.get(id);
    if (!deployment) return null;
    Object.assign(deployment, patch);
    return deployment;
  }

  // --- Comercial USB: dispositivos, entitlements, autorizaciones ---
  // Los métodos "try*/consume/complete" son síncronos por dentro: en un
  // solo isolate no hay interleaving entre la comprobación y la escritura.

  async registerLicenseDevice(licenseId, deviceIdHash, builderVersion, atIso, maxDevices) {
    const key = `${licenseId}:${deviceIdHash}`;
    const existing = this.licenseDevices.get(key);
    if (existing && !existing.revokedAt) {
      existing.lastSeenAt = atIso;
      existing.builderVersion = builderVersion ?? existing.builderVersion;
      return { ok: true, isNew: false, device: existing };
    }
    const active = [...this.licenseDevices.values()].filter(
      (d) => d.licenseId === licenseId && !d.revokedAt,
    ).length;
    if (maxDevices !== null && active >= maxDevices) {
      return { ok: false, reason: "device_limit_reached", count: active };
    }
    const device = {
      licenseId,
      deviceIdHash,
      builderVersion: builderVersion ?? null,
      firstSeenAt: existing?.firstSeenAt ?? atIso,
      lastSeenAt: atIso,
      revokedAt: null,
    };
    this.licenseDevices.set(key, device);
    return { ok: true, isNew: true, device };
  }

  async findLicenseDevice(licenseId, deviceIdHash) {
    const device = this.licenseDevices.get(`${licenseId}:${deviceIdHash}`);
    return device && !device.revokedAt ? device : null;
  }

  async revokeLicenseDevices(licenseId, atIso) {
    let count = 0;
    for (const device of this.licenseDevices.values()) {
      if (device.licenseId === licenseId && !device.revokedAt) {
        device.revokedAt = atIso;
        count += 1;
      }
    }
    return count;
  }

  async recordEntitlement(record) {
    this.entitlements.set(record.jti, { ...record, revokedAt: null });
  }

  async getEntitlement(jti) {
    return this.entitlements.get(jti) ?? null;
  }

  async revokeEntitlement(jti, atIso) {
    const record = this.entitlements.get(jti);
    if (record && !record.revokedAt) record.revokedAt = atIso;
  }

  async revokeEntitlementsForLicense(licenseId, atIso) {
    for (const record of this.entitlements.values()) {
      if (record.licenseId === licenseId && !record.revokedAt) record.revokedAt = atIso;
    }
  }

  /** Consume 1 de la cuota mensual si queda; resetea al cambiar de mes. */
  async tryConsumeQuota(licenseId, periodKey) {
    const license = this.licenses.get(licenseId);
    if (!license || license.deploymentQuota === null || license.deploymentQuota === undefined) {
      return { ok: false, reason: "no_quota" };
    }
    if (license.quotaPeriod !== periodKey) {
      license.quotaPeriod = periodKey;
      license.deploymentsUsed = 0;
    }
    if (license.deploymentsUsed >= license.deploymentQuota) {
      return { ok: false, reason: "quota_exhausted", remaining: 0 };
    }
    license.deploymentsUsed += 1;
    return { ok: true, remaining: license.deploymentQuota - license.deploymentsUsed };
  }

  async releaseQuota(licenseId, periodKey) {
    const license = this.licenses.get(licenseId);
    if (license && license.quotaPeriod === periodKey && license.deploymentsUsed > 0) {
      license.deploymentsUsed -= 1;
    }
  }

  /** Perfiles con entitlement USB emitido (cuentan para maxProfiles). */
  async countDistinctEntitlementProfiles(licenseId) {
    const hashes = new Set();
    for (const ent of this.entitlements.values()) {
      if (ent.licenseId === licenseId && ent.scope === "usb" && ent.profileHash
          && !ent.revokedAt) hashes.add(ent.profileHash);
    }
    return hashes;
  }

  async countDistinctProfiles(licenseId) {
    const hashes = new Set();
    for (const auth of this.deploymentAuthorizations.values()) {
      if (auth.licenseId === licenseId && auth.status !== "revoked") hashes.add(auth.profileHash);
    }
    return hashes;
  }

  /**
   * Inserta la autorización solo si el límite de perfiles distintos lo
   * permite (comprobación e inserción en el mismo paso síncrono).
   */
  async createDeploymentAuthorization(record, { maxProfiles = null } = {}) {
    if (maxProfiles !== null) {
      const hashes = await this.countDistinctProfiles(record.licenseId);
      if (!hashes.has(record.profileHash) && hashes.size >= maxProfiles) {
        return { ok: false, reason: "profile_limit_reached" };
      }
    }
    const stored = { ...record };
    this.deploymentAuthorizations.set(record.id, stored);
    this.authorizationsByJti.set(record.jti, record.id);
    return { ok: true, authorization: stored };
  }

  async getDeploymentAuthorizationByJti(jti) {
    const id = this.authorizationsByJti.get(jti);
    return id ? this.deploymentAuthorizations.get(id) : null;
  }

  async getDeploymentAuthorization(id) {
    return this.deploymentAuthorizations.get(id) ?? null;
  }

  /** Cierre de un solo uso: solo el primer complete gana. */
  async completeDeploymentAuthorization(id, patch) {
    const record = this.deploymentAuthorizations.get(id);
    if (!record || !["reserved", "preissued"].includes(record.status)) return false;
    Object.assign(record, patch);
    return true;
  }

  async revokeDeploymentAuthorization(id, atIso) {
    const record = this.deploymentAuthorizations.get(id);
    if (record && ["reserved", "preissued"].includes(record.status)) {
      record.status = "revoked";
      record.completedAt = atIso;
    }
  }

  async getIdempotency(scopeKey) {
    return this.idempotency.get(scopeKey) ?? null;
  }

  async saveIdempotency(scopeKey, record) {
    if (!this.idempotency.has(scopeKey)) this.idempotency.set(scopeKey, record);
  }

  async audit(event) {
    this.auditLog.push({ ...event });
  }
}

/** Artefactos en memoria: metadatos equivalentes a los de R2. */
export class MemoryArtifacts {
  constructor(objects = new Map()) {
    this.objects = objects; // key -> { sizeBytes, sha256 }
  }

  async describe(key, fallback) {
    const found = this.objects.get(key);
    return {
      key,
      sizeBytes: found?.sizeBytes ?? fallback?.sizeBytes ?? 0,
      sha256: found?.sha256 ?? fallback?.sha256 ?? null,
    };
  }
}
