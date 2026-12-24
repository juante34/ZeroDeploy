using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Text.Json.Serialization;

namespace ZeroDeploy.Builder.Models;

/// <summary>
/// Planes comerciales: "free" (defecto), "pro-tech" y "pro-msp". Pro SOLO
/// existe con un entitlement JWT firmado válido (ver Licensing/): ningún
/// valor de apps.json, de un perfil o de la UI concede Pro por sí mismo;
/// la edición guardada en config/perfil es solo una foto informativa.
/// "pro-lab" es el laboratorio interno (archivo lab-mode.json junto al
/// exe o ZERODEPLOY_LAB=1, marca LAB permanente, fuera del kit comercial)
/// y tampoco se concede desde config/perfil: lo decide el entorno al
/// arrancar. Este modelo solo conoce nombres, etiquetas y features.
/// </summary>
public static class ZeroDeployPlan
{
    public const string FreeEdition = "free";
    public const string ProTechEdition = "pro-tech";
    public const string ProMspEdition = "pro-msp";
    public const string ProLabEdition = "pro-lab";

    /// <summary>Despliegues máximos de un USB Free (por perfil firmado).</summary>
    public const int FreeMaxDeployments = 10;

    // Features (mismos tokens en el entitlement firmado, en el gating de
    // la UI y en la lista "features" firmada del perfil USB v2).
    public const string UsbWorkshopFeature = "usb-workshop";
    public const string UsbSupplierFeature = "usb-supplier";
    public const string UsbEndUserFeature = "usb-enduser";
    public const string WingetCatalogFeature = "winget-catalog";
    public const string WhiteLabelFeature = "white-label";
    public const string DomainFeature = "domain";
    public const string CustomAppsFeature = "custom-apps";
    public const string DesktopFilesFeature = "desktop-files";
    // Free solo puede llevar el backup básico; el completo es Pro.
    public const string BackupBasicFeature = "backup-basic";
    public const string BackupProFeature = "backup-pro";
    // Catálogo de drivers OEM (Pro) y preemisión offline supplier/enduser.
    // Mismos tokens que CloudApi/src/plans.js y WinPE (contrato v5.2).
    public const string OemDriversFeature = "oem-drivers";
    public const string OfflinePreissueFeature = "offline-preissue";

    // Marca que se fuerza en Free (sin marca blanca).
    public const string DefaultCompanyName = "ZeroDeploy";
    public const string DefaultLogoPath = "Assets\\zerodeploy-default.png";
    public const string DefaultAccentColor = "#0078FF";
    public const string DefaultTitle = "Configuración Automática del Equipo";
    public const string DefaultSubtitle =
        "Estamos preparando tu ordenador con las herramientas necesarias. Por favor, no apagues el equipo.";

    /// <summary>Normaliza una edición guardada (foto informativa, no concede nada).</summary>
    public static string NormalizeEdition(string? edition) =>
        (edition?.Trim().ToLowerInvariant()) switch
        {
            ProTechEdition => ProTechEdition,
            ProMspEdition => ProMspEdition,
            ProLabEdition => ProLabEdition,
            _ => FreeEdition
        };

    public static bool IsProEdition(string? edition) =>
        NormalizeEdition(edition) is ProTechEdition or ProMspEdition;

    public static bool IsLabEdition(string? edition) =>
        NormalizeEdition(edition) == ProLabEdition;

    public static string Label(string? edition) => NormalizeEdition(edition) switch
    {
        ProTechEdition => "Pro Tech",
        ProMspEdition => "Pro MSP",
        ProLabEdition => "LAB · Pro (laboratorio, no comercial)",
        _ => "Free"
    };

