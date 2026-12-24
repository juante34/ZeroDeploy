// Utilidades criptográficas basadas solo en WebCrypto (Workers y Node >= 18).
// Sin dependencias externas.

const encoder = new TextEncoder();

export function base64UrlEncode(bytes) {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
}

export function base64UrlDecode(text) {
  const padded = text.replaceAll("-", "+").replaceAll("_", "/").padEnd(Math.ceil(text.length / 4) * 4, "=");
  const binary = atob(padded);
  return Uint8Array.from(binary, (ch) => ch.charCodeAt(0));
}

/** Token aleatorio con prefijo, p. ej. zd_live_... Solo se guarda su hash. */
export function randomToken(prefix, byteLength = 32) {
  const bytes = new Uint8Array(byteLength);
  crypto.getRandomValues(bytes);
  return `${prefix}${base64UrlEncode(bytes)}`;
}

export function newId(prefix) {
  return `${prefix}_${crypto.randomUUID().replaceAll("-", "")}`;
}

/** SHA-256 en hexadecimal. Se usa para API keys, licencias y tokens. */
export async function sha256Hex(text) {
  const digest = await crypto.subtle.digest("SHA-256", encoder.encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/**
 * Comparación en tiempo constante para cadenas de igual longitud esperada
 * (hashes hexadecimales). No corta en el primer byte distinto.
 */
export function timingSafeEqual(a, b) {
  const left = encoder.encode(String(a));
  const right = encoder.encode(String(b));
  let diff = left.length ^ right.length;
  const length = Math.max(left.length, right.length);
  for (let i = 0; i < length; i += 1) {
    diff |= (left[i] ?? 0) ^ (right[i] ?? 0);
  }
  return diff === 0;
}

/** JSON canónico: claves ordenadas recursivamente. Es lo que se firma. */
export function canonicalJson(value) {
  if (value === null || typeof value !== "object") return JSON.stringify(value);
  if (Array.isArray(value)) return `[${value.map(canonicalJson).join(",")}]`;
  const keys = Object.keys(value).sort();
  return `{${keys.map((key) => `${JSON.stringify(key)}:${canonicalJson(value[key])}`).join(",")}}`;
}

const ECDSA_PARAMS = { name: "ECDSA", namedCurve: "P-256" };
const SIGN_PARAMS = { name: "ECDSA", hash: "SHA-256" };

export async function generateSigningKeyPair() {
  return crypto.subtle.generateKey(ECDSA_PARAMS, true, ["sign", "verify"]);
}

export async function exportPublicJwk(publicKey) {
  const jwk = await crypto.subtle.exportKey("jwk", publicKey);
  return { kty: jwk.kty, crv: jwk.crv, x: jwk.x, y: jwk.y };
}

/**
 * Carga la clave privada desde el secreto de entorno MANIFEST_SIGNING_KEY_JWK
 * (JWK JSON). Nunca debe ir en el código ni en wrangler.toml.
 */
export async function importSigningKeyPairFromJwk(jwkJson) {
  const jwk = typeof jwkJson === "string" ? JSON.parse(jwkJson) : jwkJson;
  const privateKey = await crypto.subtle.importKey("jwk", jwk, ECDSA_PARAMS, false, ["sign"]);
  const publicJwk = { kty: jwk.kty, crv: jwk.crv, x: jwk.x, y: jwk.y };
  const publicKey = await crypto.subtle.importKey("jwk", publicJwk, ECDSA_PARAMS, true, ["verify"]);
  return { privateKey, publicKey, publicJwk };
}

export async function signManifest(payload, privateKey) {
  const signature = await crypto.subtle.sign(
    SIGN_PARAMS,
    privateKey,
    encoder.encode(canonicalJson(payload)),
  );
  return base64UrlEncode(new Uint8Array(signature));
}

/** Verificación para el motor/cliente y para los tests. */
export async function verifyManifest(payload, signatureBase64Url, publicJwk) {
  const publicKey = await crypto.subtle.importKey("jwk", publicJwk, ECDSA_PARAMS, false, ["verify"]);
  return crypto.subtle.verify(
    SIGN_PARAMS,
    publicKey,
    base64UrlDecode(signatureBase64Url),
    encoder.encode(canonicalJson(payload)),
  );
}

/** Base64 estándar (no URL) para el sobre que verifica el bootstrap PowerShell. */
export function base64Encode(bytes) {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary);
}

export function canonicalJsonBytes(value) {
  return encoder.encode(canonicalJson(value));
}

// --- JWT ES256 (entitlements y tokens de despliegue) ---
// Cabecera: { alg: "ES256", typ: "zd-entitlement" | "zd-deployment", kid }.
// La firma ECDSA P-256 de WebCrypto ya es r||s en crudo, como exige JWS.
// La clave privada vive solo como secreto del servidor; los clientes
// verifican con la clave pública fijada (pin) por kid, nunca con una que
// venga en la respuesta.

export function base64UrlEncodeText(text) {
  return base64UrlEncode(encoder.encode(text));
}

export async function signJwt(payload, privateKey, { kid, typ }) {
  const header = { alg: "ES256", typ, kid };
  const signingInput = `${base64UrlEncodeText(JSON.stringify(header))}.${base64UrlEncodeText(JSON.stringify(payload))}`;
  const signature = await crypto.subtle.sign(SIGN_PARAMS, privateKey, encoder.encode(signingInput));
  return `${signingInput}.${base64UrlEncode(new Uint8Array(signature))}`;
}

export class JwtError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

/**
 * Verifica un JWT ES256 contra el mapa kid -> JWK público (clave vigente +
 * retiradas durante la rotación). Devuelve { header, payload } o lanza
 * JwtError con código estable: jwt_malformed, jwt_unknown_kid,
 * jwt_bad_signature, jwt_wrong_typ, jwt_expired, jwt_not_yet_valid.
 * `ignoreExpiration` solo para /complete: el token autoriza el arranque
 * (exp corta) y el resultado puede llegar después; la ventana extra la
 * limita el registro en BD, no el JWT.
 */
export async function verifyJwt(token, publicJwksByKid, { typ, nowSeconds, ignoreExpiration = false, clockSkewSeconds = 60 }) {
  if (typeof token !== "string") throw new JwtError("jwt_malformed", "Token no válido");
  const parts = token.split(".");
  if (parts.length !== 3) throw new JwtError("jwt_malformed", "Token no válido");
  let header;
  let payload;
  try {
    header = JSON.parse(new TextDecoder().decode(base64UrlDecode(parts[0])));
    payload = JSON.parse(new TextDecoder().decode(base64UrlDecode(parts[1])));
  } catch {
    throw new JwtError("jwt_malformed", "Token no válido");
  }
  if (header.alg !== "ES256" || typeof header.kid !== "string") {
    throw new JwtError("jwt_malformed", "Token no válido");
  }
  if (typ && header.typ !== typ) throw new JwtError("jwt_wrong_typ", "Tipo de token no válido");
  const publicJwk = publicJwksByKid.get(header.kid);
  if (!publicJwk) throw new JwtError("jwt_unknown_kid", "Clave de firma desconocida");
  let signature;
  try {
    signature = base64UrlDecode(parts[2]);
  } catch {
    throw new JwtError("jwt_malformed", "Token no válido");
  }
  const publicKey = await crypto.subtle.importKey("jwk", publicJwk, ECDSA_PARAMS, false, ["verify"]);
  const valid = await crypto.subtle.verify(
    SIGN_PARAMS,
    publicKey,
    signature,
    encoder.encode(`${parts[0]}.${parts[1]}`),
  );
  if (!valid) throw new JwtError("jwt_bad_signature", "Firma no válida");
  if (typeof payload.exp !== "number" || typeof payload.iat !== "number") {
    throw new JwtError("jwt_malformed", "Token no válido");
  }
  if (!ignoreExpiration && nowSeconds > payload.exp + clockSkewSeconds) {
    throw new JwtError("jwt_expired", "Token caducado");
  }
  if (payload.iat > nowSeconds + clockSkewSeconds) {
    throw new JwtError("jwt_not_yet_valid", "Token aún no válido");
  }
  return { header, payload };
}

/** Decodifica sin verificar: solo para tests/diagnóstico, nunca para auth. */
export function decodeJwtUnsafe(token) {
  const [headerPart, payloadPart] = String(token).split(".");
  return {
    header: JSON.parse(new TextDecoder().decode(base64UrlDecode(headerPart))),
    payload: JSON.parse(new TextDecoder().decode(base64UrlDecode(payloadPart))),
  };
}
