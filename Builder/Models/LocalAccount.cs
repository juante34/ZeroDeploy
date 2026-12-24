using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Serialization;

namespace ZeroDeploy.Builder.Models;

/// <summary>
/// Cuenta local que WinPE creará en el equipo desplegado.
///
/// SEGURIDAD (contrato completo en Builder/README-LOCAL-ACCOUNT.md):
/// - Este modelo es lo único que viaja en el perfil del Builder, en el
///   autoguardado y en la exportación: usuario, modo y cambio
///   obligatorio. NO tiene ningún campo para la contraseña, ni en claro
///   ni cifrada, a propósito.
/// - "technician" (solo taller): la clave la define el técnico
///   y se guarda en este equipo cifrada con DPAPI CurrentUser en un
///   almacén separado (LocalAccountSecretStore), nunca en JSON.
/// - "temporary": clave aleatoria generada en el Builder,
///   mostrada una vez para copiarla/guardarla y confirmada
///   explícitamente antes de crear el USB. No se guarda en ningún sitio
///   del Builder: vive en memoria hasta crear el USB y luego se borra.
/// - Proveedor y usuario final fuerzan SIEMPRE temporary +
///   mustChangePassword, aunque el perfil deseara otra cosa: un USB que
///   sale del taller nunca lleva una clave reutilizable del técnico.
/// - Al USB solo viaja "passwordProtected" dentro del objeto firmado
///   localAccount de usb-profile.json (ver UsbLocalAccountProtector),
///   nunca la clave en claro y nunca una clave conocida/por defecto.
/// </summary>
public class LocalAccountConfig
{
    public const string TechnicianDefinedMode = "technician";
    public const string GeneratedTemporaryMode = "temporary";

    public const string DefaultUsername = "usuario";

    [JsonPropertyName("username")]
    public string Username { get; set; } = DefaultUsername;

    /// <summary>technician | temporary (contrato WinPE; ver README).</summary>
    [JsonPropertyName("passwordMode")]
    public string PasswordMode { get; set; } = TechnicianDefinedMode;

    [JsonPropertyName("mustChangePassword")]
    public bool MustChangePassword { get; set; }

    public LocalAccountConfig Clone() => new()
    {
        Username = Username,
        PasswordMode = PasswordMode,
        MustChangePassword = MustChangePassword
    };

    public static string NormalizePasswordMode(string? mode) =>
        mode?.Trim().ToLowerInvariant() switch
        {
            // Contrato WinPE. "generated" en WinPE significa generada
            // allí por despliegue; en el Builder la generada que se
            // confirma antes de crear el USB es "temporary".
            GeneratedTemporaryMode or "generated-temporary" or "temp" or "generated"
                => GeneratedTemporaryMode,
            _ => TechnicianDefinedMode
        };

    public static bool IsSupplierOrEndUser(string? usbMode) =>
        usbMode?.Trim().ToLowerInvariant() is "supplier" or "enduser";

    /// <summary>
    /// Versión que realmente viaja firmada en el USB para ese modo.
    /// Proveedor/usuario final: temporal generada y cambio obligatorio
    /// en el primer inicio de sesión, sin excepción.
    /// </summary>
    public LocalAccountConfig ToEffective(string? usbMode)
    {
        var effective = Clone();
        effective.Username = (Username ?? string.Empty).Trim();
        effective.PasswordMode = NormalizePasswordMode(PasswordMode);
        if (IsSupplierOrEndUser(usbMode))
            effective.PasswordMode = GeneratedTemporaryMode;
        // Temporal = cambio obligatorio siempre, también en taller:
        // es lo que WinPE fuerza al leer passwordMode "temporary".
        if (effective.PasswordMode == GeneratedTemporaryMode)
            effective.MustChangePassword = true;
        return effective;
    }

    /// <summary>Errores de configuración (sin mirar la contraseña).</summary>
    public List<string> Validate(string? usbMode)
    {
        var errors = new List<string>();
        var effective = ToEffective(usbMode);
        if (!IsValidUsername(effective.Username, out var usernameError))
            errors.Add(usernameError);
        return errors;
    }

    // Nombres reservados por Windows o que no deben reutilizarse como
    // cuenta de despliegue (comparación sin distinguir mayúsculas).
    private static readonly HashSet<string> ReservedUsernames = new(StringComparer.OrdinalIgnoreCase)
    {
        "administrator", "administrador", "guest", "invitado",
        "defaultaccount", "wdagutilityaccount", "system", "localsystem",
        "networkservice", "localservice", "everyone", "users",
        "administrators", "administradores", "none", "default"
    };