    /// <summary>
    /// En Free solo viajan apps predefinidas del catálogo Winget: nada de
    /// scripts/instaladores locales, Chocolatey ni argumentos personalizados.
    /// </summary>
    private static readonly Dictionary<string, string> FreeCatalog = new(StringComparer.OrdinalIgnoreCase)
    {
        ["chrome"] = "Google.Chrome",
        ["7zip"] = "7zip.7zip",
        ["acrobat-reader"] = "Adobe.Acrobat.Reader.64-bit",
        ["vlc"] = "VideoLAN.VLC",
        ["notepad-plus-plus"] = "Notepad++.Notepad++",
        ["firefox"] = "Mozilla.Firefox"
    };

    public static bool IsFreeCatalogApp(AppItem app) =>
        app.IsPredefined &&
        string.Equals(app.InstallerType, "Winget", StringComparison.OrdinalIgnoreCase) &&
        FreeCatalog.TryGetValue(app.Id ?? string.Empty, out var wingetId) &&
        string.Equals(app.WingetId?.Trim(), wingetId, StringComparison.OrdinalIgnoreCase) &&
        string.IsNullOrWhiteSpace(app.LocalPath) &&
        string.IsNullOrWhiteSpace(app.ChocoId) &&
        string.IsNullOrWhiteSpace(app.Arguments);
}

/// <summary>
/// Foto informativa del plan en apps.json (viaja en el USB). NO concede
/// Pro: al cargar la configuración se ignora para el gating, que solo
/// depende del entitlement firmado verificado (o del modo LAB del
/// entorno). Nunca contiene la clave de licencia ni el entitlement.
/// </summary>
public class LicenseConfig
{
    /// <summary>"free" | "pro-tech" | "pro-msp" | "pro-lab" (solo LAB).</summary>
    [JsonPropertyName("edition")]
    public string Edition { get; set; } = ZeroDeployPlan.FreeEdition;

    /// <summary>"default" (Free), "entitlement" (Pro comercial) o "lab".</summary>
    [JsonPropertyName("source")]
    public string Source { get; set; } = "default";

    [JsonPropertyName("activatedAtUtc")]
    public string? ActivatedAtUtc { get; set; }

    /// <summary>Features efectivas del entitlement (o de Free/LAB).</summary>
    [JsonPropertyName("features")]
    public List<string> Features { get; set; } = new();

    /// <summary>Caducidad del entitlement (72 h); null en Free/LAB.</summary>
    [JsonPropertyName("entitlementExpiresAtUtc")]
    public string? EntitlementExpiresAtUtc { get; set; }

    /// <summary>True solo en USB de laboratorio: no es un USB comercial.</summary>
    [JsonPropertyName("lab")]
    public bool Lab { get; set; }
}

public class BrandingConfig
{
    [JsonPropertyName("companyName")]
    public string CompanyName { get; set; } = "ZeroDeploy";

    [JsonPropertyName("logoPath")]
    public string LogoPath { get; set; } = "Assets\\zerodeploy-default.png";

    [JsonPropertyName("showCompanyTextWithLogo")]
    public bool ShowCompanyTextWithLogo { get; set; } = false;

    [JsonPropertyName("accentColor")]
    public string AccentColor { get; set; } = "#0078FF";

    [JsonPropertyName("sidebarColor")]
    public string SidebarColor { get; set; } = "#000000";

    [JsonPropertyName("backgroundColor")]
    public string BackgroundColor { get; set; } = "#F8F9FA";

    [JsonPropertyName("cardColor")]
    public string CardColor { get; set; } = "#FFFFFF";

    [JsonPropertyName("title")]
    public string Title { get; set; } = "Configuración Automática del Equipo";

    [JsonPropertyName("subtitle")]
    public string Subtitle { get; set; } = "Estamos preparando tu ordenador con las herramientas necesarias. Por favor, no apagues el equipo.";
}

public class DeployConfig
{
    [JsonPropertyName("license")]
    public LicenseConfig License { get; set; } = new();

    [JsonPropertyName("branding")]
    public BrandingConfig Branding { get; set; } = new();

    [JsonPropertyName("autoStartSeconds")]
    public int AutoStartSeconds { get; set; } = 0;

