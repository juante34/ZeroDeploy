using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;
using ZeroDeploy.Builder.Licensing;
using ZeroDeploy.Builder.Models;

namespace ZeroDeploy.Builder;

public partial class MainWindow : Window
{
    private string _rootDir = string.Empty;
    private DeployConfig _config = new();
    private readonly ObservableCollection<AppItem> _apps = new();
    private readonly ObservableCollection<UsbDriveInfo> _usbDrives = new();
    private readonly ObservableCollection<BuilderProfile> _profiles = new();
    private bool _isBusy;

    // Perfiles v5: perfil cargado actualmente (si lo hay) y autoguardado.
    private string? _currentProfileId;
    private string? _currentProfileName;
    private DispatcherTimer? _autosaveTimer;
    private string _lastAutosaveHash = string.Empty;
    private bool _autosaveReady;

    // Backup: evita que los eventos de los controles pisen el resumen
    // mientras se cargan desde configuración/perfil.
    private bool _loadingBackupControls;

    // Cuenta local del equipo desplegado. _localAccount es solo la
    // configuración deseada (usuario/modo/cambio obligatorio): viaja en
    // perfil/autoguardado/exportación sin clave. La clave definida por
    // el técnico vive en memoria y cifrada con DPAPI en este equipo
    // (LocalAccountSecretStore, ligada al profileId); la temporal
    // generada vive solo en memoria, exige confirmación de copia y se
    // borra tras crear el USB. Ninguna va en claro a JSON alguno.
    private LocalAccountConfig _localAccount = new();
    private string? _technicianPassword;
    private string? _generatedPassword;
    private bool _generatedPasswordConfirmed;
    private bool _loadingLocalAccountControls;
    // False hasta terminar InitializeComponent: los Checked/TextChanged
    // declarados en XAML se disparan mientras se crea el árbol visual y
    // todavía no existen los controles posteriores (causa del fallo v5.2.1).
    private bool _uiReady;

    // Caché breve de la detección ADK/WinPE (registro + rutas conocidas).
    private AdkPrerequisiteStatus? _adkStatusCache;
    private DateTime _adkStatusCacheAtUtc = DateTime.MinValue;

    // --- Licencia comercial / laboratorio ---
    // Pro SOLO con entitlement JWT firmado válido, no caducado y vinculado
    // a este equipo (Licensing/). Ni apps.json ni un perfil conceden Pro.
    // LAB es el laboratorio interno (lab-mode.json junto al exe o
    // ZERODEPLOY_LAB=1): marca visual permanente y USB/perfiles LAB.
    private readonly bool _isLab = SafeLabMode();
    private readonly EntitlementVerifier _entitlementVerifier = SafeVerifier();
    private readonly LicenseApiClient _licenseApi = SafeLicenseApi();
    private EntitlementClaims? _entitlement;          // válido y vigente
    private EntitlementClaims? _expiredEntitlement;   // firmado pero caducado
    private string? _entitlementToken;                // memoria + DPAPI, nunca USB/perfil
    private string _licenseStatus = string.Empty;
    private string? _pendingUsbIdHash;                // hash de serie para la reserva
    private SignedUsbProfileInfo? _lastSignedProfile; // último perfil firmado (v5.2)

    /// <summary>
    /// Datos del último usb-profile.json firmado. ProfileHash es el SHA256
    /// de los bytes exactos del archivo (única fuente: Builder, Sync/
    /// Create copian byte a byte y WinPE hace Get-FileHash del mismo
    /// archivo); con él se pide el entitlement USB ligado al pendrive.
    /// </summary>
    private sealed record SignedUsbProfileInfo(
        string Mode, int? MaxInstallations, DateTime? ExpiresOn,
        IReadOnlyList<string> Features, string Edition,
        string ProfileHash, string UsbIdHash);

    private bool IsLab => _isLab;
    private bool IsPro => _isLab || _entitlement is { IsProPlan: true };
    private string EffectivePlan => _isLab
        ? ZeroDeployPlan.ProLabEdition
        : _entitlement?.Plan ?? ZeroDeployPlan.FreeEdition;
    private string PlanLabel => ZeroDeployPlan.Label(EffectivePlan);
    private bool HasFeature(string feature) =>
        LicenseGate.HasFeature(_isLab, _entitlement, feature);
    private bool HasBackupPro => HasFeature(ZeroDeployPlan.BackupProFeature);

    private static string BuilderVersion =>
        System.Reflection.Assembly.GetExecutingAssembly().GetName().Version?.ToString(3)
        ?? "1.0.0";

    /// <summary>Catálogo predefinido Winget disponible en Free (y base de Pro).</summary>
    private static readonly (string Id, string Name, string Description, string WingetId, int EstimatedSeconds)[] PredefinedCatalog =
    {
        ("chrome", "Google Chrome", "Navegador web de Google", "Google.Chrome", 60),
        ("7zip", "7-Zip", "Compresor de archivos", "7zip.7zip", 20),
        ("acrobat-reader", "Adobe Acrobat Reader", "Lector de PDF de Adobe", "Adobe.Acrobat.Reader.64-bit", 60),
        ("vlc", "VLC media player", "Reproductor multimedia", "VideoLAN.VLC", 30),
        ("notepad-plus-plus", "Notepad++", "Editor de texto avanzado", "Notepad++.Notepad++", 20),
        ("firefox", "Mozilla Firefox", "Navegador web de Mozilla", "Mozilla.Firefox", 60),
    };

    private static bool SafeLabMode() { try { return LabMode.IsEnabled(); } catch { return false; } }
    private static EntitlementVerifier SafeVerifier() { try { return new EntitlementVerifier(); } catch { return new EntitlementVerifier(new Dictionary<string,string>()); } }
    private static LicenseApiClient SafeLicenseApi() { try { return new LicenseApiClient(); } catch { return new LicenseApiClient(LicenseApiClient.PlaceholderApiBase); } }

    public MainWindow()
    {
        InitializeComponent();
        _uiReady = true;
        AppsListBox.ItemsSource = _apps;
        UsbComboBox.ItemsSource = _usbDrives;
        ProfilesListBox.ItemsSource = _profiles;

        _rootDir = DetectRootDirectory();
        RootPathLabel.Text = _rootDir;
        StartupLog.Write($"MainWindow root: {_rootDir}");

        // Ningún fallo de configuración, perfil, licencia, ADK o USB debe
        // impedir que la ventana abra: se registra y se sigue en Free.
        SafeStartupStep("licencia guardada", LoadStoredEntitlement);
        SafeStartupStep("configuración", LoadConfig);
        SafeStartupStep("modo de arranque", ApplyLaunchMode);
        if (_isLab)
        {
            LabBanner.Visibility = Visibility.Visible;
            Title = "LAB · " + Title;
            Log("MODO LAB: laboratorio interno activo (lab-mode.json o ZERODEPLOY_LAB=1). " +
                "No es una licencia comercial; perfiles y USB saldrán marcados LAB.");
        }
        SafeStartupStep("plan", ApplyPlanUi);
        _ = AutoRefreshEntitlementAsync();
        SafeStartupStep("perfiles", () => RefreshProfiles());
        SafeStartupStep("última sesión", RestoreLastSession);
        SafeStartupStep("pestaña inicial", () => ShowTab(0));
        SafeStartupStep("prerrequisitos", RefreshEngineStatus);
        SafeStartupStep("pendrives USB", () => RefreshUsbDrives());
        SafeStartupStep("autoguardado", StartAutosave);
        Loaded += (_, _) =>
        {
            // Estado visual completo solo con el árbol ya creado.
            SafeStartupStep("estado backup", ApplyBackupPlanState);
            SafeStartupStep("resumen USB", UpdateUsbProfileSummary);
            SafeStartupStep("resumen backup", UpdateBackupSummary);
        };
        Closing += (_, _) => AutosaveLastSession(force: true);
        StartupLog.Write("MainWindow ready.");
    }

    private void SafeStartupStep(string name, Action action)
    {
        try { action(); }
        catch (Exception ex)
        {
            StartupLog.Write($"Startup step failed [{name}]: {ex}");
            try { Log($"AVISO al abrir ({name}): {ex.Message}. Log: {StartupLog.LogPath}"); }
            catch { }
        }
    }

    private void ApplyLaunchMode()
    {
        // El Builder es solo USB. (El componente para otros canales vive
        // fuera de esta aplicación y no se referencia desde su UI.)
        var args = Environment.GetCommandLineArgs();
        for (int i = 0; i < args.Length - 1; i++)
        {
            if (args[i].Equals("--mode", StringComparison.OrdinalIgnoreCase) &&
                args[i + 1].Trim().Equals("usb", StringComparison.OrdinalIgnoreCase))
            {
                Title = "ZeroDeploy USB Builder";
                SidebarTitle.Text = "ZeroDeploy USB";
            }
        }
    }