    /// <summary>
    /// Nombre de cuenta local (contrato WinPE): 1-20 caracteres
    /// [A-Za-z0-9._-], sin terminar en punto y no reservado.
    /// </summary>
    public static bool IsValidUsername(string? username, out string error)
    {
        var value = (username ?? string.Empty).Trim();
        error = string.Empty;
        if (value.Length == 0)
        {
            error = "La cuenta local necesita un nombre de usuario (paso 1, «Cuenta local del equipo»).";
            return false;
        }
        if (value.Length > 20)
        {
            error = "El nombre de la cuenta local no puede superar 20 caracteres (límite de Windows).";
            return false;
        }
        if (value.EndsWith('.') || value.All(c => c is '.' or ' '))
        {
            error = "El nombre de la cuenta local no puede terminar en punto ni ser solo puntos/espacios.";
            return false;
        }
        // Contrato WinPE: solo [A-Za-z0-9._-], sin espacios ni acentos,
        // porque el nombre se inyecta en unattend/ACL sin ambigüedad.
        if (value.Any(c => !(char.IsAsciiLetterOrDigit(c) || c is '.' or '_' or '-')))
        {
            error = "El nombre de la cuenta local solo puede llevar letras sin acentos, dígitos, punto, guion y guion bajo (sin espacios), por ejemplo «usuario».";
            return false;
        }
        if (ReservedUsernames.Contains(value))
        {
            error = $"«{value}» es un nombre reservado por Windows y no puede usarse como cuenta local de despliegue. Elige otro, por ejemplo «{DefaultUsername}».";
            return false;
        }
        return true;
    }

    // Claves conocidas/por defecto que nunca deben viajar en un USB.
    private static readonly string[] KnownPasswords =
    {
        "password", "contrasena", "contraseña", "admin", "administrador",
        "changeme", "cambiame", "cámbiame", "zerodeploy", "welcome",
        "bienvenido", "letmein", "qwerty", "123456", "temporal", "temp123",
        "change_me", "change-me", "12345678"
    };

    /// <summary>
    /// Política de la clave definida por el técnico (y de la generada,
    /// que la cumple por construcción): 12-64 caracteres, al menos 3 de
    /// 4 clases (mayúsculas, minúsculas, dígitos, símbolos), sin el
    /// nombre de usuario y sin claves conocidas/por defecto.
    /// </summary>
    public static List<string> ValidatePassword(string? password, string? username)
    {
        var errors = new List<string>();
        var value = password ?? string.Empty;
        if (value.Length == 0)
        {
            errors.Add("Falta la clave de la cuenta local. Escríbela en el paso 1 o genera una temporal.");
            return errors;
        }
        if (value.Length < 12)
            errors.Add("La clave de la cuenta local debe tener al menos 12 caracteres.");
        if (value.Length > 64)
            errors.Add("La clave de la cuenta local no puede superar 64 caracteres.");
        var classes = 0;
        if (value.Any(char.IsUpper)) classes++;
        if (value.Any(char.IsLower)) classes++;
        if (value.Any(char.IsDigit)) classes++;
        if (value.Any(c => !char.IsLetterOrDigit(c))) classes++;
        if (classes < 3)
            errors.Add("La clave de la cuenta local debe mezclar al menos 3 de: mayúsculas, minúsculas, dígitos y símbolos.");
        var user = (username ?? string.Empty).Trim();
        if (user.Length >= 3 && value.Contains(user, StringComparison.OrdinalIgnoreCase))
            errors.Add("La clave de la cuenta local no puede contener el nombre de usuario.");
        var lower = value.ToLowerInvariant();
        if (KnownPasswords.Any(known => lower.Contains(known, StringComparison.Ordinal)))
            errors.Add("Esa clave es conocida o demasiado previsible. Usa una clave única para ZeroDeploy, que no reutilices en dominio ni en otros servicios.");
        return errors;
    }

    // Alfabeto sin caracteres ambiguos al teclear (0/O, 1/l/I): la clave
    // temporal se teclea a mano en el primer inicio de sesión.
    private const string GeneratedAlphabet =
        "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789";

