using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace ZeroDeploy.Builder.Licensing;

/// <summary>
/// Entitlement comercial Builder (scope=builder; el de USB, scope=usb,
/// lo verifica WinPE y nunca activa el Builder): JWT ES256 (ECDSA P-256 + SHA-256) emitido por la
/// API de licencias (POST /v1/licenses/activate y /refresh). Contrato:
///   header  { alg: "ES256", typ: "zd-entitlement", kid: "..." }
///   payload { plan: "free"|"pro-tech"|"pro-msp", features: [...],
///             limits: {...}, deviceBinding: "&lt;deviceIdHash&gt;" (o
///             { deviceIdHash: "..." }), iat, exp (72 h), jti?, sub? }
///
/// Verificación SIN librerías externas y fail-closed: cualquier duda
/// (kid desconocido, clave placeholder, firma mala, typ/alg distinto,
/// caducado, deviceBinding de otro equipo, plan desconocido, Pro sin
/// features) => no hay Pro. La clave de licencia nunca se guarda; solo
/// se conserva este entitlement firmado (protegido con DPAPI).
/// </summary>
public sealed class EntitlementLimits
{
    public int? MaxProfiles { get; init; }
    public int? MaxInstallationsPerUsb { get; init; }
    public int? MaxPreissueBatch { get; init; }
    public IReadOnlyList<string>? AllowedUsbModes { get; init; }

    /// <summary>JSON crudo de "limits" tal como vino firmado (para el USB).</summary>
    public string RawJson { get; init; } = "{}";
}

public sealed class EntitlementClaims
{
    public required string Plan { get; init; }
    public required IReadOnlyList<string> Features { get; init; }
    public required EntitlementLimits Limits { get; init; }
    public required string DeviceBindingHash { get; init; }
    public required DateTimeOffset ExpiresAtUtc { get; init; }
    public DateTimeOffset? IssuedAtUtc { get; init; }
    public string? JwtId { get; init; }
    public string? Subject { get; init; }
    public required string Kid { get; init; }

    public bool IsProPlan => Plan is "pro-tech" or "pro-msp";
    public bool HasFeature(string feature) =>
        Features.Contains(feature, StringComparer.OrdinalIgnoreCase);
}

public sealed class EntitlementVerification
{
    public bool IsValid { get; private init; }
    /// <summary>Claims solo si la firma verificó (aunque esté caducado).</summary>
    public EntitlementClaims? Claims { get; private init; }
    public string ErrorCode { get; private init; } = string.Empty;
    public string ErrorMessage { get; private init; } = string.Empty;
    public bool IsExpired => ErrorCode == "expired";

    internal static EntitlementVerification Ok(EntitlementClaims claims) =>
        new() { IsValid = true, Claims = claims };

    internal static EntitlementVerification Fail(string code, string message,
        EntitlementClaims? claims = null) =>
        new() { IsValid = false, ErrorCode = code, ErrorMessage = message, Claims = claims };
}

/// <summary>
/// Claves públicas ECDSA P-256 fijadas (pinned) por kid, en base64 de
/// SubjectPublicKeyInfo (SPKI).
///
/// ⚠️ ANTES DEL DESPLIEGUE COMERCIAL: sustituir el placeholder por la
/// clave pública real del servidor de licencias y su kid real. Mientras
/// siga el placeholder, la verificación comercial falla cerrada
/// (fail-closed): ningún entitlement activa Pro. Nunca pongas aquí una
/// clave privada; la privada vive solo en el servidor.
/// Para rotar: añade la clave nueva con su kid, despliega el Builder y
/// retira la antigua cuando los entitlements viejos hayan caducado (72 h).
/// </summary>
public static class PinnedEntitlementKeys
{
    public const string PlaceholderKid = "zd-entitlement-PLACEHOLDER";
    public const string PlaceholderSpkiBase64 =
        "PLACEHOLDER-REPLACE-WITH-REAL-P256-SPKI-BASE64-BEFORE-DEPLOYMENT";