    [JsonPropertyName("defaultDomain")]
    public string DefaultDomain { get; set; } = "";

    [JsonPropertyName("targetWindowsEdition")]
    public string TargetWindowsEdition { get; set; } = "Windows 11 Pro";

    [JsonPropertyName("emergencyExitPin")]
    public string EmergencyExitPin { get; set; } = string.Empty;

    /// <summary>SHA256("zerodeploy-pin-v1:" + PIN). Es lo único que viaja en el USB.</summary>
    [JsonPropertyName("emergencyExitPinHash")]
    public string EmergencyExitPinHash { get; set; } = string.Empty;

    [JsonPropertyName("usbProfile")]
    public UsbProfileConfig UsbProfile { get; set; } = new();

    /// <summary>
    /// Backup opcional previo a la reinstalación. En apps.json (el paquete
    /// que viaja al USB) el Builder escribe siempre la versión efectiva
    /// según el plan; la configuración deseada completa, incluidas las
    /// opciones Pro conservadas en Free, vive en el perfil/autoguardado.
    /// Nunca contiene la contraseña de cifrado ni credenciales de red.
    /// </summary>
    [JsonPropertyName("backup")]
    public BackupConfig Backup { get; set; } = new();

    [JsonPropertyName("apps")]
    public List<AppItem> Apps { get; set; } = new();
}

public class UsbProfileConfig
{
    /// <summary>workshop = taller/técnico, supplier = proveedor, enduser = usuario final.</summary>
    [JsonPropertyName("mode")]
    public string Mode { get; set; } = "workshop";

    [JsonPropertyName("maxInstallations")]
    public int? MaxInstallations { get; set; }

    /// <summary>Fecha local de caducidad elegida en el Builder, formato yyyy-MM-dd.</summary>
    [JsonPropertyName("expiresOn")]
    public string? ExpiresOn { get; set; }
}

/// <summary>
/// Configuración del backup opcional del perfil/datos del usuario antes de
/// reinstalar Windows. Es solo configuración: la copia la hará WinPE antes
/// de borrar el disco de destino y, si se pide, la restauración tras la
/// instalación.
///
/// SEGURIDAD: este modelo no tiene ningún campo para la contraseña de
/// cifrado ni para credenciales de red, a propósito. Si el cifrado está
/// activado (o el destino UNC pide credenciales), WinPE las pedirá en el
/// momento de copiar/restaurar; nunca se guardan en el perfil del Builder,
/// en el autoguardado, en apps.json ni en el perfil USB firmado.
///
/// Gating: Free = carpetas principales a la partición de datos del USB,
/// sin cifrado, sin disco externo/red y sin extras (favoritos, firmas,
/// impresoras, ajustes). Pro = todo. <see cref="ToEffective"/> es la única
/// fuente de verdad de ese recorte: lo que viaja al USB es siempre la
/// versión efectiva, aunque la deseada conserve opciones Pro sin la feature backup-pro.
/// </summary>
public class BackupConfig
{
    public const string DestinationUsbData = "usb-data";
    public const string DestinationExternalDisk = "external-disk";
    public const string DestinationNetworkUnc = "network-unc";

    /// <summary>Versión del esquema de backup (para que WinPE evolucione sin romper perfiles).</summary>
    [JsonPropertyName("version")]
    public int Version { get; set; } = 1;

    [JsonPropertyName("enabled")]
    public bool Enabled { get; set; }

    // Carpetas principales del usuario (Free y Pro). Escritorio, Documentos
    // y Descargas vienen pre-marcadas al activar; Imágenes/Vídeos no, por
    // tamaño: el técnico decide.
    [JsonPropertyName("desktop")]
    public bool Desktop { get; set; } = true;

    [JsonPropertyName("documents")]
    public bool Documents { get; set; } = true;

    [JsonPropertyName("downloads")]
    public bool Downloads { get; set; } = true;

    [JsonPropertyName("pictures")]
    public bool Pictures { get; set; }

    [JsonPropertyName("videos")]
    public bool Videos { get; set; }