    /// <summary>
    /// Clave temporal aleatoria (CSPRNG): 5 grupos de 4 separados por
    /// guiones, p. ej. "K7mP-9xQa-...". Cumple ValidatePassword.
    /// </summary>
    public static string GenerateTemporaryPassword()
    {
        while (true)
        {
            var chars = new char[20];
            for (var i = 0; i < chars.Length; i++)
                chars[i] = GeneratedAlphabet[RandomNumberGenerator.GetInt32(GeneratedAlphabet.Length)];
            var grouped = string.Join("-", Enumerable.Range(0, 5)
                .Select(g => new string(chars, g * 4, 4)));
            if (ValidatePassword(grouped, DefaultUsername).Count == 0)
                return grouped;
        }
    }

    /// <summary>Etiqueta corta sin secretos para resúmenes y perfiles.</summary>
    public string SummaryLabel(string? usbMode)
    {
        var effective = ToEffective(usbMode);
        var mode = effective.PasswordMode == GeneratedTemporaryMode
            ? "clave temporal generada"
            : "clave definida por el técnico (DPAPI en este equipo)";
        return $"cuenta local «{effective.Username}» con {mode}" +
               (effective.MustChangePassword
                   ? ", cambio obligatorio en el primer inicio de sesión"
                   : ", sin cambio obligatorio");
    }
}

/// <summary>
/// Protección de la clave para que viaje en usb-profile.json sin ir en
/// claro a simple vista, en el formato canónico que WinPE ya consume:
/// "unattend-base64:" + base64 de UTF16LE(clave + "Password"), el mismo
/// ofuscado que usa Windows en unattend con PlainText=false.
///
/// LIMITACIÓN OFFLINE (documentada, no maquillada): esto NO es cifrado.
/// WinPE tiene que poder recuperar la clave sin red y sin que nadie
/// teclee un secreto, así que quien posea el USB puede recuperarla
/// igual que WinPE; un cifrado AES/RSA/DPAPI exigiría meter la clave
/// de descifrado en boot.wim, extraíble igualmente. La protección real
/// es: (1) no viaja en claro en perfil/manifiesto/logs/capturas,
/// (2) la firma localAccountSignature + el manifiesto firmado impiden
/// sustituirla por una conocida editando el pendrive, y (3) en
/// proveedor/usuario es temporal de un solo USB con cambio obligatorio
/// en el primer inicio, así que muere al entregar el equipo. La clave
/// de taller debe ser única de ZeroDeploy (nunca de dominio ni
/// personal) y rotarse si se pierde un USB.
/// </summary>
public static class UsbLocalAccountProtector
{
    public const string FormatPrefix = "unattend-base64:";

    /// <summary>
    /// Canónico firmado de localAccount (contrato WinPE, mismo patrón
    /// que backup/entitlement): campos base64url unidos por puntos,
    /// firmado como ASCII(canónicoV2 + "." + canónicoLocalAccount).
    /// Incluye el campo password en claro siempre vacío: el Builder
    /// nunca emite la clave en claro.
    /// </summary>
    public static string CanonicalLocalAccount(
        string username, string passwordMode, string passwordProtected, bool mustChangePassword)
    {
        var fields = new[]
        {
            "zerodeploy-usb-local-account-v1", username, passwordMode,
            passwordProtected, string.Empty,
            mustChangePassword ? "true" : "false"
        };
        return string.Join(".", fields.Select(f => Base64Url(Encoding.UTF8.GetBytes(f ?? string.Empty))));
    }

    public static string Protect(string password) =>
        FormatPrefix + Convert.ToBase64String(
            Encoding.Unicode.GetBytes((password ?? string.Empty) + "Password"));

    /// <summary>
    /// Inverso de Protect. El Builder no lo necesita en producción;
    /// existe para tests y como especificación ejecutable de lo que
    /// WinPE hace tras verificar las firmas.
    /// </summary>
    public static string Unprotect(string passwordProtected)
    {
        var text = (passwordProtected ?? string.Empty).Trim();
        if (!text.StartsWith(FormatPrefix, StringComparison.OrdinalIgnoreCase))
            throw new CryptographicException(
                "passwordProtected no tiene el formato unattend-base64 esperado.");
        byte[] bytes;
        try { bytes = Convert.FromBase64String(text[FormatPrefix.Length..].Trim()); }
        catch (FormatException ex)
        {
            throw new CryptographicException("passwordProtected no es base64 válido.", ex);
        }
        var decoded = Encoding.Unicode.GetString(bytes);
        CryptographicOperations.ZeroMemory(bytes);
        if (!decoded.EndsWith("Password", StringComparison.Ordinal))
            throw new CryptographicException(
                "passwordProtected no tiene el formato unattend-base64 esperado.");
        return decoded[..^"Password".Length];
    }

    private static string Base64Url(byte[] bytes) =>
        Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
}
