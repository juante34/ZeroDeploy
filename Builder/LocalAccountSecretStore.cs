using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace ZeroDeploy.Builder;

/// <summary>
/// Claves locales definidas por el técnico, guardadas SOLO en este
/// equipo y cifradas con DPAPI (ámbito CurrentUser: solo este usuario
/// de Windows en este equipo puede descifrarlas) en
/// %LocalAppData%\ZeroDeploy\Builder\local-account-secrets.dpapi.
///
/// Nunca van en el perfil JSON, ni en el autoguardado, ni en la
/// exportación, ni en apps.json, ni en la carpeta de trabajo: el
/// archivo entero (mapa perfil -&gt; clave) se cifra como un solo blob.
/// La clave de cada entrada es el profileId del perfil local (o
/// "last-session" para la configuración suelta autoguardada); al
/// exportar/importar un perfil la clave NO viaja y hay que
/// reintroducirla, y al eliminar el perfil se borra su entrada.
///
/// Limitación DPAPI: protege en reposo frente a otros usuarios/equipos
/// y frente a copiar el archivo, pero cualquier proceso que corra como
/// este mismo usuario de Windows puede descifrarlo. P/Invoke a crypt32
/// para no añadir paquetes externos (mismo patrón que EntitlementStore,
/// con entropía distinta para que los blobs no sean intercambiables).
/// </summary>
public static class LocalAccountSecretStore
{
    private static readonly byte[] Entropy =
        Encoding.UTF8.GetBytes("zerodeploy-builder-local-account-v1");

    public static string StorePath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "ZeroDeploy", "Builder", "local-account-secrets.dpapi");

    /// <summary>Clave guardada para ese perfil local, o null si no hay.</summary>
    public static string? Load(string profileKey)
    {
        var all = LoadAll();
        return all.TryGetValue(NormalizeKey(profileKey), out var password) &&
               !string.IsNullOrEmpty(password)
            ? password
            : null;
    }

    public static void Save(string profileKey, string password)
    {
        if (string.IsNullOrEmpty(password))
            throw new InvalidOperationException("No se guarda una clave local vacía.");
        var all = LoadAll();
        all[NormalizeKey(profileKey)] = password;
        SaveAll(all);
    }

    public static void Delete(string profileKey)
    {
        try
        {
            var all = LoadAll();
            if (all.Remove(NormalizeKey(profileKey)))
                SaveAll(all);
        }
        catch { /* olvidar es best-effort; el estado en memoria ya cayó */ }
    }

    /// <summary>Al duplicar un perfil local, su clave sigue disponible en la copia.</summary>
    public static void Copy(string sourceProfileKey, string destinationProfileKey)
    {
        var password = Load(sourceProfileKey);
        if (!string.IsNullOrEmpty(password))
            Save(destinationProfileKey, password);
    }

    private static string NormalizeKey(string? profileKey)
    {
        var key = (profileKey ?? string.Empty).Trim();
        if (key.Length == 0) key = "last-session";
        // Solo identificadores simples; cualquier otra cosa se reduce a
        // su hash para no usar claves arbitrarias como nombre interno.
        return key.All(c => char.IsLetterOrDigit(c) || c is '-' or '_')
            ? key
            : Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(key)))
                .ToLowerInvariant();
    }

    private static Dictionary<string, string> LoadAll()
    {
        try
        {
            if (!File.Exists(StorePath)) return new Dictionary<string, string>();
            var plain = Unprotect(File.ReadAllBytes(StorePath));
            try
            {
                return JsonSerializer.Deserialize<Dictionary<string, string>>(plain)
                       ?? new Dictionary<string, string>();
            }
            finally { CryptographicOperations.ZeroMemory(plain); }
        }
        catch
        {
            // DPAPI ilegible (otro usuario/equipo o archivo corrupto):
            // fail-closed, como si no hubiera claves guardadas. Habrá
            // que reintroducir la clave; nunca se inventa una.
            return new Dictionary<string, string>();
        }
    }

    private static void SaveAll(Dictionary<string, string> all)
    {
        var plain = JsonSerializer.SerializeToUtf8Bytes(all);
        try
        {
            var protectedBytes = Protect(plain);
            Directory.CreateDirectory(Path.GetDirectoryName(StorePath)!);
            // Escritura atómica sencilla: temporal + reemplazo.
            var temp = StorePath + ".tmp";
            File.WriteAllBytes(temp, protectedBytes);
            File.Move(temp, StorePath, overwrite: true);
        }
        finally { CryptographicOperations.ZeroMemory(plain); }
    }

    // --- DPAPI (crypt32) CurrentUser: sin CRYPTPROTECT_LOCAL_MACHINE ---

    [StructLayout(LayoutKind.Sequential)]
    private struct DataBlob
    {
        public int cbData;
        public IntPtr pbData;
    }

    [DllImport("crypt32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool CryptProtectData(
        ref DataBlob pDataIn, string? szDataDescr, ref DataBlob pOptionalEntropy,
        IntPtr pvReserved, IntPtr pPromptStruct, int dwFlags, out DataBlob pDataOut);

    [DllImport("crypt32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool CryptUnprotectData(
        ref DataBlob pDataIn, IntPtr ppszDataDescr, ref DataBlob pOptionalEntropy,
        IntPtr pvReserved, IntPtr pPromptStruct, int dwFlags, out DataBlob pDataOut);

    [DllImport("kernel32.dll")]
    private static extern IntPtr LocalFree(IntPtr hMem);

    private const int CryptProtectUiForbidden = 0x1;

    private static byte[] Protect(byte[] plain) =>
        Crypt(plain, encrypt: true);

    private static byte[] Unprotect(byte[] protectedBytes) =>
        Crypt(protectedBytes, encrypt: false);

    private static byte[] Crypt(byte[] input, bool encrypt)
    {
        var inBlob = ToBlob(input);
        var entropyBlob = ToBlob(Entropy);
        try
        {
            DataBlob outBlob;
            bool ok = encrypt
                ? CryptProtectData(ref inBlob, "ZeroDeploy local account",
                    ref entropyBlob, IntPtr.Zero, IntPtr.Zero,
                    CryptProtectUiForbidden, out outBlob)
                : CryptUnprotectData(ref inBlob, IntPtr.Zero,
                    ref entropyBlob, IntPtr.Zero, IntPtr.Zero,
                    CryptProtectUiForbidden, out outBlob);
            if (!ok)
                throw new InvalidOperationException(
                    $"DPAPI falló al proteger la clave local (error {Marshal.GetLastWin32Error()}). " +
                    "La clave no se ha guardado en claro en ningún sitio.");
            try
            {
                var result = new byte[outBlob.cbData];
                Marshal.Copy(outBlob.pbData, result, 0, result.Length);
                return result;
            }
            finally { LocalFree(outBlob.pbData); }
        }
        finally
        {
            FreeBlob(inBlob);
            FreeBlob(entropyBlob);
        }
    }

    private static DataBlob ToBlob(byte[] bytes)
    {
        var ptr = Marshal.AllocHGlobal(Math.Max(bytes.Length, 1));
        if (bytes.Length > 0) Marshal.Copy(bytes, 0, ptr, bytes.Length);
        return new DataBlob { cbData = bytes.Length, pbData = ptr };
    }

    private static void FreeBlob(DataBlob blob)
    {
        if (blob.pbData != IntPtr.Zero) Marshal.FreeHGlobal(blob.pbData);
    }
}
