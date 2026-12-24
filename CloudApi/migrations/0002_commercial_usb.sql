-- Migración 0002: comercial USB Free/Pro sobre una BD creada con el
-- schema.sql anterior (prototipo MSP). Para BD nuevas NO hace falta:
-- schema.sql ya incluye estas columnas/tablas. Aplicar una sola vez:
--   wrangler d1 execute zerodeploy-cloudapi --remote --file=./migrations/0002_commercial_usb.sql
-- (solo cuando Teo apruebe crear recursos en Cloudflare)

ALTER TABLE licenses ADD COLUMN plan TEXT NOT NULL DEFAULT 'pro-msp'
  CHECK (plan IN ('free', 'pro-tech', 'pro-msp'));
ALTER TABLE licenses ADD COLUMN deployment_quota INTEGER
  CHECK (deployment_quota IS NULL OR deployment_quota >= 0);
ALTER TABLE licenses ADD COLUMN deployments_used INTEGER NOT NULL DEFAULT 0
  CHECK (deployments_used >= 0);
ALTER TABLE licenses ADD COLUMN quota_period TEXT;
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
  mode               TEXT NOT NULL CHECK (mode IN ('usb', 'rmm')),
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