    // Extras Pro. Favoritos/marcadores nunca incluyen contraseñas ni
    // sesiones del navegador; ajustes seguros nunca incluyen credenciales,
    // certificados ni claves.
    [JsonPropertyName("browserBookmarks")]
    public bool BrowserBookmarks { get; set; }

    [JsonPropertyName("outlookSignatures")]
    public bool OutlookSignatures { get; set; }

    [JsonPropertyName("printers")]
    public bool Printers { get; set; }

    [JsonPropertyName("safeSettings")]
    public bool SafeSettings { get; set; }

    /// <summary>usb-data (Free/Pro), external-disk o network-unc (Pro).</summary>
    [JsonPropertyName("destination")]
    public string Destination { get; set; } = DestinationUsbData;

    /// <summary>
    /// Ruta UNC preferida (\\servidor\recurso\carpeta), solo Pro y solo
    /// si el destino es red. Sin usuario ni contraseña: si el recurso pide
    /// credenciales, WinPE las pedirá en el momento de la copia.
    /// </summary>
    [JsonPropertyName("networkUncPath")]
    public string NetworkUncPath { get; set; } = string.Empty;

    /// <summary>
    /// Solo activar/desactivar el cifrado con contraseña (Pro). La
    /// contraseña NO se pide ni se guarda en el Builder: se pedirá en
    /// WinPE al copiar y al restaurar.
    /// </summary>
    [JsonPropertyName("encryptWithPassword")]
    public bool EncryptWithPassword { get; set; }

    /// <summary>Restaurar la copia automáticamente tras instalar Windows.</summary>
    [JsonPropertyName("restoreAfterInstall")]
    public bool RestoreAfterInstall { get; set; } = true;

    public BackupConfig Clone() => (BackupConfig)MemberwiseClone();

    public static string NormalizeDestination(string? destination) =>
        (destination ?? string.Empty).Trim().ToLowerInvariant() switch
        {
            DestinationExternalDisk => DestinationExternalDisk,
            DestinationNetworkUnc => DestinationNetworkUnc,
            _ => DestinationUsbData
        };

    /// <summary>Claves estables de carpetas elegidas (para firma/WinPE).</summary>
    [JsonIgnore]
    public List<string> FolderKeys
    {
        get
        {
            var keys = new List<string>();
            if (Desktop) keys.Add("desktop");
            if (Documents) keys.Add("documents");
            if (Downloads) keys.Add("downloads");
            if (Pictures) keys.Add("pictures");
            if (Videos) keys.Add("videos");
            return keys;
        }
    }

    /// <summary>Claves estables de extras Pro elegidos (para firma/WinPE).</summary>
    [JsonIgnore]
    public List<string> ExtraKeys
    {
        get
        {
            var keys = new List<string>();
            if (BrowserBookmarks) keys.Add("browser-bookmarks");
            if (OutlookSignatures) keys.Add("outlook-signatures");
            if (Printers) keys.Add("printers");
            if (SafeSettings) keys.Add("safe-settings");
            return keys;
        }
    }

    [JsonIgnore]
    public bool HasAnyItem => FolderKeys.Count > 0 || ExtraKeys.Count > 0;

    /// <summary>True si la configuración deseada usa algo que en Free no viaja.</summary>
    [JsonIgnore]
    public bool HasProOptions =>
        ExtraKeys.Count > 0 ||
        NormalizeDestination(Destination) != DestinationUsbData ||
        EncryptWithPassword;