    private static string DetectRootDirectory()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir != null)
        {
            if (File.Exists(Path.Combine(dir.FullName, "apps.json")) &&
                Directory.Exists(Path.Combine(dir.FullName, "DeployEngine")))
            {
                return dir.FullName;
            }
            dir = dir.Parent;
        }
        return AppContext.BaseDirectory;
    }

    private void Log(string msg)
    {
        Dispatcher.Invoke(() =>
        {
            ConsoleBox.AppendText($"[{DateTime.Now:HH:mm:ss}] {msg}{Environment.NewLine}");
            ConsoleBox.ScrollToEnd();
        });
    }

    private void LoadConfig()
    {
        var appsJson = Path.Combine(_rootDir, "apps.json");
        if (!File.Exists(appsJson))
        {
            Log($"AVISO: No se encontró apps.json en {_rootDir}");
            return;
        }

        _config = JsonSerializer.Deserialize<DeployConfig>(File.ReadAllText(appsJson)) ?? new DeployConfig();
        _config.License ??= new LicenseConfig();
        _config.Backup ??= new BackupConfig();
        // La edición de apps.json es solo una foto: no concede Pro. Si
        // decía Pro/LAB y no hay entitlement válido ni modo LAB, se
        // trabaja en Free (los valores Pro se conservan, no viajan).
        if (!_isLab && _entitlement == null &&
            ZeroDeployPlan.NormalizeEdition(_config.License.Edition) != ZeroDeployPlan.FreeEdition)
            Log("AVISO: apps.json marcaba un plan Pro/LAB, pero sin entitlement firmado válido " +
                "el Builder trabaja en Free. Activa la licencia en la barra lateral.");
        TxtCompanyName.Text = _config.Branding.CompanyName;
        TxtDefaultDomain.Text = _config.DefaultDomain;
        TxtLogoPath.Text = _config.Branding.LogoPath;
        TxtAccentColor.Text = _config.Branding.AccentColor;
        TxtTitle.Text = _config.Branding.Title;
        TxtSubtitle.Text = _config.Branding.Subtitle;
        TxtEmergencyPin.Text = _config.EmergencyExitPin ?? string.Empty;
        CmbWindowsEdition.Text = string.IsNullOrWhiteSpace(_config.TargetWindowsEdition)
            ? "Windows 11 Pro"
            : _config.TargetWindowsEdition;

        RefreshSidebarBranding();

        _apps.Clear();
        foreach (var app in _config.Apps) _apps.Add(app);
        if (_apps.Count > 0) AppsListBox.SelectedIndex = 0;

        LoadUsbProfileControls();
        LoadBackupControls();
        // La cuenta local no vive en apps.json (que viaja al USB): su
        // configuración se restaura del autoguardado/perfil y su clave
        // definida, si existe, del almacén DPAPI de este equipo.
        LoadLocalAccountControls(new LocalAccountConfig(), "last-session");
        ApplyPlanUi();
        RefreshDesktopFiles();
        Log("Configuración cargada correctamente.");
    }

    private void RefreshDesktopFiles()
    {
        DesktopFilesListBox.Items.Clear();
        var dir = Path.Combine(_rootDir, "Installers", "DesktopFiles");
        if (!Directory.Exists(dir)) return;
        foreach (var f in Directory.GetFiles(dir))
        {
            DesktopFilesListBox.Items.Add(Path.GetFileName(f));
        }
    }

    private void AddDesktopFile_Click(object sender, RoutedEventArgs e)
    {
        if (!HasFeature(ZeroDeployPlan.DesktopFilesFeature)) { ShowProOnlyMessage("Los archivos personalizados en el Escritorio"); return; }
        var dlg = new OpenFileDialog { Filter = "Documentos y archivos|*.pdf;*.docx;*.txt;*.url|Todos|*.*" };
        if (dlg.ShowDialog() != true) return;
        var dir = Path.Combine(_rootDir, "Installers", "DesktopFiles");
        Directory.CreateDirectory(dir);
        File.Copy(dlg.FileName, Path.Combine(dir, Path.GetFileName(dlg.FileName)), true);
        RefreshDesktopFiles();
        Log($"Archivo '{Path.GetFileName(dlg.FileName)}' añadido al Escritorio default.");
    }

    private void RemoveDesktopFile_Click(object sender, RoutedEventArgs e)
    {
        if (!HasFeature(ZeroDeployPlan.DesktopFilesFeature)) { ShowProOnlyMessage("Los archivos personalizados en el Escritorio"); return; }
        if (DesktopFilesListBox.SelectedItem is not string name) return;
        var path = Path.Combine(_rootDir, "Installers", "DesktopFiles", name);
        if (File.Exists(path)) File.Delete(path);
        RefreshDesktopFiles();
    }

    private void Nav_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && int.TryParse(btn.Tag?.ToString(), out int idx))
        {
            ShowTab(idx);
        }
    }

    private void ShowTab(int index)
    {
        PanelProfiles.Visibility = index == 0 ? Visibility.Visible : Visibility.Collapsed;
        PanelBranding.Visibility = index == 1 ? Visibility.Visible : Visibility.Collapsed;
        PanelApps.Visibility = index == 2 ? Visibility.Visible : Visibility.Collapsed;
        PanelBackup.Visibility = index == 3 ? Visibility.Visible : Visibility.Collapsed;
        PanelEngine.Visibility = index == 4 ? Visibility.Visible : Visibility.Collapsed;
        PanelUsb.Visibility = index == 5 ? Visibility.Visible : Visibility.Collapsed;

        var activeBg = new SolidColorBrush((Color)ColorConverter.ConvertFromString("#1E293B"));
        var mutedFg = new SolidColorBrush((Color)ColorConverter.ConvertFromString("#94A3B8"));
        var navButtons = new[] { BtnNavProfiles, BtnNavBranding, BtnNavApps, BtnNavBackup, BtnNavEngine, BtnNavUsb };
        for (int i = 0; i < navButtons.Length; i++)
        {
            navButtons[i].Background = i == index ? activeBg : Brushes.Transparent;
            navButtons[i].Foreground = i == index ? Brushes.White : mutedFg;
            navButtons[i].FontWeight = i == index ? FontWeights.SemiBold : FontWeights.Medium;
        }

        if (index == 0) RefreshProfiles(selectCurrent: true);
        if (index == 3) UpdateBackupSummary();
        if (index == 4) RefreshEngineStatus();
        if (index == 5) { RefreshEngineStatus(); RefreshUsbDrives(); }
    }

    private void GoEngine_Click(object sender, RoutedEventArgs e) => ShowTab(4);

    private void ChangeRoot_Click(object sender, RoutedEventArgs e)
    {
        var dlg = new OpenFolderDialog { Title = "Selecciona la carpeta raíz de ZeroDeploy" };
        if (dlg.ShowDialog() == true)
        {
            _rootDir = dlg.FolderName;
            RootPathLabel.Text = _rootDir;
            _currentProfileId = null;
            _currentProfileName = null;
            _lastAutosaveHash = string.Empty;
            LoadConfig();
            RefreshProfiles();
            UpdateCurrentProfileUi();
            RefreshEngineStatus();
            Log("Carpeta de trabajo cambiada. Los perfiles se leen de su carpeta Profiles; la última configuración autoguardada de esa carpeta se restaurará la próxima vez que abras el Builder desde ella.");
        }
    }

    private void TxtAccentColor_TextChanged(object sender, TextChangedEventArgs e)
    {
        if (!_uiReady || AccentSwatch == null) return;
        try
        {
            AccentSwatch.Background = new SolidColorBrush((Color)ColorConverter.ConvertFromString(TxtAccentColor.Text));
        }
        catch { }
    }

    private void BrowseLogo_Click(object sender, RoutedEventArgs e)
    {
        if (!HasFeature(ZeroDeployPlan.WhiteLabelFeature)) { ShowProOnlyMessage("El logo y la marca blanca"); return; }
        var dlg = new OpenFileDialog { Filter = "Imágenes|*.png;*.jpg;*.jpeg;*.bmp" };
        if (dlg.ShowDialog() == true)
        {
            var assetsDir = Path.Combine(_rootDir, "Assets");
            Directory.CreateDirectory(assetsDir);
            var dest = Path.Combine(assetsDir, Path.GetFileName(dlg.FileName));
            File.Copy(dlg.FileName, dest, true);
            TxtLogoPath.Text = Path.Combine("Assets", Path.GetFileName(dlg.FileName));
            SidebarLogo.Source = new BitmapImage(new Uri(dest, UriKind.Absolute));
            SidebarLogo.Visibility = Visibility.Visible;
        }
    }

    private void AppsListBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_uiReady) return;
        if (AppsListBox.SelectedItem is not AppItem app) return;
        TxtAppName.Text = app.Name;
        TxtAppDesc.Text = app.Description;
        CmbAppCategory.Text = app.Category;
        CmbAppType.Text = app.InstallerType;
        TxtAppLocalPath.Text = app.LocalPath;
        TxtAppArgs.Text = app.Arguments;
        TxtAppChoco.Text = app.ChocoId;
        TxtAppWinget.Text = app.WingetId;
        TxtAppTimeout.Text = app.TimeoutSeconds.ToString();
        ChkAppDefaultSelected.IsChecked = app.IsDefaultSelected || string.Equals(app.Category, "Mandatory", StringComparison.OrdinalIgnoreCase);
        ApplyAppEditorPlanState();
    }

    private bool ApplySelectedAppEdits()
    {
        if (AppsListBox.SelectedItem is not AppItem app) return false;
        app.Category = CmbAppCategory.Text;
        if (int.TryParse(TxtAppTimeout.Text, out int t)) app.TimeoutSeconds = t;
        app.IsDefaultSelected = ChkAppDefaultSelected.IsChecked == true;
        if (HasFeature(ZeroDeployPlan.CustomAppsFeature))
        {
            var identityChanged =
                !string.Equals(app.Name, TxtAppName.Text.Trim(), StringComparison.Ordinal) ||
                !string.Equals(app.InstallerType, CmbAppType.Text, StringComparison.OrdinalIgnoreCase) ||
                !string.Equals(app.LocalPath, TxtAppLocalPath.Text.Trim(), StringComparison.OrdinalIgnoreCase) ||
                !string.Equals(app.WingetId, TxtAppWinget.Text.Trim(), StringComparison.OrdinalIgnoreCase) ||
                !string.Equals(app.ChocoId, TxtAppChoco.Text.Trim(), StringComparison.OrdinalIgnoreCase) ||
                !string.Equals(app.Arguments, TxtAppArgs.Text.Trim(), StringComparison.Ordinal);
            app.Name = TxtAppName.Text.Trim();
            app.Description = TxtAppDesc.Text.Trim();
            app.InstallerType = CmbAppType.Text;
            app.LocalPath = TxtAppLocalPath.Text.Trim();
            app.Arguments = TxtAppArgs.Text.Trim();
            app.ChocoId = TxtAppChoco.Text.Trim();
            app.WingetId = TxtAppWinget.Text.Trim();
            // Una app del catálogo editada a mano ya no es "predefinida":
            // no podrá colarse en un USB Free al volver a ese plan.
            if (identityChanged) app.IsPredefined = false;
        }
        // En Free los campos Pro están deshabilitados y no se aplican:
        // la app conserva su definición y solo viaja si es del catálogo.
        UpdateUsbProfileSummary();
        return true;
    }

    private void ApplyAppEdits_Click(object sender, RoutedEventArgs e)
    {
        if (ApplySelectedAppEdits() && AppsListBox.SelectedItem is AppItem app)
        {
            Log($"Cambios aplicados en memoria a '{app.Name}'. Se guardarán al sincronizar o al crear el USB.");
        }
    }

    private void AddApp_Click(object sender, RoutedEventArgs e)
    {
        if (!HasFeature(ZeroDeployPlan.CustomAppsFeature))
        {
            var next = PredefinedCatalog.FirstOrDefault(c =>
                !_apps.Any(a => string.Equals(a.Id, c.Id, StringComparison.OrdinalIgnoreCase)));
            if (next.Id == null)
            {
                MessageBox.Show(
                    "Ya tienes todo el catálogo predefinido Free en la lista.\n\n" +
                    "Las aplicaciones personalizadas (scripts, MSI/EXE o IDs Winget propios) son Pro.",
                    "Catálogo Free completo", MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }
            var catalogItem = new AppItem
            {
                Id = next.Id,
                Name = next.Name,
                Description = next.Description,
                Category = "Optional",
                IsDefaultSelected = false,
                IsPredefined = true,
                InstallerType = "Winget",
                WingetId = next.WingetId,
                EstimatedSeconds = next.EstimatedSeconds
            };
            _apps.Add(catalogItem);
            AppsListBox.SelectedItem = catalogItem;
            Log($"App del catálogo Free añadida: {catalogItem.Name}.");
            return;
        }

        var item = new AppItem { Name = "Nueva App", Category = "Optional", InstallerType = "LocalScript" };
        _apps.Add(item);
        AppsListBox.SelectedItem = item;
    }

    private void RemoveApp_Click(object sender, RoutedEventArgs e)
    {
        if (AppsListBox.SelectedItem is AppItem app) _apps.Remove(app);
    }

    private void MoveAppUp_Click(object sender, RoutedEventArgs e)
    {
        var idx = AppsListBox.SelectedIndex;
        if (idx > 0) { _apps.Move(idx, idx - 1); AppsListBox.SelectedIndex = idx - 1; }
    }

    private void MoveAppDown_Click(object sender, RoutedEventArgs e)
    {
        var idx = AppsListBox.SelectedIndex;
        if (idx >= 0 && idx < _apps.Count - 1) { _apps.Move(idx, idx + 1); AppsListBox.SelectedIndex = idx + 1; }
    }

    private void BrowseAppFile_Click(object sender, RoutedEventArgs e)
    {
        if (!HasFeature(ZeroDeployPlan.CustomAppsFeature)) { ShowProOnlyMessage("Los scripts e instaladores personalizados"); return; }
        var dlg = new OpenFileDialog { Filter = "Instaladores y Scripts|*.ps1;*.msi;*.exe;*.bat;*.cmd|Todos|*.*" };
        if (dlg.ShowDialog() == true)
        {
            var installDir = Path.Combine(_rootDir, "Installers", "Custom");
            Directory.CreateDirectory(installDir);
            var dest = Path.Combine(installDir, Path.GetFileName(dlg.FileName));
            if (!dlg.FileName.StartsWith(_rootDir, StringComparison.OrdinalIgnoreCase))
            {
                File.Copy(dlg.FileName, dest, true);
                TxtAppLocalPath.Text = Path.Combine("Installers", "Custom", Path.GetFileName(dlg.FileName));
            }
            else
            {
                TxtAppLocalPath.Text = Path.GetRelativePath(_rootDir, dlg.FileName);
            }
        }
    }


    // ------------------------------------------------------------------
    // Plan Free / Pro comercial / LAB. USB primero: Free = taller +
    // catálogo Winget + 10 despliegues. Pro (pro-tech/pro-msp) solo con
    // entitlement JWT ES256 firmado, vigente y vinculado a este equipo;
    // el gating es por features/límites del entitlement. LAB es el
    // laboratorio interno separado (marca permanente, fuera del kit
    // comercial). No existe activación Pro local.
    // ------------------------------------------------------------------

    private void ShowProOnlyMessage(string feature)
    {
        var hint = _isLab
            ? "Estás en modo LAB; esta función debería estar desbloqueada."
            : _entitlement is { IsProPlan: true }
                ? $"Tu plan {PlanLabel} no incluye esta función. Revisa las funciones de tu licencia o contacta con quien te la vendió."
                : "Activa una licencia Pro en la barra lateral (clave de licencia + «Activar licencia»). " +
                  "La activación vincula la licencia a este equipo; la clave no se guarda.";
        MessageBox.Show($"{feature} es una función Pro.\n\n{hint}",
            "Función Pro", MessageBoxButton.OK, MessageBoxImage.Information);
    }

    /// <summary>Carga y verifica el entitlement guardado (DPAPI) al arrancar.</summary>
    private void LoadStoredEntitlement()
    {
        if (_isLab)
        {
            _licenseStatus = "LAB: laboratorio interno activo. No es una licencia comercial.";
            return;
        }
        var token = EntitlementStore.Load();
        if (token == null)
        {
            _licenseStatus = "Free. Pro requiere una licencia activada en este equipo.";
            return;
        }
        _entitlementToken = token;
        var result = _entitlementVerifier.Verify(token, DeviceIdentity.GetDeviceIdHash());
        if (result.IsValid && result.Claims != null)
        {
            _entitlement = result.Claims;
            _licenseStatus = LicenseStatusLine();
        }
        else if (result.IsExpired && result.Claims != null)
        {
            // Firmado pero caducado: sin Pro, pero se conserva para refrescar.
            _expiredEntitlement = result.Claims;
            _licenseStatus = result.ErrorMessage;
        }
        else
        {
            _licenseStatus = "Entitlement guardado no válido: " + result.ErrorMessage +
                             " Trabajando en Free.";
        }
    }

    private string LicenseStatusLine()
    {
        if (_isLab) return "LAB: laboratorio interno activo. No es una licencia comercial.";
        if (_entitlement is { } claims)
            return $"{PlanLabel} activo en este equipo · entitlement válido hasta " +
                   $"{claims.ExpiresAtUtc.ToLocalTime():dd/MM/yyyy HH:mm} · " +
                   $"funciones: {string.Join(", ", claims.Features)}";
        if (_expiredEntitlement != null)
            return $"{ZeroDeployPlan.Label(_expiredEntitlement.Plan)} caducado el " +
                   $"{_expiredEntitlement.ExpiresAtUtc.ToLocalTime():dd/MM/yyyy HH:mm}. " +
                   "Pulsa «Refrescar» con conexión o vuelve a activar la licencia.";
        return "Free. Pro requiere una licencia activada en este equipo.";
    }

    /// <summary>Si el entitlement caduca con el Builder abierto, Pro cae a Free.</summary>
    private bool RefreshEntitlementValidity()
    {
        if (_entitlement != null && _entitlement.ExpiresAtUtc <= DateTimeOffset.UtcNow)
        {
            _expiredEntitlement = _entitlement;
            _entitlement = null;
            _licenseStatus = LicenseStatusLine();
            Log("AVISO: el entitlement Pro ha caducado. El Builder pasa a Free hasta refrescar la licencia.");
            ApplyPlanUi();
            return false;
        }
        return true;
    }

    /// <summary>Refresco silencioso si quedan menos de 24 h y la API es real.</summary>
    private async Task AutoRefreshEntitlementAsync()
    {
        try
        {
            if (_isLab || _licenseApi.IsPlaceholder || _entitlementToken == null) return;
            var claims = _entitlement ?? _expiredEntitlement;
            if (claims == null || claims.ExpiresAtUtc - DateTimeOffset.UtcNow > TimeSpan.FromHours(24))
                return;
            var jwt = await _licenseApi.RefreshAsync(
                _entitlementToken, DeviceIdentity.GetDeviceIdHash());
            if (AcceptEntitlement(jwt, "refrescado automáticamente"))
                Log($"Licencia refrescada automáticamente: {LicenseStatusLine()}");
        }
        catch (Exception ex)
        {
            Log($"AVISO: no se pudo refrescar la licencia automáticamente: {ex.Message}");
        }
    }

    /// <summary>Verifica un entitlement recién recibido; solo entonces concede Pro.</summary>
    private bool AcceptEntitlement(string jwt, string how)
    {
        var result = _entitlementVerifier.Verify(jwt, DeviceIdentity.GetDeviceIdHash());
        if (!result.IsValid || result.Claims == null)
        {
            _licenseStatus = "Entitlement rechazado: " + result.ErrorMessage;
            ApplyPlanUi();
            return false;
        }
        _entitlement = result.Claims;
        _expiredEntitlement = null;
        _entitlementToken = jwt.Trim();
        try { EntitlementStore.Save(_entitlementToken); }
        catch (Exception ex)
        {
            Log($"AVISO: no se pudo guardar el entitlement con DPAPI ({ex.Message}). " +
                "Pro estará activo en esta sesión, pero habrá que reactivar al reabrir.");
        }
        _licenseStatus = LicenseStatusLine();
        Log($"Licencia {how}: {LicenseStatusLine()}");
        ApplyPlanUi();
        return true;
    }

    private async void ActivateLicense_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy)
        {
            MessageBox.Show("Hay una operación en curso. Espera a que termine.", "ZeroDeploy Builder", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }
        if (_isLab)
        {
            MessageBox.Show("Estás en modo LAB (laboratorio interno). La activación comercial no se usa aquí; " +
                            "cierra el Builder, retira lab-mode.json / ZERODEPLOY_LAB y vuelve a abrirlo para activar una licencia real.",
                "Modo LAB", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }
        var licenseKey = TxtLicenseKey.Password.Trim();
        if (string.IsNullOrWhiteSpace(licenseKey))
        {
            MessageBox.Show("Escribe la clave de licencia y pulsa «Activar licencia».",
                "Activar licencia", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }
        BtnActivateLicense.IsEnabled = false;
        try
        {
            var jwt = await _licenseApi.ActivateAsync(
                licenseKey, DeviceIdentity.GetDeviceIdHash(), BuilderVersion);
            // La clave no se guarda ni se registra: se limpia de la UI.
            TxtLicenseKey.Clear();
            if (!AcceptEntitlement(jwt, "activada"))
                MessageBox.Show(_licenseStatus, "Activar licencia",
                    MessageBoxButton.OK, MessageBoxImage.Warning);
            else
                await SaveAndSyncAsync();
        }
        catch (Exception ex)
        {
            _licenseStatus = ex.Message;
            ApplyPlanUi();
            MessageBox.Show(ex.Message, "Activar licencia",
                MessageBoxButton.OK, MessageBoxImage.Warning);
        }
        finally { BtnActivateLicense.IsEnabled = true; }
    }

    private async void RefreshLicense_Click(object sender, RoutedEventArgs e)
    {
        if (_isLab || _entitlementToken == null)
        {
            MessageBox.Show(_isLab
                ? "Estás en modo LAB: no hay licencia comercial que refrescar."
                : "Todavía no hay ninguna licencia activada en este equipo que refrescar.",
                "Refrescar licencia", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }
        BtnRefreshLicense.IsEnabled = false;
        try
        {
            var jwt = await _licenseApi.RefreshAsync(
                _entitlementToken, DeviceIdentity.GetDeviceIdHash());
            if (!AcceptEntitlement(jwt, "refrescada"))
                MessageBox.Show(_licenseStatus, "Refrescar licencia",
                    MessageBoxButton.OK, MessageBoxImage.Warning);
        }
        catch (Exception ex)
        {
            _licenseStatus = ex.Message;
            ApplyPlanUi();
            MessageBox.Show(ex.Message, "Refrescar licencia",
                MessageBoxButton.OK, MessageBoxImage.Warning);
        }
        finally { BtnRefreshLicense.IsEnabled = true; }
    }

    private async void DeactivateLicense_Click(object sender, RoutedEventArgs e)
    {
        if (_isLab || _entitlementToken == null)
        {
            MessageBox.Show(_isLab
                ? "Estás en modo LAB: no hay licencia comercial que desactivar."
                : "No hay ninguna licencia activada en este equipo.",
                "Desactivar licencia", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }
        var confirm = MessageBox.Show(
            "Se eliminará el entitlement guardado en este equipo y el Builder pasará a Free.\n\n" +
            "La licencia en sí no se cancela; podrás volver a activarla con tu clave. " +
            "Los USB ya creados no cambian.\n\n¿Desactivar en este equipo?",
            "Desactivar licencia", MessageBoxButton.YesNo, MessageBoxImage.Question);
        if (confirm != MessageBoxResult.Yes) return;
        EntitlementStore.Delete();
        _entitlement = null;
        _expiredEntitlement = null;
        _entitlementToken = null;
        _licenseStatus = LicenseStatusLine();
        ApplyPlanUi();
        Log("Licencia desactivada en este equipo. Plan Free.");
        await SaveAndSyncAsync();
    }

    private void RefreshSidebarBranding()
    {
        // En Free la marca visible es siempre ZeroDeploy, aunque la
        // configuración conserve valores de marca blanca para Pro.
        var logoPath = HasFeature(ZeroDeployPlan.WhiteLabelFeature) ? _config.Branding.LogoPath : ZeroDeployPlan.DefaultLogoPath;
        var logoFull = Path.IsPathRooted(logoPath) ? logoPath : Path.Combine(_rootDir, logoPath);
        if (!File.Exists(logoFull))
            logoFull = Path.Combine(_rootDir, "Assets", "zerodeploy-default.png");
        if (File.Exists(logoFull))
        {
            try
            {
                var bmp = new BitmapImage();
                bmp.BeginInit(); bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.UriSource = new Uri(logoFull, UriKind.Absolute); bmp.EndInit(); bmp.Freeze();
                SidebarLogo.Source = bmp;
                SidebarLogo.Visibility = Visibility.Visible;
            }
            catch { }
        }
    }

    private void ApplyAppEditorPlanState()
    {
        var pro = HasFeature(ZeroDeployPlan.CustomAppsFeature);
        TxtAppName.IsEnabled = pro;
        TxtAppDesc.IsEnabled = pro;
        CmbAppType.IsEnabled = pro;
        TxtAppLocalPath.IsEnabled = pro;
        BtnBrowseAppFile.IsEnabled = pro;
        TxtAppArgs.IsEnabled = pro;
        TxtAppWinget.IsEnabled = pro;
        TxtAppChoco.IsEnabled = pro;
        // Categoría, selección por defecto y timeout sí se pueden ajustar en Free.
        CmbAppCategory.IsEnabled = true;
        ChkAppDefaultSelected.IsEnabled = true;
        TxtAppTimeout.IsEnabled = true;
    }

    private void ApplyPlanUi()
    {
        var whiteLabel = HasFeature(ZeroDeployPlan.WhiteLabelFeature);
        var domain = HasFeature(ZeroDeployPlan.DomainFeature);
        var customApps = HasFeature(ZeroDeployPlan.CustomAppsFeature);
        var desktopFiles = HasFeature(ZeroDeployPlan.DesktopFilesFeature);
        var supplier = HasFeature(ZeroDeployPlan.UsbSupplierFeature) && UsbModeAllowed("supplier");
        var endUser = HasFeature(ZeroDeployPlan.UsbEndUserFeature) && UsbModeAllowed("enduser");
        var pro = IsPro;

        PlanBadgeText.Text = _isLab ? "LAB · Pro (laboratorio)" : PlanLabel;
        PlanDescriptionText.Text = _isLab
            ? "LABORATORIO INTERNO: todo desbloqueado para pruebas. No es una licencia comercial; perfiles y USB van marcados LAB."
            : pro
                ? $"{PlanLabel} activo en este equipo. Funciones según tu licencia: " +
                  $"{string.Join(", ", _entitlement!.Features)}."
                : "USB de taller, apps del catálogo Winget, backup básico de carpetas al USB y máximo 10 despliegues por USB. Sin dominio ni marca blanca.";
        LicenseStatusText.Text = _licenseStatus.Length > 0 ? _licenseStatus : LicenseStatusLine();
        LicenseApiNoteText.Text = _isLab
            ? "Modo LAB: la activación comercial está deshabilitada en esta sesión."
            : _licenseApi.IsPlaceholder
                ? $"API de licencias aún no desplegada ({LicenseApiClient.PlaceholderApiBase} es un placeholder no activo): la activación se rechazará sin enviar nada."
                : "La clave no se guarda: solo el entitlement firmado (72 h), protegido con DPAPI para tu usuario.";
        TxtLicenseKey.IsEnabled = !_isLab;
        BtnActivateLicense.IsEnabled = !_isLab;
        BtnRefreshLicense.IsEnabled = !_isLab && _entitlementToken != null;
        BtnDeactivateLicense.IsEnabled = !_isLab && _entitlementToken != null;

        // Marca blanca + dominio (features separadas). Sin la feature se
        // conservan los valores escritos, pero deshabilitados y fuera
        // del paquete/perfil firmado.
        TxtCompanyName.IsEnabled = whiteLabel;
        TxtDefaultDomain.IsEnabled = domain;
        TxtLogoPath.IsEnabled = whiteLabel;
        BtnBrowseLogo.IsEnabled = whiteLabel;
        TxtAccentColor.IsEnabled = whiteLabel;
        TxtTitle.IsEnabled = whiteLabel;
        TxtSubtitle.IsEnabled = whiteLabel;
        BrandingProNote.Visibility = whiteLabel && domain ? Visibility.Collapsed : Visibility.Visible;
        try
        {
            AccentSwatch.Background = new SolidColorBrush((Color)ColorConverter.ConvertFromString(
                whiteLabel ? TxtAccentColor.Text : ZeroDeployPlan.DefaultAccentColor));
        }
        catch { }

        // Archivos de escritorio personalizados (feature desktop-files).
        DesktopFilesListBox.IsEnabled = desktopFiles;
        BtnAddDesktopFile.IsEnabled = desktopFiles;
        BtnRemoveDesktopFile.IsEnabled = desktopFiles;

        // Apps: sin custom-apps solo catálogo predefinido Winget.
        BtnAddApp.Content = customApps ? "Añadir aplicación" : "Añadir del catálogo";
        AppsProNote.Visibility = customApps ? Visibility.Collapsed : Visibility.Visible;
        ApplyAppEditorPlanState();

        // Tipo de USB: Free = solo taller, 10 despliegues, sin caducidad.
        // Pro: modos según features/límites del entitlement.
        UsbModeSupplier.IsEnabled = supplier;
        UsbModeEndUser.IsEnabled = endUser;
        UsbProNote.Visibility = supplier && endUser ? Visibility.Collapsed : Visibility.Visible;
        UsbModeWorkshopHint.Text = pro
            ? "El técnico elige aplicaciones en WinPE. Sin límite salvo que lo actives abajo o lo fije tu licencia."
            : "El técnico elige aplicaciones en WinPE. En Free: fijo, máximo 10 despliegues por USB.";
        if (!pro)
        {
            UsbModeWorkshop.IsChecked = true;
            ChkUsbMaxInstallations.IsChecked = true;
            TxtUsbMaxInstallations.Text = ZeroDeployPlan.FreeMaxDeployments.ToString(CultureInfo.InvariantCulture);
            ChkUsbExpiry.IsChecked = false;
        }
        else if ((UsbModeSupplier.IsChecked == true && !supplier) ||
                 (UsbModeEndUser.IsChecked == true && !endUser))
        {
            UsbModeWorkshop.IsChecked = true;
        }
        ChkUsbMaxInstallations.IsEnabled = pro;
        TxtUsbMaxInstallations.IsEnabled = pro && ChkUsbMaxInstallations.IsChecked == true;
        ChkUsbExpiry.IsEnabled = pro;
        DateUsbExpiry.IsEnabled = pro && ChkUsbExpiry.IsChecked == true;

        // Backup: básico sin backup-pro, completo con la feature.
        ApplyBackupPlanState();

        RefreshSidebarBranding();
        UpdateUsbProfileSummary();
    }

    /// <summary>Modo USB permitido por los límites del entitlement (si los trae).</summary>
    private bool UsbModeAllowed(string mode)
    {
        if (_isLab) return true;
        var allowed = _entitlement?.Limits.AllowedUsbModes;
        return allowed == null || allowed.Count == 0 ||
               allowed.Contains(mode, StringComparer.OrdinalIgnoreCase);
    }

    /// <summary>Apps que realmente viajan en el paquete según las features.</summary>
    private List<AppItem> IncludedApps() =>
        HasFeature(ZeroDeployPlan.CustomAppsFeature)
            ? _apps.ToList()
            : _apps.Where(ZeroDeployPlan.IsFreeCatalogApp).ToList();

    private (string CompanyName, string AccentColor) EffectiveBranding() =>
        HasFeature(ZeroDeployPlan.WhiteLabelFeature)
            ? (_config.Branding.CompanyName, _config.Branding.AccentColor)
            : (ZeroDeployPlan.DefaultCompanyName, ZeroDeployPlan.DefaultAccentColor);

    /// <summary>
    /// Features que viajan firmadas en el perfil USB: solo las que el
    /// entitlement concede (o Free/LAB) y que este USB realmente usa.
    /// </summary>
    private List<string> PlanFeatures(List<AppItem> includedApps, BackupConfig effectiveBackup)
    {
        var features = new List<string> { ZeroDeployPlan.UsbWorkshopFeature };
        if (!IsPro)
        {
            features.Add(ZeroDeployPlan.WingetCatalogFeature);
            if (effectiveBackup.Enabled) features.Add(ZeroDeployPlan.BackupBasicFeature);
            return features;
        }

        var mode = SelectedUsbMode;
        if (mode == "supplier" && HasFeature(ZeroDeployPlan.UsbSupplierFeature))
            features.Add(ZeroDeployPlan.UsbSupplierFeature);
        if (mode == "enduser" && HasFeature(ZeroDeployPlan.UsbEndUserFeature))
            features.Add(ZeroDeployPlan.UsbEndUserFeature);
        if (mode != "workshop" && HasFeature(ZeroDeployPlan.OfflinePreissueFeature))
            features.Add(ZeroDeployPlan.OfflinePreissueFeature);
        if (HasFeature(ZeroDeployPlan.OemDriversFeature))
            features.Add(ZeroDeployPlan.OemDriversFeature);
        if (HasFeature(ZeroDeployPlan.WhiteLabelFeature))
            features.Add(ZeroDeployPlan.WhiteLabelFeature);
        if (effectiveBackup.Enabled)
        {
            features.Add(ZeroDeployPlan.BackupBasicFeature);
            if (effectiveBackup.HasProOptions && HasBackupPro)
                features.Add(ZeroDeployPlan.BackupProFeature);
        }
        if (!string.IsNullOrWhiteSpace(_config.DefaultDomain) &&
            HasFeature(ZeroDeployPlan.DomainFeature))
            features.Add(ZeroDeployPlan.DomainFeature);
        if (includedApps.Any(a => !ZeroDeployPlan.IsFreeCatalogApp(a)) &&
            HasFeature(ZeroDeployPlan.CustomAppsFeature))
            features.Add(ZeroDeployPlan.CustomAppsFeature);
        var desktopDir = Path.Combine(_rootDir, "Installers", "DesktopFiles");
        if (Directory.Exists(desktopDir) && Directory.GetFiles(desktopDir).Length > 0 &&
            HasFeature(ZeroDeployPlan.DesktopFilesFeature))
            features.Add(ZeroDeployPlan.DesktopFilesFeature);
        return features;
    }

    private string PackDir => Path.Combine(_rootDir, "ZeroDeployPack");
    private string WindowsEsdPath => Path.Combine(PackDir, "sources", "install.esd");
    private string WindowsWimPath => Path.Combine(PackDir, "sources", "install.wim");
    private string BootWimPath => Path.Combine(PackDir, "boot", "boot.wim");
    private string BootSdiPath => Path.Combine(PackDir, "boot", "boot.sdi");
    private string ApplyImageScriptPath => Path.Combine(_rootDir, "DeployEngine", "WinPE", "Apply-ZeroDeployImage.ps1");
    private string WinPeHtaPath => Path.Combine(_rootDir, "DeployEngine", "WinPE", "ZeroDeploy-WinPE.hta");
    private string UsbSigningKeyPath => Path.Combine(_rootDir, ".zerodeploy-usb-signing-key.pkcs8");
    private string UsbPublicKeyPath => Path.Combine(_rootDir, "usb-profile-public-key.txt");
    private string UsbProfilePath => Path.Combine(_rootDir, "usb-profile.json");
    private string UsbEntitlementPath => Path.Combine(_rootDir, "entitlement.jwt");
    private string OfflineTokensPath => Path.Combine(_rootDir, "offline-deployment-tokens.json");
    private string BootPublicKeyFingerprintPath => Path.Combine(PackDir, "boot", "usb-public-key.sha256");


    private static bool FileReady(string path)
    {
        try { return File.Exists(path) && new FileInfo(path).Length > 0; }
        catch { return false; }
    }

    private bool IsWinPeStale()
    {
        if (!FileReady(BootWimPath)) return false;
        var bootTime = File.GetLastWriteTimeUtc(BootWimPath);
        var winPeInputs = new[]
        {
            ApplyImageScriptPath, WinPeHtaPath,
            Path.Combine(_rootDir, "DeployEngine", "WinPE", "ZeroDeploy-Backup.ps1"),
            Path.Combine(_rootDir, "DeployEngine", "WinPE", "Restore-ZeroDeployBackup.ps1"),
            Path.Combine(_rootDir, "DeployEngine", "WinPE", "Generate-Autounattend.ps1"),
            Path.Combine(_rootDir, "DeployEngine", "WinPE", "ZeroDeploy-Licensing.ps1"),
            Path.Combine(_rootDir, "DeployEngine", "Drivers", "Get-ZeroDeployDrivers.ps1"),
            Path.Combine(_rootDir, "DeployEngine", "Build-WinPE.ps1")
        };
        foreach (var input in winPeInputs)
        {
            if (FileReady(input) && File.GetLastWriteTimeUtc(input) > bootTime) return true;
        }
        var winPeDriversDir = Path.Combine(_rootDir, "DeployEngine", "Drivers", "WinPE");
        if (Directory.Exists(winPeDriversDir) &&
            Directory.GetFiles(winPeDriversDir, "*.inf", SearchOption.AllDirectories)
                .Any(f => File.GetLastWriteTimeUtc(f) > bootTime)) return true;

        // La clave pública que verifica el perfil USB va fijada dentro de boot.wim.
        // Si cambia la clave del Builder, hay que reconstruir WinPE.
        try
        {
            EnsureUsbSigningKey();
            var expected = ComputeFileSha256Hex(UsbPublicKeyPath);
            if (!FileReady(BootPublicKeyFingerprintPath)) return true;
            if (!string.Equals(File.ReadAllText(BootPublicKeyFingerprintPath).Trim(), expected, StringComparison.OrdinalIgnoreCase))
                return true;
            // Claves públicas de licencia + endpoint fijados en boot.wim:
            // si la config pública local cambia, hay que reconstruir.
            var keysPath = Path.Combine(_rootDir, "entitlement-public-keys.json");
            var keysFingerprint = Path.Combine(PackDir, "boot", "entitlement-public-keys.sha256");
            if (FileReady(keysPath) &&
                (!FileReady(keysFingerprint) ||
                 !string.Equals(File.ReadAllText(keysFingerprint).Trim(),
                     ComputeFileSha256Hex(keysPath), StringComparison.OrdinalIgnoreCase)))
                return true;
            var apiMarker = Path.Combine(PackDir, "boot", "licensing-api-base.txt");
            var expectedApi = _licenseApi.IsPlaceholder ? string.Empty : _licenseApi.ApiBaseUrl;
            var actualApi = FileReady(apiMarker) ? File.ReadAllText(apiMarker).Trim() : string.Empty;
            return !string.Equals(actualApi, expectedApi, StringComparison.OrdinalIgnoreCase);
        }
        catch
        {
            return true;
        }
    }

    private static string ComputeFileSha256Hex(string path)
        => Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(path))).ToLowerInvariant();

    private bool NeedsWinPeBuild() => !FileReady(BootWimPath) || !FileReady(BootSdiPath) || IsWinPeStale();

    private string SelectedUsbMode =>
        UsbModeSupplier?.IsChecked == true ? "supplier" :
        UsbModeEndUser?.IsChecked == true ? "enduser" : "workshop";

    private static string UsbModeLabel(string mode) => mode switch
    {
        "supplier" => "Proveedor",
        "enduser" => "Usuario final",
        _ => "Taller / técnicos"
    };

    private void LoadUsbProfileControls()
    {
        _config.UsbProfile ??= new UsbProfileConfig();
        var mode = (_config.UsbProfile.Mode ?? "workshop").Trim().ToLowerInvariant();
        UsbModeWorkshop.IsChecked = mode == "workshop";
        UsbModeSupplier.IsChecked = mode == "supplier";
        UsbModeEndUser.IsChecked = mode == "enduser";
        if (UsbModeWorkshop.IsChecked != true && UsbModeSupplier.IsChecked != true && UsbModeEndUser.IsChecked != true)
            UsbModeWorkshop.IsChecked = true;

        ChkUsbMaxInstallations.IsChecked = _config.UsbProfile.MaxInstallations.HasValue;
        TxtUsbMaxInstallations.Text = (_config.UsbProfile.MaxInstallations ?? 10).ToString(CultureInfo.InvariantCulture);
        TxtUsbMaxInstallations.IsEnabled = ChkUsbMaxInstallations.IsChecked == true;

        DateTime? expiry = null;
        if (DateTime.TryParseExact(_config.UsbProfile.ExpiresOn, "yyyy-MM-dd", CultureInfo.InvariantCulture,
                DateTimeStyles.None, out var parsed))
            expiry = parsed;
        ChkUsbExpiry.IsChecked = expiry.HasValue;
        DateUsbExpiry.SelectedDate = expiry ?? DateTime.Today.AddMonths(3);
        DateUsbExpiry.IsEnabled = ChkUsbExpiry.IsChecked == true;
        UpdateUsbProfileSummary();
    }

    private void UsbMode_Changed(object sender, RoutedEventArgs e)
    {
        if (!_uiReady) return;
        var mode = SelectedUsbMode;
        var modeFeature = mode == "supplier" ? ZeroDeployPlan.UsbSupplierFeature
            : mode == "enduser" ? ZeroDeployPlan.UsbEndUserFeature : null;
        if (modeFeature != null && (!HasFeature(modeFeature) || !UsbModeAllowed(mode)))
        {
            UsbModeWorkshop.IsChecked = true;
            Log($"Modo USB {UsbModeLabel(mode)} no incluido en tu plan/licencia; se mantiene taller.");
            return;
        }
        // Proveedor/usuario necesitan al menos un límite: si no hay ninguno, se propone 10 instalaciones.
        if (SelectedUsbMode != "workshop" &&
            ChkUsbMaxInstallations.IsChecked != true && ChkUsbExpiry.IsChecked != true)
        {
            ChkUsbMaxInstallations.IsChecked = true;
            if (string.IsNullOrWhiteSpace(TxtUsbMaxInstallations.Text)) TxtUsbMaxInstallations.Text = "10";
        }
        // Proveedor/usuario fuerzan cuenta local temporal + cambio
        // obligatorio; se refleja al momento en el paso 1.
        UpdateLocalAccountUi();
        UpdateUsbProfileSummary();
    }

    private void UsbLimits_Changed(object sender, RoutedEventArgs e)
    {
        if (!_uiReady || TxtUsbMaxInstallations == null || DateUsbExpiry == null) return;
        TxtUsbMaxInstallations.IsEnabled = ChkUsbMaxInstallations.IsChecked == true;
        DateUsbExpiry.IsEnabled = ChkUsbExpiry.IsChecked == true;
        UpdateUsbProfileSummary();
    }

    private void UsbLimits_Changed(object sender, SelectionChangedEventArgs e) { if (_uiReady) UpdateUsbProfileSummary(); }

    private (string Mode, int? MaxInstallations, DateTime? ExpiresOn) ReadUsbProfileControls(bool validate)
    {
        if (!IsPro)
        {
            // Free, siempre: taller + máximo 10 despliegues + sin caducidad.
            // Se impone aquí aunque la UI se manipule, y WinPE lo re-verifica
            // contra el perfil firmado v2.
            return ("workshop", ZeroDeployPlan.FreeMaxDeployments, null);
        }

        var mode = SelectedUsbMode;
        var modeFeature = mode == "supplier" ? ZeroDeployPlan.UsbSupplierFeature
            : mode == "enduser" ? ZeroDeployPlan.UsbEndUserFeature : null;
        if (modeFeature != null && (!HasFeature(modeFeature) || !UsbModeAllowed(mode)))
        {
            if (validate)
                throw new InvalidOperationException(
                    $"El modo USB {UsbModeLabel(mode)} no está incluido en tu licencia {PlanLabel}.");
            mode = "workshop";
        }
        int? max = null;
        if (ChkUsbMaxInstallations.IsChecked == true)
        {
            if (!int.TryParse(TxtUsbMaxInstallations.Text.Trim(), NumberStyles.Integer,
                    CultureInfo.InvariantCulture, out var parsed) || parsed < 1 || parsed > 100000)
            {
                if (validate) throw new InvalidOperationException("El límite de instalaciones del USB debe ser un número entre 1 y 100000.");
            }
            else max = parsed;
        }

        DateTime? expiry = null;
        if (ChkUsbExpiry.IsChecked == true)
        {
            expiry = DateUsbExpiry.SelectedDate?.Date;
            if (validate && (!expiry.HasValue || expiry.Value < DateTime.Today))
                throw new InvalidOperationException("Elige una fecha de caducidad del USB que sea hoy o posterior.");
        }

        // Límite del entitlement: ningún USB puede superar el máximo de
        // instalaciones por USB de la licencia; sin límite elegido, se
        // aplica el de la licencia (nunca "ilimitado" por encima de él).
        var licenseCap = _isLab ? null : _entitlement?.Limits.MaxInstallationsPerUsb;
        if (licenseCap is > 0)
        {
            if (!max.HasValue) max = licenseCap;
            else if (max.Value > licenseCap.Value)
            {
                if (validate)
                    throw new InvalidOperationException(
                        $"Tu licencia {PlanLabel} permite como máximo {licenseCap} instalaciones por USB.");
                max = licenseCap;
            }
        }

        if (validate && mode != "workshop" && !max.HasValue && !expiry.HasValue)
        {
            throw new InvalidOperationException(
                $"Un USB de {UsbModeLabel(mode).ToLowerInvariant()} debe llevar límite de instalaciones, fecha de caducidad o ambos.");
        }

        return (mode, max, expiry);
    }

    private List<AppItem> FixedUsbApps() => IncludedApps()
        .Where(a => a.IsDefaultSelected || string.Equals(a.Category, "Mandatory", StringComparison.OrdinalIgnoreCase))
        .ToList();

    private void UpdateUsbProfileSummary()
    {
        if (!_uiReady || UsbProfileSummaryText == null) return;
        try
        {
            var (mode, max, expiry) = ReadUsbProfileControls(validate: false);
            var fixedApps = FixedUsbApps();
            var appsText = mode == "workshop"
                ? HasFeature(ZeroDeployPlan.CustomAppsFeature)
                    ? "En WinPE el técnico podrá elegir aplicaciones del catálogo."
                    : "En WinPE el técnico podrá elegir aplicaciones del catálogo predefinido Winget."
                : fixedApps.Count == 0
                    ? "Aplicaciones fijas: ninguna marcada. Marca apps como incluidas en la pestaña Aplicaciones."
                    : $"Aplicaciones fijas: {string.Join(", ", fixedApps.Select(a => a.Name))}. No se podrán cambiar en WinPE.";
            var limitText = (max, expiry) switch
            {
                (not null, not null) => $"Límite: {max} instalaciones y caducidad el {expiry:dd/MM/yyyy}.",
                (not null, null) => $"Límite: {max} instalaciones.",
                (null, not null) => $"Caducidad: {expiry:dd/MM/yyyy}.",
                _ => mode == "workshop" ? "Sin límite de instalaciones ni caducidad." : "Falta un límite obligatorio."
            };
            var excluded = _apps.Count - IncludedApps().Count;
            var excludedText = excluded > 0
                ? $" {excluded} app(s) personalizada(s) quedan fuera (sin la función custom-apps en tu plan)."
                : string.Empty;
            UsbProfileSummaryText.Text = $"Plan {PlanLabel}. {UsbModeLabel(mode)}. {appsText} {limitText}{excludedText} {BackupSummaryLine()} {LocalAccountSummaryLine(mode)} El perfil irá firmado y WinPE rechazará cambios no autorizados.";
            UpdateUsbRestrictionUi(mode, max, expiry);
        }
        catch
        {
            UsbProfileSummaryText.Text = "Revisa el tipo de USB y sus límites.";
            UpdateUsbRestrictionUi(SelectedUsbMode, null, null);
        }
    }

    /// <summary>Restricciones de uso claras y validación en línea (paso 5).</summary>
    private void UpdateUsbRestrictionUi(string mode, int? max, DateTime? expiry)
    {
        if (UsbRestrictionText == null) return;
        string? error = null;
        if (!IsPro)
        {
            UsbRestrictionText.Text =
                $"Free: USB de taller con un máximo fijo de {ZeroDeployPlan.FreeMaxDeployments} despliegues por USB, sin fecha de caducidad. " +
                "El contador va en el perfil firmado; al agotarse, el USB dejará de desplegar. Los límites a medida y los modos proveedor/usuario son Pro.";
        }
        else if (mode == "workshop")
        {
            var cap = _isLab ? null : _entitlement?.Limits.MaxInstallationsPerUsb;
            UsbRestrictionText.Text =
                $"{PlanLabel} · Taller: sin restricción obligatoria salvo la de tu licencia" +
                (cap is > 0 ? $" (máximo {cap} instalaciones por USB)" : "") +
                ". Puedes activar un máximo de instalaciones y/o una fecha de caducidad si quieres limitar más este USB." +
                (_isLab ? " USB LAB: no comercial." : "");
        }
        else
        {
            UsbRestrictionText.Text =
                $"{PlanLabel} · {UsbModeLabel(mode)}: es obligatorio fijar un máximo de instalaciones, una fecha de caducidad o ambos. " +
                "Al alcanzarse el límite o la fecha, el USB dejará de desplegar." +
                (_isLab ? " USB LAB: no comercial." : "");
            if (!max.HasValue && !expiry.HasValue)
                error = "Falta la restricción obligatoria: activa el límite de instalaciones y/o la fecha de caducidad. Sin ella no se podrá crear el USB.";
        }
        if (IsPro && ChkUsbMaxInstallations.IsChecked == true && !max.HasValue)
            error = "El límite de instalaciones debe ser un número entre 1 y 100000.";
        if (IsPro && ChkUsbExpiry.IsChecked == true &&
            (!DateUsbExpiry.SelectedDate.HasValue || DateUsbExpiry.SelectedDate.Value.Date < DateTime.Today))
            error = "Elige una fecha de caducidad que sea hoy o posterior.";
        UsbLimitsValidationText.Text = error ?? string.Empty;
        UsbLimitsValidationText.Visibility = error == null ? Visibility.Collapsed : Visibility.Visible;
    }

    // ------------------------------------------------------------------
    // Backup opcional de perfil/datos antes de reinstalar (paso 3).
    // Free básico: carpetas principales a la partición de datos del USB,
    // sin cifrado ni extras. Pro completo: extras, disco externo/red UNC
    // y cifrado con contraseña. La contraseña de cifrado y las
    // credenciales de red NUNCA se piden ni se guardan aquí: se pedirán
    // en WinPE al copiar/restaurar. Lo que viaja al USB es siempre
    // BackupConfig.ToEffective(plan); la configuración deseada completa
    // se conserva en perfil/autoguardado aunque el plan sea Free.
    // ------------------------------------------------------------------

    private void LoadBackupControls()
    {
        var backup = _config.Backup ??= new BackupConfig();
        _loadingBackupControls = true;
        try
        {
            ChkBackupEnabled.IsChecked = backup.Enabled;
            ChkBackupDesktop.IsChecked = backup.Desktop;
            ChkBackupDocuments.IsChecked = backup.Documents;
            ChkBackupDownloads.IsChecked = backup.Downloads;
            ChkBackupPictures.IsChecked = backup.Pictures;
            ChkBackupVideos.IsChecked = backup.Videos;
            ChkBackupBookmarks.IsChecked = backup.BrowserBookmarks;
            ChkBackupOutlookSignatures.IsChecked = backup.OutlookSignatures;
            ChkBackupPrinters.IsChecked = backup.Printers;
            ChkBackupSafeSettings.IsChecked = backup.SafeSettings;
            var destination = BackupConfig.NormalizeDestination(backup.Destination);
            BackupDestUsb.IsChecked = destination == BackupConfig.DestinationUsbData;
            BackupDestExternal.IsChecked = destination == BackupConfig.DestinationExternalDisk;
            BackupDestNetwork.IsChecked = destination == BackupConfig.DestinationNetworkUnc;
            TxtBackupUncPath.Text = backup.NetworkUncPath ?? string.Empty;
            ChkBackupEncrypt.IsChecked = backup.EncryptWithPassword;
            ChkBackupRestore.IsChecked = backup.RestoreAfterInstall;
        }
        finally { _loadingBackupControls = false; }
        ApplyBackupPlanState();
    }

    /// <summary>Configuración deseada tal como está en pantalla (con opciones Pro aunque el plan sea Free).</summary>
    private BackupConfig ReadBackupControls() => new()
    {
        Version = 1,
        Enabled = ChkBackupEnabled.IsChecked == true,
        Desktop = ChkBackupDesktop.IsChecked == true,
        Documents = ChkBackupDocuments.IsChecked == true,
        Downloads = ChkBackupDownloads.IsChecked == true,
        Pictures = ChkBackupPictures.IsChecked == true,
        Videos = ChkBackupVideos.IsChecked == true,
        BrowserBookmarks = ChkBackupBookmarks.IsChecked == true,
        OutlookSignatures = ChkBackupOutlookSignatures.IsChecked == true,
        Printers = ChkBackupPrinters.IsChecked == true,
        SafeSettings = ChkBackupSafeSettings.IsChecked == true,
        Destination = BackupDestExternal.IsChecked == true
            ? BackupConfig.DestinationExternalDisk
            : BackupDestNetwork.IsChecked == true
                ? BackupConfig.DestinationNetworkUnc
                : BackupConfig.DestinationUsbData,
        NetworkUncPath = TxtBackupUncPath.Text.Trim(),
        EncryptWithPassword = ChkBackupEncrypt.IsChecked == true,
        RestoreAfterInstall = ChkBackupRestore.IsChecked == true
    };

    /// <summary>Backup que realmente viajará en el USB según el plan actual.</summary>
    private BackupConfig EffectiveBackup() => ReadBackupControls().ToEffective(HasBackupPro);

    private void Backup_Changed(object sender, RoutedEventArgs e)
    {
        if (!_uiReady || _loadingBackupControls) return;
        ApplyBackupPlanState();
        UpdateUsbProfileSummary();
    }

    private void BackupUnc_TextChanged(object sender, TextChangedEventArgs e)
    {
        if (!_uiReady || _loadingBackupControls) return;
        UpdateBackupSummary();
        UpdateUsbProfileSummary();
    }

    /// <summary>Gating visible del paso 3: en Free, lo Pro queda deshabilitado pero conservado.</summary>
    private void ApplyBackupPlanState()
    {
        if (!_uiReady || ChkBackupEnabled == null || BackupProNote == null ||
            ChkBackupDesktop == null || ChkBackupDocuments == null ||
            ChkBackupDownloads == null || ChkBackupPictures == null ||
            ChkBackupVideos == null || ChkBackupBookmarks == null ||
            ChkBackupOutlookSignatures == null || ChkBackupPrinters == null ||
            ChkBackupSafeSettings == null || BackupDestUsb == null ||
            BackupDestExternal == null || BackupDestNetwork == null ||
            TxtBackupUncPath == null || ChkBackupEncrypt == null ||
            ChkBackupRestore == null) return;
        var pro = HasBackupPro;
        var enabled = ChkBackupEnabled.IsChecked == true;

        BackupProNote.Visibility = pro ? Visibility.Collapsed : Visibility.Visible;

        // Carpetas principales: Free y Pro, solo con el backup activado.
        ChkBackupDesktop.IsEnabled = enabled;
        ChkBackupDocuments.IsEnabled = enabled;
        ChkBackupDownloads.IsEnabled = enabled;
        ChkBackupPictures.IsEnabled = enabled;
        ChkBackupVideos.IsEnabled = enabled;

        // Extras, destinos alternativos y cifrado: solo Pro.
        ChkBackupBookmarks.IsEnabled = enabled && pro;
        ChkBackupOutlookSignatures.IsEnabled = enabled && pro;
        ChkBackupPrinters.IsEnabled = enabled && pro;
        ChkBackupSafeSettings.IsEnabled = enabled && pro;
        BackupDestUsb.IsEnabled = enabled;
        BackupDestExternal.IsEnabled = enabled && pro;
        BackupDestNetwork.IsEnabled = enabled && pro;
        TxtBackupUncPath.IsEnabled = enabled && pro && BackupDestNetwork.IsChecked == true;
        ChkBackupEncrypt.IsEnabled = enabled && pro;

        ChkBackupRestore.IsEnabled = enabled;
        UpdateBackupSummary();
    }

    private static string BackupDestinationLabel(BackupConfig effective) =>
        effective.Destination switch
        {
            BackupConfig.DestinationExternalDisk => "disco externo (se elegirá en WinPE)",
            BackupConfig.DestinationNetworkUnc => $"carpeta de red {effective.NetworkUncPath}",
            _ => "partición de datos del USB"
        };

    private static List<string> BackupItemLabels(BackupConfig backup)
    {
        var labels = new List<string>();
        if (backup.Desktop) labels.Add("Escritorio");
        if (backup.Documents) labels.Add("Documentos");
        if (backup.Downloads) labels.Add("Descargas");
        if (backup.Pictures) labels.Add("Imágenes");
        if (backup.Videos) labels.Add("Vídeos");
        if (backup.BrowserBookmarks) labels.Add("favoritos del navegador");
        if (backup.OutlookSignatures) labels.Add("firmas de Outlook");
        if (backup.Printers) labels.Add("impresoras");
        if (backup.SafeSettings) labels.Add("ajustes seguros");
        return labels;
    }

    /// <summary>
    /// Resumen del backup efectivo para el paso 3, el resumen del USB
    /// (paso 5) y la confirmación previa a crear el pendrive.
    /// </summary>
    private string BackupSummaryLine(bool detailed = false)
    {
        var desired = ReadBackupControls();
        var effective = desired.ToEffective(HasBackupPro);
        if (!effective.Enabled)
            return detailed
                ? "Backup: desactivado. No se copiará nada del equipo antes de reinstalar; los datos de su disco se perderán."
                : "Backup desactivado.";

        var items = BackupItemLabels(effective);
        var itemsText = items.Count == 0 ? "sin elementos elegidos" : string.Join(", ", items);
        var line = $"Backup activado ({(HasBackupPro ? "Pro" : "básico Free")}): {itemsText} → {BackupDestinationLabel(effective)}; " +
                   (effective.EncryptWithPassword
                       ? "cifrado con contraseña (se pedirá en WinPE, no se guarda aquí); "
                       : "sin cifrado; ") +
                   (effective.RestoreAfterInstall
                       ? "restaurar tras instalar Windows."
                       : "sin restauración automática (la copia quedará en el destino).");

        if (!HasBackupPro && desired.HasProOptions)
        {
            var excluded = new List<string>();
            var extraLabels = BackupItemLabels(new BackupConfig
            {
                Desktop = false, Documents = false, Downloads = false,
                BrowserBookmarks = desired.BrowserBookmarks,
                OutlookSignatures = desired.OutlookSignatures,
                Printers = desired.Printers,
                SafeSettings = desired.SafeSettings
            });
            if (extraLabels.Count > 0) excluded.Add(string.Join(", ", extraLabels));
            if (BackupConfig.NormalizeDestination(desired.Destination) != BackupConfig.DestinationUsbData)
                excluded.Add("destino externo/red");
            if (desired.EncryptWithPassword) excluded.Add("cifrado");
            line += $" En Free quedan fuera (Pro, se conservan en tu configuración): {string.Join("; ", excluded)}.";
        }
        return line;
    }

    private void UpdateBackupSummary()
    {
        if (!_uiReady || BackupSummaryText == null || BackupValidationText == null) return;
        BackupSummaryText.Text = BackupSummaryLine(detailed: true);
        var errors = ReadBackupControls().Validate(HasBackupPro);
        BackupValidationText.Text = string.Join("\n", errors);
        BackupValidationText.Visibility = errors.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    /// <summary>Bloquea guardar/crear el USB si el backup efectivo no es válido.</summary>
    private BackupConfig ValidateBackupControls()
    {
        var errors = ReadBackupControls().Validate(HasBackupPro);
        if (errors.Count > 0)
            throw new InvalidOperationException(string.Join("\n\n", errors));
        return EffectiveBackup();
    }

    // ==================================================================
    // Cuenta local del equipo desplegado (paso 1). Contrato completo y
    // limitación offline en Builder/README-LOCAL-ACCOUNT.md.
    // ==================================================================

    /// <summary>Clave DPAPI de la configuración actual (perfil o suelta).</summary>
    private string LocalAccountSecretKey =>
        string.IsNullOrWhiteSpace(_currentProfileId) ? "last-session" : _currentProfileId;

    private LocalAccountConfig ReadLocalAccountControls()
    {
        if (!_uiReady || TxtLocalAccountUsername == null) return _localAccount.Clone();
        _localAccount = new LocalAccountConfig
        {
            Username = TxtLocalAccountUsername.Text.Trim(),
            PasswordMode = LocalModeGenerated?.IsChecked == true
                ? LocalAccountConfig.GeneratedTemporaryMode
                : LocalAccountConfig.TechnicianDefinedMode,
            MustChangePassword = ChkLocalMustChange?.IsChecked == true
        };
        return _localAccount.Clone();
    }

    private void LoadLocalAccountControls(LocalAccountConfig config, string secretKey)
    {
        _localAccount = (config ?? new LocalAccountConfig()).Clone();
        _localAccount.Username = string.IsNullOrWhiteSpace(_localAccount.Username)
            ? LocalAccountConfig.DefaultUsername
            : _localAccount.Username.Trim();
        _localAccount.PasswordMode =
            LocalAccountConfig.NormalizePasswordMode(_localAccount.PasswordMode);
        // La temporal nunca se restaura: cada sesión/USB genera la suya
        // y exige copiarla y confirmarla de nuevo.
        ClearGeneratedLocalPassword();
        try { _technicianPassword = LocalAccountSecretStore.Load(secretKey); }
        catch { _technicianPassword = null; }

        _loadingLocalAccountControls = true;
        try
        {
            TxtLocalAccountUsername.Text = _localAccount.Username;
            LocalModeGenerated.IsChecked =
                _localAccount.PasswordMode == LocalAccountConfig.GeneratedTemporaryMode;
            LocalModeDefined.IsChecked = !LocalModeGenerated.IsChecked;
            ChkLocalMustChange.IsChecked = _localAccount.MustChangePassword;
            TxtLocalAccountPassword.Password = string.Empty;
        }
        finally { _loadingLocalAccountControls = false; }
        UpdateLocalAccountUi();
    }

    private void ClearGeneratedLocalPassword()
    {
        _generatedPassword = null;
        _generatedPasswordConfirmed = false;
        if (TxtGeneratedLocalPassword != null) TxtGeneratedLocalPassword.Text = string.Empty;
        if (ChkGeneratedPasswordConfirmed != null)
        {
            ChkGeneratedPasswordConfirmed.IsChecked = false;
            ChkGeneratedPasswordConfirmed.IsEnabled = false;
        }
        if (BtnCopyGeneratedLocalPassword != null)
            BtnCopyGeneratedLocalPassword.IsEnabled = false;
    }

    private void UpdateLocalAccountUi()
    {
        if (!_uiReady || LocalDefinedStatusText == null) return;
        var desired = ReadLocalAccountControls();
        var usbMode = SelectedUsbMode;
        var effective = desired.ToEffective(usbMode);
        // Temporal (elegida o forzada por proveedor/usuario) siempre
        // lleva cambio obligatorio, como fuerza WinPE al leerla.
        var forcedTemporary = LocalAccountConfig.IsSupplierOrEndUser(usbMode) ||
            effective.PasswordMode == LocalAccountConfig.GeneratedTemporaryMode;

        ChkLocalMustChange.IsEnabled = !forcedTemporary;
        if (forcedTemporary && ChkLocalMustChange.IsChecked != true)
        {
            _loadingLocalAccountControls = true;
            try { ChkLocalMustChange.IsChecked = true; }
            finally { _loadingLocalAccountControls = false; }
        }
        LocalMustChangeHint.Text =
            LocalAccountConfig.IsSupplierOrEndUser(usbMode)
                ? $"USB de {UsbModeLabel(usbMode).ToLowerInvariant()}: temporal generada y cambio obligatorio forzados, aunque arriba elijas otra cosa."
                : forcedTemporary
                    ? "Clave temporal: cambio obligatorio siempre."
                    : "En proveedor/usuario final se fuerza siempre.";

        var typed = TxtLocalAccountPassword.Password;
        LocalDefinedStatusText.Text =
            !string.IsNullOrEmpty(typed)
                ? "Clave escrita sin guardar todavía: se guardará cifrada con DPAPI en este equipo al pulsar «Guardar clave», guardar el perfil o crear el USB. Nunca va en claro a ningún JSON."
                : !string.IsNullOrEmpty(_technicianPassword)
                    ? "Hay una clave definida guardada cifrada con DPAPI en este equipo para esta configuración. Deja el campo vacío para usarla en USB de taller, o escribe otra para sustituirla."
                    : "Todavía no hay clave guardada en este equipo para esta configuración. Escríbela y guárdala, o genera una temporal.";

        var errors = LocalAccountErrors(effective, requirePasswordReady: false);
        LocalAccountStatusText.Text = string.Join("\n", errors);
        LocalAccountStatusText.Visibility =
            errors.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    /// <summary>
    /// Errores que impiden crear el USB por la cuenta local. Con
    /// requirePasswordReady también exige la clave lista: definida
    /// escrita/guardada DPAPI, o temporal generada + copia confirmada.
    /// </summary>
    private List<string> LocalAccountErrors(
        LocalAccountConfig effective, bool requirePasswordReady)
    {
        var errors = effective.Validate(SelectedUsbMode);
        if (!requirePasswordReady) return errors;

        if (effective.PasswordMode == LocalAccountConfig.GeneratedTemporaryMode)
        {
            if (string.IsNullOrEmpty(_generatedPassword))
                errors.Add(
                    "La cuenta local llevará una clave temporal generada, pero todavía no la has generado. " +
                    "Ve al paso 1, «Cuenta local del equipo desplegado», pulsa «Generar clave temporal», cópiala y confirma que la has guardado. Sin eso no se crea el USB.");
            else if (!_generatedPasswordConfirmed)
                errors.Add(
                    "Has generado la clave temporal de la cuenta local, pero falta confirmarla: cópiala/guardala en el paso 1 y marca «He copiado/guardado esta clave temporal…». No se podrá recuperar después de crear el USB.");
            else
                errors.AddRange(LocalAccountConfig.ValidatePassword(
                    _generatedPassword, effective.Username));
        }
        else
        {
            var typed = TxtLocalAccountPassword?.Password ?? string.Empty;
            var password = !string.IsNullOrEmpty(typed) ? typed : _technicianPassword;
            if (string.IsNullOrEmpty(password))
                errors.Add(
                    "La cuenta local de taller necesita la clave definida por el técnico. Escríbela en el paso 1 " +
                    "(se guardará cifrada con DPAPI en este equipo, nunca en claro) o cambia a clave temporal generada. No existe ninguna clave por defecto.");
            else
                errors.AddRange(LocalAccountConfig.ValidatePassword(
                    password, effective.Username));
        }
        return errors;
    }

    /// <summary>Valida la cuenta local para ese modo USB o lanza con el motivo.</summary>
    private LocalAccountConfig ValidateLocalAccountForUsb(string usbMode)
    {
        var effective = ReadLocalAccountControls().ToEffective(usbMode);
        var errors = LocalAccountErrors(effective, requirePasswordReady: true);
        if (errors.Count > 0)
            throw new InvalidOperationException(string.Join("\n\n", errors));
        return effective;
    }

    /// <summary>
    /// Clave que viajará cifrada en el perfil firmado. Solo se llama al
    /// firmar (guardar configuración/crear USB), nunca para guardar en
    /// perfil/autoguardado/exportación. La definida escrita se persiste
    /// entonces en DPAPI; la temporal no se persiste en ningún sitio.
    /// </summary>
    private string ResolveLocalAccountPassword(LocalAccountConfig effective)
    {
        if (effective.PasswordMode == LocalAccountConfig.GeneratedTemporaryMode)
        {
            if (string.IsNullOrEmpty(_generatedPassword) || !_generatedPasswordConfirmed)
                throw new InvalidOperationException(
                    "Falta generar y confirmar la copia de la clave temporal de la cuenta local (paso 1).");
            return _generatedPassword;
        }
        var typed = TxtLocalAccountPassword?.Password ?? string.Empty;
        var password = !string.IsNullOrEmpty(typed) ? typed : _technicianPassword;
        if (string.IsNullOrEmpty(password))
            throw new InvalidOperationException(
                "Falta la clave local definida por el técnico (paso 1). No existe ninguna clave por defecto.");
        return password;
    }

    /// <summary>Tras firmar: la definida queda en DPAPI y fuera de pantalla.</summary>
    private void PersistTechnicianPasswordAfterSigning(LocalAccountConfig effective)
    {
        if (effective.PasswordMode != LocalAccountConfig.TechnicianDefinedMode) return;
        var typed = TxtLocalAccountPassword?.Password ?? string.Empty;
        if (!string.IsNullOrEmpty(typed))
        {
            LocalAccountSecretStore.Save(LocalAccountSecretKey, typed);
            _technicianPassword = typed;
            if (TxtLocalAccountPassword != null) TxtLocalAccountPassword.Password = string.Empty;
            Log("Clave local definida guardada cifrada con DPAPI en este equipo (ligada a esta configuración; no va en perfil, autoguardado ni exportación).");
        }
        UpdateLocalAccountUi();
    }

    private string LocalAccountSummaryLine(string usbMode) =>
        ReadLocalAccountControls().SummaryLabel(usbMode) +
        "; la clave viaja solo protegida (unattend-base64) y firmada en usb-profile.json, nunca en claro.";

    private void LocalAccount_Changed(object sender, RoutedEventArgs e)
    {
        if (!_uiReady || _loadingLocalAccountControls) return;
        UpdateLocalAccountUi();
        UpdateUsbProfileSummary();
    }

    private void LocalAccount_Changed(object sender, TextChangedEventArgs e)
    {
        if (!_uiReady || _loadingLocalAccountControls) return;
        UpdateLocalAccountUi();
        UpdateUsbProfileSummary();
    }

    private void LocalAccountPassword_Changed(object sender, RoutedEventArgs e)
    {
        if (!_uiReady || _loadingLocalAccountControls) return;
        UpdateLocalAccountUi();
    }

    private void SaveLocalAccountPassword_Click(object sender, RoutedEventArgs e)
    {
        var desired = ReadLocalAccountControls();
        var typed = TxtLocalAccountPassword.Password;
        var errors = desired.Validate("workshop");
        errors.AddRange(LocalAccountConfig.ValidatePassword(typed, desired.Username));
        if (errors.Count > 0)
        {
            MessageBox.Show(string.Join("\n\n", errors), "Cuenta local",
                MessageBoxButton.OK, MessageBoxImage.Warning);
            return;
        }
        try
        {
            LocalAccountSecretStore.Save(LocalAccountSecretKey, typed);
            _technicianPassword = typed;
            TxtLocalAccountPassword.Password = string.Empty;
            UpdateLocalAccountUi();
            Log("Clave local definida guardada cifrada con DPAPI en este equipo. No se ha escrito en claro en ningún archivo.");
            MessageBox.Show(
                "Clave local guardada cifrada con DPAPI en este equipo, ligada a esta configuración.\n\n" +
                "No viaja en el perfil JSON, ni en el autoguardado, ni al exportar: en otro equipo o usuario habrá que reintroducirla.",
                "Cuenta local", MessageBoxButton.OK, MessageBoxImage.Information);
        }
        catch (Exception ex)
        {
            MessageBox.Show(ex.Message, "Cuenta local",
                MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private void ForgetLocalAccountPassword_Click(object sender, RoutedEventArgs e)
    {
        LocalAccountSecretStore.Delete(LocalAccountSecretKey);
        _technicianPassword = null;
        TxtLocalAccountPassword.Password = string.Empty;
        UpdateLocalAccountUi();
        Log("Clave local definida olvidada en este equipo (borrada del almacén DPAPI). Los USB ya creados no cambian.");
    }

    private void GenerateLocalAccountPassword_Click(object sender, RoutedEventArgs e)
    {
        _generatedPassword = LocalAccountConfig.GenerateTemporaryPassword();
        _generatedPasswordConfirmed = false;
        TxtGeneratedLocalPassword.Text = _generatedPassword;
        ChkGeneratedPasswordConfirmed.IsChecked = false;
        ChkGeneratedPasswordConfirmed.IsEnabled = true;
        BtnCopyGeneratedLocalPassword.IsEnabled = true;
        // Generar implica querer temporal en taller; en proveedor/
        // usuario ya viene forzada aunque el radio diga otra cosa.
        _loadingLocalAccountControls = true;
        try { LocalModeGenerated.IsChecked = true; }
        finally { _loadingLocalAccountControls = false; }
        UpdateLocalAccountUi();
        UpdateUsbProfileSummary();
        Log("Clave temporal de la cuenta local generada y mostrada en el paso 1. Cópiala y confirma que la has guardado: no se guarda en ningún sitio y sin confirmación no se crea el USB.");
    }

    private void CopyGeneratedLocalAccountPassword_Click(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrEmpty(_generatedPassword)) return;
        try
        {
            Clipboard.SetText(_generatedPassword);
            Log("Clave temporal copiada al portapapeles. Guárdala en tu gestor y marca la confirmación del paso 1.");
        }
        catch (Exception ex)
        {
            MessageBox.Show($"No se pudo copiar al portapapeles: {ex.Message}\n\nCópiala a mano desde el paso 1.",
                "Cuenta local", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
    }

    private void GeneratedPasswordConfirmed_Changed(object sender, RoutedEventArgs e)
    {
        if (!_uiReady || _loadingLocalAccountControls) return;
        _generatedPasswordConfirmed =
            ChkGeneratedPasswordConfirmed.IsChecked == true &&
            !string.IsNullOrEmpty(_generatedPassword);
        UpdateLocalAccountUi();
        UpdateUsbProfileSummary();
    }

    private RSA EnsureUsbSigningKey()
    {
        Directory.CreateDirectory(_rootDir);
        var rsa = RSA.Create(2048);
        if (File.Exists(UsbSigningKeyPath) && new FileInfo(UsbSigningKeyPath).Length > 0)
        {
            rsa.ImportPkcs8PrivateKey(File.ReadAllBytes(UsbSigningKeyPath), out _);
        }
        else
        {
            File.WriteAllBytes(UsbSigningKeyPath, rsa.ExportPkcs8PrivateKey());
            try
            {
                var info = new FileInfo(UsbSigningKeyPath);
                var security = info.GetAccessControl();
                security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
                security.AddAccessRule(new System.Security.AccessControl.FileSystemAccessRule(
                    System.Security.Principal.WindowsIdentity.GetCurrent().User!,
                    System.Security.AccessControl.FileSystemRights.FullControl,
                    System.Security.AccessControl.AccessControlType.Allow));
                info.SetAccessControl(security);
            }
            catch (Exception ex) { Log($"AVISO: no se pudo restringir la ACL de la clave de firma: {ex.Message}"); }
            Log("Clave de firma USB creada en la carpeta de trabajo (ACL solo para tu usuario). Protégela: quien la tenga puede firmar perfiles USB.");
        }

        // Formato CSP blob público: verificable desde PowerShell/.NET Framework en WinPE.
        using var csp = new RSACryptoServiceProvider();
        csp.ImportParameters(rsa.ExportParameters(false));
        File.WriteAllText(UsbPublicKeyPath, Convert.ToBase64String(csp.ExportCspBlob(false)));
        return rsa;
    }

    private static string Base64Url(byte[] bytes)
        => Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');

    // Perfil firmado v2: añade edición/plan, features y el catálogo de apps
    // permitido, para que WinPE pueda rechazar un USB Free manipulado
    // (otro modo, más de 10 despliegues, dominio o apps personalizadas).
    // Los perfiles v1 se rechazan en WinPE: hay que recrear el USB, y el
    // Builder reconstruye WinPE automáticamente al detectar el cambio.
    private static string CanonicalUsbProfile(
        string profileId, string mode, string issuedAtUtc, string expiresAtUtc,
        string maxInstallations, IEnumerable<string> fixedAppIds, string companyName, string accentColor,
        string edition, IEnumerable<string> features, IEnumerable<string> allowedAppIds)
    {
        var fields = new[]
        {
            "zerodeploy-usb-profile-v2", profileId, mode, issuedAtUtc, expiresAtUtc,
            maxInstallations, string.Join(",", fixedAppIds), companyName, accentColor,
            edition, string.Join(",", features), string.Join(",", allowedAppIds)
        };
        return string.Join(".", fields.Select(f => Base64Url(Encoding.UTF8.GetBytes(f ?? string.Empty))));
    }

    // Backup dentro del perfil USB firmado, sin romper la verificación
    // WinPE existente:
    //  - El canónico v2 y su firma NO cambian de formato (version sigue
    //    siendo 2): el WinPE actual verifica igual que antes e ignora los
    //    campos nuevos del JSON. Solo viaja además el token firmado
    //    backup-basic/backup-pro dentro de "features".
    //  - El detalle viaja en el objeto "backup" (versión efectiva según
    //    el plan, sin contraseña ni credenciales) firmado aparte en
    //    "backupSignature": RSA-SHA256-PKCS1 sobre
    //    ASCII(canónicoV2 + "." + canónicoBackup), con la misma clave.
    //  - Cuando WinPE lea el backup deberá: verificar primero la firma
    //    v2 como hoy, reconstruir canónicoBackup desde el objeto
    //    "backup" con el mismo orden/formato de abajo, verificar
    //    backupSignature con la clave pública fijada en boot.wim, y
    //    re-aplicar el gating (Free: solo carpetas a usb-data, sin
    //    cifrado/extras/red y sin token backup-pro) antes de copiar o
    //    borrar nada. Si falta backup/backupSignature, tratar como
    //    backup desactivado (USB creados antes de esta función).
    private static string CanonicalUsbBackup(BackupConfig effective)
    {
        var fields = new[]
        {
            "zerodeploy-usb-backup-v1",
            effective.Enabled ? "1" : "0",
            string.Join(",", effective.FolderKeys),
            string.Join(",", effective.ExtraKeys),
            effective.Destination,
            effective.NetworkUncPath,
            effective.EncryptWithPassword ? "1" : "0",
            effective.RestoreAfterInstall ? "1" : "0"
        };
        return string.Join(".", fields.Select(f => Base64Url(Encoding.UTF8.GetBytes(f ?? string.Empty))));
    }

    // Claims de licencia dentro del perfil USB, sin romper la
    // verificación WinPE v2 existente (mismo patrón que el backup):
    //  - Viajan solo claims necesarios: plan, source (default/
    //    entitlement/lab), lab, features usadas, límites firmados del
    //    entitlement, su caducidad, jti, kid y deviceBindingHash.
    //  - NUNCA viaja el entitlement JWT (es Bearer de refresco) ni la
    //    clave de licencia.
    //  - "entitlementSignature": RSA-SHA256-PKCS1 sobre
    //    ASCII(canónicoV2 + "." + canónicoEntitlement).
    //  - "reservation": usbIdHash (fórmula única DeviceIdHash/
    //    Get-ZDUsbIdHash, nunca la serie en claro; vacío si el perfil se
    //    firmó sin pendrive), modo, límite y caducidad, firmado en
    //    "reservationSignature". profileHash NO va dentro del archivo
    //    (sería circular): es el SHA256 de los bytes exactos de
    //    usb-profile.json ya escrito, la misma cuenta que hace WinPE con
    //    Get-FileHash; con él se pide el entitlement USB (scope=usb) que
    //    sí viaja como entitlement.jwt. El entitlement Builder y la
    //    clave de licencia nunca viajan. Un USB LAB lleva lab=true y
    //    edition "pro-lab": no es comercial y no llama a la API.
    private static string CanonicalUsbEntitlement(
        string edition, string source, bool lab, IEnumerable<string> features,
        string limitsJson, string entitlementExpiresAtUtc, string jwtId,
        string kid, string deviceBindingHash)
    {
        var fields = new[]
        {
            "zerodeploy-usb-entitlement-v1", edition, source, lab ? "1" : "0",
            string.Join(",", features), limitsJson, entitlementExpiresAtUtc,
            jwtId, kid, deviceBindingHash
        };
        return string.Join(".", fields.Select(f => Base64Url(Encoding.UTF8.GetBytes(f ?? string.Empty))));
    }

    private static string CanonicalUsbReservation(
        string usbIdHash, string profileId, string mode,
        string maxInstallations, string expiresAtUtc, string edition)
    {
        var fields = new[]
        {
            "zerodeploy-usb-reservation-v2", usbIdHash,
            profileId, mode, maxInstallations, expiresAtUtc, edition
        };
        return string.Join(".", fields.Select(f => Base64Url(Encoding.UTF8.GetBytes(f ?? string.Empty))));
    }

    // Cuenta local dentro del perfil USB firmado, sin romper la
    // verificación WinPE v2 existente (mismo patrón que el backup):
    //  - Contrato (el que WinPE ya consume, ver
    //    DeployEngine/WinPE/README-LOCAL-ACCOUNT.md): "localAccount":
    //    { username, passwordMode ("technician"|"temporary"),
    //    passwordProtected ("unattend-base64:…"), mustChangePassword }.
    //    Nunca la clave en claro ni conocida; sin campo password.
    //  - "localAccountSignature": RSA-SHA256-PKCS1 sobre
    //    ASCII(canónicoV2 + "." + canónicoLocalAccount). Además el
    //    manifiesto firmado cubre los bytes exactos de usb-profile.json.
    //  - Proveedor/usuario final: siempre temporary +
    //    mustChangePassword=true (ToEffective), con confirmación de
    //    copia obligatoria en el Builder antes de firmar/crear el USB.
    //  - WinPE debe verificar v2 y localAccountSignature, re-forzar
    //    temporal+mustChange en supplier/enduser, descifrar solo tras
    //    verificar, crear la cuenta sin registrar la clave en logs y
    //    fallar cerrado si localAccount falta o no verifica en un USB
    //    nuevo. Detalle y limitación offline:
    //    Builder/README-LOCAL-ACCOUNT.md.
    private void WriteSignedUsbProfile()
    {
        var (mode, max, expiryDate) = ReadUsbProfileControls(validate: true);
        var effectiveBackup = ValidateBackupControls();
        // Sin clave lista (definida guardada/escrita, o temporal
        // generada con copia confirmada) no se firma ningún perfil:
        // así tampoco "Guardar configuración" puede saltárselo.
        var effectiveLocalAccount = ValidateLocalAccountForUsb(mode);
        var localAccountPassword = ResolveLocalAccountPassword(effectiveLocalAccount);
        _config.UsbProfile = new UsbProfileConfig
        {
            Mode = mode,
            MaxInstallations = max,
            ExpiresOn = expiryDate?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)
        };

        var profileId = Guid.NewGuid().ToString("N");
        var issuedAt = DateTime.UtcNow;
        // Caducidad al final del día local elegido, guardada en UTC.
        var expiresAt = expiryDate.HasValue
            ? DateTime.SpecifyKind(expiryDate.Value.AddDays(1).AddTicks(-1), DateTimeKind.Local).ToUniversalTime()
            : (DateTime?)null;
        var includedApps = IncludedApps();
        var fixedIds = FixedUsbApps().Select(a => a.Id).Where(id => !string.IsNullOrWhiteSpace(id)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        var allowedIds = includedApps.Select(a => a.Id).Where(id => !string.IsNullOrWhiteSpace(id)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        var edition = EffectivePlan;
        var features = PlanFeatures(includedApps, effectiveBackup);
        var (effectiveCompany, effectiveAccent) = EffectiveBranding();
        var issuedText = issuedAt.ToString("o", CultureInfo.InvariantCulture);
        var expiresText = expiresAt?.ToString("o", CultureInfo.InvariantCulture) ?? string.Empty;
        var maxText = max?.ToString(CultureInfo.InvariantCulture) ?? string.Empty;
        var canonical = CanonicalUsbProfile(profileId, mode, issuedText, expiresText, maxText,
            fixedIds, effectiveCompany, effectiveAccent, edition, features, allowedIds);

        var licenseSource = _isLab ? "lab" : _entitlement != null ? "entitlement" : "default";
        var limitsJson = _entitlement?.Limits.RawJson ?? "{}";
        var entitlementExpiresText = _entitlement?.ExpiresAtUtc.ToString("o", CultureInfo.InvariantCulture) ?? string.Empty;
        var entitlementCanonical = CanonicalUsbEntitlement(
            edition, licenseSource, _isLab, features, limitsJson,
            entitlementExpiresText, _entitlement?.JwtId ?? string.Empty,
            _entitlement?.Kid ?? string.Empty,
            _entitlement?.DeviceBindingHash ?? string.Empty);
        var backupCanonical = CanonicalUsbBackup(effectiveBackup);
        var usbIdHash = _pendingUsbIdHash ?? string.Empty;
        var reservationCanonical = CanonicalUsbReservation(
            usbIdHash, profileId, mode, maxText, expiresText, edition);

        using var rsa = EnsureUsbSigningKey();
        var passwordProtected = UsbLocalAccountProtector.Protect(localAccountPassword);
        var localAccountCanonical = UsbLocalAccountProtector.CanonicalLocalAccount(
            effectiveLocalAccount.Username, effectiveLocalAccount.PasswordMode,
            passwordProtected, effectiveLocalAccount.MustChangePassword);
        var signature = rsa.SignData(Encoding.ASCII.GetBytes(canonical), HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        var backupSignature = rsa.SignData(
            Encoding.ASCII.GetBytes(canonical + "." + backupCanonical),
            HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        var entitlementSignature = rsa.SignData(
            Encoding.ASCII.GetBytes(canonical + "." + entitlementCanonical),
            HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        var reservationSignature = rsa.SignData(
            Encoding.ASCII.GetBytes(canonical + "." + reservationCanonical),
            HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        var localAccountSignature = rsa.SignData(
            Encoding.ASCII.GetBytes(canonical + "." + localAccountCanonical),
            HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        using var limitsDoc = JsonDocument.Parse(limitsJson);
        var envelope = new
        {
            version = 2,
            profileId,
            mode,
            issuedAtUtc = issuedText,
            expiresAtUtc = expiresText,
            maxInstallations = max,
            fixedAppIds = fixedIds,
            allowedAppIds = allowedIds,
            companyName = effectiveCompany,
            accentColor = effectiveAccent,
            edition,
            licenseSource,
            lab = _isLab,
            features,
            // Claims necesarios del entitlement (sin token ni clave).
            entitlement = new
            {
                plan = edition,
                source = licenseSource,
                lab = _isLab,
                features,
                entitlementFeatures = _entitlement?.Features ?? (IReadOnlyList<string>)features,
                limits = limitsDoc.RootElement.Clone(),
                expiresAtUtc = entitlementExpiresText,
                jwtId = _entitlement?.JwtId ?? string.Empty,
                kid = _entitlement?.Kid ?? string.Empty,
                deviceBindingHash = _entitlement?.DeviceBindingHash ?? string.Empty
            },
            entitlementSignatureAlgorithm = "RS256-PKCS1-CSPBLOB",
            entitlementSignature = Convert.ToBase64String(entitlementSignature),
            // Datos de reserva para WinPE/servidor (hashes, sin serie).
            reservation = new
            {
                // profileHash = SHA256(bytes exactos de este archivo); no
                // puede ir dentro. Ver SignedUsbProfileInfo.
                usbIdHash,
                profileId,
                mode,
                maxInstallations = max,
                expiresAtUtc = expiresText,
                edition,
                lab = _isLab
            },
            reservationSignatureAlgorithm = "RS256-PKCS1-CSPBLOB",
            reservationSignature = Convert.ToBase64String(reservationSignature),
            // Backup efectivo (sin secretos): la contraseña de cifrado y
            // las credenciales de red se piden en WinPE, nunca viajan.
            backup = new
            {
                version = effectiveBackup.Version,
                enabled = effectiveBackup.Enabled,
                desktop = effectiveBackup.Desktop,
                documents = effectiveBackup.Documents,
                downloads = effectiveBackup.Downloads,
                pictures = effectiveBackup.Pictures,
                videos = effectiveBackup.Videos,
                browserBookmarks = effectiveBackup.BrowserBookmarks,
                outlookSignatures = effectiveBackup.OutlookSignatures,
                printers = effectiveBackup.Printers,
                safeSettings = effectiveBackup.SafeSettings,
                destination = effectiveBackup.Destination,
                networkUncPath = effectiveBackup.NetworkUncPath,
                encryptWithPassword = effectiveBackup.EncryptWithPassword,
                encryptionPasswordPrompt = effectiveBackup.EncryptWithPassword ? "winpe" : "none",
                restoreAfterInstall = effectiveBackup.RestoreAfterInstall
            },
            backupSignatureAlgorithm = "RS256-PKCS1-CSPBLOB",
            backupSignature = Convert.ToBase64String(backupSignature),
            // Cuenta local: solo estos cuatro campos. La clave viaja
            // protegida (passwordProtected unattend-base64) y firmada;
            // nunca en claro, nunca conocida y no va en apps.json.
            localAccount = new
            {
                username = effectiveLocalAccount.Username,
                passwordMode = effectiveLocalAccount.PasswordMode,
                passwordProtected,
                mustChangePassword = effectiveLocalAccount.MustChangePassword
            },
            localAccountSignatureAlgorithm = "RS256-PKCS1-CSPBLOB",
            localAccountSignature = Convert.ToBase64String(localAccountSignature),
            signatureAlgorithm = "RS256-PKCS1-CSPBLOB",
            signature = Convert.ToBase64String(signature)
        };
        File.WriteAllText(UsbProfilePath,
            JsonSerializer.Serialize(envelope, new JsonSerializerOptions { WriteIndented = true }));
        // Fuente única de profileHash: bytes exactos recién escritos.
        // Sync/Create copian el archivo byte a byte y WinPE repite
        // Get-FileHash sobre el mismo contenido.
        var profileHash = ComputeFileSha256Hex(UsbProfilePath);
        _lastSignedProfile = new SignedUsbProfileInfo(
            mode, max, expiryDate, features, edition, profileHash, usbIdHash);
        Log($"Perfil USB firmado v2 (plan {PlanLabel}{(_isLab ? ", LAB no comercial" : "")}): {UsbModeLabel(mode)}" +
            (max.HasValue ? $", máximo {max} instalaciones" : ", sin límite de instalaciones") +
            (expiryDate.HasValue ? $", caduca el {expiryDate:dd/MM/yyyy}" : ", sin caducidad") + ".");
        Log(BackupSummaryLine(detailed: true));
        // Sin la clave en el registro: solo usuario/modo/cambio.
        Log($"Cuenta local firmada: {LocalAccountSummaryLine(mode)}");
        PersistTechnicianPasswordAfterSigning(effectiveLocalAccount);
    }

    private static string ComputePinHash(string pin) =>
        Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(
            System.Text.Encoding.UTF8.GetBytes("zerodeploy-pin-v1:" + pin))).ToLowerInvariant();

    private void SaveConfigToDisk()
    {
        ApplySelectedAppEdits();

        _config.Branding.CompanyName = TxtCompanyName.Text.Trim();
        _config.DefaultDomain = TxtDefaultDomain.Text.Trim();
        _config.Branding.LogoPath = TxtLogoPath.Text.Trim();
        _config.Branding.AccentColor = TxtAccentColor.Text.Trim();
        _config.Branding.Title = TxtTitle.Text.Trim();
        _config.Branding.Subtitle = TxtSubtitle.Text.Trim();
        var typedPin = TxtEmergencyPin.Text.Trim();
        if (!string.IsNullOrWhiteSpace(typedPin))
        {
            _config.EmergencyExitPin = typedPin;
            _config.EmergencyExitPinHash = ComputePinHash(typedPin);
        }
        else if (string.IsNullOrWhiteSpace(_config.EmergencyExitPinHash))
        {
            _config.EmergencyExitPin = string.Empty;
        }
        // Campo vacío + hash previo = conservar el PIN ya guardado.
        _config.TargetWindowsEdition = CmbWindowsEdition.Text.Trim();
        _config.Backup = ReadBackupControls();
        _config.Apps = _apps.ToList();

        RefreshEntitlementValidity();
        if (!_isLab && _entitlement == null && _expiredEntitlement != null &&
            (SelectedUsbMode != "workshop" ||
             _apps.Any(a => !ZeroDeployPlan.IsFreeCatalogApp(a)) ||
             !string.IsNullOrWhiteSpace(_config.DefaultDomain) ||
             (_config.Backup.Enabled && _config.Backup.HasProOptions)))
            throw new InvalidOperationException(
                "Tu entitlement Pro ha caducado y esta configuración usa funciones Pro.\n\n" +
                "Pulsa «Refrescar» en la barra lateral (con conexión) o vuelve a activar la licencia " +
                "antes de guardar/crear el USB. No se ha guardado un USB Pro sin licencia vigente.");

        // Foto informativa del plan (no concede nada al recargar).
        _config.License = new LicenseConfig
        {
            Edition = EffectivePlan,
            Source = _isLab ? "lab" : _entitlement != null ? "entitlement" : "default",
            ActivatedAtUtc = _entitlement?.IssuedAtUtc?.ToString("o", CultureInfo.InvariantCulture),
            Features = PlanFeatures(IncludedApps(), EffectiveBackup()),
            EntitlementExpiresAtUtc = _entitlement?.ExpiresAtUtc.ToString("o", CultureInfo.InvariantCulture),
            Lab = _isLab
        };
        var excluded = _apps.Count - IncludedApps().Count;
        if (excluded > 0)
            Log($"{excluded} app(s) personalizada(s) no viajan en el paquete (sin custom-apps; se conservan en tu configuración).");
        if (!string.IsNullOrWhiteSpace(_config.DefaultDomain) &&
            !HasFeature(ZeroDeployPlan.DomainFeature))
            Log("El dominio configurado no viaja en el paquete (sin la función domain).");
        if (_config.Backup.Enabled && _config.Backup.HasProOptions && !HasBackupPro)
            Log("Las opciones Pro del backup (extras, disco externo/red, cifrado) no viajan en el paquete; se conservan en tu configuración/perfil.");

        Directory.CreateDirectory(_rootDir);
        // Cada guardado firma un perfil nuevo (nuevo profileHash): un
        // entitlement/tokens de un USB anterior ya no corresponden y se
        // retiran. El entitlement USB fresco se emite solo al crear el
        // USB Pro comercial (IssueUsbEntitlementAsync), nunca en LAB/Free.
        foreach (var stale in new[] { UsbEntitlementPath, OfflineTokensPath })
        {
            if (File.Exists(stale)) File.Delete(stale);
        }
        WriteSignedUsbProfile();
        // apps.json es el paquete que viaja al USB: lleva el backup
        // EFECTIVO según el plan (en Free, recortado), nunca las opciones
        // Pro conservadas ni secreto alguno. La configuración deseada
        // completa se restaura en memoria y vive en perfil/autoguardado.
        // La cuenta local no forma parte de DeployConfig a propósito:
        // ni su clave ni passwordProtected van en apps.json; solo viajan
        // protegidos y firmados en usb-profile.json.
        var desiredBackup = _config.Backup;
        var plainPin = _config.EmergencyExitPin;
        var desiredDomain = _config.DefaultDomain;
        var desiredApps = _config.Apps;
        var desiredBranding = _config.Branding;
        string json;
        try
        {
            // En el paquete solo viaja lo que el plan/features permiten.
            _config.Backup = desiredBackup.ToEffective(HasBackupPro);
            _config.EmergencyExitPin = string.Empty; // en el USB solo el hash
            if (!HasFeature(ZeroDeployPlan.DomainFeature))
                _config.DefaultDomain = string.Empty;
            _config.Apps = IncludedApps();
            if (!HasFeature(ZeroDeployPlan.WhiteLabelFeature))
                _config.Branding = new BrandingConfig();
            json = JsonSerializer.Serialize(_config, new JsonSerializerOptions { WriteIndented = true });
        }
        finally
        {
            _config.Backup = desiredBackup;
            _config.EmergencyExitPin = plainPin;
            _config.DefaultDomain = desiredDomain;
            _config.Apps = desiredApps;
            _config.Branding = desiredBranding;
        }
        File.WriteAllText(Path.Combine(_rootDir, "apps.json"), json);
        Log("Configuración guardada en apps.json.");
        AutosaveLastSession(force: true);
    }


    private bool IsCommercialPro => !_isLab && _entitlement is { IsProPlan: true };

    /// <summary>
    /// USB Pro comercial (v5.2): tras firmar el perfil y conocer el
    /// profileHash exacto (bytes de usb-profile.json) y el usbIdHash del
    /// pendrive elegido, pide a la API el entitlement USB (scope=usb,
    /// 72 h) y, en supplier/enduser, preemite tokens offline = límite
    /// del USB con tope del plan (caducidad <= 72 h). Escribe
    /// entitlement.jwt y offline-deployment-tokens.json en la raíz para
    /// que Sync los copie al pack y el manifiesto firmado los cubra.
    /// Sin API real/red/serie: bloquea antes de tocar el pendrive.
    /// LAB nunca llama a la API; Free tampoco. La clave de licencia no
    /// se guarda ni se envía aquí (solo el entitlement Builder en memoria).
    /// </summary>
    private async Task IssueUsbEntitlementAsync()
    {
        if (!IsCommercialPro) return;
        var profile = _lastSignedProfile
            ?? throw new InvalidOperationException(
                "No hay perfil USB firmado para pedir el entitlement. Vuelve a pulsar «Crear USB».");
        if (_licenseApi.IsPlaceholder)
            throw new InvalidOperationException(
                "USB Pro comercial bloqueado: la API de licencias aún no está desplegada " +
                $"(dirección placeholder {_licenseApi.ApiBaseUrl}). Sin entitlement USB ligado " +
                "a este pendrive, WinPE rechazaría el despliegue Pro. El pendrive no se ha tocado. " +
                "Cuando el servicio exista, configura ZERODEPLOY_LICENSE_API_BASE o license-api.json.");
        if (string.IsNullOrWhiteSpace(profile.UsbIdHash))
            throw new InvalidOperationException(
                "USB Pro comercial bloqueado: el pendrive no tiene número de serie identificable " +
                "y el entitlement USB debe ligarse a él (usbIdHash). Usa otro pendrive con serie. " +
                "El pendrive no se ha tocado.");
        if (string.IsNullOrWhiteSpace(_entitlementToken) || _entitlement == null)
            throw new InvalidOperationException(
                "USB Pro comercial bloqueado: no hay entitlement Builder vigente. " +
                "Refresca o reactiva la licencia con conexión. El pendrive no se ha tocado.");

        Log("Pidiendo entitlement USB a la API de licencias (ligado a perfil/pendrive/modo, 72 h)...");
        var usbJwt = await _licenseApi.UsbEntitlementAsync(
            _entitlementToken, profile.ProfileHash, profile.UsbIdHash,
            profile.Mode, profile.Features, profile.MaxInstallations);
        var check = UsbEntitlementCheck.ValidateBinding(
            usbJwt, profile.ProfileHash, profile.UsbIdHash, profile.Mode, profile.Edition);
        File.WriteAllText(UsbEntitlementPath, usbJwt.Trim() + "\n");
        Log($"Entitlement USB emitido; caduca el {check.ExpiresAtUtc.ToLocalTime():dd/MM/yyyy HH:mm}. " +
            "Viajará como entitlement.jwt (WinPE verifica su firma ES256).");

        if (profile.Mode == "workshop")
        {
            if (File.Exists(OfflineTokensPath)) File.Delete(OfflineTokensPath);
            Log("Taller Pro: sin tokens preemitidos; WinPE reserva online o usa la gracia " +
                "offline firmada del entitlement (máx. 3 en 72 h).");
            return;
        }

        var batchCap = _entitlement.Limits.MaxPreissueBatch
            ?? (profile.Edition == ZeroDeployPlan.ProMspEdition ? 50 : 10);
        if (batchCap < 1)
            throw new InvalidOperationException(
                "Tu plan no incluye preemisión offline (offline-preissue); no se crea el USB " +
                "supplier/enduser. El pendrive no se ha tocado.");
        var count = Math.Min(profile.MaxInstallations ?? batchCap, batchCap);
        var expiresInHours = 72;
        if (profile.ExpiresOn.HasValue)
        {
            var untilExpiry = profile.ExpiresOn.Value.Date.AddDays(1) - DateTime.Today;
            expiresInHours = Math.Clamp((int)Math.Floor(untilExpiry.TotalHours), 1, 72);
        }
        Log($"Preemitiendo {count} token(s) offline {profile.Mode} (caducidad {expiresInHours} h)...");
        var tokens = await _licenseApi.PreissueAsync(
            _entitlementToken, count, profile.ProfileHash, profile.UsbIdHash,
            profile.Mode, expiresInHours, check.Jti);
        var doc = new
        {
            version = 1,
            profileHash = profile.ProfileHash,
            usbIdHash = profile.UsbIdHash,
            mode = profile.Mode,
            tokens = tokens.Select(t => new
            {
                deploymentId = t.DeploymentId,
                token = t.Token,
                expiresAt = t.ExpiresAt
            }).ToArray()
        };
        File.WriteAllText(OfflineTokensPath,
            JsonSerializer.Serialize(doc, new JsonSerializerOptions { WriteIndented = true }));
        Log($"{tokens.Count} token(s) offline guardados en offline-deployment-tokens.json " +
            "(un solo uso, ligados a este perfil/pendrive/modo).");
        if (profile.MaxInstallations.HasValue && profile.MaxInstallations.Value > count)
            Log($"AVISO: el límite del USB ({profile.MaxInstallations}) supera el lote preemitido " +
                $"({count}, tope del plan); el resto necesitará reserva online en WinPE.");
    }

    private async void SaveConfig_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy)
        {
            MessageBox.Show("Hay una operación en curso. Espera a que termine.", "ZeroDeploy Builder", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }
        await SaveAndSyncAsync();
    }

    private async Task SaveAndSyncAsync()
    {
        try
        {
            SaveConfigToDisk();
            var exitCode = await RunPowerShellScriptAsync(Path.Combine(_rootDir, "DeployEngine", "Sync-ZeroDeployPack.ps1"), "");
            if (exitCode != 0)
            {
                Log("ERROR: La configuración se guardó, pero no se pudo sincronizar el paquete. Revisa el registro.");
            }
            RefreshEngineStatus();
            UpdateUsbProfileSummary();
        }
        catch (Exception ex)
        {
            Log($"ERROR guardando la configuración: {ex.Message}");
            MessageBox.Show($"No se pudo guardar la configuración.\n\n{ex.Message}", "ZeroDeploy Builder", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private void RefreshPrereqs_Click(object sender, RoutedEventArgs e)
    {
        _adkStatusCache = null;
        RefreshEngineStatus();
        var status = DetectAdkPrerequisites();
        Log(status.IsReady
            ? "Prerrequisitos comprobados: Windows ADK y complemento WinPE detectados."
            : "Prerrequisitos comprobados: falta Windows ADK y/o el complemento WinPE. Puedes instalarlos con «Instalar desde Microsoft».");
    }

    private static void SetStatusRow(TextBlock dot, TextBlock text, bool ok, bool warn, string message)
    {
        dot.Foreground = new SolidColorBrush((Color)ColorConverter.ConvertFromString(
            ok ? "#15803D" : warn ? "#D97706" : "#DC2626"));
        text.Text = message;
    }

    /// <summary>Estado visible en el apartado 4 y resumen en el paso 5.</summary>
    private void RefreshEngineStatus()
    {
        var adk = DetectAdkPrerequisites();
        var needsWinPe = NeedsWinPeBuild();
        var bootStale = FileReady(BootWimPath) && FileReady(BootSdiPath) && IsWinPeStale();

        SetStatusRow(AdkStatusDot, AdkStatusText, adk.AdkInstalled, false,
            adk.AdkInstalled
                ? $"Instalado{(string.IsNullOrWhiteSpace(adk.AdkVersion) ? "" : $" · versión {adk.AdkVersion}")}{(string.IsNullOrWhiteSpace(adk.AdkRoot) ? "" : $" · {adk.AdkRoot}")}"
                : "No detectado. Necesario para preparar el arranque del USB.");
        SetStatusRow(WinPeAddonStatusDot, WinPeAddonStatusText, adk.WinPeAddonInstalled, adk.VersionsDiffer,
            adk.WinPeAddonInstalled
                ? $"Instalado{(string.IsNullOrWhiteSpace(adk.WinPeVersion) ? "" : $" · versión {adk.WinPeVersion}")}" +
                  (adk.VersionsDiffer ? " · Ojo: la versión difiere de la del ADK; Microsoft recomienda la misma versión para ambos." : "")
                : "No detectado. Se instala después del ADK, en la misma versión.");
        if (adk.WinPeAddonInstalled && !string.IsNullOrWhiteSpace(adk.WinPeRoot))
        {
            // Ruta personalizada válida: se usa tal cual, sin reinstalar.
            WinPeAddonStatusText.Text += $" · {adk.WinPeRoot}";
        }

        var imageOk = FileReady(WindowsEsdPath);
        SetStatusRow(WindowsImageStatusDot, WindowsImageStatusText, imageOk, !imageOk,
            imageOk
                ? $"Lista: install.esd ({new FileInfo(WindowsEsdPath).Length / 1024 / 1024} MB). No se descargará nada."
                : FileReady(WindowsWimPath)
                    ? "Hay install.wim, pero el creador USB usa install.esd: se descargará el ESD oficial de Microsoft al crear el USB."
                    : "Falta. Se descargará automáticamente desde Microsoft al crear el USB.");
        SetStatusRow(BootWimStatusDot, BootWimStatusText, !needsWinPe, needsWinPe,
            !needsWinPe
                ? "Listo y actualizado. No se reconstruirá."
                : bootStale
                    ? "Desactualizado (cambió la interfaz WinPE o la clave de firma). Se actualizará automáticamente al crear el USB."
                    : "Falta boot.wim. Se creará automáticamente al crear el USB.");

        EngineStatusText.Text = adk.IsReady
            ? "Prerrequisitos completos. El paso 5 solo tendrá que preparar lo que falte de imagen/WinPE."
            : "Faltan prerrequisitos de Microsoft. Instálalos aquí o en el paso 5; el USB no se creará (ni se formateará nada) sin ellos.";
        AdkMissingNote.Visibility = adk.IsReady ? Visibility.Collapsed : Visibility.Visible;
        BtnInstallAdk.Visibility = adk.IsReady ? Visibility.Collapsed : Visibility.Visible;
        BtnInstallAdkUsb.Visibility = adk.IsReady ? Visibility.Collapsed : Visibility.Visible;

        PrereqUsbText.Text =
            $"Windows ADK: {(adk.AdkInstalled ? $"OK{(string.IsNullOrWhiteSpace(adk.AdkVersion) ? "" : $" ({adk.AdkVersion})")}" : "FALTA")} · " +
            $"Complemento WinPE: {(adk.WinPeAddonInstalled ? $"OK{(string.IsNullOrWhiteSpace(adk.WinPeVersion) ? "" : $" ({adk.WinPeVersion})")}" : "FALTA")} · " +
            $"Imagen de Windows: {(imageOk ? "lista" : "se descargará al crear el USB")} · " +
            $"boot.wim: {(!needsWinPe ? "listo" : bootStale ? "se actualizará al crear el USB" : "se creará al crear el USB")}.";
    }

    private async void ReadEditions_Click(object sender, RoutedEventArgs e)
    {
        var pack = Path.Combine(PackDir, "sources");
        var img = FileReady(WindowsWimPath) ? WindowsWimPath : WindowsEsdPath;

        if (!FileReady(img))
        {
            MessageBox.Show("Todavía no hay imagen de Windows. No hace falta hacer nada ahora: «Crear USB» (paso 5) la descargará automáticamente desde Microsoft si falta, y después podrás leer sus ediciones aquí.", "ZeroDeploy Builder", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }

        await Task.Run(() =>
        {
            var psi = new ProcessStartInfo
            {
                FileName = "powershell.exe",
                Arguments = $"-NoProfile -Command \"Get-WindowsImage -ImagePath '{img}' | ForEach-Object {{ $_.ImageName }}\"",
                UseShellExecute = false,
                RedirectStandardOutput = true,
                CreateNoWindow = true
            };
            using var p = Process.Start(psi);
            var outStr = p?.StandardOutput.ReadToEnd() ?? string.Empty;
            p?.WaitForExit();
            var lines = outStr.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
            Dispatcher.Invoke(() =>
            {
                if (lines.Length > 0)
                {
                    CmbWindowsEdition.Items.Clear();
                    foreach (var l in lines) CmbWindowsEdition.Items.Add(l.Trim());
                    CmbWindowsEdition.SelectedIndex = 0;
                    Log($"Detectadas {lines.Length} ediciones en {Path.GetFileName(img)}.");
                }
            });
        });
    }

    private void RefreshUsb_Click(object sender, RoutedEventArgs e) => RefreshUsbDrives();

    private UsbDriveInfo? RefreshUsbDrives(int? preferredDiskNumber = null, bool updateStatus = true)
    {
        var preferred = preferredDiskNumber ?? (UsbComboBox.SelectedItem as UsbDriveInfo)?.DiskNumber;
        _usbDrives.Clear();

        try
        {
            var psi = new ProcessStartInfo
            {
                FileName = "powershell.exe",
                Arguments = "-NoProfile -Command \"Get-Disk | Where-Object { $_.BusType -eq 'USB' -and $_.OperationalStatus -eq 'Online' } | ForEach-Object { '{0}|{1}|{2}|{3}' -f $_.Number, $_.FriendlyName, ([math]::Round($_.Size/1GB,1)), ([string]$_.SerialNumber).Trim() }\"",
                UseShellExecute = false,
                RedirectStandardOutput = true,
                CreateNoWindow = true
            };
            using var p = Process.Start(psi);
            var outStr = p?.StandardOutput.ReadToEnd() ?? string.Empty;
            p?.WaitForExit();

            foreach (var line in outStr.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries))
            {
                var parts = line.Split('|');
                if (parts.Length >= 3 &&
                    int.TryParse(parts[0], out int num) &&
                    double.TryParse(parts[2].Replace(',', '.'), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out double gb))
                {
                    _usbDrives.Add(new UsbDriveInfo
                    {
                        DiskNumber = num, FriendlyName = parts[1], SizeGB = gb,
                        SerialNumber = parts.Length >= 4 ? parts[3].Trim() : string.Empty
                    });
                }
            }
        }
        catch (Exception ex)
        {
            Log($"Error listando USBs: {ex.Message}");
        }

        UsbDriveInfo? selected = null;
        if (preferred.HasValue)
        {
            selected = _usbDrives.FirstOrDefault(d => d.DiskNumber == preferred.Value);
        }

        // En el flujo normal, si no hay selección previa válida, se propone el primer pendrive.
        // En la verificación final se pasa preferredDiskNumber y solo se acepta ese disco exacto.
        // Con varios pendrives no se adivina: el tecnico elige por serie.
        if (selected == null && !preferredDiskNumber.HasValue && _usbDrives.Count == 1)
        {
            selected = _usbDrives[0];
        }

        UsbComboBox.SelectedItem = selected;

        if (updateStatus && !_isBusy)
        {
            UsbWorkflowStatusText.Text = selected != null
                ? $"Pendrive seleccionado: {selected.DisplayText}. Pulsa «Crear USB listo para desplegar» y el Builder preparará todo lo que falte."
                : _usbDrives.Count > 0
                    ? "Selecciona el pendrive que quieres convertir en USB de despliegue."
                    : "Conecta un pendrive de 16 GB o más y pulsa «Actualizar lista».";
        }

        return selected;
    }

    private void SetWorkflowStep(int step, int total, string message)
    {
        UsbWorkflowProgress.Visibility = Visibility.Visible;
        UsbWorkflowProgress.Maximum = total;
        UsbWorkflowProgress.Value = step;
        UsbWorkflowStatusText.Text = $"Paso {step}/{total}: {message}";
        Log($"[USB {step}/{total}] {message}");
    }

    private void LogAdkMissing(AdkPrerequisiteStatus status)
    {
        Log("ERROR: Falta Windows ADK y/o el complemento WinPE. No se ha tocado el pendrive.");
        foreach (var root in status.SearchedRoots) Log($"  Raíz ADK evaluada: {root}");
        foreach (var file in status.MissingFiles) Log($"  No encontrado: {file}");
    }

    private async Task EnsurePackSyncedAsync()
    {
        var exitCode = await RunPowerShellScriptInternalAsync(
            Path.Combine(_rootDir, "DeployEngine", "Sync-ZeroDeployPack.ps1"), "");
        var syncedApps = Path.Combine(PackDir, "PostInstall", "apps.json");
        if (exitCode != 0 || !FileReady(syncedApps))
        {
            throw new InvalidOperationException(
                "No se pudo sincronizar el paquete ZeroDeploy.\n\n" +
                "Comprueba que la carpeta de trabajo no esté bloqueada por otro programa o antivirus, " +
                "que tengas permisos de escritura y revisa el Registro de actividad. El pendrive no se ha tocado.");
        }
        WriteSignedPackManifest();
    }

    /// <summary>
    /// Manifiesto firmado con SHA256 de todo el contenido ejecutable y de
    /// configuración del pack (PostInstall, WinPE, script de drivers,
    /// perfil). WinPE lo verifica antes de ejecutar/copiar nada: editar
    /// apps.json o un script en el pendrive invalida el USB. La imagen
    /// Windows y boot.wim quedan fuera a propósito.
    /// </summary>
    private void WriteSignedPackManifest()
    {
        var entries = new List<(string Path, string Sha256)>();
        void AddFile(string fullPath)
        {
            var relative = Path.GetRelativePath(PackDir, fullPath).Replace('/', '\\');
            entries.Add((relative, ComputeFileSha256Hex(fullPath)));
        }
        foreach (var dir in new[] { "PostInstall", "WinPE" })
        {
            var fullDir = Path.Combine(PackDir, dir);
            if (!Directory.Exists(fullDir)) continue;
            foreach (var file in Directory.GetFiles(fullDir, "*", SearchOption.AllDirectories))
                AddFile(file);
        }
        foreach (var extra in new[]
                 {
                     Path.Combine(PackDir, "usb-profile.json"),
                     // Sustituir entitlement/tokens invalida el manifiesto
                     // (además WinPE verifica la firma JWT ES256).
                     Path.Combine(PackDir, "entitlement.jwt"),
                     Path.Combine(PackDir, "offline-deployment-tokens.json"),
                     Path.Combine(PackDir, "entitlement-public-keys.json"),
                     Path.Combine(PackDir, "licensing-config.json"),
                     Path.Combine(PackDir, "Drivers", "Get-ZeroDeployDrivers.ps1")
                 })
        {
            if (File.Exists(extra)) AddFile(extra);
        }
        entries.Sort((a, b) => string.CompareOrdinal(
            $"{a.Path}={a.Sha256}", $"{b.Path}={b.Sha256}"));
        var canonical = "zerodeploy-pack-manifest-v1." + string.Join(".",
            entries.Select(e => Base64Url(Encoding.UTF8.GetBytes($"{e.Path}={e.Sha256}"))));
        using var rsa = EnsureUsbSigningKey();
        var signature = rsa.SignData(Encoding.ASCII.GetBytes(canonical),
            HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        var manifest = new
        {
            version = 1,
            files = entries.Select(e => new { path = e.Path, sha256 = e.Sha256 }).ToArray(),
            signatureAlgorithm = "RS256-PKCS1-CSPBLOB",
            signature = Convert.ToBase64String(signature)
        };
        File.WriteAllText(Path.Combine(PackDir, "pack-manifest.json"),
            JsonSerializer.Serialize(manifest, new JsonSerializerOptions { WriteIndented = true }));
        Log($"Manifiesto del paquete firmado ({entries.Count} archivos). WinPE lo verificará antes de desplegar.");
    }

    private async Task EnsureWindowsImageAsync()
    {
        if (FileReady(WindowsEsdPath))
        {
            Log("Imagen de Windows ya disponible: install.esd. No se descarga nada.");
            return;
        }

        if (FileReady(WindowsWimPath))
        {
            Log("Hay install.wim, pero el creador USB actual necesita install.esd. Se descargará el ESD oficial de Microsoft.");
        }
        else
        {
            Log("Falta la imagen de Windows. Se descargará el ESD oficial de Microsoft; puede tardar según la conexión.");
        }

        Directory.CreateDirectory(Path.Combine(PackDir, "sources"));
        var release = (CmbWin11Release.SelectedItem as ComboBoxItem)?.Tag?.ToString() ?? "26H2";
        var exitCode = await RunPowerShellScriptInternalAsync(
            Path.Combine(_rootDir, "DeployEngine", "Get-Win11ESD.ps1"),
            $"-OutputPath \"{WindowsEsdPath}\" -Language \"es-es\" -Release \"{release}\"");

        if (exitCode != 0 || !FileReady(WindowsEsdPath))
        {
            throw new InvalidOperationException(
                "No se pudo descargar la imagen de Windows desde Microsoft.\n\n" +
                "El Registro de actividad muestra el detalle real (host, HTTP, curl y excepción). " +
                "Vuelve a pulsar «Crear USB listo para desplegar»: reanudará la descarga parcial sin tocar el pendrive. " +
                "Si se repite, envía a soporte las líneas [3/3], HEAD, curl.exe y el error final del registro.\n\n" +
                "El pendrive no se ha tocado.");
        }

        Log("Imagen de Windows descargada y verificada: install.esd.");
    }

    private async Task EnsureWinPeAsync()
    {
        if (!NeedsWinPeBuild())
        {
            Log("WinPE ya está construido y actualizado. No se reconstruye.");
            return;
        }

        Log(IsWinPeStale()
            ? "WinPE está desactualizado respecto a la GUI/perfil USB. Se reconstruirá boot.wim."
            : "Falta WinPE. Se construirá boot.wim con Windows ADK.");

        Directory.CreateDirectory(Path.Combine(PackDir, "boot"));
        var adk = DetectAdkPrerequisites(forceRefresh: true);
        var winPeRootArg = string.IsNullOrWhiteSpace(adk.WinPeRoot)
            ? string.Empty
            : $" -AdkWinPeRoot \"{adk.WinPeRoot}\"";
        var dismArg = string.IsNullOrWhiteSpace(adk.DismPath)
            ? string.Empty
            : $" -DismPath \"{adk.DismPath}\"";
        // Config pública de licencias fijada en boot.wim (sin secretos):
        // claves públicas JWK si existen junto al kit y endpoint real si
        // está configurado. Sin ellos, Pro comercial falla cerrado.
        var keysPath = Path.Combine(_rootDir, "entitlement-public-keys.json");
        var keysArg = FileReady(keysPath)
            ? $" -EntitlementPublicKeysPath \"{keysPath}\"" : string.Empty;
        var apiArg = _licenseApi.IsPlaceholder
            ? string.Empty
            : $" -LicensingApiBaseUrl \"{_licenseApi.ApiBaseUrl}\"";
        var exitCode = await RunPowerShellScriptInternalAsync(
            Path.Combine(_rootDir, "DeployEngine", "Build-WinPE.ps1"),
            $"-OutputBootDir \"{Path.Combine(PackDir, "boot")}\" -UsbPublicKeyPath \"{UsbPublicKeyPath}\"{winPeRootArg}{dismArg}{keysArg}{apiArg} -LicensingIssuer \"zerodeploy-cloudapi\"");

        if (exitCode != 0 || !FileReady(BootWimPath) || !FileReady(BootSdiPath))
        {
            throw new InvalidOperationException(
                "No se pudo construir WinPE (boot.wim).\n\n" +
                "Abre ZeroDeploy Builder como administrador y comprueba que Windows ADK y el complemento WinPE estén instalados y sean de la misma versión. " +
                "Revisa el Registro de actividad para ver el error de DISM.\n\n" +
                "El pendrive no se ha tocado.");
        }

        Log("WinPE construido y verificado: boot.wim + boot.sdi.");
    }

    private async void CreateUsb_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy)
        {
            MessageBox.Show("Hay una operación en curso. Espera a que termine.", "ZeroDeploy Builder", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }

        // Refrescar y proponer selección antes de cualquier descarga larga.
        var usb = RefreshUsbDrives();
        if (usb == null)
        {
            var message = _usbDrives.Count == 0
                ? "No se ha detectado ningún pendrive USB.\n\nConecta un pendrive de 16 GB o más, pulsa «Actualizar lista» y vuelve a intentarlo. No se ha descargado ni borrado nada."
                : "Selecciona el pendrive que quieres convertir en USB de despliegue y vuelve a pulsar el botón principal.";
            Log("ERROR: No hay pendrive USB seleccionado. No se ha iniciado la preparación.");
            MessageBox.Show(message, "Selecciona un pendrive", MessageBoxButton.OK, MessageBoxImage.Warning);
            return;
        }

        if (usb.SizeGB < 7.5)
        {
            Log($"ERROR: El pendrive seleccionado es demasiado pequeño ({usb.DisplayText}).");
            MessageBox.Show(
                $"El pendrive seleccionado es demasiado pequeño: {usb.DisplayText}.\n\nUsa uno de 16 GB o más para que quepan WinPE y la imagen de Windows.",
                "Pendrive demasiado pequeño",
                MessageBoxButton.OK,
                MessageBoxImage.Warning);
            return;
        }

        var requiredScripts = new[]
        {
            Path.Combine(_rootDir, "DeployEngine", "Sync-ZeroDeployPack.ps1"),
            Path.Combine(_rootDir, "DeployEngine", "Get-Win11ESD.ps1"),
            Path.Combine(_rootDir, "DeployEngine", "Build-WinPE.ps1"),
            Path.Combine(_rootDir, "DeployEngine", "Create-ZeroDeployUSB.ps1"),
            ApplyImageScriptPath,
            WinPeHtaPath
        };
        var missingScripts = requiredScripts.Where(f => !File.Exists(f)).ToList();
        if (missingScripts.Count > 0)
        {
            Log("ERROR: Faltan archivos del motor ZeroDeploy. No se ha tocado el pendrive.");
            foreach (var file in missingScripts) Log($"  No encontrado: {file}");
            MessageBox.Show(
                "Faltan archivos del motor ZeroDeploy en la carpeta de trabajo.\n\n" +
                "Vuelve a descomprimir el kit completo en una carpeta nueva y abre el Builder desde ahí.\n\n" +
                "Archivos no encontrados:\n" + string.Join("\n", missingScripts.Select(f => "- " + f)),
                "Kit incompleto",
                MessageBoxButton.OK,
                MessageBoxImage.Error);
            return;
        }

        try { ReadUsbProfileControls(validate: true); }
        catch (Exception ex)
        {
            MessageBox.Show(ex.Message, "Revisa el tipo de USB", MessageBoxButton.OK, MessageBoxImage.Warning);
            ShowTab(5);
            return;
        }

        try { ValidateBackupControls(); }
        catch (Exception ex)
        {
            MessageBox.Show(ex.Message, "Revisa el backup (paso 3)", MessageBoxButton.OK, MessageBoxImage.Warning);
            ShowTab(3);
            return;
        }

        // Cuenta local lista ANTES de descargar/instalar/confirmar el
        // borrado: en proveedor/usuario la temporal debe estar generada,
        // copiada y confirmada; en taller, la definida escrita/guardada.
        try { ValidateLocalAccountForUsb(ReadUsbProfileControls(validate: true).Mode); }
        catch (Exception ex)
        {
            MessageBox.Show(ex.Message, "Revisa la cuenta local (paso 1)", MessageBoxButton.OK, MessageBoxImage.Warning);
            ShowTab(1);
            return;
        }

        // Pro comercial: sin API real o sin serie de pendrive no hay
        // entitlement USB posible; se bloquea antes de descargar nada.
        // LAB no llama a la API y Free no la necesita.
        RefreshEntitlementValidity();
        if (IsCommercialPro && _licenseApi.IsPlaceholder)
        {
            Log("ERROR: USB Pro comercial bloqueado: API de licencias placeholder, sin desplegar.");
            MessageBox.Show(
                "USB Pro comercial bloqueado: la API de licencias aún no está desplegada " +
                $"(dirección placeholder {_licenseApi.ApiBaseUrl}).\n\n" +
                "Crear el USB Pro exige pedir el entitlement USB ligado a este pendrive; " +
                "sin servicio no se crea un USB que WinPE rechazaría. No se ha descargado ni borrado nada.\n\n" +
                "Puedes crear un USB Free, o configurar la API real cuando exista " +
                "(ZERODEPLOY_LICENSE_API_BASE o license-api.json).",
                "Licencia Pro sin servicio", MessageBoxButton.OK, MessageBoxImage.Warning);
            return;
        }
        if (IsCommercialPro && string.IsNullOrWhiteSpace(DeviceIdHash.ComputeUsbIdHash(usb.SerialNumber)))
        {
            Log("ERROR: USB Pro comercial bloqueado: pendrive sin serie identificable.");
            MessageBox.Show(
                "USB Pro comercial bloqueado: este pendrive no tiene número de serie " +
                "identificable y el entitlement USB debe ligarse a él.\n\n" +
                "Usa otro pendrive con serie. No se ha descargado ni borrado nada.",
                "Pendrive sin serie", MessageBoxButton.OK, MessageBoxImage.Warning);
            return;
        }

        // Prerrequisitos ADK/WinPE: aviso claro ANTES de formatear y
        // opción de instalar desde Microsoft. Si se instalan, el mismo
        // flujo continúa (reintento) sin reconfigurar nada.
        RefreshEngineStatus();
        if (!await EnsureAdkReadyAsync(offerInstall: true))
        {
            RefreshEngineStatus();
            return;
        }

        var needsDownload = !FileReady(WindowsEsdPath);
        var needsWinPe = NeedsWinPeBuild();
        RefreshEngineStatus();

        var pending = new List<string>
        {
            "- Guardar la configuración y sincronizar el paquete"
        };
        pending.Add(needsDownload
            ? "- Descargar la imagen de Windows desde Microsoft (puede tardar)"
            : "- Usar la imagen de Windows ya descargada");
        pending.Add(needsWinPe
            ? (FileReady(BootWimPath)
                ? "- Actualizar WinPE (boot.wim) porque está desactualizado"
                : "- Crear WinPE (boot.wim) con Windows ADK")
            : "- Usar el WinPE ya construido");
        pending.Add("- Volver a comprobar que el pendrive sigue siendo el mismo");
        pending.Add("- BORRAR POR COMPLETO el pendrive y crear el USB de despliegue");

        var (confirmMode, confirmMax, confirmExpiry) = ReadUsbProfileControls(validate: false);
        var restrictionLine = !IsPro
            ? $"Restricción Free: máximo fijo de {ZeroDeployPlan.FreeMaxDeployments} despliegues, sin caducidad."
            : confirmMode == "workshop" && !confirmMax.HasValue && !confirmExpiry.HasValue
                ? $"Restricción: ninguna (taller {PlanLabel} sin límite ni caducidad)."
                : $"Restricción: {(confirmMax.HasValue ? $"máximo {confirmMax} instalaciones" : "sin límite de instalaciones")}" +
                  $"{(confirmExpiry.HasValue ? $", caduca el {confirmExpiry:dd/MM/yyyy}" : ", sin caducidad")}.";
        var confirm = MessageBox.Show(
            $"Se preparará todo automáticamente y, al final, se borrará por completo este pendrive:\n\n{usb.DisplayText}\n\n" +
            $"Perfil: {(string.IsNullOrWhiteSpace(_currentProfileName) ? "configuración actual (sin perfil guardado)" : _currentProfileName)}\n" +
            $"Tipo de USB: {UsbProfileSummaryText.Text}\n{restrictionLine}\n" +
            (_isLab ? "LAB: USB de laboratorio interno, marcado LAB; no es un USB comercial ni llama a la API.\n" : "") +
            (IsCommercialPro
                ? "Licencia: se pedirá el entitlement USB a la API (72 h, ligado a este pendrive)" +
                  (confirmMode != "workshop" ? " y se preemitirán tokens offline." : ".") + "\n"
                : "") +
            $"{BackupSummaryLine(detailed: true)}\n" +
            $"Cuenta local: {LocalAccountSummaryLine(confirmMode)}\n\n" +
            "Pasos que hará el Builder:\n" + string.Join("\n", pending) + "\n\n" +
            "No retires el pendrive durante el proceso. ¿Quieres continuar?",
            "Crear USB listo para desplegar",
            MessageBoxButton.YesNo,
            MessageBoxImage.Warning);

        if (confirm != MessageBoxResult.Yes)
        {
            Log("Creación de USB cancelada por el usuario antes de preparar o borrar nada.");
            return;
        }

        var usbCreationStarted = false;
        _isBusy = true;
        CreateUsbBtn.IsEnabled = false;
        CreateUsbBtn.Content = "Preparando USB...";
        UsbComboBox.IsEnabled = false;

        try
        {
            SetWorkflowStep(1, 6, "Guardando configuración y sincronizando el paquete...");
            // Solo el hash de la serie viaja en la reserva firmada.
            var usbIdHash = DeviceIdHash.ComputeUsbIdHash(usb.SerialNumber);
            _pendingUsbIdHash = string.IsNullOrWhiteSpace(usbIdHash) ? null : usbIdHash;
            SaveConfigToDisk();
            // Entitlement USB + tokens (solo Pro comercial) antes de
            // sincronizar: Sync los copia al pack y el manifiesto firmado
            // los cubre. Si la API falla, el pendrive no se ha tocado.
            await IssueUsbEntitlementAsync();
            await EnsurePackSyncedAsync();
            RefreshEngineStatus();

            SetWorkflowStep(2, 6, needsDownload
                ? "Descargando la imagen de Windows desde Microsoft..."
                : "Comprobando la imagen de Windows ya descargada...");
            await EnsureWindowsImageAsync();
            RefreshEngineStatus();

            SetWorkflowStep(3, 6, needsWinPe
                ? "Construyendo WinPE (boot.wim)..."
                : "Comprobando que WinPE está actualizado...");
            await EnsureWinPeAsync();
            RefreshEngineStatus();

            SetWorkflowStep(4, 6, "Verificando que el pendrive sigue siendo el seleccionado...");
            var verifiedUsb = RefreshUsbDrives(usb.DiskNumber, updateStatus: false);
            if (verifiedUsb == null ||
                !string.Equals(verifiedUsb.FriendlyName, usb.FriendlyName, StringComparison.OrdinalIgnoreCase) ||
                !string.Equals(verifiedUsb.SerialNumber, usb.SerialNumber, StringComparison.OrdinalIgnoreCase) ||
                Math.Abs(verifiedUsb.SizeGB - usb.SizeGB) > 0.2)
            {
                throw new InvalidOperationException(
                    "El pendrive seleccionado ya no aparece o ha cambiado durante la preparación.\n\n" +
                    "No se ha borrado ningún disco. Conecta el pendrive correcto, actualiza la lista y vuelve a pulsar «Crear USB listo para desplegar».");
            }

            SetWorkflowStep(5, 6, $"Borrando y creando el USB en {verifiedUsb.DisplayText}...");
            usbCreationStarted = true;
            var adkForUsb = DetectAdkPrerequisites(forceRefresh: true);
            var mediaArg = string.IsNullOrWhiteSpace(adkForUsb.MediaRoot)
                ? string.Empty
                : $" -AdkMediaRoot \"{adkForUsb.MediaRoot}\"";
            var exitCode = await RunPowerShellScriptInternalAsync(
                Path.Combine(_rootDir, "DeployEngine", "Create-ZeroDeployUSB.ps1"),
                $"-PackPath \"{PackDir}\"{mediaArg} -UsbDiskNumber {verifiedUsb.DiskNumber} " +
                $"-ExpectedDiskSerial \"{verifiedUsb.SerialNumber.Replace("\"", "")}\" " +
                $"-ExpectedDiskSizeBytes {(long)(verifiedUsb.SizeGB * 1024 * 1024 * 1024)} -Force");
            if (exitCode != 0)
            {
                throw new InvalidOperationException(
                    "No se pudo crear el USB.\n\n" +
                    "El pendrive puede haber quedado parcialmente formateado, así que no lo uses para desplegar todavía. " +
                    "Reconéctalo, abre el Builder como administrador, comprueba que sigue seleccionado y vuelve a intentarlo. Revisa el Registro de actividad para ver el error exacto.");
            }

            SetWorkflowStep(6, 6, "USB creado correctamente. Ya puedes arrancar el equipo de laboratorio en modo UEFI desde este pendrive.");
            RefreshEngineStatus();
            // Temporal de un solo USB: tras crear, fuera de memoria y de
            // pantalla. Para otro USB habrá que generar y confirmar otra.
            if (!string.IsNullOrEmpty(_generatedPassword))
            {
                ClearGeneratedLocalPassword();
                UpdateLocalAccountUi();
                Log("Clave temporal de la cuenta local borrada del Builder tras crear el USB. La copia que guardaste es la única: entrégala por un canal seguro.");
            }
            AutosaveLastSession(force: true);
            Log("Configuración autoguardada: se restaurará al volver a abrir el Builder.");
            MessageBox.Show(
                $"USB creado correctamente en {verifiedUsb.DisplayText}.\n\nYa puedes arrancar la VM o el equipo de laboratorio en modo UEFI desde este pendrive.\n\n" +
                "La configuración se ha autoguardado y se restaurará al abrir el Builder.",
                "USB listo para desplegar",
                MessageBoxButton.OK,
                MessageBoxImage.Information);
            OfferSaveProfileAfterUsb();
        }
        catch (Exception ex)
        {
            var state = usbCreationStarted
                ? "La creación del USB ya había empezado; revisa el pendrive antes de usarlo."
                : "El pendrive no se ha tocado.";
            Log($"ERROR en el flujo de creación USB: {ex.Message}");
            UsbWorkflowStatusText.Text = $"Proceso detenido. {state} Revisa el Registro de actividad.";
            MessageBox.Show(ex.Message, "No se pudo crear el USB", MessageBoxButton.OK, MessageBoxImage.Error);
        }
        finally
        {
            _pendingUsbIdHash = null;
            _isBusy = false;
            CreateUsbBtn.IsEnabled = true;
            CreateUsbBtn.Content = "Crear USB listo para desplegar";
            UsbComboBox.IsEnabled = true;
            UsbWorkflowProgress.Visibility = Visibility.Collapsed;
            RefreshEngineStatus();
        }
    }

    private async Task<int> RunPowerShellScriptAsync(string scriptPath, string args)
    {
        if (_isBusy)
        {
            MessageBox.Show("Hay una operación en curso. Espera a que termine.", "ZeroDeploy Builder", MessageBoxButton.OK, MessageBoxImage.Information);
            return -1;
        }

        _isBusy = true;
        CreateUsbBtn.IsEnabled = false;
        try
        {
            return await RunPowerShellScriptInternalAsync(scriptPath, args);
        }
        finally
        {
            _isBusy = false;
            CreateUsbBtn.IsEnabled = true;
            RefreshEngineStatus();
        }
    }

    private async Task<int> RunPowerShellScriptInternalAsync(string scriptPath, string args)
    {
        if (!File.Exists(scriptPath))
        {
            Log($"ERROR: No existe el script {scriptPath}");
            return -1;
        }

        Log($"Ejecutando: {Path.GetFileName(scriptPath)} {args}");

        return await Task.Run(() =>
        {
            var psi = new ProcessStartInfo
            {
                FileName = "powershell.exe",
                Arguments = $"-NoProfile -ExecutionPolicy Bypass -File \"{scriptPath}\" {args}".Trim(),
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                CreateNoWindow = true
            };
            using var p = new Process { StartInfo = psi };
            p.OutputDataReceived += (_, e) => { if (!string.IsNullOrWhiteSpace(e.Data)) Log(e.Data); };
            p.ErrorDataReceived += (_, e) => { if (!string.IsNullOrWhiteSpace(e.Data)) Log("[ERR] " + e.Data); };
            p.Start();
            p.BeginOutputReadLine();
            p.BeginErrorReadLine();
            p.WaitForExit();
            Log($"Finalizado {Path.GetFileName(scriptPath)} (código {p.ExitCode}).");
            return p.ExitCode;
        });
    }

    // ==================================================================
    // Perfiles de configuración v5 (Profiles\*.json, JSON versionado,
    // sin secretos) + autoguardado de la última configuración. La
    // clave local definida vive en DPAPI fuera de esos JSON.
    // ==================================================================

    private string ProfilesDir => Path.Combine(_rootDir, "Profiles");
    private string LastSessionPath => Path.Combine(ProfilesDir, "_last-session.json");
    private static readonly JsonSerializerOptions ProfileJsonOptions = new() { WriteIndented = true };

    private static List<AppItem> CloneApps(IEnumerable<AppItem> apps) =>
        JsonSerializer.Deserialize<List<AppItem>>(JsonSerializer.Serialize(apps)) ?? new List<AppItem>();

    private static BuilderProfile CloneProfile(BuilderProfile profile) =>
        JsonSerializer.Deserialize<BuilderProfile>(JsonSerializer.Serialize(profile)) ?? new BuilderProfile();

    /// <summary>
    /// Fotografía de la configuración actual. Nunca incluye el PIN ni
    /// contraseñas (tampoco la de cifrado del backup ni credenciales de
    /// red, ni la clave local definida/temporal): el modelo de perfil
    /// no tiene campos para secretos. La definida vive en DPAPI ligada
    /// al profileId; la temporal, solo en memoria.
    /// </summary>
    private BuilderProfile CaptureProfile(string name, string profileId)
    {
        RefreshEntitlementValidity();
        ApplySelectedAppEdits();
        var (mode, max, expiry) = ReadUsbProfileControls(validate: false);
        var release = (CmbWin11Release.SelectedItem as ComboBoxItem)?.Tag?.ToString() ?? "26H2";
        return new BuilderProfile
        {
            SchemaVersion = BuilderProfile.CurrentSchemaVersion,
            ProfileId = string.IsNullOrWhiteSpace(profileId) ? Guid.NewGuid().ToString("N") : profileId,
            Name = name,
            PlanEdition = EffectivePlan,
            Lab = _isLab,
            UsbMode = mode,
            MaxInstallations = max,
            ExpiresOn = expiry?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
            WindowsEdition = string.IsNullOrWhiteSpace(CmbWindowsEdition.Text) ? "Windows 11 Pro" : CmbWindowsEdition.Text.Trim(),
            WindowsRelease = release,
            Branding = new BrandingConfig
            {
                CompanyName = TxtCompanyName.Text.Trim(),
                LogoPath = TxtLogoPath.Text.Trim(),
                ShowCompanyTextWithLogo = _config.Branding.ShowCompanyTextWithLogo,
                AccentColor = TxtAccentColor.Text.Trim(),
                SidebarColor = _config.Branding.SidebarColor,
                BackgroundColor = _config.Branding.BackgroundColor,
                CardColor = _config.Branding.CardColor,
                Title = TxtTitle.Text.Trim(),
                Subtitle = TxtSubtitle.Text.Trim()
            },
            DefaultDomain = TxtDefaultDomain.Text.Trim(),
            // Backup deseado completo (sin contraseña de cifrado ni
            // credenciales de red: no existen campos para guardarlas).
            Backup = ReadBackupControls(),
            // Cuenta local deseada (usuario/modo/cambio obligatorio).
            // Sin clave: definida en DPAPI, temporal solo en memoria.
            LocalAccount = ReadLocalAccountControls(),
            Apps = CloneApps(_apps),
            DesktopFiles = DesktopFilesListBox.Items.OfType<string>().ToList(),
            SecretsExcluded = true
        };
    }

    private void ApplyProfile(BuilderProfile profile, string sourceLabel)
    {
        // El perfil NO concede plan: su planEdition/lab son solo la foto
        // de cuando se guardó. Manda el entitlement verificado (o LAB
        // del entorno); las opciones Pro del perfil se conservan y el
        // gating decide qué viaja al USB.
        _config.License = new LicenseConfig
        {
            Edition = EffectivePlan,
            Source = _isLab ? "lab" : _entitlement != null ? "entitlement" : "default",
            Lab = _isLab
        };
        _config.Branding = profile.Branding ?? new BrandingConfig();
        _config.DefaultDomain = profile.DefaultDomain ?? string.Empty;
        _config.Backup = (profile.Backup ?? new BackupConfig()).Clone();
        _config.TargetWindowsEdition = profile.WindowsEdition;

        TxtCompanyName.Text = _config.Branding.CompanyName;
        TxtDefaultDomain.Text = _config.DefaultDomain;
        TxtLogoPath.Text = _config.Branding.LogoPath;
        TxtAccentColor.Text = _config.Branding.AccentColor;
        TxtTitle.Text = _config.Branding.Title;
        TxtSubtitle.Text = _config.Branding.Subtitle;
        // El PIN no viaja en perfiles: se conserva el que hubiera en pantalla
        // y se avisa para revisarlo. Nunca se sobrescribe desde un perfil.
        CmbWindowsEdition.Text = string.IsNullOrWhiteSpace(profile.WindowsEdition)
            ? "Windows 11 Pro" : profile.WindowsEdition;
        foreach (var item in CmbWin11Release.Items.OfType<ComboBoxItem>())
        {
            if (string.Equals(item.Tag?.ToString(), profile.WindowsRelease, StringComparison.OrdinalIgnoreCase))
                CmbWin11Release.SelectedItem = item;
        }

        _apps.Clear();
        foreach (var app in CloneApps(profile.Apps ?? new List<AppItem>())) _apps.Add(app);
        if (_apps.Count > 0) AppsListBox.SelectedIndex = 0;

        _config.UsbProfile = new UsbProfileConfig
        {
            Mode = profile.UsbMode,
            MaxInstallations = profile.MaxInstallations,
            ExpiresOn = profile.ExpiresOn
        };
        LoadUsbProfileControls();
        LoadBackupControls();
        // Cuenta local: configuración del perfil + clave definida desde
        // DPAPI de este equipo si existe para ese profileId (perfil
        // importado/exportado: no existirá y habrá que reintroducirla).
        // La temporal se limpia: hay que generarla y confirmarla.
        LoadLocalAccountControls(
            profile.LocalAccount ?? new LocalAccountConfig(),
            string.IsNullOrWhiteSpace(profile.ProfileId) ? "last-session" : profile.ProfileId);
        ApplyPlanUi();
        RefreshSidebarBranding();
        RefreshDesktopFiles();

        _currentProfileId = string.IsNullOrWhiteSpace(profile.Name) ? null : profile.ProfileId;
        _currentProfileName = string.IsNullOrWhiteSpace(profile.Name) ? null : profile.Name;
        if (!string.IsNullOrWhiteSpace(profile.Name)) TxtProfileName.Text = profile.Name;
        UpdateCurrentProfileUi();
        UpdateUsbProfileSummary();
        RefreshEngineStatus();

        var missingDesktop = (profile.DesktopFiles ?? new List<string>())
            .Where(f => !File.Exists(Path.Combine(_rootDir, "Installers", "DesktopFiles", f)))
            .ToList();
        Log($"Configuración cargada desde {sourceLabel}: plan actual {PlanLabel} " +
            $"(el perfil se guardó como {ZeroDeployPlan.Label(profile.PlanEdition)}{(profile.Lab ? ", LAB" : "")}; " +
            $"eso no concede Pro), {UsbModeLabel(SelectedUsbMode)}, {_apps.Count} apps, {profile.WindowsEdition}.");
        if ((profile.Lab || ZeroDeployPlan.IsLabEdition(profile.PlanEdition)) && !_isLab)
            Log("AVISO: es un perfil LAB de laboratorio. Sin modo LAB, sus opciones Pro quedan " +
                "conservadas pero no viajan al USB salvo que tu licencia las incluya.");
        if (ZeroDeployPlan.IsProEdition(profile.PlanEdition) && !_isLab && _entitlement == null)
            Log("AVISO: el perfil se guardó con plan Pro, pero no hay entitlement vigente en este " +
                "equipo: se trabaja en Free hasta activar/refrescar la licencia.");
        Log(BackupSummaryLine(detailed: true));
        Log("Recuerda: el perfil no contiene PIN ni contraseñas (tampoco la de cifrado del backup ni credenciales de red: se pedirán en WinPE). Revisa el PIN de salida IT y la cuenta local en «1 · Marca y dominio» antes de crear el USB: la clave definida solo se recupera si estaba guardada con DPAPI en este equipo para este perfil, y la temporal hay que generarla, copiarla y confirmarla en cada sesión.");
        if (missingDesktop.Count > 0)
            Log($"AVISO: el perfil recuerda archivos de escritorio que no están en Installers\\DesktopFiles: {string.Join(", ", missingDesktop)}. Vuelve a añadirlos si los necesitas (su contenido no viaja en el perfil).");
        if (!IsPro && !string.Equals(profile.UsbMode, "workshop", StringComparison.OrdinalIgnoreCase))
            Log("AVISO: el perfil pedía un modo USB Pro pero el plan actual es Free; se ha forzado taller con máximo 10 despliegues.");
        if (!HasBackupPro && _config.Backup.Enabled && _config.Backup.HasProOptions)
            Log("AVISO: el perfil trae opciones Pro de backup (extras, disco externo/red o cifrado) pero tu plan no incluye backup-pro; en el USB viajará solo el backup básico. Las opciones Pro quedan conservadas en el paso 3.");
    }

    private void UpdateCurrentProfileUi()
    {
        CurrentProfileText.Text = string.IsNullOrWhiteSpace(_currentProfileName)
            ? "Sin perfil (configuración suelta)"
            : _currentProfileName;
    }

    private static string Slugify(string name)
    {
        var slug = new string(name.Trim().ToLowerInvariant()
            .Select(c => char.IsLetterOrDigit(c) ? c : '-').ToArray());
        while (slug.Contains("--")) slug = slug.Replace("--", "-");
        slug = slug.Trim('-');
        return string.IsNullOrWhiteSpace(slug) ? "perfil" : slug[..Math.Min(slug.Length, 60)];
    }

    private void WriteProfileFile(BuilderProfile profile)
    {
        Directory.CreateDirectory(ProfilesDir);
        if (string.IsNullOrWhiteSpace(profile.FilePath))
        {
            var safeId = new string((profile.ProfileId ?? string.Empty)
                .Where(char.IsLetterOrDigit).ToArray());
            var suffix = safeId.Length >= 8 ? safeId[..8] : safeId;
            if (string.IsNullOrWhiteSpace(suffix)) suffix = Guid.NewGuid().ToString("N")[..8];
            profile.FilePath = Path.Combine(ProfilesDir, $"{Slugify(profile.Name)}-{suffix}.json");
        }
        profile.SchemaVersion = BuilderProfile.CurrentSchemaVersion;
        profile.SecretsExcluded = true;
        profile.UpdatedAtUtc = DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture);
        File.WriteAllText(profile.FilePath, JsonSerializer.Serialize(profile, ProfileJsonOptions));
    }

    private void RefreshProfiles(bool selectCurrent = false)
    {
        var selectedId = selectCurrent
            ? _currentProfileId
            : (ProfilesListBox.SelectedItem as BuilderProfile)?.ProfileId;
        _profiles.Clear();
        try
        {
            if (Directory.Exists(ProfilesDir))
            {
                foreach (var file in Directory.GetFiles(ProfilesDir, "*.json")
                             .Where(f => !Path.GetFileName(f).StartsWith("_", StringComparison.Ordinal))
                             .OrderBy(f => f, StringComparer.OrdinalIgnoreCase))
                {
                    try
                    {
                        var profile = JsonSerializer.Deserialize<BuilderProfile>(File.ReadAllText(file));
                        if (profile == null) continue;
                        profile.FilePath = file;
                        _profiles.Add(profile);
                    }
                    catch (Exception ex)
                    {
                        Log($"AVISO: perfil ilegible ignorado ({Path.GetFileName(file)}): {ex.Message}");
                    }
                }
            }
        }
        catch (Exception ex)
        {
            Log($"AVISO: no se pudieron leer los perfiles: {ex.Message}");
        }

        var sorted = _profiles.OrderBy(p => p.Name, StringComparer.OrdinalIgnoreCase).ToList();
        _profiles.Clear();
        foreach (var profile in sorted) _profiles.Add(profile);

        ProfilesEmptyText.Visibility = _profiles.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        var toSelect = _profiles.FirstOrDefault(p =>
            string.Equals(p.ProfileId, selectedId, StringComparison.OrdinalIgnoreCase));
        ProfilesListBox.SelectedItem = toSelect;
        UpdateSelectedProfileDetail();
    }

    private void ProfilesListBox_SelectionChanged(object sender, SelectionChangedEventArgs e) { if (_uiReady) UpdateSelectedProfileDetail(); }

    private void UpdateSelectedProfileDetail()
    {
        var profile = ProfilesListBox.SelectedItem as BuilderProfile;
        var has = profile != null;
        BtnLoadProfile.IsEnabled = has;
        BtnCreateUsbFromProfile.IsEnabled = has;
        BtnDuplicateProfile.IsEnabled = has;
        BtnExportProfile.IsEnabled = has;
        BtnDeleteProfile.IsEnabled = has;
        if (!has)
        {
            SelectedProfileDetailText.Text = _profiles.Count == 0
                ? "Todavía no hay perfiles guardados."
                : "Selecciona un perfil de la lista para cargarlo, duplicarlo, exportarlo o crear un USB desde él.";
            return;
        }

        var updated = DateTime.TryParse(profile!.UpdatedAtUtc, CultureInfo.InvariantCulture,
            DateTimeStyles.RoundtripKind, out var parsed)
            ? parsed.ToLocalTime().ToString("dd/MM/yyyy HH:mm", CultureInfo.InvariantCulture)
            : profile.UpdatedAtUtc;
        var selectedApps = profile.Apps
            .Where(a => a.IsDefaultSelected || string.Equals(a.Category, "Mandatory", StringComparison.OrdinalIgnoreCase))
            .Select(a => a.Name).ToList();
        SelectedProfileDetailText.Text =
            $"{profile.Name}\n{profile.Summary}\n" +
            $"Marca: {profile.Branding?.CompanyName} · Dominio: {(string.IsNullOrWhiteSpace(profile.DefaultDomain) ? "sin dominio" : profile.DefaultDomain)} · " +
            $"Apps incluidas: {(selectedApps.Count == 0 ? "ninguna marcada" : string.Join(", ", selectedApps))}\n" +
            $"Backup: {(profile.Backup ?? new BackupConfig()).SummaryLabel(ZeroDeployPlan.IsProEdition(profile.PlanEdition) || profile.Lab)} (sin contraseña guardada; se pedirá en WinPE si hay cifrado).\n" +
            $"Cuenta local: {(profile.LocalAccount ?? new LocalAccountConfig()).SummaryLabel(profile.UsbMode)} (la clave no va en el perfil: definida en DPAPI de este equipo o temporal por generar).\n" +
            $"Actualizado: {updated} · Sin PIN ni contraseñas en el JSON (hay que revisarlos al cargar).";
        TxtProfileName.Text = profile.Name;
    }

    private bool SaveProfileNamed(string name, bool confirmOverwrite)
    {
        name = name.Trim();
        if (string.IsNullOrWhiteSpace(name))
        {
            MessageBox.Show("Pon un nombre al perfil, por ejemplo «Taller — Chrome y 7-Zip».",
                "Guardar perfil", MessageBoxButton.OK, MessageBoxImage.Information);
            return false;
        }

        // Clave local escrita pero inválida: no guardar un perfil que
        // luego no podrá crear el USB de taller.
        var typedLocalPassword = TxtLocalAccountPassword.Password;
        if (!string.IsNullOrEmpty(typedLocalPassword))
        {
            var localErrors = LocalAccountConfig.ValidatePassword(
                typedLocalPassword, ReadLocalAccountControls().Username);
            if (localErrors.Count > 0)
            {
                MessageBox.Show(string.Join("\n\n", localErrors), "Cuenta local",
                    MessageBoxButton.OK, MessageBoxImage.Warning);
                return false;
            }
        }

        var existing = _profiles.FirstOrDefault(p =>
            string.Equals(p.Name, name, StringComparison.OrdinalIgnoreCase));
        var maxProfiles = _isLab ? null : _entitlement?.Limits.MaxProfiles;
        if (existing == null && maxProfiles is > 0 && _profiles.Count >= maxProfiles.Value)
        {
            MessageBox.Show(
                $"Tu licencia {PlanLabel} permite como máximo {maxProfiles} perfiles guardados " +
                $"y ya tienes {_profiles.Count}. Elimina uno o sobrescribe un perfil existente.",
                "Guardar perfil", MessageBoxButton.OK, MessageBoxImage.Warning);
            return false;
        }
        if (existing != null && confirmOverwrite)
        {
            var confirm = MessageBox.Show(
                $"Ya existe un perfil llamado «{existing.Name}».\n\n¿Sobrescribirlo con la configuración actual?",
                "Guardar perfil", MessageBoxButton.YesNo, MessageBoxImage.Question);
            if (confirm != MessageBoxResult.Yes) return false;
        }

        var profile = CaptureProfile(name, existing?.ProfileId ?? Guid.NewGuid().ToString("N"));
        if (existing != null)
        {
            profile.CreatedAtUtc = existing.CreatedAtUtc;
            profile.FilePath = existing.FilePath;
        }
        else
        {
            profile.CreatedAtUtc = DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture);
        }
        WriteProfileFile(profile);
        _currentProfileId = profile.ProfileId;
        _currentProfileName = profile.Name;
        // La clave definida (escrita o ya cargada) queda en DPAPI ligada
        // a este perfil; en su JSON nunca va, ni en claro ni cifrada.
        var localToStore = !string.IsNullOrEmpty(typedLocalPassword)
            ? typedLocalPassword : _technicianPassword;
        if (!string.IsNullOrEmpty(localToStore))
        {
            try
            {
                LocalAccountSecretStore.Save(profile.ProfileId, localToStore);
                _technicianPassword = localToStore;
                if (!string.IsNullOrEmpty(typedLocalPassword))
                    TxtLocalAccountPassword.Password = string.Empty;
            }
            catch (Exception ex)
            {
                Log($"AVISO: no se pudo guardar la clave local con DPAPI: {ex.Message} El perfil se guardó sin ella y habrá que reintroducirla.");
            }
        }
        UpdateCurrentProfileUi();
        UpdateLocalAccountUi();
        RefreshProfiles(selectCurrent: true);
        AutosaveLastSession(force: true);
        Log($"Perfil «{profile.Name}» guardado en Profiles\\{Path.GetFileName(profile.FilePath)} (sin PIN ni contraseñas en el JSON; clave local definida, si la hay, en DPAPI de este equipo).");
        return true;
    }

    private void SaveProfile_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy) { MessageBox.Show("Hay una operación en curso. Espera a que termine.", "ZeroDeploy Builder", MessageBoxButton.OK, MessageBoxImage.Information); return; }
        var name = TxtProfileName.Text.Trim();
        if (string.IsNullOrWhiteSpace(name))
            name = $"{TxtCompanyName.Text.Trim()} — {UsbModeLabel(SelectedUsbMode)}";
        SaveProfileNamed(name, confirmOverwrite: true);
    }

    private void LoadProfile_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy) { MessageBox.Show("Hay una operación en curso. Espera a que termine.", "ZeroDeploy Builder", MessageBoxButton.OK, MessageBoxImage.Information); return; }
        if (ProfilesListBox.SelectedItem is not BuilderProfile profile) return;
        ApplyProfile(CloneProfile(profile), $"el perfil «{profile.Name}»");
        AutosaveLastSession(force: true);
        MessageBox.Show(
            $"Perfil «{profile.Name}» cargado.\n\n{profile.Summary}\n\n" +
            "El perfil no contiene PIN ni contraseñas en su JSON (tampoco la de cifrado del backup: se pedirá en WinPE). " +
            "Revisa el PIN y la cuenta local en «1 · Marca y dominio» (la clave definida solo estará si se guardó con DPAPI en este equipo para este perfil; la temporal hay que generarla, copiarla y confirmarla) y el backup en el paso 3. " +
            "Cuando quieras, ve al paso 5 y crea el USB sin reconfigurar.",
            "Perfil cargado", MessageBoxButton.OK, MessageBoxImage.Information);
    }

    private void CreateUsbFromProfile_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy) { MessageBox.Show("Hay una operación en curso. Espera a que termine.", "ZeroDeploy Builder", MessageBoxButton.OK, MessageBoxImage.Information); return; }
        if (ProfilesListBox.SelectedItem is not BuilderProfile profile) return;
        ApplyProfile(CloneProfile(profile), $"el perfil «{profile.Name}»");
        AutosaveLastSession(force: true);
        ShowTab(5);
        Log($"Perfil «{profile.Name}» listo en el paso 5. Elige el pendrive y pulsa «Crear USB listo para desplegar»; no hace falta reconfigurar nada.");
    }

    private void DuplicateProfile_Click(object sender, RoutedEventArgs e)
    {
        if (ProfilesListBox.SelectedItem is not BuilderProfile profile) return;
        var copy = CloneProfile(profile);
        var sourceProfileId = profile.ProfileId;
        copy.ProfileId = Guid.NewGuid().ToString("N");
        copy.FilePath = string.Empty;
        copy.CreatedAtUtc = DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture);
        var baseName = $"{profile.Name} (copia)";
        copy.Name = baseName;
        for (int i = 2; _profiles.Any(p => string.Equals(p.Name, copy.Name, StringComparison.OrdinalIgnoreCase)); i++)
            copy.Name = $"{baseName} {i}";
        WriteProfileFile(copy);
        // La copia local conserva la clave definida en DPAPI (nuevo
        // profileId); sigue sin ir en ningún JSON.
        try { LocalAccountSecretStore.Copy(sourceProfileId, copy.ProfileId); }
        catch { /* sin clave en la copia: habrá que reintroducirla */ }
        RefreshProfiles();
        ProfilesListBox.SelectedItem = _profiles.FirstOrDefault(p => p.ProfileId == copy.ProfileId);
        Log($"Perfil duplicado como «{copy.Name}» (clave local definida, si la había, copiada solo dentro del almacén DPAPI de este equipo).");
    }

    private void ExportProfile_Click(object sender, RoutedEventArgs e)
    {
        if (ProfilesListBox.SelectedItem is not BuilderProfile profile) return;
        var dlg = new SaveFileDialog
        {
            Title = "Exportar perfil ZeroDeploy",
            Filter = "Perfil ZeroDeploy (JSON)|*.json",
            FileName = $"{Slugify(profile.Name)}.zerodeploy-profile.json"
        };
        if (dlg.ShowDialog() != true) return;
        var export = CloneProfile(profile);
        export.FilePath = string.Empty;
        export.SecretsExcluded = true;
        // LocalAccount del modelo solo lleva usuario/modo/cambio
        // obligatorio: ni la clave definida (DPAPI local) ni la
        // temporal (memoria) pueden salir en la exportación.
        File.WriteAllText(dlg.FileName, JsonSerializer.Serialize(export, ProfileJsonOptions));
        Log($"Perfil «{profile.Name}» exportado a {dlg.FileName}. No contiene PIN ni contraseñas, tampoco la clave local.");
        MessageBox.Show(
            "Perfil exportado.\n\nNo contiene el PIN de salida IT ni contraseñas de dominio, cuenta local, cifrado del backup o red: " +
            "quien lo importe tendrá que revisarlos en su Builder (la clave local definida se guarda con DPAPI en cada equipo y no viaja ni cifrada en el JSON; la temporal se genera y confirma allí; la del backup se pedirá en WinPE). Sí viaja la configuración de la cuenta local (usuario, modo y cambio obligatorio) y la del backup, incluida la ruta UNC si la pusiste. Los archivos de escritorio solo viajan por nombre y los argumentos silenciosos de las apps forman parte de su definición: revísalos si contenían credenciales.",
            "Exportar perfil", MessageBoxButton.OK, MessageBoxImage.Information);
    }

    private void ImportProfile_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy) { MessageBox.Show("Hay una operación en curso. Espera a que termine.", "ZeroDeploy Builder", MessageBoxButton.OK, MessageBoxImage.Information); return; }
        var dlg = new OpenFileDialog
        {
            Title = "Importar perfil ZeroDeploy",
            Filter = "Perfil ZeroDeploy (JSON)|*.json|Todos|*.*"
        };
        if (dlg.ShowDialog() != true) return;
        try
        {
            var profile = JsonSerializer.Deserialize<BuilderProfile>(File.ReadAllText(dlg.FileName))
                ?? throw new InvalidOperationException("El archivo está vacío o no es un perfil.");
            if (profile.SchemaVersion < 1 || profile.SchemaVersion > BuilderProfile.CurrentSchemaVersion)
                throw new InvalidOperationException(
                    $"Versión de perfil no soportada ({profile.SchemaVersion}). Actualiza ZeroDeploy Builder e inténtalo de nuevo.");
            profile.Apps ??= new List<AppItem>();
            ValidateImportedProfile(profile);
            profile.Branding ??= new BrandingConfig();
            profile.LocalAccount ??= new LocalAccountConfig();
            profile.LocalAccount.Username =
                string.IsNullOrWhiteSpace(profile.LocalAccount.Username)
                    ? LocalAccountConfig.DefaultUsername
                    : profile.LocalAccount.Username.Trim();
            profile.LocalAccount.PasswordMode =
                LocalAccountConfig.NormalizePasswordMode(profile.LocalAccount.PasswordMode);
            profile.Backup ??= new BackupConfig();
            profile.Backup.Destination = BackupConfig.NormalizeDestination(profile.Backup.Destination);
            profile.Backup.NetworkUncPath = (profile.Backup.NetworkUncPath ?? string.Empty).Trim();
            profile.FilePath = string.Empty;
            // ID siempre nuevo: el importado no se usa en rutas ni se confia en el.
            profile.ProfileId = Guid.NewGuid().ToString("N");
            if (string.IsNullOrWhiteSpace(profile.Name)) profile.Name = "Perfil importado";
            var baseName = profile.Name;
            for (int i = 2; _profiles.Any(p => string.Equals(p.Name, profile.Name, StringComparison.OrdinalIgnoreCase)); i++)
                profile.Name = $"{baseName} (importado{(i > 2 ? $" {i}" : "")})";
            WriteProfileFile(profile);
            RefreshProfiles();
            ProfilesListBox.SelectedItem = _profiles.FirstOrDefault(p => p.ProfileId == profile.ProfileId);
            Log($"Perfil importado como «{profile.Name}». Pulsa «Cargar perfil» o «Crear USB desde este perfil». Recuerda revisar PIN y cuenta local: ninguna clave viaja en el perfil; la definida hay que reintroducirla (DPAPI de este equipo) y la temporal generarla y confirmarla.");
        }
        catch (Exception ex)
        {
            Log($"ERROR importando el perfil: {ex.Message}");
            MessageBox.Show($"No se pudo importar el perfil.\n\n{ex.Message}", "Importar perfil",
                MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private static void ValidateImportedProfile(BuilderProfile profile)
    {
        if (profile.Apps.Count > 200)
            throw new InvalidOperationException("El perfil trae demasiadas aplicaciones; no parece un perfil ZeroDeploy válido.");
        foreach (var app in profile.Apps)
        {
            if (string.IsNullOrWhiteSpace(app.Id) || app.Id.Length > 100)
                throw new InvalidOperationException("El perfil trae una aplicación sin identificador válido.");
            var local = (app.LocalPath ?? string.Empty).Trim();
            if (local.Length > 0 &&
                (Path.IsPathRooted(local) || local.Contains("..") || local.StartsWith("\\\\")))
                throw new InvalidOperationException(
                    $"La aplicación '{app.Id}' trae una ruta local no segura ('{local}'). Solo rutas relativas dentro de Installers\\Custom.");
        }
        foreach (var desktop in profile.DesktopFiles ?? new List<string>())
        {
            if (desktop.Contains("..") || Path.IsPathRooted(desktop) ||
                desktop.Contains("/") || desktop.Contains("\\"))
                throw new InvalidOperationException(
                    $"El perfil trae un archivo de escritorio no seguro ('{desktop}').");
        }
        var logo = (profile.Branding?.LogoPath ?? string.Empty).Trim();
        if (logo.Length > 0 && (Path.IsPathRooted(logo) || logo.Contains("..")))
            throw new InvalidOperationException("El perfil trae una ruta de logo no segura.");
        // Cuenta local importada: solo usuario/modo/cambio obligatorio.
        // Un JSON con campos de clave extra se ignora al deserializar
        // (el modelo no los tiene) y nunca se usa como secreto.
        if (profile.LocalAccount != null &&
            !LocalAccountConfig.IsValidUsername(profile.LocalAccount.Username, out var localError))
            throw new InvalidOperationException($"Cuenta local del perfil no válida: {localError}");
    }

    private void DeleteProfile_Click(object sender, RoutedEventArgs e)
    {
        if (ProfilesListBox.SelectedItem is not BuilderProfile profile) return;
        var confirm = MessageBox.Show(
            $"¿Eliminar el perfil «{profile.Name}»?\n\nSe borrará Profiles\\{Path.GetFileName(profile.FilePath)}. " +
            "La configuración actual en pantalla no cambia.",
            "Eliminar perfil", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No);
        if (confirm != MessageBoxResult.Yes) return;
        try { if (File.Exists(profile.FilePath)) File.Delete(profile.FilePath); }
        catch (Exception ex) { Log($"ERROR eliminando el perfil: {ex.Message}"); return; }
        // Su clave local definida también se olvida en este equipo.
        LocalAccountSecretStore.Delete(profile.ProfileId);
        if (string.Equals(_currentProfileId, profile.ProfileId, StringComparison.OrdinalIgnoreCase))
        {
            _currentProfileId = null;
            _currentProfileName = null;
            _technicianPassword = null;
            TxtLocalAccountPassword.Password = string.Empty;
            UpdateCurrentProfileUi();
            UpdateLocalAccountUi();
        }
        RefreshProfiles();
        Log($"Perfil «{profile.Name}» eliminado, incluida su clave local guardada con DPAPI en este equipo.");
    }

    private void OpenProfilesFolder_Click(object sender, RoutedEventArgs e)
    {
        Directory.CreateDirectory(ProfilesDir);
        Process.Start(new ProcessStartInfo { FileName = ProfilesDir, UseShellExecute = true });
    }

    /// <summary>Tras crear un USB con éxito: ofrecer guardar/actualizar perfil.</summary>
    private void OfferSaveProfileAfterUsb()
    {
        var current = _profiles.FirstOrDefault(p =>
            string.Equals(p.ProfileId, _currentProfileId, StringComparison.OrdinalIgnoreCase));
        if (current != null)
        {
            var update = MessageBox.Show(
                $"¿Actualizar el perfil «{current.Name}» con la configuración que acabas de usar?\n\n" +
                "Así el próximo USB saldrá igual sin reconfigurar. El PIN y las contraseñas no van en el JSON del perfil (la clave local definida queda en DPAPI de este equipo; la temporal no se guarda).",
                "Guardar perfil", MessageBoxButton.YesNo, MessageBoxImage.Question);
            if (update == MessageBoxResult.Yes)
                SaveProfileNamed(current.Name, confirmOverwrite: false);
            return;
        }

        var suggested = !string.IsNullOrWhiteSpace(TxtProfileName.Text)
            ? TxtProfileName.Text.Trim()
            : $"{TxtCompanyName.Text.Trim()} — {UsbModeLabel(SelectedUsbMode)} {DateTime.Today:yyyy-MM-dd}";
        var save = MessageBox.Show(
            $"¿Guardar esta configuración como perfil «{suggested}»?\n\n" +
            "Podrás crear otro USB igual desde Perfiles sin reconfigurar. " +
            "El PIN y las contraseñas no van en el JSON del perfil (la clave local definida queda en DPAPI de este equipo; la temporal no se guarda). " +
            "Puedes cambiar el nombre después duplicándolo o guardándolo con otro nombre.",
            "Guardar perfil", MessageBoxButton.YesNo, MessageBoxImage.Question);
        if (save == MessageBoxResult.Yes)
        {
            var name = suggested;
            for (int i = 2; _profiles.Any(p => string.Equals(p.Name, name, StringComparison.OrdinalIgnoreCase)); i++)
                name = $"{suggested} ({i})";
            SaveProfileNamed(name, confirmOverwrite: false);
        }
    }

    // --- Autoguardado de la última configuración (sin secretos en claro) ---

    private void StartAutosave()
    {
        _autosaveTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(4) };
        _autosaveTimer.Tick += (_, _) => { if (!_isBusy) AutosaveLastSession(force: false); };
        _autosaveTimer.Start();
    }

    private void RestoreLastSession()
    {
        try
        {
            if (File.Exists(LastSessionPath))
            {
                var profile = JsonSerializer.Deserialize<BuilderProfile>(File.ReadAllText(LastSessionPath));
                if (profile != null && profile.SchemaVersion <= BuilderProfile.CurrentSchemaVersion)
                {
                    ApplyProfile(profile, "la última configuración autoguardada");
                    AutosaveStatusText.Text = "Autoguardado: última configuración restaurada";
                }
            }
        }
        catch (Exception ex)
        {
            Log($"AVISO: no se pudo restaurar la última configuración autoguardada: {ex.Message}");
        }
        finally
        {
            _autosaveReady = true;
            _lastAutosaveHash = string.Empty;
            AutosaveLastSession(force: true);
        }
    }

    private void AutosaveLastSession(bool force)
    {
        if (!_autosaveReady) return;
        try
        {
            var profile = CaptureProfile(_currentProfileName ?? string.Empty, _currentProfileId ?? "last-session");
            profile.CreatedAtUtc = string.Empty;
            profile.UpdatedAtUtc = string.Empty;
            var payload = JsonSerializer.Serialize(profile, ProfileJsonOptions);
            var hash = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(payload)));
            if (!force && hash == _lastAutosaveHash) return;
            profile.UpdatedAtUtc = DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture);
            Directory.CreateDirectory(ProfilesDir);
            File.WriteAllText(LastSessionPath, JsonSerializer.Serialize(profile, ProfileJsonOptions));
            _lastAutosaveHash = hash;
            AutosaveStatusText.Text = $"Autoguardado: {DateTime.Now:HH:mm:ss} (sin PIN ni claves en claro)";
        }
        catch (Exception ex)
        {
            AutosaveStatusText.Text = "Autoguardado: no se pudo escribir en Profiles";
            if (force) Log($"AVISO: no se pudo autoguardar la última configuración: {ex.Message}");
        }
    }

    // ==================================================================
    // Prerrequisitos Windows ADK + complemento WinPE: detección
    // (registro/rutas conocidas), instalación oficial desde Microsoft
    // con UAC e instalación silenciosa, y bloqueo antes de formatear.
    // Enlaces fwlink oficiales de la página de Microsoft Learn
    // «Download and install the Windows ADK» (ADK 10.1.26100).
    // ==================================================================

    private const string AdkSetupUrl = "https://go.microsoft.com/fwlink/?linkid=2289980";
    private const string AdkWinPeSetupUrl = "https://go.microsoft.com/fwlink/?linkid=2289981";
    private const string AdkGuideUrl = "https://learn.microsoft.com/en-us/windows-hardware/get-started/adk-install";
    private AdkPrerequisiteStatus DetectAdkPrerequisites(bool forceRefresh = false)
    {
        if (!forceRefresh && _adkStatusCache != null &&
            DateTime.UtcNow - _adkStatusCacheAtUtc < TimeSpan.FromSeconds(15))
            return _adkStatusCache;

        var candidates = new List<AdkPrerequisites.Candidate>();
        var priority = 0;
        void AddCandidate(string? path, string source)
        {
            if (!string.IsNullOrWhiteSpace(path))
                candidates.Add(new AdkPrerequisites.Candidate(path, source, priority++));
        }

        // 1) Registro Windows Kits (KitsRoot10), vistas 32 y 64 bits.
        foreach (var view in new[] { RegistryView.Registry32, RegistryView.Registry64 })
        {
            try
            {
                using var baseKey = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, view);
                using var kitsKey = baseKey.OpenSubKey(@"SOFTWARE\Microsoft\Windows Kits\Installed Roots");
                AddCandidate(kitsKey?.GetValue("KitsRoot10") as string, $"registro KitsRoot10 ({view})");
            }
            catch { /* registro no accesible: quedan entorno y rutas conocidas */ }
        }

        // 2) Variables del Deployment and Imaging Tools Environment y
        //    override explícito de ZeroDeploy.
        foreach (var env in new[]
                 {
                     "ZERODEPLOY_ADK_ROOT", "WinPERoot", "DandIRoot", "DISMRoot",
                     "WindowsKitsRoot", "KitsRoot10",
                 })
        {
            AddCandidate(Environment.GetEnvironmentVariable(env), $"variable {env}");
        }

        // 3) InstallLocation de desinstalación (ADK y complemento WinPE
        //    pueden estar registrados en raíces distintas).
        var uninstall = ReadAdkUninstallInfo();
        foreach (var location in uninstall.InstallLocations)
            AddCandidate(location, "registro de desinstalación");

        // 4) Rutas conocidas según Program Files del equipo (no solo C:).
        foreach (var env in new[] { "ProgramFiles(x86)", "ProgramFiles" })
        {
            var programFiles = Environment.GetEnvironmentVariable(env);
            if (!string.IsNullOrWhiteSpace(programFiles))
                AddCandidate(Path.Combine(programFiles, "Windows Kits", "10"), $"ruta conocida {env}");
        }
        AddCandidate(@"C:\Program Files (x86)\Windows Kits\10", "ruta conocida");
        AddCandidate(@"C:\Program Files\Windows Kits\10", "ruta conocida");

        var status = AdkPrerequisites.Evaluate(
            candidates,
            FileReady,
            dir =>
            {
                try
                {
                    return Directory.Exists(dir)
                        ? Directory.GetDirectories(dir)
                        : Array.Empty<string>();
                }
                catch { return Array.Empty<string>(); }
            });

        status.AdkVersion = uninstall.AdkVersion ?? FileVersionOf(status.DismPath);
        status.WinPeVersion = uninstall.WinPeVersion ??
            FileVersionOf(status.WinPeRoot == null
                ? null
                : Path.Combine(status.WinPeRoot, "Media", "EFI", "Boot", "bootx64.efi"));

        _adkStatusCache = status;
        _adkStatusCacheAtUtc = DateTime.UtcNow;
        return status;
    }

    private static string? FileVersionOf(string? path)
    {
        try
        {
            if (string.IsNullOrWhiteSpace(path) || !File.Exists(path)) return null;
            var version = FileVersionInfo.GetVersionInfo(path).ProductVersion?.Trim();
            return string.IsNullOrWhiteSpace(version) ? null : version;
        }
        catch { return null; }
    }

    private sealed record AdkUninstallInfo(
        string? AdkVersion, string? WinPeVersion, List<string> InstallLocations);

    private static AdkUninstallInfo ReadAdkUninstallInfo()
    {
        string? adk = null, winPe = null;
        var locations = new List<string>();
        foreach (var view in new[] { RegistryView.Registry32, RegistryView.Registry64 })
        {
            try
            {
                using var baseKey = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, view);
                using var uninstall = baseKey.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall");
                if (uninstall == null) continue;
                foreach (var subName in uninstall.GetSubKeyNames())
                {
                    using var sub = uninstall.OpenSubKey(subName);
                    if (sub?.GetValue("DisplayName") is not string displayName) continue;
                    var isWinPe = displayName.Contains("Windows PE", StringComparison.OrdinalIgnoreCase) &&
                        (displayName.Contains("Add-on", StringComparison.OrdinalIgnoreCase) ||
                         displayName.Contains("Addon", StringComparison.OrdinalIgnoreCase) ||
                         displayName.Contains("complemento", StringComparison.OrdinalIgnoreCase));
                    var isAdk = displayName.Contains("Assessment and Deployment Kit", StringComparison.OrdinalIgnoreCase) ||
                        displayName.Contains("Windows ADK", StringComparison.OrdinalIgnoreCase);
                    if (!isWinPe && !isAdk) continue;
                    var version = sub.GetValue("DisplayVersion") as string;
                    if (isWinPe) winPe ??= version;
                    else adk ??= version;
                    if (sub.GetValue("InstallLocation") is string location &&
                        !string.IsNullOrWhiteSpace(location))
                        locations.Add(location.Trim());
                }
            }
            catch { /* sin acceso al registro: quedan KitsRoot10 y rutas conocidas */ }
        }
        return new AdkUninstallInfo(adk, winPe, locations);
    }

    private void OpenAdkGuide_Click(object sender, RoutedEventArgs e) =>
        Process.Start(new ProcessStartInfo { FileName = AdkGuideUrl, UseShellExecute = true });

    private async void InstallAdk_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy)
        {
            MessageBox.Show("Hay una operación en curso. Espera a que termine.", "ZeroDeploy Builder", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }
        await EnsureAdkReadyAsync(offerInstall: true, skipOffer: true);
        RefreshEngineStatus();
    }

    /// <summary>
    /// Puerta de prerrequisitos: si falta ADK/WinPE avisa antes de tocar
    /// el pendrive, ofrece instalar desde Microsoft y, si la instalación
    /// se verifica, devuelve true para que el flujo continúe/reintente.
    /// </summary>
    private async Task<bool> EnsureAdkReadyAsync(bool offerInstall, bool skipOffer = false)
    {
        var status = DetectAdkPrerequisites(forceRefresh: true);
        if (status.IsReady) return true;
        LogAdkMissing(status);
        RefreshEngineStatus();
        if (!offerInstall) return false;

        var missing = new List<string>();
        if (!status.AdkInstalled) missing.Add("Windows ADK (Deployment Tools)");
        if (!status.WinPeAddonInstalled) missing.Add("complemento Windows PE del ADK");
        if (missing.Count == 0)
            missing.Add("archivos completos del ADK/WinPE en la raíz detectada");

        if (!skipOffer)
        {
            var offer = MessageBox.Show(
                $"Falta {string.Join(" y ", missing)}, necesario para preparar el arranque WinPE del USB.\n\n" +
                "No se ha tocado ni se formateará el pendrive sin estos prerrequisitos.\n\n" +
                "¿Instalar ahora desde Microsoft? Se descargarán los instaladores oficiales (ADK y complemento WinPE de la misma versión), " +
                "Windows pedirá permiso de administrador (UAC) y la instalación será silenciosa. " +
                "Al terminar se verificará y el flujo de creación del USB continuará automáticamente.\n\n" +
                "Pulsa «No» para cancelar sin tocar nada (en el paso 4 tienes la guía oficial de Microsoft).",
                "Faltan prerrequisitos: Windows ADK / WinPE",
                MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No);
            if (offer != MessageBoxResult.Yes)
            {
                Log("Instalación de prerrequisitos cancelada por el usuario. No se ha tocado el pendrive.");
                return false;
            }
        }

        _isBusy = true;
        CreateUsbBtn.IsEnabled = false;
        BtnInstallAdk.IsEnabled = false;
        BtnInstallAdkUsb.IsEnabled = false;
        try
        {
            UsbWorkflowStatusText.Text = "Instalando prerrequisitos de Microsoft (ADK/WinPE)… Revisa el registro de actividad.";
            await InstallAdkFromMicrosoftAsync(status, repair: false);
            var afterInstall = await WaitForAdkReadyAsync();
            if (!afterInstall.IsReady)
            {
                // Código 0 no basta: si faltan archivos se repara una vez
                // reinstalando solo el componente incompleto en la raíz
                // detectada, sin pedir desinstalar nada al usuario.
                Log("La primera instalación no dejó archivos completos; reparando el componente que falta…");
                LogAdkMissing(afterInstall);
                await InstallAdkFromMicrosoftAsync(afterInstall, repair: true);
                afterInstall = await WaitForAdkReadyAsync();
            }
            if (!afterInstall.IsReady)
                LogAdkMissing(afterInstall);
        }
        catch (Exception ex)
        {
            Log($"ERROR instalando prerrequisitos: {ex.Message}");
            UsbWorkflowStatusText.Text = "No se pudieron instalar los prerrequisitos. El pendrive no se ha tocado.";
            var guide = MessageBox.Show(
                $"No se pudieron instalar los prerrequisitos automáticamente.\n\n{ex.Message}\n\n" +
                "El pendrive no se ha tocado y la creación del USB queda bloqueada hasta instalarlos.\n\n" +
                "¿Abrir la guía oficial de Microsoft para instalar el ADK y el complemento WinPE manualmente? " +
                "Instala ambos en la misma versión (la ruta personalizada es válida), vuelve al Builder y pulsa «Crear USB» otra vez.",
                "No se pudieron instalar los prerrequisitos",
                MessageBoxButton.YesNo, MessageBoxImage.Error);
            if (guide == MessageBoxResult.Yes)
                Process.Start(new ProcessStartInfo { FileName = AdkGuideUrl, UseShellExecute = true });
            return false;
        }
        finally
        {
            _isBusy = false;
            CreateUsbBtn.IsEnabled = true;
            BtnInstallAdk.IsEnabled = true;
            BtnInstallAdkUsb.IsEnabled = true;
            RefreshEngineStatus();
        }

        var verified = DetectAdkPrerequisites(forceRefresh: true);
        RefreshEngineStatus();
        if (!verified.IsReady)
        {
            LogAdkMissing(verified);
            var guide = MessageBox.Show(
                "La instalación terminó pero el Builder sigue sin detectar archivos completos del ADK/complemento WinPE.\n\n" +
                "El pendrive no se ha tocado. Revisa el registro de actividad, reinicia el equipo si el instalador lo pidió y vuelve a intentarlo, " +
                "o sigue la guía oficial de Microsoft.\n\n¿Abrir la guía oficial ahora?",
                "Prerrequisitos no verificados",
                MessageBoxButton.YesNo, MessageBoxImage.Error);
            if (guide == MessageBoxResult.Yes)
                Process.Start(new ProcessStartInfo { FileName = AdkGuideUrl, UseShellExecute = true });
            return false;
        }

        Log($"Prerrequisitos verificados: ADK {verified.AdkVersion ?? ""} y complemento WinPE {verified.WinPeVersion ?? ""} listos.".Trim());
        UsbWorkflowStatusText.Text = "Prerrequisitos de Microsoft instalados y verificados.";
        return true;
    }

    private async Task<AdkPrerequisiteStatus> WaitForAdkReadyAsync()
    {
        // El instalador puede terminar antes de que registro/archivos
        // sean visibles para este proceso: se sondea sin exigir reinicio.
        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(45);
        while (true)
        {
            var current = DetectAdkPrerequisites(forceRefresh: true);
            if (current.IsReady || DateTime.UtcNow >= deadline) return current;
            await Task.Delay(TimeSpan.FromSeconds(2));
        }
    }

    private async Task InstallAdkFromMicrosoftAsync(AdkPrerequisiteStatus status, bool repair)
    {
        var installAdk = !status.AdkInstalled;
        var installWinPe = !status.WinPeAddonInstalled;
        // Si ya hay una raíz detectada (aunque incompleta), se instala/
        // repara ahí; no se crea una segunda instalación en otra ruta.
        var installPath = AdkPrerequisites.InstallPathFor(
            status.AdkInstalled || !installAdk ? status.AdkRoot
            : status.WinPeRoot == null ? status.AdkRoot
            : AdkPrerequisites.NormalizeAdkRoot(status.WinPeRoot));
        var installPathArg = string.IsNullOrWhiteSpace(installPath)
            ? string.Empty
            : $" /installpath \"{installPath}\"";
        if (repair) Log("Reparación: se reinstala solo el componente incompleto, sin desinstalar el ADK.");
        var workDir = Path.Combine(Path.GetTempPath(), "ZeroDeploy-AdkInstall-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(workDir);
        Log($"Descargando instaladores oficiales de Microsoft en {workDir}…");

        if (installAdk)
        {
            var setup = Path.Combine(workDir, "adksetup.exe");
            await DownloadOfficialInstallerAsync(AdkSetupUrl, setup, "Windows ADK");
            await RunElevatedInstallerAsync(setup,
                $"/quiet /norestart /ceip off{installPathArg} /features OptionId.DeploymentTools",
                "Windows ADK (Deployment Tools)");
        }
        else
        {
            Log("Windows ADK ya está instalado; no se reinstala.");
        }

        if (installWinPe)
        {
            var setup = Path.Combine(workDir, "adkwinpesetup.exe");
            await DownloadOfficialInstallerAsync(AdkWinPeSetupUrl, setup, "complemento WinPE");
            await RunElevatedInstallerAsync(setup,
                $"/quiet /norestart /ceip off{installPathArg} /features OptionId.WindowsPreinstallationEnvironment",
                "complemento Windows PE");
        }
        else
        {
            Log("El complemento WinPE ya está instalado; no se reinstala.");
        }
    }

    private async Task DownloadOfficialInstallerAsync(string url, string destination, string label)
    {
        Log($"Descargando {label} desde Microsoft ({url})…");
        // Redirecciones manuales: go.microsoft.com redirige a
        // download.microsoft.com; cada salto debe seguir en dominios
        // oficiales Microsoft por HTTPS, nunca a un tercero.
        using var handler = new HttpClientHandler { AllowAutoRedirect = false };
        using var http = new HttpClient(handler) { Timeout = TimeSpan.FromMinutes(30) };
        var current = ValidateMicrosoftDownloadUri(new Uri(url), label);
        HttpResponseMessage? response = null;
        for (var redirect = 0; redirect <= 5; redirect++)
        {
            response?.Dispose();
            response = await http.GetAsync(current, HttpCompletionOption.ResponseHeadersRead);
            if ((int)response.StatusCode is 301 or 302 or 303 or 307 or 308)
            {
                var location = response.Headers.Location
                    ?? throw new InvalidOperationException($"Redirección de Microsoft sin destino descargando {label}.");
                current = ValidateMicrosoftDownloadUri(new Uri(current, location), label);
                continue;
            }
            break;
        }
        if (response is null || (int)response.StatusCode is 301 or 302 or 303 or 307 or 308)
            throw new InvalidOperationException($"Demasiadas redirecciones descargando {label} desde Microsoft.");
        using var _responseGuard = response;
        response.EnsureSuccessStatusCode();
        var total = response.Content.Headers.ContentLength;
        await using (var source = await response.Content.ReadAsStreamAsync())
        await using (var target = File.Create(destination))
        {
            var buffer = new byte[81920];
            long downloaded = 0;
            long lastLoggedMb = -1;
            int read;
            while ((read = await source.ReadAsync(buffer)) > 0)
            {
                await target.WriteAsync(buffer.AsMemory(0, read));
                downloaded += read;
                var mb = downloaded / 1024 / 1024;
                if (mb != lastLoggedMb && mb % 5 == 0)
                {
                    lastLoggedMb = mb;
                    Log(total.HasValue
                        ? $"  {label}: {mb} MB de {total.Value / 1024 / 1024} MB descargados…"
                        : $"  {label}: {mb} MB descargados…");
                }
            }
        }
        if (!FileReady(destination))
            throw new InvalidOperationException($"La descarga de {label} quedó vacía. Comprueba la conexión y el proxy/firewall.");
        VerifyMicrosoftSignature(destination, label);
        Log($"{label} descargado ({new FileInfo(destination).Length / 1024} KB) y firma de Microsoft verificada.");
    }

    private static Uri ValidateMicrosoftDownloadUri(Uri uri, string label)
    {
        string[] domains = ["microsoft.com", "windowsupdate.com", "aka.ms"];
        var host = uri.Host.TrimEnd('.').ToLowerInvariant();
        var allowed = domains.Any(d => host == d || host.EndsWith("." + d, StringComparison.Ordinal));
        if (uri.Scheme == Uri.UriSchemeHttp && allowed)
        {
            var builder = new UriBuilder(uri) { Scheme = Uri.UriSchemeHttps };
            if (builder.Port == 80) builder.Port = -1;
            uri = builder.Uri;
        }
        if (uri.Scheme != Uri.UriSchemeHttps || !allowed ||
            !string.IsNullOrEmpty(uri.UserInfo) || !uri.IsDefaultPort)
            throw new InvalidOperationException(
                $"Descarga de {label} cancelada: destino fuera de Microsoft ({uri.Host}).");
        return uri;
    }

    private void VerifyMicrosoftSignature(string path, string label)
    {
        try
        {
#pragma warning disable SYSLIB0057 // CreateFromSignedFile: vía soportada para Authenticode en .NET 8
            using var cert = new X509Certificate2(X509Certificate.CreateFromSignedFile(path));
#pragma warning restore SYSLIB0057
            Log($"  Firma de {label}: {cert.Subject}");
            if (!cert.Subject.Contains("Microsoft", StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException(
                    $"El instalador de {label} descargado no está firmado por Microsoft ({cert.Subject}). Se cancela por seguridad.");
            // Cadena completa hasta una raíz de confianza, no solo el
            // texto del sujeto (un certificado autofirmado "Microsoft"
            // no debe pasar).
            using var chain = new X509Chain();
            chain.ChainPolicy.RevocationMode = X509RevocationMode.Online;
            chain.ChainPolicy.RevocationFlag = X509RevocationFlag.ExcludeRoot;
            if (!chain.Build(cert))
                throw new InvalidOperationException(
                    $"La cadena de firma del instalador de {label} no es de confianza. Se cancela por seguridad.");
        }
        catch (InvalidOperationException) { throw; }
        catch (Exception ex)
        {
            throw new InvalidOperationException(
                $"No se pudo verificar la firma de Microsoft del instalador de {label}: {ex.Message}. Se cancela por seguridad.");
        }
    }

    private async Task RunElevatedInstallerAsync(string setupPath, string arguments, string label)
    {
        var logPath = Path.Combine(Path.GetDirectoryName(setupPath)!,
            $"{Path.GetFileNameWithoutExtension(setupPath)}-install.log");
        var fullArguments = $"{arguments} /log \"{logPath}\"";
        Log($"Instalando {label} en silencio (Windows pedirá permiso de administrador, UAC)…");
        Log($"  {Path.GetFileName(setupPath)} {fullArguments}");

        int exitCode;
        try
        {
            exitCode = await Task.Run(() =>
            {
                var psi = new ProcessStartInfo
                {
                    FileName = setupPath,
                    Arguments = fullArguments,
                    UseShellExecute = true,
                    Verb = "runas" // elevación UAC
                };
                using var process = Process.Start(psi)
                    ?? throw new InvalidOperationException($"No se pudo iniciar el instalador de {label}.");
                process.WaitForExit();
                return process.ExitCode;
            });
        }
        catch (Win32Exception ex) when (ex.NativeErrorCode == 1223)
        {
            throw new InvalidOperationException(
                $"Has cancelado el permiso de administrador (UAC) para instalar {label}. Sin ese permiso no se puede instalar.");
        }

        Log($"Instalador de {label} finalizado con código {exitCode}. Registro: {logPath}");
        LogInstallerTail(logPath, label);
        // 0 = OK; 3010/1641 = OK, reinicio pendiente.
        if (exitCode is 3010 or 1641)
            Log($"AVISO: {label} pide reiniciar el equipo. Se verificará igualmente; si no se detecta, reinicia y vuelve a pulsar «Crear USB».");
        else if (exitCode != 0)
            throw new InvalidOperationException(
                $"El instalador de {label} falló con código {exitCode}. Revisa su registro en {logPath} " +
                "(causas típicas: otra versión del ADK a medio instalar, antivirus o falta de espacio). " +
                "No desinstales nada: vuelve a pulsar «Instalar desde Microsoft» y el Builder intentará reparar el componente que falta.");
    }

    private void LogInstallerTail(string logPath, string label)
    {
        try
        {
            if (!File.Exists(logPath)) return;
            var lines = File.ReadLines(logPath)
                .Where(l => l.Contains("error", StringComparison.OrdinalIgnoreCase) ||
                            l.Contains("fail", StringComparison.OrdinalIgnoreCase) ||
                            l.Contains("return code", StringComparison.OrdinalIgnoreCase) ||
                            l.Contains("exit code", StringComparison.OrdinalIgnoreCase))
                .TakeLast(8)
                .ToList();
            foreach (var line in lines)
                Log($"  [{label} log] {line.Trim()}");
        }
        catch { /* el log del instalador es diagnóstico, no bloqueante */ }
    }

}
