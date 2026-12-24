using System.IO;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;

namespace ZeroDeploy.Builder.Licensing;

/// <summary>
/// Cliente de la API de licencias. Contrato:
///   POST /v1/licenses/activate { licenseKey, deviceIdHash, builderVersion }
///   POST /v1/licenses/refresh  Authorization: Bearer &lt;entitlement&gt;
///                              { deviceIdHash }
/// Ambos devuelven un entitlement JWT ES256 (typ zd-entitlement, 72 h),
/// como { "entitlement": "..." } (se aceptan también token /
/// entitlementToken / jwt o el JWT en texto plano).
///
/// Base configurable: variable ZERODEPLOY_LICENSE_API_BASE o archivo
/// "license-api.json" junto al ejecutable { "apiBaseUrl": "https://..." }.
/// Por defecto es un PLACEHOLDER NO ACTIVO (https://api.zerodeploy.example):
/// con él no se hace ninguna petición y la activación se rechaza con un
/// mensaje claro. Solo se admite https (http solo en localhost, desarrollo).
/// La clave de licencia se envía una vez en la activación y no se guarda
/// ni se registra en logs.
/// </summary>
public sealed class LicenseApiClient
{
    public const string PlaceholderApiBase = "https://api.zerodeploy.example";
    public const string ApiBaseEnvVar = "ZERODEPLOY_LICENSE_API_BASE";
    public const string ApiConfigFileName = "license-api.json";

    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(30) };

    public string ApiBaseUrl { get; }
    public bool IsPlaceholder { get; }

    public LicenseApiClient() : this(ResolveApiBase()) { }

    internal LicenseApiClient(string apiBaseUrl)
    {
        ApiBaseUrl = (apiBaseUrl ?? string.Empty).Trim().TrimEnd('/');
        IsPlaceholder = IsPlaceholderBase(ApiBaseUrl);
    }

    public static string ResolveApiBase()
    {
        var fromEnv = Environment.GetEnvironmentVariable(ApiBaseEnvVar);
        if (!string.IsNullOrWhiteSpace(fromEnv)) return fromEnv.Trim();
        try
        {
            var configPath = Path.Combine(AppContext.BaseDirectory, ApiConfigFileName);
            if (File.Exists(configPath))
            {
                using var doc = JsonDocument.Parse(File.ReadAllText(configPath));
                if (doc.RootElement.TryGetProperty("apiBaseUrl", out var value) &&
                    value.ValueKind == JsonValueKind.String &&
                    !string.IsNullOrWhiteSpace(value.GetString()))
                    return value.GetString()!.Trim();
            }
        }
        catch { /* config ilegible: placeholder, fail-closed */ }
        return PlaceholderApiBase;
    }

    internal static bool IsPlaceholderBase(string? apiBase) =>
        string.IsNullOrWhiteSpace(apiBase) ||
        apiBase.Contains(".example", StringComparison.OrdinalIgnoreCase) ||
        apiBase.Contains("placeholder", StringComparison.OrdinalIgnoreCase);

    public async Task<string> ActivateAsync(string licenseKey, string deviceIdHash,
        string builderVersion, CancellationToken ct = default) =>
        ExtractEntitlement(await PostRawAsync("/v1/licenses/activate",
            new { licenseKey = licenseKey.Trim(), deviceIdHash, builderVersion },
            bearerToken: null, idempotencyKey: null, ct))
        ?? throw NoEntitlement();

    public async Task<string> RefreshAsync(string entitlementJwt, string deviceIdHash,
        CancellationToken ct = default) =>
        ExtractEntitlement(await PostRawAsync("/v1/licenses/refresh",
            new { deviceIdHash }, bearerToken: entitlementJwt,
            idempotencyKey: null, ct))
        ?? throw NoEntitlement();

    /// <summary>
    /// Entitlement USB (scope=usb) para este perfil/pendrive/modo. Solo
    /// con entitlement Builder vigente; la API valida plan/features/topes.
    /// </summary>
    public async Task<string> UsbEntitlementAsync(string builderEntitlementJwt,
        string profileHash, string usbIdHash, string mode,
        IReadOnlyList<string> features, int? maxInstallations,
        CancellationToken ct = default) =>
        ExtractEntitlement(await PostRawAsync("/v1/licenses/usb-entitlement",
            new { profileHash, usbIdHash, mode, features, maxInstallations },
            bearerToken: builderEntitlementJwt, idempotencyKey: null, ct))
        ?? throw NoEntitlement();

    public sealed record PreissuedToken(string DeploymentId, string Token, string? ExpiresAt);

    /// <summary>
    /// Tokens offline preemitidos (supplier/enduser, exp &lt;= 72 h). Cada
    /// llamada usa una Idempotency-Key nueva: reintentar la creación del
    /// USB consume de nuevo solo si la anterior no llegó a emitirse.
    /// </summary>
    public async Task<IReadOnlyList<PreissuedToken>> PreissueAsync(
        string builderEntitlementJwt, int count, string profileHash,
        string usbIdHash, string mode, int expiresInHours,
        string usbEntitlementJti, CancellationToken ct = default)
    {
        var text = await PostRawAsync("/v1/deployments/preissue",
            new
            {
                count, profileHash, usbIdHash, mode, expiresInHours,
                usbEntitlementJti
            },
            bearerToken: builderEntitlementJwt,
            idempotencyKey: "zd-builder-" + Guid.NewGuid().ToString("N"), ct);
        var tokens = ExtractPreissuedTokens(text);
        if (tokens.Count != count)
            throw new InvalidOperationException(
                $"La API devolvió {tokens.Count} token(s) offline y se pidieron {count}; " +
                "no se crea el USB Pro. Vuelve a intentarlo con conexión.");
        return tokens;
    }

    internal static List<PreissuedToken> ExtractPreissuedTokens(string responseText)
    {
        var tokens = new List<PreissuedToken>();
        try
        {
            using var doc = JsonDocument.Parse(responseText);
            if (doc.RootElement.TryGetProperty("tokens", out var list) &&
                list.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in list.EnumerateArray())
                {
                    string? Get(string name) =>
                        item.ValueKind == JsonValueKind.Object &&
                        item.TryGetProperty(name, out var v) &&
                        v.ValueKind == JsonValueKind.String ? v.GetString() : null;
                    var token = Get("deploymentToken") ?? Get("token");
                    if (!string.IsNullOrWhiteSpace(token))
                        tokens.Add(new PreissuedToken(
                            Get("deploymentId") ?? string.Empty, token.Trim(),
                            Get("expiresAt")));
                }
            }
        }
        catch { /* respuesta no JSON: sin tokens, el llamante bloquea */ }
        return tokens;
    }

    private static InvalidOperationException NoEntitlement() => new(
        "La API de licencias respondió sin entitlement. " +
        "No se ha activado/creado nada; inténtalo de nuevo más tarde.");

    private async Task<string> PostRawAsync(string path, object body,
        string? bearerToken, string? idempotencyKey, CancellationToken ct)
    {
        if (IsPlaceholder)
            throw new InvalidOperationException(
                "La API de licencias aún no está desplegada: la dirección configurada " +
                $"({PlaceholderApiBase}) es un placeholder no activo. " +
                "Cuando exista el servicio, configura ZERODEPLOY_LICENSE_API_BASE o " +
                "license-api.json junto al ejecutable. No se ha enviado nada.");

        if (!Uri.TryCreate(ApiBaseUrl, UriKind.Absolute, out var baseUri) ||
            !(baseUri.Scheme == Uri.UriSchemeHttps ||
              (baseUri.Scheme == Uri.UriSchemeHttp && baseUri.IsLoopback)))
            throw new InvalidOperationException(
                "La dirección de la API de licencias no es válida: debe ser https " +
                "(http solo se admite en localhost para desarrollo).");

        using var request = new HttpRequestMessage(HttpMethod.Post,
            new Uri(baseUri, path));
        request.Content = new StringContent(
            JsonSerializer.Serialize(body), Encoding.UTF8, "application/json");
        request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        if (!string.IsNullOrWhiteSpace(bearerToken))
            request.Headers.Authorization =
                new AuthenticationHeaderValue("Bearer", bearerToken.Trim());
        if (!string.IsNullOrWhiteSpace(idempotencyKey))
            request.Headers.Add("Idempotency-Key", idempotencyKey);

        HttpResponseMessage response;
        try
        {
            response = await Http.SendAsync(request, ct);
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException)
        {
            throw new InvalidOperationException(
                "No se pudo contactar con la API de licencias. Comprueba la conexión " +
                "a Internet y vuelve a intentarlo. Tu plan actual no ha cambiado.");
        }

        using (response)
        {
            var text = await response.Content.ReadAsStringAsync(ct);
            if (!response.IsSuccessStatusCode)
                throw new InvalidOperationException(
                    $"La API de licencias rechazó la operación ({(int)response.StatusCode})" +
                    ServerMessageSuffix(text) +
                    " No se ha creado el USB Pro ni se ha tocado el pendrive.");
            return text;
        }
    }

    internal static string? ExtractEntitlement(string responseText)
    {
        var text = (responseText ?? string.Empty).Trim();
        if (text.Split('.').Length == 3 && !text.StartsWith("{")) return text;
        try
        {
            using var doc = JsonDocument.Parse(text);
            foreach (var name in new[] { "entitlement", "entitlementToken", "token", "jwt" })
            {
                if (doc.RootElement.TryGetProperty(name, out var value) &&
                    value.ValueKind == JsonValueKind.String &&
                    !string.IsNullOrWhiteSpace(value.GetString()))
                    return value.GetString()!.Trim();
            }
        }
        catch { /* respuesta no JSON: sin entitlement */ }
        return null;
    }

    private static string ServerMessageSuffix(string responseText)
    {
        try
        {
            using var doc = JsonDocument.Parse(responseText);
            // Forma API: { "error": { "code": "...", "message": "..." } }
            if (doc.RootElement.TryGetProperty("error", out var error) &&
                error.ValueKind == JsonValueKind.Object &&
                error.TryGetProperty("message", out var nested) &&
                nested.ValueKind == JsonValueKind.String &&
                !string.IsNullOrWhiteSpace(nested.GetString()))
            {
                var message = nested.GetString()!.Trim();
                if (message.Length > 200) message = message[..200] + "…";
                return $": {message}.";
            }
            foreach (var name in new[] { "message", "error" })
            {
                if (doc.RootElement.TryGetProperty(name, out var value) &&
                    value.ValueKind == JsonValueKind.String &&
                    !string.IsNullOrWhiteSpace(value.GetString()))
                {
                    var message = value.GetString()!.Trim();
                    if (message.Length > 200) message = message[..200] + "…";
                    return $": {message}.";
                }
            }
        }
        catch { /* sin mensaje del servidor */ }
        return ".";
    }
}