    public static readonly IReadOnlyDictionary<string, string> ByKid =
        new Dictionary<string, string>(StringComparer.Ordinal)
        {
            [PlaceholderKid] = PlaceholderSpkiBase64
            // Ejemplo de entrada real (sustituir kid y valor):
            // ["zd-entitlement-2026-01"] = "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE..."
        };

    public static bool IsPlaceholder(string? spkiBase64) =>
        string.IsNullOrWhiteSpace(spkiBase64) ||
        spkiBase64.Contains("PLACEHOLDER", StringComparison.OrdinalIgnoreCase);
}

public sealed class EntitlementVerifier
{
    public const string ExpectedTyp = "zd-entitlement";
    public const string ExpectedAlg = "ES256";

    /// <summary>El contrato emite entitlements de 72 h; más vigencia = sospechoso.</summary>
    public static readonly TimeSpan MaxLifetime = TimeSpan.FromHours(72);
    private static readonly TimeSpan ClockSkew = TimeSpan.FromMinutes(5);

    private readonly IReadOnlyDictionary<string, string> _keysByKid;

    /// <summary>Verificador comercial: solo claves fijadas en el binario.</summary>
    public EntitlementVerifier() : this(PinnedEntitlementKeys.ByKid) { }

    /// <summary>
    /// Costura solo para tests (mismo ensamblado/fuentes enlazadas). No hay
    /// ninguna vía de configuración en producción para inyectar claves:
    /// eso convertiría la verificación en autoactivable.
    /// </summary>
    internal EntitlementVerifier(IReadOnlyDictionary<string, string> keysByKid) =>
        _keysByKid = keysByKid;

