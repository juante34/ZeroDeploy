-- ZeroDeploy CloudApi — esquema D1 (SQLite)
-- Aplicar con: wrangler d1 execute zerodeploy-cloudapi --file=./schema.sql
-- (solo cuando Teo apruebe crear recursos en Cloudflare)
--
-- Regla: en BD solo se guardan HASHES SHA-256 de API keys, claves de
-- licencia, tokens de despliegue y tokens de resultado. Nunca en claro.

PRAGMA foreign_keys = ON;

-- Tenants = MSPs clientes de ZeroDeploy.
CREATE TABLE IF NOT EXISTS tenants (
  id             TEXT PRIMARY KEY,
  name           TEXT NOT NULL,
  status         TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'suspended')),
  credit_balance INTEGER NOT NULL DEFAULT 0 CHECK (credit_balance >= 0),
  created_at     TEXT NOT NULL
);

-- Claves API del tenant (hasheadas). Revocables sin borrar historial.
CREATE TABLE IF NOT EXISTS api_keys (
  id         TEXT PRIMARY KEY,
  tenant_id  TEXT NOT NULL REFERENCES tenants(id),
  key_hash   TEXT NOT NULL UNIQUE,
  label      TEXT,
  created_at TEXT NOT NULL,
  revoked_at TEXT
);
CREATE INDEX IF NOT EXISTS idx_api_keys_tenant ON api_keys(tenant_id);

-- Licencias comerciales por tenant.
CREATE TABLE IF NOT EXISTS licenses (
  id               TEXT PRIMARY KEY,
  tenant_id        TEXT NOT NULL REFERENCES tenants(id),
  key_hash         TEXT NOT NULL UNIQUE,
  status           TEXT NOT NULL DEFAULT 'pending'
                   CHECK (status IN ('pending', 'active', 'revoked')),
  expires_at       TEXT,
  activated_at     TEXT,
  activation_count INTEGER NOT NULL DEFAULT 0,
  created_at       TEXT NOT NULL,
  -- Comercial USB/MSP: plan y cuota mensual incluida (NULL = por créditos).
  plan             TEXT NOT NULL DEFAULT 'pro-msp'
                   CHECK (plan IN ('free', 'pro-tech', 'pro-msp')),
  deployment_quota INTEGER CHECK (deployment_quota IS NULL OR deployment_quota >= 0),
  deployments_used INTEGER NOT NULL DEFAULT 0 CHECK (deployments_used >= 0),
  quota_period     TEXT
);
CREATE INDEX IF NOT EXISTS idx_licenses_tenant ON licenses(tenant_id, status);

-- Perfiles de despliegue del MSP. config_json = ajustes (apps, dominio...).
-- El artefacto opcional del perfil vive en R2 (clave + tamaño + SHA-256).
CREATE TABLE IF NOT EXISTS profiles (
  id                    TEXT PRIMARY KEY,
  tenant_id             TEXT NOT NULL REFERENCES tenants(id),
  name                  TEXT NOT NULL,
  config_json           TEXT NOT NULL DEFAULT '{}',
  artifact_key          TEXT,
  artifact_size_bytes   INTEGER,
  artifact_sha256       TEXT,
  created_at            TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_profiles_tenant ON profiles(tenant_id);

-- Versiones del motor de despliegue publicadas en R2.
-- Nunca se aloja una imagen de Windows: solo el motor/perfil propios.
CREATE TABLE IF NOT EXISTS engine_versions (
  id                  TEXT PRIMARY KEY,
  version             TEXT NOT NULL UNIQUE,
  status              TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'retired')),
  artifact_key        TEXT NOT NULL,
  artifact_size_bytes INTEGER NOT NULL,
  artifact_sha256     TEXT NOT NULL,
  created_at          TEXT NOT NULL
);

