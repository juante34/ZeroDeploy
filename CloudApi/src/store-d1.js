// Adaptador D1 (Cloudflare) + R2. Misma interfaz que store-memory.js.
// Las consultas usan solo columnas definidas en schema.sql.

function tenantFromRow(row) {
  if (!row) return null;
  return {
    id: row.id,
    name: row.name,
    status: row.status,
    creditBalance: row.credit_balance,
    createdAt: row.created_at,
  };
}

function licenseFromRow(row) {
  if (!row) return null;
  return {
    id: row.id,
    tenantId: row.tenant_id,
    keyHash: row.key_hash,
    status: row.status,
    expiresAt: row.expires_at,
    activatedAt: row.activated_at,
    activationCount: row.activation_count,
    createdAt: row.created_at,
    plan: row.plan ?? "pro-msp",
    deploymentQuota: row.deployment_quota ?? null,
    deploymentsUsed: row.deployments_used ?? 0,
    quotaPeriod: row.quota_period ?? null,
  };
}

function authorizationFromRow(row) {
  if (!row) return null;
  return {
    id: row.id,
    tenantId: row.tenant_id,
    licenseId: row.license_id,
    plan: row.plan,
    mode: row.mode,
    profileHash: row.profile_hash,
    usbIdHash: row.usb_id_hash,
    targetSerialHash: row.target_serial_hash,
    deviceIdHash: row.device_id_hash,
    jti: row.jti,
    nonce: row.nonce,
    tokenHash: row.token_hash,
    status: row.status,
    consumptionSource: row.consumption_source,
    resultStatus: row.result_status,
    errorCode: row.error_code,
    message: row.message,
    durationSeconds: row.duration_seconds,
    createdAt: row.created_at,
    expiresAt: row.expires_at,
    completedAt: row.completed_at,
  };
}

function profileFromRow(row) {
  if (!row) return null;
  return {
    id: row.id,
    tenantId: row.tenant_id,
    name: row.name,
    config: JSON.parse(row.config_json || "{}"),
    artifactKey: row.artifact_key,
    artifactSizeBytes: row.artifact_size_bytes,
    artifactSha256: row.artifact_sha256,
    createdAt: row.created_at,
  };
}

function engineFromRow(row) {
  if (!row) return null;
  return {
    id: row.id,
    version: row.version,
    status: row.status,
    artifactKey: row.artifact_key,
    artifactSizeBytes: row.artifact_size_bytes,
    artifactSha256: row.artifact_sha256,
    createdAt: row.created_at,
  };
}

function tokenFromRow(row) {
  if (!row) return null;
  return {
    id: row.id,
    tenantId: row.tenant_id,
    licenseId: row.license_id,
    profileId: row.profile_id,
    tokenHash: row.token_hash,
    expiresAt: row.expires_at,
    usedAt: row.used_at,
    createdAt: row.created_at,
  };
}

function deploymentFromRow(row) {
  if (!row) return null;
  return {
    id: row.id,
    tenantId: row.tenant_id,
    licenseId: row.license_id,
    profileId: row.profile_id,
    engineVersionId: row.engine_version_id,
    deploymentTokenId: row.deployment_token_id,
    resultTokenHash: row.result_token_hash,
    status: row.status,
    errorCode: row.error_code,
    message: row.message,
    durationSeconds: row.duration_seconds,
    createdAt: row.created_at,
    completedAt: row.completed_at,
  };
}

export class D1Store {
  constructor(db) {
    this.db = db;
  }

  async createTenant(tenant) {
    await this.db
      .prepare("INSERT INTO tenants (id, name, status, credit_balance, created_at) VALUES (?, ?, ?, ?, ?)")
      .bind(tenant.id, tenant.name, tenant.status, tenant.creditBalance, tenant.createdAt)
      .run();
    return tenant;
  }

  async getTenant(id) {
    return tenantFromRow(await this.db.prepare("SELECT * FROM tenants WHERE id = ?").bind(id).first());
  }