    public EntitlementVerification Verify(string? jwt, string expectedDeviceIdHash,
        DateTimeOffset? nowUtc = null)
    {
        var now = nowUtc ?? DateTimeOffset.UtcNow;
        if (string.IsNullOrWhiteSpace(jwt))
            return EntitlementVerification.Fail("empty", "No hay entitlement guardado.");
        if (string.IsNullOrWhiteSpace(expectedDeviceIdHash))
            return EntitlementVerification.Fail("device", "No se pudo identificar este equipo.");

        var parts = jwt.Trim().Split('.');
        if (parts.Length != 3)
            return EntitlementVerification.Fail("malformed", "El entitlement no tiene formato JWT.");

        JsonDocument headerDoc, payloadDoc;
        byte[] signature;
        try
        {
            headerDoc = JsonDocument.Parse(Base64UrlDecode(parts[0]));
            payloadDoc = JsonDocument.Parse(Base64UrlDecode(parts[1]));
            signature = Base64UrlDecode(parts[2]);
        }
        catch
        {
            return EntitlementVerification.Fail("malformed", "El entitlement no se pudo decodificar.");
        }

        using (headerDoc)
        using (payloadDoc)
        {
            var header = headerDoc.RootElement;
            var alg = GetString(header, "alg");
            var typ = GetString(header, "typ");
            var kid = GetString(header, "kid");
            if (!string.Equals(alg, ExpectedAlg, StringComparison.Ordinal))
                return EntitlementVerification.Fail("alg", "Algoritmo de firma no admitido (se exige ES256).");
            if (!string.Equals(typ, ExpectedTyp, StringComparison.OrdinalIgnoreCase))
                return EntitlementVerification.Fail("typ", "Tipo de token no admitido (se exige zd-entitlement).");
            if (string.IsNullOrWhiteSpace(kid) ||
                !_keysByKid.TryGetValue(kid, out var spkiBase64))
                return EntitlementVerification.Fail("kid",
                    "El entitlement está firmado con una clave no reconocida por esta versión del Builder.");
            if (PinnedEntitlementKeys.IsPlaceholder(spkiBase64))
                return EntitlementVerification.Fail("placeholder-key",
                    "Esta compilación aún no lleva la clave pública comercial fijada " +
                    "(placeholder sin sustituir): Pro queda desactivado por seguridad.");

            // Firma primero: ningún claim se cree antes de verificarla.
            if (!VerifySignature(spkiBase64, parts[0] + "." + parts[1], signature))
                return EntitlementVerification.Fail("signature",
                    "La firma del entitlement no es válida.");

            var payload = payloadDoc.RootElement;
            var plan = GetString(payload, "plan")?.Trim().ToLowerInvariant();
            if (plan is not ("free" or "pro-tech" or "pro-msp"))
                return EntitlementVerification.Fail("plan", "Plan del entitlement no reconocido.");

            var scope = GetString(payload, "scope")?.Trim().ToLowerInvariant();
            if (scope != null && scope != "builder")
                return EntitlementVerification.Fail("scope",
                    "Este entitlement es de USB (scope=usb), no del Builder: no activa Pro en este equipo.");

            var features = GetStringArray(payload, "features");
            if (plan != "free" && features.Count == 0)
                return EntitlementVerification.Fail("features",
                    "El entitlement Pro no trae ninguna función (features).");

            var deviceBinding = GetDeviceBinding(payload);
            if (string.IsNullOrWhiteSpace(deviceBinding))
                return EntitlementVerification.Fail("device-binding",
                    "El entitlement no trae vinculación a este equipo (deviceBinding).");
            if (!FixedTimeEqualsHex(deviceBinding, expectedDeviceIdHash))
                return EntitlementVerification.Fail("device-binding",
                    "El entitlement está vinculado a otro equipo o usuario. Activa la licencia en este equipo.");

            if (!TryGetUnixTime(payload, "exp", out var expiresAt))
                return EntitlementVerification.Fail("exp", "El entitlement no trae caducidad (exp).");
            DateTimeOffset? issuedAt = TryGetUnixTime(payload, "iat", out var iat) ? iat : null;
            if (issuedAt.HasValue)
            {
                if (issuedAt.Value > now + ClockSkew)
                    return EntitlementVerification.Fail("iat",
                        "El entitlement tiene fecha de emisión futura; revisa el reloj del equipo.");
                if (expiresAt - issuedAt.Value > MaxLifetime + ClockSkew)
                    return EntitlementVerification.Fail("lifetime",
                        "El entitlement supera la vigencia máxima de 72 horas del contrato.");
            }
            if (TryGetUnixTime(payload, "nbf", out var notBefore) && notBefore > now + ClockSkew)
                return EntitlementVerification.Fail("nbf", "El entitlement aún no es válido.");

            var claims = new EntitlementClaims
            {
                Plan = plan,
                Features = features,
                Limits = ParseLimits(payload),
                DeviceBindingHash = deviceBinding.Trim().ToLowerInvariant(),
                ExpiresAtUtc = expiresAt,
                IssuedAtUtc = issuedAt,
                JwtId = GetString(payload, "jti"),
                Subject = GetString(payload, "sub") ?? GetString(payload, "licenseId"),
                Kid = kid
            };

            if (expiresAt <= now - ClockSkew)
                return EntitlementVerification.Fail("expired",
                    $"El entitlement caducó el {expiresAt.ToLocalTime():dd/MM/yyyy HH:mm}. " +
                    "Pulsa «Refrescar» (con conexión) o vuelve a activar la licencia.",
                    claims);

            return EntitlementVerification.Ok(claims);
        }
    }

    private static bool VerifySignature(string spkiBase64, string signingInput, byte[] signature)
    {
        try
        {
            using var ecdsa = ECDsa.Create();
            ecdsa.ImportSubjectPublicKeyInfo(Convert.FromBase64String(spkiBase64), out var read);
            if (read == 0 || ecdsa.KeySize != 256) return false; // solo P-256
            return ecdsa.VerifyData(Encoding.ASCII.GetBytes(signingInput), signature,
                HashAlgorithmName.SHA256,
                DSASignatureFormat.IeeeP1363FixedFieldConcatenation);
        }
        catch
        {
            return false; // clave ilegible o firma mal formada: fail-closed
        }
    }

