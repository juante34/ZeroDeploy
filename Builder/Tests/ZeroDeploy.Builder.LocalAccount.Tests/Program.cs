using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using ZeroDeploy.Builder.Models;

var failures = new List<string>();
void Check(bool condition, string name)
{
    Console.WriteLine($"{(condition ? "OK  " : "FAIL")} {name}");
    if (!condition) failures.Add(name);
}

// 1. Modos efectivos: proveedor/usuario fuerzan temporal + cambio
//    obligatorio aunque el perfil desee clave del técnico.
{
    var desired = new LocalAccountConfig
    {
        Username = "usuario",
        PasswordMode = LocalAccountConfig.TechnicianDefinedMode,
        MustChangePassword = false
    };
    foreach (var usbMode in new[] { "supplier", "enduser" })
    {
        var effective = desired.ToEffective(usbMode);
        Check(effective.PasswordMode == "temporary" && effective.MustChangePassword,
            $"{usbMode} fuerza temporary + mustChangePassword");
    }
    var workshop = desired.ToEffective("workshop");
    Check(workshop.PasswordMode == "technician" && !workshop.MustChangePassword,
        "taller conserva technician sin cambio obligatorio");

    // Temporal elegida en taller también fuerza el cambio (WinPE).
    var temporary = new LocalAccountConfig
    {
        PasswordMode = LocalAccountConfig.GeneratedTemporaryMode,
        MustChangePassword = false
    }.ToEffective("workshop");
    Check(temporary.PasswordMode == "temporary" && temporary.MustChangePassword,
        "temporary en taller fuerza mustChangePassword");

    Check(LocalAccountConfig.NormalizePasswordMode("generated-temporary") == "temporary" &&
          LocalAccountConfig.NormalizePasswordMode("lo-que-sea") == "technician",
        "normalización de modos con alias tolerado");
}

// 2. Usuario: contrato WinPE [A-Za-z0-9._-], 1-20, no reservado.
{
    Check(LocalAccountConfig.IsValidUsername("usuario", out _), "usuario válido");
    Check(LocalAccountConfig.IsValidUsername("tec.nico-1_2", out _), "usuario con ._- válido");
    foreach (var bad in new[]
             {
                 "", "con espacio", "acentuadoá", "Administrator", "SYSTEM",
                 "termina.", new string('a', 21), "con/barra", "con@arroba"
             })
        Check(!LocalAccountConfig.IsValidUsername(bad, out _),
            $"usuario rechazado: '{bad}'");
}

// 3. Política de clave definida: longitud, clases, usuario, conocidas.
{
    Check(LocalAccountConfig.ValidatePassword("Clave-Unica-2026!", "usuario").Count == 0,
        "clave definida válida");
    Check(LocalAccountConfig.ValidatePassword("Corta1!", "usuario").Count > 0,
        "clave corta rechazada");
    Check(LocalAccountConfig.ValidatePassword("solominusculaslarga", "usuario").Count > 0,
        "clave de una sola clase rechazada");
    Check(LocalAccountConfig.ValidatePassword("Usuario-Clave-2026!", "usuario").Count > 0,
        "clave con el usuario rechazada");
    Check(LocalAccountConfig.ValidatePassword("Password-2026!x", "usuario").Count > 0,
        "clave conocida rechazada");
    Check(LocalAccountConfig.ValidatePassword("CHANGE_ME-2026!x", "usuario").Count > 0,
        "marcador CHANGE_ME rechazado");
    Check(LocalAccountConfig.ValidatePassword("", "usuario").Count > 0,
        "clave vacía rechazada (sin clave por defecto)");
}

// 4. Temporal generada: formato, política y aleatoriedad.
{
    var generated = Enumerable.Range(0, 50)
        .Select(_ => LocalAccountConfig.GenerateTemporaryPassword()).ToList();
    Check(generated.All(p => p.Length == 24 && p.Count(c => c == '-') == 4),
        "temporal de 5 grupos de 4");
    Check(generated.All(p =>
            LocalAccountConfig.ValidatePassword(p, "usuario").Count == 0),
        "temporal cumple la política");
    Check(generated.Distinct().Count() == generated.Count,
        "temporales distintas entre generaciones");
    Check(generated.All(p => !p.Any(c => c is '0' or 'O' or '1' or 'l' or 'I')),
        "temporal sin caracteres ambiguos");
}

