// Entrada de Cloudflare Workers.
// Bindings esperados (ver wrangler.toml): DB (D1) y ARTIFACTS (R2).
// Secretos esperados (wrangler secret put): ADMIN_TOKEN,
// MANIFEST_SIGNING_KEY_JWK. Nunca valores reales en el repo.

import { createApp } from "./app.js";
import { D1Store, R2Artifacts } from "./store-d1.js";
import { MemoryArtifacts, MemoryStore } from "./store-memory.js";

// Fallback solo para desarrollo local sin bindings: no persiste entre
// reinicios y NO debe usarse en producción.
let fallbackApp = null;

export default {
  async fetch(request, env = {}) {
    if (env.DB) {
      const app = createApp({
        store: new D1Store(env.DB),
        artifacts: new R2Artifacts(env.ARTIFACTS ?? null),
        env,
      });
      return app.fetch(request);
    }
    if (!fallbackApp) {
      fallbackApp = createApp({
        store: new MemoryStore(),
        artifacts: new MemoryArtifacts(),
        env,
      });
    }
    return fallbackApp.fetch(request);
  },
};