    /// <summary>
    /// Versión que realmente viaja al USB según el plan. Desactivado =
    /// todo a cero (payload firmado inequívoco). En Free se recortan
    /// extras, destino y cifrado; la ruta UNC solo viaja si el destino
    /// efectivo es red.
    /// </summary>
    public BackupConfig ToEffective(bool hasBackupPro)
    {
        var effective = Clone();
        effective.Version = 1;
        effective.Destination = NormalizeDestination(Destination);
        effective.NetworkUncPath = (NetworkUncPath ?? string.Empty).Trim();

        if (!Enabled)
        {
            effective.Desktop = effective.Documents = effective.Downloads = false;
            effective.Pictures = effective.Videos = false;
            effective.BrowserBookmarks = effective.OutlookSignatures = false;
            effective.Printers = effective.SafeSettings = false;
            effective.Destination = DestinationUsbData;
            effective.NetworkUncPath = string.Empty;
            effective.EncryptWithPassword = false;
            effective.RestoreAfterInstall = false;
            return effective;
        }

        if (!hasBackupPro)
        {
            effective.BrowserBookmarks = effective.OutlookSignatures = false;
            effective.Printers = effective.SafeSettings = false;
            effective.Destination = DestinationUsbData;
            effective.EncryptWithPassword = false;
        }

        if (effective.Destination != DestinationNetworkUnc)
            effective.NetworkUncPath = string.Empty;
        return effective;
    }

    /// <summary>
    /// Errores que impiden crear el USB, evaluados sobre la versión
    /// efectiva: en Free, unas opciones Pro conservadas (p. ej. una UNC a
    /// medio escribir) no bloquean, porque no viajan.
    /// </summary>
    public List<string> Validate(bool hasBackupPro)
    {
        var errors = new List<string>();
        var effective = ToEffective(hasBackupPro);
        if (!effective.Enabled) return errors;

        if (!effective.HasAnyItem)
            errors.Add(hasBackupPro
                ? "El backup está activado pero no has elegido nada que copiar. Marca al menos una carpeta o un extra, o desactiva el backup en el paso 3."
                : "El backup está activado pero no has elegido ninguna carpeta. En Free el backup copia carpetas principales al USB: marca al menos una o desactiva el backup en el paso 3.");

        if (effective.Destination == DestinationNetworkUnc && !IsValidUncPath(effective.NetworkUncPath))
            errors.Add("La ruta de red del backup no es una ruta UNC válida. Debe ser como \\\\servidor\\copias o \\\\servidor\\copias\\ZeroDeploy, sin usuario ni contraseña (se pedirán en WinPE si hacen falta).");

        return errors;
    }

    /// <summary>
    /// UNC \\servidor\recurso[\subcarpeta…]: sin comodines, sin
    /// credenciales incrustadas y sin caracteres ilegales en rutas Windows.
    /// </summary>
    public static bool IsValidUncPath(string? path)
    {
        var value = (path ?? string.Empty).Trim();
        if (!value.StartsWith("\\\\", StringComparison.Ordinal)) return false;
        if (value.Any(c => char.IsControl(c) || c is '<' or '>' or '"' or '|' or '?' or '*'))
            return false;
        var parts = value[2..].Split('\\', StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length < 2) return false;
        // Servidor: nombre, FQDN o IP; nada de usuario@servidor ni "."/"..".
        if (parts[0].Contains('@') || parts[0].Contains(':') ||
            parts[0] is "." or ".." || parts.Any(part => part is "." or ".."))
            return false;
        return parts.All(part => !string.IsNullOrWhiteSpace(part));
    }

    /// <summary>Etiqueta corta para listas de perfiles (versión efectiva).</summary>
    public string SummaryLabel(bool hasBackupPro)
    {
        var effective = ToEffective(hasBackupPro);
        if (!effective.Enabled) return "sin backup";
        var destination = effective.Destination switch
        {
            DestinationExternalDisk => "disco externo",
            DestinationNetworkUnc => "red UNC",
            _ => "USB"
        };
        var items = effective.FolderKeys.Count + effective.ExtraKeys.Count;
        return $"backup a {destination} ({items} elemento{(items == 1 ? "" : "s")}" +
               $"{(effective.EncryptWithPassword ? ", cifrado" : "")}" +
               $"{(effective.RestoreAfterInstall ? ", restaurar" : ", sin restaurar")})";
    }
}