  async createApiKey(record) {
    await this.db
      .prepare("INSERT INTO api_keys (id, tenant_id, key_hash, label, created_at) VALUES (?, ?, ?, ?, ?)")
      .bind(record.id, record.tenantId, record.keyHash, record.label ?? null, record.createdAt)
      .run();
  }

  async findApiKeyByHash(keyHash) {
    const row = await this.db
      .prepare(
        `SELECT k.id AS key_id, k.tenant_id AS key_tenant_id, k.label, k.revoked_at,
                t.id, t.name, t.status, t.credit_balance, t.created_at
           FROM api_keys k JOIN tenants t ON t.id = k.tenant_id
          WHERE k.key_hash = ? AND k.revoked_at IS NULL AND t.status = 'active'`,
      )
      .bind(keyHash)
      .first();
    if (!row) return null;
    return {
      apiKey: { id: row.key_id, tenantId: row.key_tenant_id, label: row.label },
      tenant: tenantFromRow(row),
    };
  }

  async createLicense(license) {
    await this.db
      .prepare(
        `INSERT INTO licenses (id, tenant_id, key_hash, status, expires_at, activated_at, activation_count, created_at,
           plan, deployment_quota, deployments_used, quota_period)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      )
      .bind(
        license.id, license.tenantId, license.keyHash, license.status,
        license.expiresAt ?? null, license.activatedAt ?? null,
        license.activationCount ?? 0, license.createdAt,
        license.plan ?? "pro-msp", license.deploymentQuota ?? null,
        license.deploymentsUsed ?? 0, license.quotaPeriod ?? null,
      )
      .run();
  }

  async findLicenseByHash(keyHash) {
    return licenseFromRow(
      await this.db.prepare("SELECT * FROM licenses WHERE key_hash = ?").bind(keyHash).first(),
    );
  }

  async findLicenseById(id) {
    return licenseFromRow(await this.db.prepare("SELECT * FROM licenses WHERE id = ?").bind(id).first());
  }

  async findActiveLicense(tenantId) {
    return licenseFromRow(
      await this.db
        .prepare("SELECT * FROM licenses WHERE tenant_id = ? AND status = 'active' ORDER BY created_at LIMIT 1")
        .bind(tenantId)
        .first(),
    );
  }

  async updateLicense(id, patch) {
    const current = await this.findLicenseById(id);
    if (!current) return null;
    const next = { ...current, ...patch };
    await this.db
      .prepare(
        `UPDATE licenses SET status = ?, activated_at = ?, activation_count = ?,
           plan = ?, deployment_quota = ?, expires_at = ? WHERE id = ?`,
      )
      .bind(
        next.status, next.activatedAt ?? null, next.activationCount ?? 0,
        next.plan ?? "pro-msp", next.deploymentQuota ?? null, next.expiresAt ?? null, id,
      )
      .run();
    return this.findLicenseById(id);
  }

  async createProfile(profile) {
    await this.db
      .prepare(
        `INSERT INTO profiles (id, tenant_id, name, config_json, artifact_key, artifact_size_bytes, artifact_sha256, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
      )
      .bind(
        profile.id, profile.tenantId, profile.name, JSON.stringify(profile.config ?? {}),
        profile.artifactKey ?? null, profile.artifactSizeBytes ?? null,
        profile.artifactSha256 ?? null, profile.createdAt,
      )
      .run();
  }

  async getProfile(id) {
    return profileFromRow(await this.db.prepare("SELECT * FROM profiles WHERE id = ?").bind(id).first());
  }

  async createEngineVersion(version) {
    await this.db
      .prepare(
        `INSERT INTO engine_versions (id, version, status, artifact_key, artifact_size_bytes, artifact_sha256, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?)`,
      )
      .bind(
        version.id, version.version, version.status, version.artifactKey,
        version.artifactSizeBytes, version.artifactSha256, version.createdAt,
      )
      .run();
  }

  async getLatestEngineVersion() {
    return engineFromRow(
      await this.db
        .prepare("SELECT * FROM engine_versions WHERE status = 'active' ORDER BY created_at DESC LIMIT 1")
        .first(),
    );
  }

  /**
   * Descuento con guarda atómica en el UPDATE (credit_balance + delta >= 0):
   * dos peticiones concurrentes no pueden dejar el saldo negativo.
   * El asiento del ledger se inserta después; ver límites en el README.
   */
  async adjustCredits(tenantId, delta, reason, referenceId, createdAt) {
    const result = await this.db
      .prepare("UPDATE tenants SET credit_balance = credit_balance + ? WHERE id = ? AND credit_balance + ? >= 0")
      .bind(delta, tenantId, delta)
      .run();
    const tenant = await this.getTenant(tenantId);
    if (!result.meta || result.meta.changes === 0) {
      return { ok: false, balance: tenant?.creditBalance ?? 0 };
    }
    await this.db
      .prepare(
        `INSERT INTO credit_ledger (id, tenant_id, delta, balance_after, reason, reference_id, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?)`,
      )
      .bind(`led_${crypto.randomUUID().replaceAll("-", "")}`, tenantId, delta, tenant.creditBalance, reason, referenceId ?? null, createdAt)
      .run();
    return { ok: true, balance: tenant.creditBalance };
  }

  async listLedger(tenantId, limit = 20) {
    const { results } = await this.db
      .prepare("SELECT * FROM credit_ledger WHERE tenant_id = ? ORDER BY created_at DESC LIMIT ?")
      .bind(tenantId, limit)
      .all();
    return results.map((row) => ({
      id: row.id,
      tenantId: row.tenant_id,
      delta: row.delta,
      balanceAfter: row.balance_after,
      reason: row.reason,
      referenceId: row.reference_id,
      createdAt: row.created_at,
    }));
  }

  async createDeploymentToken(record) {
    await this.db
      .prepare(
        `INSERT INTO deployment_tokens (id, tenant_id, license_id, profile_id, token_hash, expires_at, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?)`,
      )
      .bind(record.id, record.tenantId, record.licenseId, record.profileId, record.tokenHash, record.expiresAt, record.createdAt)
      .run();
  }

  async findTokenByHash(tokenHash) {
    return tokenFromRow(
      await this.db.prepare("SELECT * FROM deployment_tokens WHERE token_hash = ?").bind(tokenHash).first(),
    );
  }

  /** Consumo de un solo uso con UPDATE condicionado: solo un llamante gana. */
  async consumeToken(tokenHash, usedAtIso) {
    const result = await this.db
      .prepare(
        "UPDATE deployment_tokens SET used_at = ? WHERE token_hash = ? AND used_at IS NULL AND expires_at > ?",
      )
      .bind(usedAtIso, tokenHash, usedAtIso)
      .run();
    return Boolean(result.meta && result.meta.changes > 0);
  }

  async createDeployment(deployment) {
    await this.db
      .prepare(
        `INSERT INTO deployments (id, tenant_id, license_id, profile_id, engine_version_id,
           deployment_token_id, result_token_hash, status, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      )
      .bind(
        deployment.id, deployment.tenantId, deployment.licenseId, deployment.profileId,
        deployment.engineVersionId, deployment.deploymentTokenId,
        deployment.resultTokenHash, deployment.status, deployment.createdAt,
      )
      .run();
  }

  async getDeployment(id) {
    return deploymentFromRow(
      await this.db.prepare("SELECT * FROM deployments WHERE id = ?").bind(id).first(),
    );
  }

  async updateDeployment(id, patch) {
    await this.db
      .prepare(
        `UPDATE deployments SET status = ?, error_code = ?, message = ?,
           duration_seconds = ?, completed_at = ? WHERE id = ?`,
      )
      .bind(patch.status, patch.errorCode ?? null, patch.message ?? null, patch.durationSeconds ?? null, patch.completedAt ?? null, id)
      .run();
    return this.getDeployment(id);
  }

  // --- Comercial USB: dispositivos, entitlements, autorizaciones ---
  // Atomicidad con UPDATE/INSERT condicionados (changes = 0 => no ganó).

  async registerLicenseDevice(licenseId, deviceIdHash, builderVersion, atIso, maxDevices) {
    const existing = await this.findLicenseDevice(licenseId, deviceIdHash);
    if (existing) {
      await this.db
        .prepare(
          "UPDATE license_devices SET last_seen_at = ?, builder_version = COALESCE(?, builder_version) WHERE license_id = ? AND device_id_hash = ?",
        )
        .bind(atIso, builderVersion ?? null, licenseId, deviceIdHash)
        .run();
      return { ok: true, isNew: false, device: existing };
    }
    // Inserción con guarda de límite: solo entra si hay hueco (o si el
    // dispositivo existía revocado, se reactiva con el mismo límite).
    const result = await this.db
      .prepare(
        `INSERT INTO license_devices (license_id, device_id_hash, builder_version, first_seen_at, last_seen_at, revoked_at)
         SELECT ?, ?, ?, ?, ?, NULL
          WHERE ? IS NULL
             OR (SELECT COUNT(*) FROM license_devices WHERE license_id = ? AND revoked_at IS NULL) < ?
         ON CONFLICT (license_id, device_id_hash)
         DO UPDATE SET revoked_at = NULL, last_seen_at = excluded.last_seen_at,
                       builder_version = excluded.builder_version`,
      )
      .bind(
        licenseId, deviceIdHash, builderVersion ?? null, atIso, atIso,
        maxDevices, licenseId, maxDevices,
      )
      .run();
    if (!result.meta || result.meta.changes === 0) {
      return { ok: false, reason: "device_limit_reached" };
    }
    return { ok: true, isNew: true, device: await this.findLicenseDevice(licenseId, deviceIdHash) };
  }

  async findLicenseDevice(licenseId, deviceIdHash) {
    const row = await this.db
      .prepare(
        "SELECT * FROM license_devices WHERE license_id = ? AND device_id_hash = ? AND revoked_at IS NULL",
      )
      .bind(licenseId, deviceIdHash)
      .first();
    if (!row) return null;
    return {
      licenseId: row.license_id,
      deviceIdHash: row.device_id_hash,
      builderVersion: row.builder_version,
      firstSeenAt: row.first_seen_at,
      lastSeenAt: row.last_seen_at,
      revokedAt: row.revoked_at,
    };
  }

  async revokeLicenseDevices(licenseId, atIso) {
    const result = await this.db
      .prepare("UPDATE license_devices SET revoked_at = ? WHERE license_id = ? AND revoked_at IS NULL")
      .bind(atIso, licenseId)
      .run();
    return result.meta?.changes ?? 0;
  }

  async recordEntitlement(record) {
    await this.db
      .prepare(
        `INSERT INTO entitlements (jti, license_id, tenant_id, device_id_hash, scope,
           profile_hash, usb_id_hash, mode, expires_at, revoked_at, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?)`,
      )
      .bind(record.jti, record.licenseId, record.tenantId, record.deviceIdHash,
        record.scope ?? "builder", record.profileHash ?? null,
        record.usbIdHash ?? null, record.mode ?? null,
        record.expiresAt, record.createdAt)
      .run();
  }

  async getEntitlement(jti) {
    const row = await this.db.prepare("SELECT * FROM entitlements WHERE jti = ?").bind(jti).first();
    if (!row) return null;
    return {
      jti: row.jti,
      licenseId: row.license_id,
      tenantId: row.tenant_id,
      deviceIdHash: row.device_id_hash,
      scope: row.scope ?? "builder",
      profileHash: row.profile_hash ?? null,
      usbIdHash: row.usb_id_hash ?? null,
      mode: row.mode ?? null,
      expiresAt: row.expires_at,
      revokedAt: row.revoked_at,
      createdAt: row.created_at,
    };
  }

  async revokeEntitlement(jti, atIso) {
    await this.db
      .prepare("UPDATE entitlements SET revoked_at = ? WHERE jti = ? AND revoked_at IS NULL")
      .bind(atIso, jti)
      .run();
  }

  async revokeEntitlementsForLicense(licenseId, atIso) {
    await this.db
      .prepare("UPDATE entitlements SET revoked_at = ? WHERE license_id = ? AND revoked_at IS NULL")
      .bind(atIso, licenseId)
      .run();
  }

  /** Consume 1 de cuota mensual con guarda atómica; resetea al cambiar de mes. */
  async tryConsumeQuota(licenseId, periodKey) {
    const result = await this.db
      .prepare(
        `UPDATE licenses
            SET deployments_used = CASE WHEN quota_period = ? THEN deployments_used + 1 ELSE 1 END,
                quota_period = ?
          WHERE id = ? AND deployment_quota IS NOT NULL
            AND (quota_period IS NULL OR quota_period <> ? OR deployments_used < deployment_quota)`,
      )
      .bind(periodKey, periodKey, licenseId, periodKey)
      .run();
    if (!result.meta || result.meta.changes === 0) {
      const license = await this.findLicenseById(licenseId);
      return {
        ok: false,
        reason: license?.deploymentQuota == null ? "no_quota" : "quota_exhausted",
        remaining: 0,
      };
    }
    const license = await this.findLicenseById(licenseId);
    return { ok: true, remaining: license.deploymentQuota - license.deploymentsUsed };
  }

  async releaseQuota(licenseId, periodKey) {
    await this.db
      .prepare(
        "UPDATE licenses SET deployments_used = deployments_used - 1 WHERE id = ? AND quota_period = ? AND deployments_used > 0",
      )
      .bind(licenseId, periodKey)
      .run();
  }

  async countDistinctEntitlementProfiles(licenseId) {
    const rows = await this.db
      .prepare(
        `SELECT DISTINCT profile_hash FROM entitlements
          WHERE license_id = ? AND scope = 'usb' AND revoked_at IS NULL
            AND profile_hash IS NOT NULL`,
      )
      .bind(licenseId)
      .all();
    return new Set((rows.results ?? []).map((row) => row.profile_hash));
  }

  async countDistinctProfiles(licenseId) {
    const { results } = await this.db
      .prepare(
        "SELECT DISTINCT profile_hash FROM deployment_authorizations WHERE license_id = ? AND status <> 'revoked'",
      )
      .bind(licenseId)
      .all();
    return new Set(results.map((row) => row.profile_hash));
  }

  /**
   * INSERT ... SELECT con guarda de perfiles distintos: si el perfil es
   * nuevo y ya se alcanzó el límite, no inserta (changes = 0) y el
   * llamante devuelve la cuota/crédito consumido (fail-closed).
   */
  async createDeploymentAuthorization(record, { maxProfiles = null } = {}) {
    const result = await this.db
      .prepare(
        `INSERT INTO deployment_authorizations
           (id, tenant_id, license_id, plan, mode, profile_hash, usb_id_hash, target_serial_hash,
            device_id_hash, jti, nonce, token_hash, status, consumption_source, created_at, expires_at)
         SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?
          WHERE ? IS NULL
             OR EXISTS (SELECT 1 FROM deployment_authorizations
                         WHERE license_id = ? AND profile_hash = ? AND status <> 'revoked')
             OR (SELECT COUNT(DISTINCT profile_hash) FROM deployment_authorizations
                  WHERE license_id = ? AND status <> 'revoked') < ?`,
      )
      .bind(
        record.id, record.tenantId, record.licenseId, record.plan, record.mode,
        record.profileHash, record.usbIdHash, record.targetSerialHash ?? null,
        record.deviceIdHash ?? null, record.jti, record.nonce, record.tokenHash,
        record.status, record.consumptionSource ?? null, record.createdAt, record.expiresAt,
        maxProfiles, record.licenseId, record.profileHash, record.licenseId, maxProfiles,
      )
      .run();
    if (!result.meta || result.meta.changes === 0) {
      return { ok: false, reason: "profile_limit_reached" };
    }
    return { ok: true, authorization: record };
  }

  async getDeploymentAuthorizationByJti(jti) {
    return authorizationFromRow(
      await this.db.prepare("SELECT * FROM deployment_authorizations WHERE jti = ?").bind(jti).first(),
    );
  }

  async getDeploymentAuthorization(id) {
    return authorizationFromRow(
      await this.db.prepare("SELECT * FROM deployment_authorizations WHERE id = ?").bind(id).first(),
    );
  }

  /** Cierre de un solo uso con UPDATE condicionado: solo el primero gana. */
  async completeDeploymentAuthorization(id, patch) {
    const result = await this.db
      .prepare(
        `UPDATE deployment_authorizations
            SET status = ?, result_status = ?, error_code = ?, message = ?,
                duration_seconds = ?, completed_at = ?
          WHERE id = ? AND status IN ('reserved', 'preissued')`,
      )
      .bind(
        patch.status, patch.resultStatus, patch.errorCode ?? null, patch.message ?? null,
        patch.durationSeconds ?? null, patch.completedAt, id,
      )
      .run();
    return Boolean(result.meta && result.meta.changes > 0);
  }

  async revokeDeploymentAuthorization(id, atIso) {
    await this.db
      .prepare(
        "UPDATE deployment_authorizations SET status = 'revoked', completed_at = ? WHERE id = ? AND status IN ('reserved', 'preissued')",
      )
      .bind(atIso, id)
      .run();
  }

  async getIdempotency(scopeKey) {
    const row = await this.db
      .prepare("SELECT * FROM idempotency_keys WHERE scope_key = ?")
      .bind(scopeKey)
      .first();
    if (!row) return null;
    return {
      requestHash: row.request_hash,
      status: row.response_status,
      body: JSON.parse(row.response_body),
      createdAt: row.created_at,
    };
  }

  async saveIdempotency(scopeKey, record) {
    await this.db
      .prepare(
        `INSERT OR IGNORE INTO idempotency_keys (scope_key, request_hash, response_status, response_body, created_at)
         VALUES (?, ?, ?, ?, ?)`,
      )
      .bind(scopeKey, record.requestHash, record.status, JSON.stringify(record.body), record.createdAt)
      .run();
  }

  async audit(event) {
    await this.db
      .prepare(
        "INSERT INTO audit_log (id, tenant_id, actor, action, target_id, detail_json, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
      )
      .bind(
        event.id, event.tenantId ?? null, event.actor, event.action,
        event.targetId ?? null, JSON.stringify(event.detail ?? {}), event.createdAt,
      )
      .run();
  }
}

/**
 * Artefactos en R2: el manifiesto lleva clave/ruta, tamaño y SHA-256.
 * El SHA-256 autoritativo se guarda en D1 al publicar la versión (y puede
 * duplicarse en customMetadata del objeto). No se aloja Windows aquí.
 */
export class R2Artifacts {
  constructor(bucket) {
    this.bucket = bucket;
  }

  async describe(key, fallback) {
    let sizeBytes = fallback?.sizeBytes ?? 0;
    let sha256 = fallback?.sha256 ?? null;
    if (this.bucket && typeof this.bucket.head === "function") {
      const head = await this.bucket.head(key);
      if (head) {
        sizeBytes = head.size ?? sizeBytes;
        sha256 = head.customMetadata?.sha256 ?? sha256;
      }
    }
    return { key, sizeBytes, sha256 };
  }
}