-- Ledger de créditos: cada movimiento con saldo resultante (auditable).
CREATE TABLE IF NOT EXISTS credit_ledger (
  id            TEXT PRIMARY KEY,
  tenant_id     TEXT NOT NULL REFERENCES tenants(id),
  delta         INTEGER NOT NULL,
  balance_after INTEGER NOT NULL,
  reason        TEXT NOT NULL,
  reference_id  TEXT,
  created_at    TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_ledger_tenant ON credit_ledger(tenant_id, created_at);

-- Tokens de despliegue de un solo uso, con caducidad corta.
CREATE TABLE IF NOT EXISTS deployment_tokens (
  id         TEXT PRIMARY KEY,
  tenant_id  TEXT NOT NULL REFERENCES tenants(id),
  license_id TEXT NOT NULL REFERENCES licenses(id),
  profile_id TEXT NOT NULL REFERENCES profiles(id),
  token_hash TEXT NOT NULL UNIQUE,
  expires_at TEXT NOT NULL,
  used_at    TEXT,
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_tokens_tenant ON deployment_tokens(tenant_id, created_at);

-- Despliegues: se crean al canjear el token y emitir el manifiesto.
CREATE TABLE IF NOT EXISTS deployments (
  id                  TEXT PRIMARY KEY,
  tenant_id           TEXT NOT NULL REFERENCES tenants(id),
  license_id          TEXT REFERENCES licenses(id),
  profile_id          TEXT REFERENCES profiles(id),
  engine_version_id   TEXT REFERENCES engine_versions(id),
  deployment_token_id TEXT REFERENCES deployment_tokens(id),
  result_token_hash   TEXT,
  status              TEXT NOT NULL DEFAULT 'manifest_issued'
                      CHECK (status IN ('manifest_issued', 'success', 'failed')),
  error_code          TEXT,
  message             TEXT,
  duration_seconds    INTEGER,
  created_at          TEXT NOT NULL,
  completed_at        TEXT
);
CREATE INDEX IF NOT EXISTS idx_deployments_tenant ON deployments(tenant_id, created_at);

-- Idempotencia: primera respuesta por (ámbito + clave hasheada).
-- OJO producción: response_body puede contener un token recién creado;
-- aplicar TTL corto (purgar > 24 h) y/o cifrado. Ver checklist del README.
CREATE TABLE IF NOT EXISTS idempotency_keys (
  scope_key       TEXT PRIMARY KEY,
  request_hash    TEXT NOT NULL,
  response_status INTEGER NOT NULL,
  response_body   TEXT NOT NULL,
  created_at      TEXT NOT NULL
);

-- Auditoría de acciones relevantes (sin secretos en detail_json).
CREATE TABLE IF NOT EXISTS audit_log (
  id          TEXT PRIMARY KEY,
  tenant_id   TEXT REFERENCES tenants(id),
  actor       TEXT NOT NULL,
  action      TEXT NOT NULL,
  target_id   TEXT,
  detail_json TEXT NOT NULL DEFAULT '{}',
  created_at  TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_audit_tenant ON audit_log(tenant_id, created_at);

-- Dispositivos Builder vinculados a una licencia (solo hash del id).
CREATE TABLE IF NOT EXISTS license_devices (
  license_id      TEXT NOT NULL REFERENCES licenses(id),
  device_id_hash  TEXT NOT NULL,
  builder_version TEXT,
  first_seen_at   TEXT NOT NULL,
  last_seen_at    TEXT NOT NULL,
  revoked_at      TEXT,
  PRIMARY KEY (license_id, device_id_hash)
);

-- Entitlements JWT emitidos: permite revocar un jti concreto (rotación en
-- refresh, revocación de licencia) antes de su exp de 72 h.
CREATE TABLE IF NOT EXISTS entitlements (
  jti            TEXT PRIMARY KEY,
  license_id     TEXT NOT NULL REFERENCES licenses(id),
  tenant_id      TEXT NOT NULL REFERENCES tenants(id),
  device_id_hash TEXT NOT NULL,
  scope          TEXT NOT NULL DEFAULT 'builder' CHECK (scope IN ('builder', 'usb')),
  profile_hash   TEXT,
  usb_id_hash    TEXT,
  mode           TEXT CHECK (mode IS NULL OR mode IN ('workshop', 'supplier', 'enduser')),
  expires_at     TEXT NOT NULL,
  revoked_at     TEXT,
  created_at     TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_entitlements_license ON entitlements(license_id, created_at);

-- Autorizaciones de despliegue (reserve online y preissue offline): token
-- JWT de un solo uso ligado a licencia/perfil/USB/equipo/modo. Solo se
-- guarda el hash del token y su jti/nonce, nunca el token en claro.
CREATE TABLE IF NOT EXISTS deployment_authorizations (
  id                 TEXT PRIMARY KEY,
  tenant_id          TEXT NOT NULL REFERENCES tenants(id),
  license_id         TEXT NOT NULL REFERENCES licenses(id),
  plan               TEXT NOT NULL,
  mode               TEXT NOT NULL CHECK (mode IN ('workshop', 'supplier', 'enduser')),
  profile_hash       TEXT NOT NULL,
  usb_id_hash        TEXT NOT NULL,
  target_serial_hash TEXT,
  device_id_hash     TEXT,
  jti                TEXT NOT NULL UNIQUE,
  nonce              TEXT NOT NULL,
  token_hash         TEXT NOT NULL UNIQUE,
  status             TEXT NOT NULL DEFAULT 'reserved'
                     CHECK (status IN ('reserved', 'preissued', 'completed', 'revoked')),
  consumption_source TEXT CHECK (consumption_source IN ('quota', 'credit')),
  result_status      TEXT CHECK (result_status IN ('success', 'failed')),
  error_code         TEXT,
  message            TEXT,
  duration_seconds   INTEGER,
  created_at         TEXT NOT NULL,
  expires_at         TEXT NOT NULL,
  completed_at       TEXT
);
CREATE INDEX IF NOT EXISTS idx_authz_license ON deployment_authorizations(license_id, created_at);
CREATE INDEX IF NOT EXISTS idx_authz_profile ON deployment_authorizations(license_id, profile_hash);