public class AppItem : INotifyPropertyChanged
{
    private string _name = "Nueva Aplicación";
    private string _category = "Optional";

    [JsonPropertyName("id")]
    public string Id { get; set; } = Guid.NewGuid().ToString("N")[..8];

    [JsonPropertyName("name")]
    public string Name
    {
        get => _name;
        set { _name = value; OnPropertyChanged(); }
    }

    [JsonPropertyName("description")]
    public string Description { get; set; } = string.Empty;

    [JsonPropertyName("category")]
    public string Category
    {
        get => _category;
        set { _category = value; OnPropertyChanged(); }
    }

    [JsonPropertyName("isDefaultSelected")]
    public bool IsDefaultSelected { get; set; } = true;

    /// <summary>
    /// App del catálogo predefinido ZeroDeploy (Winget). Solo estas apps
    /// pueden viajar en un USB Free; al editarla a mano en Pro deja de serlo.
    /// </summary>
    [JsonPropertyName("isPredefined")]
    public bool IsPredefined { get; set; }

    [JsonPropertyName("installerType")]
    public string InstallerType { get; set; } = "LocalScript";

    [JsonPropertyName("localPath")]
    public string LocalPath { get; set; } = string.Empty;

    [JsonPropertyName("arguments")]
    public string Arguments { get; set; } = string.Empty;

    [JsonPropertyName("wingetId")]
    public string WingetId { get; set; } = string.Empty;

    [JsonPropertyName("chocoId")]
    public string ChocoId { get; set; } = string.Empty;

    [JsonPropertyName("estimatedSeconds")]
    public int EstimatedSeconds { get; set; } = 20;

    [JsonPropertyName("timeoutSeconds")]
    public int TimeoutSeconds { get; set; } = 900;

    public event PropertyChangedEventHandler? PropertyChanged;
    protected void OnPropertyChanged([CallerMemberName] string? prop = null)
        => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(prop));
}

public class UsbDriveInfo
{
    public int DiskNumber { get; set; }
    public string FriendlyName { get; set; } = string.Empty;
    public double SizeGB { get; set; }
    public string SerialNumber { get; set; } = string.Empty;
    public string DisplayText => $"Disco {DiskNumber}: {FriendlyName} ({SizeGB:F1} GB" +
        (string.IsNullOrWhiteSpace(SerialNumber) ? ")" : $", serie {SerialNumber})");
}

/// <summary>
/// Perfil de configuración del Builder (v5), guardado como JSON versionado en
/// la carpeta Profiles de la raíz de trabajo. Permite crear otro USB sin
/// reconfigurar: plan, modo USB, apps/catálogo, límites, marca, dominio y
/// edición de Windows y backup opcional previo a la reinstalación.
///
/// SEGURIDAD: un perfil NUNCA contiene secretos. El PIN de salida IT y
/// cualquier contraseña de dominio, de cuenta local, de cifrado del
/// backup o de red quedan fuera a propósito (no existen campos para
/// ellos en este modelo); al cargar un perfil hay que
/// revisar/reintroducir el PIN en la pestaña Marca y Dominio. La clave
/// local definida por el técnico vive cifrada con DPAPI en un almacén
/// separado de este equipo (LocalAccountSecretStore), ligada al
/// profileId: no viaja en este JSON, ni en el autoguardado (que usa
/// este mismo modelo), ni al exportar. La temporal generada no se
/// guarda en ningún sitio.
/// </summary>
public class BuilderProfile
{
    // v2 añade la configuración de backup (sin secretos). v3 marca los
    // perfiles de laboratorio (lab) y guarda la edición comercial como
    // foto informativa. v4 añade la cuenta local (usuario/modo/cambio
    // obligatorio, sin clave). Los perfiles v1-v3 se siguen leyendo.
    public const int CurrentSchemaVersion = 4;

    [JsonPropertyName("schemaVersion")]
    public int SchemaVersion { get; set; } = CurrentSchemaVersion;

