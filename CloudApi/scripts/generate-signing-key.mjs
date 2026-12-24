// Genera localmente el par ECDSA P-256 para firmar entitlements, tokens
// de despliegue y manifiestos (ES256).
// Uso: node scripts/generate-signing-key.mjs [kid]
// La clave PRIVADA se guarda solo como secreto de Cloudflare:
//   wrangler secret put SIGNING_KEY_JWK   (pegar el JWK privado)
// y el kid va en wrangler.toml (SIGNING_KEY_ID). La clave PÚBLICA se fija
// (pin) en Builder/motor por kid para verificar firmas; al rotar, la
// pública anterior pasa a SIGNING_RETIRED_PUBLIC_KEYS_JSON.
// No guardes la privada en el repo ni la compartas por chat/email.
const kid = process.argv[2] ?? "zd-signing-1";

const pair = await crypto.subtle.generateKey(
  { name: "ECDSA", namedCurve: "P-256" },
  true,
  ["sign", "verify"],
);
const privateJwk = await crypto.subtle.exportKey("jwk", pair.privateKey);
const publicJwk = await crypto.subtle.exportKey("jwk", pair.publicKey);

console.log(`SIGNING_KEY_JWK (secreto, solo para wrangler secret put) — kid: ${kid}`);
console.log(JSON.stringify(privateJwk));
console.log("\nClave pública (para fijar en el motor):");
console.log(JSON.stringify({ kid, kty: publicJwk.kty, crv: publicJwk.crv, x: publicJwk.x, y: publicJwk.y }));