// 5. passwordProtected: formato canónico unattend-base64 de WinPE.
{
    var password = string.Concat("Clave", "-Unica-", "2026", "!");
    var protectedValue = UsbLocalAccountProtector.Protect(password);
    Check(protectedValue.StartsWith("unattend-base64:", StringComparison.Ordinal),
        "passwordProtected lleva el prefijo unattend-base64");
    Check(!protectedValue.Contains(password, StringComparison.Ordinal),
        "passwordProtected no contiene la clave en claro");
    var expected = "unattend-base64:" + Convert.ToBase64String(
        Encoding.Unicode.GetBytes(password + "Password"));
    Check(protectedValue == expected,
        "passwordProtected es base64 de UTF16LE(clave+Password)");
    Check(UsbLocalAccountProtector.Unprotect(protectedValue) == password,
        "Unprotect recupera la clave (especificación WinPE)");
    foreach (var bad in new[] { "", "en-claro", "aes:AAAA", "unattend-base64:!!!",
                 "unattend-base64:" + Convert.ToBase64String(Encoding.Unicode.GetBytes("sin-sufijo")) })
    {
        var rejected = false;
        try { UsbLocalAccountProtector.Unprotect(bad); }
        catch (CryptographicException) { rejected = true; }
        Check(rejected, $"passwordProtected rechazado: '{bad}'");
    }
}

// 6. Canónico firmado: campos exactos del contrato WinPE, incluido el
//    campo password siempre vacío y mustChange como true/false.
{
    static string B64Url(string value) =>
        Convert.ToBase64String(Encoding.UTF8.GetBytes(value))
            .TrimEnd('=').Replace('+', '-').Replace('/', '_');
    var protectedValue = UsbLocalAccountProtector.Protect("Temporal-2026!x");
    var canonical = UsbLocalAccountProtector.CanonicalLocalAccount(
        "usuario", "temporary", protectedValue, mustChangePassword: true);
    var expected = string.Join(".", new[]
    {
        B64Url("zerodeploy-usb-local-account-v1"), B64Url("usuario"),
        B64Url("temporary"), B64Url(protectedValue), B64Url(""), B64Url("true")
    });
    Check(canonical == expected, "canónico localAccount exacto (contrato WinPE)");
    Check(UsbLocalAccountProtector.CanonicalLocalAccount(
              "usuario", "temporary", protectedValue, mustChangePassword: false) != canonical,
        "canónico cambia con mustChangePassword");
    Check(UsbLocalAccountProtector.CanonicalLocalAccount(
              "usuario", "technician", protectedValue, mustChangePassword: true) != canonical,
        "canónico cambia con passwordMode");
}

// 7. Perfil/autoguardado/exportación: el JSON de la cuenta local no
//    tiene ningún campo de clave, y el perfil v4 lo incluye sin secreto.
{
    var config = new LocalAccountConfig
    {
        Username = "usuario",
        PasswordMode = "temporary",
        MustChangePassword = true
    };
    var json = JsonSerializer.Serialize(config);
    using var doc = JsonDocument.Parse(json);
    var names = doc.RootElement.EnumerateObject().Select(p => p.Name).ToList();
    Check(names.SequenceEqual(new[] { "username", "passwordMode", "mustChangePassword" }),
        "JSON de cuenta local solo lleva username/passwordMode/mustChangePassword");

    var profile = new BuilderProfile { LocalAccount = config };
    Check(profile.SchemaVersion == 4, "perfil en esquema v4");
    var profileJson = JsonSerializer.Serialize(profile);
    Check(!profileJson.Contains("passwordProtected", StringComparison.Ordinal) &&
          !profileJson.Contains("\"password\"", StringComparison.Ordinal),
        "JSON de perfil sin passwordProtected ni password");
    var roundTrip = JsonSerializer.Deserialize<BuilderProfile>(profileJson);
    Check(roundTrip?.LocalAccount.Username == "usuario" &&
          roundTrip.LocalAccount.PasswordMode == "temporary" &&
          roundTrip.LocalAccount.MustChangePassword,
        "perfil v4 conserva la cuenta local sin secreto");

    // Perfil antiguo sin localAccount: valores por defecto seguros.
    var legacy = JsonSerializer.Deserialize<BuilderProfile>(
        """{"schemaVersion":3,"name":"Viejo"}""");
    Check(legacy?.LocalAccount.Username == "usuario" &&
          legacy.LocalAccount.PasswordMode == "technician",
        "perfil v3 sin localAccount usa valores por defecto");
}

Console.WriteLine(failures.Count == 0 ? "TODO OK" : $"{failures.Count} FALLOS");
return failures.Count == 0 ? 0 : 1;
