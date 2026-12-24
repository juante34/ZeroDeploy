using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace ZeroDeploy.Builder.Licensing;

/// <summary>
/// Guarda el entitlement firmado protegido con DPAPI (ámbito CurrentUser:
/// solo este usuario de Windows en este equipo puede descifrarlo) en
/// %LocalAppData%\ZeroDeploy\Builder\entitlement.dpapi.
/// La clave de licencia NUNCA se guarda. El entitlement no va en la
/// carpeta de trabajo, ni en perfiles, ni en el USB (al USB solo viajan
/// claims necesarios, sin el token: es un Bearer de refresco).
/// P/Invoke a crypt32 para no añadir paquetes externos.
/// </summary>
public static class EntitlementStore
{
    private static readonly byte[] Entropy =
        Encoding.UTF8.GetBytes("zerodeploy-builder-entitlement-v1");

    public static string StorePath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "ZeroDeploy", "Builder", "entitlement.dpapi");

    public static void Save(string entitlementJwt)
    {
        var plain = Encoding.UTF8.GetBytes(entitlementJwt.Trim());
        var protectedBytes = Protect(plain);
        Directory.CreateDirectory(Path.GetDirectoryName(StorePath)!);
        // Escritura atómica sencilla: temporal + reemplazo.
        var temp = StorePath + ".tmp";
        File.WriteAllBytes(temp, protectedBytes);
        File.Move(temp, StorePath, overwrite: true);
    }

    public static string? Load()
    {
        try
        {
            if (!File.Exists(StorePath)) return null;
            var plain = Unprotect(File.ReadAllBytes(StorePath));
            var jwt = Encoding.UTF8.GetString(plain).Trim();
            return jwt.Length == 0 ? null : jwt;
        }
        catch
        {
            // DPAPI ilegible (otro usuario/equipo o archivo corrupto):
            // fail-closed, como si no hubiera entitlement.
            return null;
        }
    }

    public static void Delete()
    {
        try { if (File.Exists(StorePath)) File.Delete(StorePath); }
        catch { /* desactivar es best-effort; el estado en memoria ya cayó */ }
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
                ? CryptProtectData(ref inBlob, "ZeroDeploy entitlement",
                    ref entropyBlob, IntPtr.Zero, IntPtr.Zero,
                    CryptProtectUiForbidden, out outBlob)
                : CryptUnprotectData(ref inBlob, IntPtr.Zero,
                    ref entropyBlob, IntPtr.Zero, IntPtr.Zero,
                    CryptProtectUiForbidden, out outBlob);
            if (!ok)
                throw new InvalidOperationException(
                    $"DPAPI falló (error {Marshal.GetLastWin32Error()}).");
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
        var ptr = Marshal.AllocHGlobal(bytes.Length);
        Marshal.Copy(bytes, 0, ptr, bytes.Length);
        return new DataBlob { cbData = bytes.Length, pbData = ptr };
    }

    private static void FreeBlob(DataBlob blob)
    {
        if (blob.pbData != IntPtr.Zero) Marshal.FreeHGlobal(blob.pbData);
    }
}
