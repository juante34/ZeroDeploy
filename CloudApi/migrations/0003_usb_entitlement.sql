-- Migración 0003 (v5.2): entitlement USB (scope=usb) + modos unificados
-- workshop/supplier/enduser. Para BD nuevas NO hace falta: schema.sql ya
-- incluye estas columnas/checks. Aplicar una sola vez sobre una BD con
-- 0002 (solo cuando Teo apruebe crear recursos en Cloudflare):
--   wrangler d1 execute zerodeploy-cloudapi --remote --file=./migrations/0003_usb_entitlement.sql

ALTER TABLE entitlements ADD COLUMN scope TEXT NOT NULL DEFAULT 'builder'
  CHECK (scope IN ('builder', 'usb'));
ALTER TABLE entitlements ADD COLUMN profile_hash TEXT;
ALTER TABLE entitlements ADD COLUMN usb_id_hash TEXT;
ALTER TABLE entitlements ADD COLUMN mode TEXT
  CHECK (mode IS NULL OR mode IN ('workshop', 'supplier', 'enduser'));

-- deployment_authorizations.mode tenía CHECK ('usb','rmm'): SQLite no
-- permite alterar un CHECK, se reconstruye la tabla conservando datos.
-- Las filas históricas usb/rmm se mapean a workshop (no deben existir en
-- producción: el servicio aún no está desplegado).
CREATE TABLE deployment_authorizations_new (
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
INSERT INTO deployment_authorizations_new
  SELECT id, tenant_id, license_id, plan,
         CASE WHEN mode IN ('workshop', 'supplier', 'enduser') THEN mode ELSE 'workshop' END,
         profile_hash, usb_id_hash, target_serial_hash, device_id_hash, jti,
         nonce, token_hash, status, consumption_source, result_status,
         error_code, message, duration_seconds, created_at, expires_at,
         completed_at
    FROM deployment_authorizations;
DROP TABLE deployment_authorizations;
ALTER TABLE deployment_authorizations_new RENAME TO deployment_authorizations;
CREATE INDEX IF NOT EXISTS idx_authz_license ON deployment_authorizations(license_id, created_at);
CREATE INDEX IF NOT EXISTS idx_authz_profile ON deployment_authorizations(license_id, profile_hash);
