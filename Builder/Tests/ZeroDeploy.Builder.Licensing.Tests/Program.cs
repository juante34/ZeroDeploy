using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using ZeroDeploy.Builder.Licensing;

// Tests estáticos/funcionales de licencias: sin red, sin cuentas.
// Salida 0 = todo verde; 1 = algún fallo (se listan).

var failures = new List<string>();
void Check(bool condition, string name)
{
    Console.WriteLine($"{(condition ? "OK  " : "FAIL")} {name}");
    if (!condition) failures.Add(name);
}

var now = DateTimeOffset.UtcNow;
var deviceHash = DeviceIdHash.Compute("{11111111-2222-3333-4444-555555555555}", "S-1-5-21-1");
var otherDeviceHash = DeviceIdHash.Compute("{99999999-8888-7777-6666-555555555555}", "S-1-5-21-1");

using var signingKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
var spki = Convert.ToBase64String(signingKey.ExportSubjectPublicKeyInfo());
const string kid = "test-kid-1";
var verifier = new EntitlementVerifier(
    new Dictionary<string, string> { [kid] = spki });

string MakeJwt(object payload, string typ = "zd-entitlement",
    string alg = "ES256", string tokenKid = kid, ECDsa? key = null)
{
    var header = EntitlementVerifier.Base64UrlEncode(Encoding.UTF8.GetBytes(
        JsonSerializer.Serialize(new { alg, typ, kid = tokenKid })));
    var body = EntitlementVerifier.Base64UrlEncode(Encoding.UTF8.GetBytes(
        JsonSerializer.Serialize(payload)));
    var input = header + "." + body;
    var signature = (key ?? signingKey).SignData(Encoding.ASCII.GetBytes(input),
        HashAlgorithmName.SHA256, DSASignatureFormat.IeeeP1363FixedFieldConcatenation);
    return input + "." + EntitlementVerifier.Base64UrlEncode(signature);
}

object Payload(string plan = "pro-tech", string? binding = null,
    long? iat = null, long? exp = null, string[]? features = null,
    string scope = "builder") => new
{
    scope,
    plan,
    features = features ?? new[] { "usb-workshop", "usb-supplier", "usb-enduser", "white-label", "backup-pro", "oem-drivers", "offline-preissue" },
    modes = new[] { "workshop", "supplier", "enduser" },
    limits = new
    {
        maxProfiles = 5,
        maxInstallationsPerUsb = 50,
        maxPreissueBatch = 10,
        allowedUsbModes = new[] { "workshop", "supplier", "enduser" }
    },
    deviceBinding = binding ?? deviceHash,
    iat = iat ?? now.AddMinutes(-5).ToUnixTimeSeconds(),
    exp = exp ?? now.AddHours(72).AddMinutes(-5).ToUnixTimeSeconds(),
    jti = "test-jti",
    sub = "lic-test"
};

// 1. Entitlement Pro válido
var valid = verifier.Verify(MakeJwt(Payload()), deviceHash, now);
Check(valid.IsValid && valid.Claims is { IsProPlan: true, Plan: "pro-tech" },
    "entitlement pro-tech válido concede Pro");
Check(valid.Claims!.Limits.MaxProfiles == 5 &&
      valid.Claims.Limits.MaxInstallationsPerUsb == 50 &&
      valid.Claims.Limits.MaxPreissueBatch == 10 &&
      valid.Claims.Limits.AllowedUsbModes!.Contains("enduser"),
    "límites parseados (perfiles, instalaciones/USB, preissue, modos)");
Check(valid.Claims.HasFeature("white-label") && !valid.Claims.HasFeature("domain"),
    "features exactas del entitlement");

// 2. Caducado: sin Pro, pero claims para refrescar
var expired = verifier.Verify(MakeJwt(Payload(
    iat: now.AddHours(-80).ToUnixTimeSeconds(),
    exp: now.AddHours(-8).ToUnixTimeSeconds())), deviceHash, now);
Check(!expired.IsValid && expired.IsExpired && expired.Claims != null,
    "caducado no concede Pro (claims solo para refrescar)");