    [JsonPropertyName("profileId")]
    public string ProfileId { get; set; } = Guid.NewGuid().ToString("N");

    [JsonPropertyName("name")]
    public string Name { get; set; } = "Perfil sin nombre";

    [JsonPropertyName("createdAtUtc")]
    public string CreatedAtUtc { get; set; } = DateTime.UtcNow.ToString("o");

    [JsonPropertyName("updatedAtUtc")]
    public string UpdatedAtUtc { get; set; } = DateTime.UtcNow.ToString("o");

    /// <summary>
    /// Foto del plan al guardar: "free"/"pro-tech"/"pro-msp"/"pro-lab".
    /// Al cargar NO concede Pro: manda el entitlement verificado (o LAB).
    /// </summary>
    [JsonPropertyName("planEdition")]
    public string PlanEdition { get; set; } = ZeroDeployPlan.FreeEdition;

    /// <summary>Perfil creado en laboratorio: marcado LAB, no comercial.</summary>
    [JsonPropertyName("lab")]
    public bool Lab { get; set; }

    /// <summary>workshop / supplier / enduser.</summary>
    [JsonPropertyName("usbMode")]
    public string UsbMode { get; set; } = "workshop";

    [JsonPropertyName("maxInstallations")]
    public int? MaxInstallations { get; set; }

    /// <summary>Fecha local de caducidad yyyy-MM-dd, o null.</summary>
    [JsonPropertyName("expiresOn")]
    public string? ExpiresOn { get; set; }

    [JsonPropertyName("windowsEdition")]
    public string WindowsEdition { get; set; } = "Windows 11 Pro";

    /// <summary>Versión de Windows 11 a descargar si falta la imagen (p. ej. 25H2).</summary>
    [JsonPropertyName("windowsRelease")]
    public string WindowsRelease { get; set; } = "26H2";

    [JsonPropertyName("branding")]
    public BrandingConfig Branding { get; set; } = new();

    /// <summary>Nombre del dominio por defecto (no es un secreto; la contraseña nunca se guarda).</summary>
    [JsonPropertyName("defaultDomain")]
    public string DefaultDomain { get; set; } = string.Empty;

    /// <summary>Catálogo completo con la selección por defecto de cada app.</summary>
    [JsonPropertyName("apps")]
    public List<AppItem> Apps { get; set; } = new();

    /// <summary>
    /// Backup opcional previo a la reinstalación, tal como se configuró
    /// (incluye opciones Pro conservadas aunque el plan sea Free; al crear
    /// el USB viaja solo la versión efectiva). Sin contraseña de cifrado
    /// ni credenciales de red: se piden en WinPE.
    /// </summary>
    [JsonPropertyName("backup")]
    public BackupConfig Backup { get; set; } = new();

    /// <summary>
    /// Cuenta local del equipo desplegado: solo usuario, modo de clave
    /// y cambio obligatorio. La clave definida por el técnico se guarda
    /// cifrada con DPAPI fuera de este JSON (ligada al profileId); la
    /// temporal generada no se guarda. Proveedor/usuario final fuerzan
    /// temporal + cambio obligatorio al crear el USB.
    /// </summary>
    [JsonPropertyName("localAccount")]
    public LocalAccountConfig LocalAccount { get; set; } = new();

    /// <summary>Solo nombres de archivo de escritorio; el contenido no viaja en el perfil.</summary>
    [JsonPropertyName("desktopFiles")]
    public List<string> DesktopFiles { get; set; } = new();

    /// <summary>Marca explícita para quien reciba el JSON exportado.</summary>
    [JsonPropertyName("secretsExcluded")]
    public bool SecretsExcluded { get; set; } = true;

    /// <summary>Ruta del archivo en disco; no se serializa.</summary>
    [JsonIgnore]
    public string FilePath { get; set; } = string.Empty;