    private static EntitlementLimits ParseLimits(JsonElement payload)
    {
        if (!payload.TryGetProperty("limits", out var limits) ||
            limits.ValueKind != JsonValueKind.Object)
            return new EntitlementLimits();

        int? GetInt(params string[] names)
        {
            foreach (var name in names)
            {
                if (limits.TryGetProperty(name, out var value) &&
                    value.ValueKind == JsonValueKind.Number &&
                    value.TryGetInt32(out var n) && n >= 0)
                    return n;
            }
            return null;
        }

        List<string>? modes = null;
        foreach (var name in new[] { "allowedUsbModes", "usbModes", "modes" })
        {
            var list = GetStringArray(limits, name);
            if (list.Count > 0) { modes = list; break; }
        }

        if (modes == null)
        {
            var topModes = GetStringArray(payload, "modes");
            if (topModes.Count > 0) modes = topModes;
        }

        return new EntitlementLimits
        {
            MaxProfiles = GetInt("maxProfiles", "profiles"),
            MaxInstallationsPerUsb = GetInt("maxInstallationsPerUsb",
                "maxDeploymentsPerUsb", "maxInstallations", "maxDeployments"),
            MaxPreissueBatch = GetInt("maxPreissueBatch"),
            AllowedUsbModes = modes,
            RawJson = limits.GetRawText()
        };
    }

    private static string? GetDeviceBinding(JsonElement payload)
    {
        if (!payload.TryGetProperty("deviceBinding", out var binding)) return null;
        if (binding.ValueKind == JsonValueKind.String) return binding.GetString();
        if (binding.ValueKind == JsonValueKind.Object)
            return GetString(binding, "deviceIdHash") ?? GetString(binding, "hash");
        return null;
    }

    private static string? GetString(JsonElement obj, string name) =>
        obj.ValueKind == JsonValueKind.Object &&
        obj.TryGetProperty(name, out var value) &&
        value.ValueKind == JsonValueKind.String
            ? value.GetString()
            : null;

    private static List<string> GetStringArray(JsonElement obj, string name)
    {
        var result = new List<string>();
        if (obj.ValueKind == JsonValueKind.Object &&
            obj.TryGetProperty(name, out var value) &&
            value.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in value.EnumerateArray())
            {
                if (item.ValueKind == JsonValueKind.String &&
                    !string.IsNullOrWhiteSpace(item.GetString()))
                    result.Add(item.GetString()!.Trim().ToLowerInvariant());
            }
        }
        return result;
    }

    private static bool TryGetUnixTime(JsonElement obj, string name, out DateTimeOffset value)
    {
        value = default;
        if (obj.ValueKind != JsonValueKind.Object ||
            !obj.TryGetProperty(name, out var raw) ||
            raw.ValueKind != JsonValueKind.Number ||
            !raw.TryGetInt64(out var seconds))
            return false;
        try { value = DateTimeOffset.FromUnixTimeSeconds(seconds); return true; }
        catch { return false; }
    }

    private static bool FixedTimeEqualsHex(string a, string b)
    {
        var left = Encoding.ASCII.GetBytes(a.Trim().ToLowerInvariant());
        var right = Encoding.ASCII.GetBytes(b.Trim().ToLowerInvariant());
        return left.Length == right.Length &&
               CryptographicOperations.FixedTimeEquals(left, right);
    }

    internal static byte[] Base64UrlDecode(string value)
    {
        var text = value.Replace('-', '+').Replace('_', '/');
        switch (text.Length % 4)
        {
            case 2: text += "=="; break;
            case 3: text += "="; break;
            case 0: break;
            default: throw new FormatException("base64url inválido");
        }
        return Convert.FromBase64String(text);
    }

    internal static string Base64UrlEncode(byte[] bytes) =>
        Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
}

/// <summary>
/// Gating por features. Free tiene su conjunto fijo; Pro solo lo que el
/// entitlement firmado incluya (con implicaciones mínimas: backup-pro
/// incluye backup-basic, cualquier modo USB incluye usb-workshop).
/// El laboratorio (LAB) desbloquea todo, pero nunca se confunde con Pro
/// comercial: ver <see cref="LabMode"/>.
/// </summary>
public static class LicenseGate
{
    public static readonly IReadOnlyList<string> FreeFeatures =
        new[] { "usb-workshop", "winget-catalog", "backup-basic" };