// 3. Otro equipo
Check(!verifier.Verify(MakeJwt(Payload(binding: otherDeviceHash)), deviceHash, now).IsValid,
    "deviceBinding de otro equipo rechazado");

// 4. Firma manipulada / otra clave
var good = MakeJwt(Payload());
var tampered = good[..^4] + (good[^4] == 'A' ? "BBBB" : "AAAA");
Check(!verifier.Verify(tampered, deviceHash, now).IsValid, "firma manipulada rechazada");
using var otherKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
Check(!verifier.Verify(MakeJwt(Payload(), key: otherKey), deviceHash, now).IsValid,
    "firmado con otra clave rechazado");

// 5. typ/alg/kid incorrectos
Check(!verifier.Verify(MakeJwt(Payload(), typ: "JWT"), deviceHash, now).IsValid,
    "typ distinto de zd-entitlement rechazado");
Check(!verifier.Verify(MakeJwt(Payload(), alg: "none"), deviceHash, now).IsValid,
    "alg distinto de ES256 rechazado");
Check(!verifier.Verify(MakeJwt(Payload(), tokenKid: "desconocido"), deviceHash, now).IsValid,
    "kid desconocido rechazado (fail-closed)");

// 6. Placeholder comercial: el verificador de producción no concede Pro
var production = new EntitlementVerifier();
var placeholderResult = production.Verify(
    MakeJwt(Payload(), tokenKid: PinnedEntitlementKeys.PlaceholderKid), deviceHash, now);
Check(!placeholderResult.IsValid && placeholderResult.ErrorCode == "placeholder-key",
    "clave placeholder de producción: fail-closed, sin Pro");

// 7. Plan desconocido / Pro sin features / vigencia > 72 h
Check(!verifier.Verify(MakeJwt(Payload(plan: "pro-ultra")), deviceHash, now).IsValid,
    "plan desconocido rechazado");
Check(!verifier.Verify(MakeJwt(Payload(features: Array.Empty<string>())), deviceHash, now).IsValid,
    "Pro sin features rechazado");
Check(!verifier.Verify(MakeJwt(Payload(
        exp: now.AddDays(30).ToUnixTimeSeconds())), deviceHash, now).IsValid,
    "vigencia superior a 72 h rechazada");

// 8. Free firmado no es Pro; gating por features
var free = verifier.Verify(MakeJwt(Payload(plan: "free",
    features: new[] { "usb-workshop", "winget-catalog", "backup-basic" })), deviceHash, now);
Check(free.IsValid && !free.Claims!.IsProPlan, "entitlement free válido pero no Pro");
Check(LicenseGate.HasFeature(false, null, "backup-basic") &&
      !LicenseGate.HasFeature(false, null, "backup-pro") &&
      !LicenseGate.HasFeature(false, null, "white-label"),
    "gating Free: básico sí, Pro no");
Check(LicenseGate.HasFeature(false, valid.Claims, "backup-basic") &&
      LicenseGate.HasFeature(false, valid.Claims, "usb-enduser") &&
      LicenseGate.HasFeature(false, valid.Claims, "oem-drivers") &&
      !LicenseGate.HasFeature(false, valid.Claims, "domain"),
    "gating Pro por features (backup-pro implica backup-basic)");
Check(LicenseGate.HasFeature(true, null, "usb-enduser"),
    "LAB desbloquea todo (pero marcado LAB, no comercial)");

// 9. deviceIdHash estable y no reversible en claro
Check(DeviceIdHash.Compute("{11111111-2222-3333-4444-555555555555}", "S-1-5-21-1") == deviceHash &&
      deviceHash.Length == 64 && !deviceHash.Contains("1111"),
    "deviceIdHash SHA256 estable, sin valores en claro");
Check(DeviceIdHash.ComputeUsbIdHash("SERIE-123") != DeviceIdHash.ComputeUsbIdHash("SERIE-124"),
    "usbIdHash distingue pendrives sin exponer la serie");

// 10. LAB solo por archivo/variable exactos
Check(!LabMode.IsEnabled(null, false) && !LabMode.IsEnabled("0", false) &&
      !LabMode.IsEnabled("true", false) &&
      LabMode.IsEnabled("1", false) && LabMode.IsEnabled(null, true),
    "LAB solo con ZERODEPLOY_LAB=1 o lab-mode.json");