    [JsonIgnore]
    public string Summary
    {
        get
        {
            var mode = UsbMode switch
            {
                "supplier" => "Proveedor",
                "enduser" => "Usuario final",
                _ => "Taller"
            };
            var limit = (MaxInstallations, ExpiresOn) switch
            {
                (not null, not null) => $"{MaxInstallations} instalaciones · caduca {ExpiresOn}",
                (not null, null) => $"{MaxInstallations} instalaciones",
                (null, not null) => $"caduca {ExpiresOn}",
                _ => "sin límite"
            };
            var selected = Apps.Count(a => a.IsDefaultSelected ||
                string.Equals(a.Category, "Mandatory", StringComparison.OrdinalIgnoreCase));
            var backup = (Backup ?? new BackupConfig())
                .SummaryLabel(ZeroDeployPlan.IsProEdition(PlanEdition) ||
                              ZeroDeployPlan.IsLabEdition(PlanEdition) || Lab);
            var plan = Lab || ZeroDeployPlan.IsLabEdition(PlanEdition)
                ? "LAB · Pro (laboratorio, no comercial)"
                : ZeroDeployPlan.Label(PlanEdition);
            var localAccount = (LocalAccount ?? new LocalAccountConfig()).SummaryLabel(UsbMode);
            return $"{plan} · {mode} · {limit} · {selected}/{Apps.Count} apps · {WindowsEdition} · {backup} · {localAccount}";
        }
    }
}

/// <summary>
/// Estado de los prerrequisitos Windows ADK + complemento WinPE detectados
/// en este equipo (registro de Windows Kits / desinstalación y rutas
/// conocidas). Lo usa el apartado Motor y el flujo Crear USB.
/// </summary>
public class AdkPrerequisiteStatus
{
    public bool AdkInstalled { get; set; }
    public bool WinPeAddonInstalled { get; set; }
    public string? AdkVersion { get; set; }
    public string? WinPeVersion { get; set; }

    /// <summary>Raíz ADK detectada (…\Assessment and Deployment Kit), si existe.</summary>
    public string? AdkRoot { get; set; }

    /// <summary>Raíz WinPE amd64 detectada, si existe.</summary>
    public string? WinPeRoot { get; set; }

    /// <summary>DISM del ADK detectado (Deployment Tools), si existe.</summary>
    public string? DismPath { get; set; }

    /// <summary>copype.cmd detectado, si existe (informativo).</summary>
    public string? CopypePath { get; set; }

    /// <summary>winpe.wim detectado (cualquier idioma), si existe.</summary>
    public string? WinPeWimPath { get; set; }

    /// <summary>Carpeta Media de WinPE amd64 detectada, si existe.</summary>
    public string? MediaRoot { get; set; }

    /// <summary>Raíces ADK evaluadas, con su origen, para diagnóstico.</summary>
    public List<string> SearchedRoots { get; set; } = new();

    /// <summary>
    /// True si Deployment Tools y WinPE están completos en alguna raíz
    /// detectada (registro, entorno o ruta personalizada). Los scripts
    /// reciben esas rutas explícitas; no se exige la ruta por defecto.
    /// </summary>
    public bool UsableByKitScripts { get; set; }

    public List<string> MissingFiles { get; set; } = new();

    public bool IsReady => AdkInstalled && WinPeAddonInstalled && UsableByKitScripts;

    /// <summary>
    /// Compara el componente de build (10.1.26100.x frente a 10.0.26100.x
    /// en archivos EFI) para no avisar en falso cuando solo cambia el
    /// formato de versión entre registro y archivos.
    /// </summary>
    public bool VersionsDiffer
    {
        get
        {
            if (string.IsNullOrWhiteSpace(AdkVersion) || string.IsNullOrWhiteSpace(WinPeVersion))
                return false;
            static string BuildOf(string version)
            {
                var parts = version.Split('.');
                return parts.Length >= 3 ? parts[2] : version;
            }
            return !string.Equals(BuildOf(AdkVersion), BuildOf(WinPeVersion),
                StringComparison.OrdinalIgnoreCase);
        }
    }
}