    public static bool HasFeature(bool isLab, EntitlementClaims? claims, string feature)
    {
        if (isLab) return true;
        if (claims is { IsProPlan: true })
        {
            if (claims.HasFeature(feature)) return true;
            if (feature == "backup-basic" && claims.HasFeature("backup-pro")) return true;
            if (feature == "usb-workshop" &&
                (claims.HasFeature("usb-supplier") || claims.HasFeature("usb-enduser")))
                return true;
            if (feature == "winget-catalog" && claims.HasFeature("custom-apps"))
                return true;
            return false;
        }
        return FreeFeatures.Contains(feature, StringComparer.OrdinalIgnoreCase);
    }
}

/// <summary>
/// Comprobación de forma/binding del entitlement USB (scope=usb) que la
/// API emite para el pendrive, antes de escribir entitlement.jwt. NO
/// verifica la firma ES256 (eso lo hace WinPE con la clave fijada en
/// boot.wim, y la API viaja por https): solo evita guardar un token que
/// no corresponde a este perfil/pendrive/modo/plan o ya caducado.
/// </summary>
public static class UsbEntitlementCheck
{
    public sealed record Result(string Jti, DateTimeOffset ExpiresAtUtc);

    public static Result ValidateBinding(string? jwt, string profileHash,
        string usbIdHash, string mode, string plan)
    {
        var parts = (jwt ?? string.Empty).Trim().Split('.');
        if (parts.Length != 3)
            throw new InvalidOperationException(
                "La API devolvió un entitlement USB mal formado; no se crea el USB Pro.");
        JsonDocument headerDoc, payloadDoc;
        try
        {
            headerDoc = JsonDocument.Parse(EntitlementVerifier.Base64UrlDecode(parts[0]));
            payloadDoc = JsonDocument.Parse(EntitlementVerifier.Base64UrlDecode(parts[1]));
        }
        catch
        {
            throw new InvalidOperationException(
                "La API devolvió un entitlement USB ilegible; no se crea el USB Pro.");
        }
        using (headerDoc)
        using (payloadDoc)
        {
            var header = headerDoc.RootElement;
            var payload = payloadDoc.RootElement;
            string? Get(JsonElement obj, string name) =>
                obj.ValueKind == JsonValueKind.Object &&
                obj.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String
                    ? v.GetString() : null;
            if (Get(header, "alg") != "ES256" ||
                !string.Equals(Get(header, "typ"), "zd-entitlement", StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException(
                    "El entitlement USB no es ES256/zd-entitlement; no se crea el USB Pro.");
            if (!string.Equals(Get(payload, "scope"), "usb", StringComparison.OrdinalIgnoreCase) ||
                !string.Equals(Get(payload, "plan"), plan, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException(
                    "El entitlement USB no declara scope=usb y tu plan; no se crea el USB Pro.");
            if (!payload.TryGetProperty("deviceBinding", out var binding) ||
                binding.ValueKind != JsonValueKind.Object ||
                !string.Equals(Get(binding, "profileHash"), profileHash, StringComparison.OrdinalIgnoreCase) ||
                !string.Equals(Get(binding, "usbIdHash"), usbIdHash, StringComparison.OrdinalIgnoreCase) ||
                !string.Equals(Get(binding, "mode"), mode, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException(
                    "El entitlement USB no está ligado a este perfil/pendrive/modo; no se crea el USB Pro.");
            var jti = Get(payload, "jti");
            if (string.IsNullOrWhiteSpace(jti) ||
                !payload.TryGetProperty("exp", out var expRaw) ||
                !expRaw.TryGetInt64(out var expSeconds))
                throw new InvalidOperationException(
                    "El entitlement USB no trae jti/caducidad; no se crea el USB Pro.");
            var expires = DateTimeOffset.FromUnixTimeSeconds(expSeconds);
            if (expires <= DateTimeOffset.UtcNow)
                throw new InvalidOperationException(
                    "El entitlement USB ya caducó; revisa el reloj y vuelve a intentarlo.");
            return new Result(jti, expires);
        }
    }
}
