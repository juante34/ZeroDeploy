-- Seed de EJEMPLO, totalmente ficticio. NO usar en producción.
-- Los hashes son placeholders no utilizables a propósito: las claves reales
-- se crean con POST /v1/admin/bootstrap (devuelve apiKey/licenseKey una vez)
-- o generando el SHA-256 de una clave aleatoria fuera de este repo.
--
-- Uso local opcional tras aplicar schema.sql:
--   wrangler d1 execute zerodeploy-cloudapi --local --file=./seed.example.sql

INSERT OR IGNORE INTO tenants (id, name, status, credit_balance, created_at)
VALUES ('ten_ejemplo_ficticio', 'MSP Ejemplo Ficticio S.L.', 'active', 10, '2026-01-01T00:00:00.000Z');

INSERT OR IGNORE INTO licenses (id, tenant_id, key_hash, status, expires_at, activation_count, created_at,
                                plan, deployment_quota)
VALUES ('lic_ejemplo_ficticio', 'ten_ejemplo_ficticio',
        'REPLACE_WITH_SHA256_OF_A_RANDOM_LICENSE_KEY', 'pending', NULL, 0, '2026-01-01T00:00:00.000Z',
        'pro-msp', NULL);

INSERT OR IGNORE INTO profiles (id, tenant_id, name, config_json, created_at)
VALUES ('prf_ejemplo_ficticio', 'ten_ejemplo_ficticio', 'Perfil ejemplo ficticio',
        '{"apps":["ejemplo"],"joinDomain":false}', '2026-01-01T00:00:00.000Z');

INSERT OR IGNORE INTO engine_versions (id, version, status, artifact_key, artifact_size_bytes, artifact_sha256, created_at)
VALUES ('eng_ejemplo_ficticio', '0.1.0-prototype', 'active',
        'engine/ZeroDeploy.Staging.exe', 0,
        '0000000000000000000000000000000000000000000000000000000000000000',
        '2026-01-01T00:00:00.000Z');