// 11. API placeholder y extracción de entitlement
Check(LicenseApiClient.IsPlaceholderBase(LicenseApiClient.PlaceholderApiBase) &&
      !LicenseApiClient.IsPlaceholderBase("https://licenses.zerodeploy.com"),
    "base placeholder .example detectada");
Check(LicenseApiClient.ExtractEntitlement("{\"entitlement\":\"a.b.c\"}") == "a.b.c" &&
      LicenseApiClient.ExtractEntitlement("a.b.c") == "a.b.c" &&
      LicenseApiClient.ExtractEntitlement("{\"error\":\"x\"}") == null,
    "extracción de entitlement de la respuesta API");

// 12. v5.2: scope usb no activa Builder; usbIdHash fórmula WinPE
var usbScope = verifier.Verify(MakeJwt(Payload(scope: "usb")), deviceHash, now);
Check(!usbScope.IsValid && usbScope.ErrorCode == "scope",
    "entitlement scope=usb rechazado en el Builder");
var expectedUsbHash = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(
    "zerodeploy-usb-id-v1:serial:SERIE 123"))).ToLowerInvariant();
Check(DeviceIdHash.ComputeUsbIdHash("  serie   123 ") == expectedUsbHash,
    "usbIdHash = SHA256(zerodeploy-usb-id-v1:serial:NORMALIZADA) como WinPE");
Check(DeviceIdHash.ComputeUsbIdHash("") == string.Empty &&
      DeviceIdHash.ComputeUsbIdHash("To Be Filled By O.E.M.") == string.Empty,
    "usbIdHash vacío sin serie/placeholder (bloquea USB Pro comercial)");

// 13. v5.2: binding del entitlement USB y extracción de preissue
var profileHash = new string('a', 64);
var usbHash = new string('c', 64);
string UsbJwt(string mode = "supplier", string plan = "pro-tech") => MakeJwt(new
{
    scope = "usb",
    plan,
    features = new[] { "usb-supplier", "offline-preissue" },
    modes = new[] { mode },
    limits = new { offlineGrace = (object?)null },
    deviceBinding = new { profileHash, usbIdHash = usbHash, mode },
    iat = now.AddMinutes(-1).ToUnixTimeSeconds(),
    exp = now.AddHours(72).ToUnixTimeSeconds(),
    jti = "ent-usb-test",
    sub = "lic-test"
});
var usbCheck = UsbEntitlementCheck.ValidateBinding(
    UsbJwt(), profileHash, usbHash, "supplier", "pro-tech");
Check(usbCheck.Jti == "ent-usb-test" && usbCheck.ExpiresAtUtc > now,
    "entitlement USB ligado a perfil/pendrive/modo/plan aceptado");
foreach (var (jwt, mode, plan, name) in new[]
{
    (UsbJwt(mode: "enduser"), "supplier", "pro-tech", "modo distinto"),
    (UsbJwt(plan: "pro-msp"), "supplier", "pro-tech", "plan distinto"),
    (MakeJwt(Payload()), "supplier", "pro-tech", "entitlement Builder como USB"),
})
{
    var rejected = false;
    try { UsbEntitlementCheck.ValidateBinding(jwt, profileHash, usbHash, mode, plan); }
    catch (InvalidOperationException) { rejected = true; }
    Check(rejected, $"entitlement USB rechazado: {name}");
}
var preissued = LicenseApiClient.ExtractPreissuedTokens(
    "{\"tokens\":[{\"deploymentId\":\"dep_1\",\"deploymentToken\":\"x.y.z\",\"expiresAt\":\"2026-01-04T00:00:00Z\"}]}");
Check(preissued.Count == 1 && preissued[0].Token == "x.y.z" &&
      LicenseApiClient.ExtractPreissuedTokens("{}").Count == 0,
    "extracción de tokens preemitidos de la respuesta API");

Console.WriteLine(failures.Count == 0
    ? "\nTODOS LOS TESTS OK"
    : $"\n{failures.Count} FALLO(S): {string.Join("; ", failures)}");
return failures.Count == 0 ? 0 : 1;
