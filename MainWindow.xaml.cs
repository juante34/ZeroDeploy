using System.Collections.ObjectModel;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using ZeroDeploy.UI.Models;
using ZeroDeploy.UI.Services;

namespace ZeroDeploy.UI;

public partial class MainWindow : Window
{
    private readonly ObservableCollection<AppItem> _apps = new();
    private readonly InstallEngine _engine = new();
    private readonly DispatcherTimer _timer = new();
    private DateTime _startTime;
    private CancellationTokenSource? _cts;
    private bool _isRunning;
    private bool _isFinished;
    private bool _isLockedMode;
    private bool _promptDomainOnFinish;
    private string _defaultDomain = string.Empty;
    private string _emergencyPin = string.Empty;
    private string _emergencyPinHash = string.Empty;

    // Modo/plan del despliegue (perfil USB firmado vía usb-deploy-state.json, o
    // apps.json en manual/Datto). Deciden si se puede saltar sin red.
    private string _mode = "enduser"; // fail-closed: sin modo valido no se salta sin red      // workshop | supplier | enduser
    private string _edition = "free";       // free | pro-tech | pro-msp | pro-lab
    private string _profileId = string.Empty;
    private DeploymentState? _state;
    private bool _resumeLimitReached;
    private bool _finalIncomplete;

    private enum NetworkWaitAction { Online, Postpone, SkipOffline }
    private TaskCompletionSource<NetworkWaitAction>? _networkWaitTcs;

    private bool IsWorkshop => string.Equals(_mode, "workshop", StringComparison.OrdinalIgnoreCase);
    /// <summary>Solo taller (Free o Pro) puede terminar saltando apps de red, con confirmación.</summary>
    private bool CanSkipOffline => IsWorkshop;
    private string ModeLabel => _mode.ToLowerInvariant() switch
    {
        "supplier" => "Proveedor",
        "enduser" => "Usuario final",
        _ => "Taller"
    };
    private string PlanLabel => _edition.ToLowerInvariant() switch
    {
        "pro-tech" => "Pro Tech",
        "pro-msp" => "Pro MSP",
        "pro-lab" => "Pro (laboratorio)",
        _ => "Free"
    };

    private static string NormalizeEdition(string? edition) =>
        edition?.Trim().ToLowerInvariant() switch
        {
            "pro-tech" => "pro-tech",
            "pro-msp" => "pro-msp",
            "pro-lab" => "pro-lab",
            _ => "free"
        };

    public MainWindow()
    {
        InitializeComponent();
        AppsItemsControl.ItemsSource = _apps;

        _engine.LogReceived += OnEngineLog;
        _timer.Interval = TimeSpan.FromSeconds(1);
        _timer.Tick += (_, _) =>
        {
            var elapsed = DateTime.Now - _startTime;
            ElapsedText.Text = $"Tiempo transcurrido: {elapsed:mm\\:ss}";
        };

        LoadConfiguration();
        CheckCommandLineArgs();
        RestorePersistedState();

        Closing += (_, e) =>
        {
            if (_isLockedMode && !_isFinished && !_finalIncomplete)
            {
                // En modo bloqueado no se cierra a mitad: o se completa, o se
                // pospone/salta explícitamente desde la pantalla de espera.
                e.Cancel = true;
            }
        };
    }

    private void LoadConfiguration()
    {
        var configPath = Path.Combine(AppContext.BaseDirectory, "apps.json");
        if (!File.Exists(configPath))
        {
            MessageBox.Show($"No se encontró el archivo de configuración:\n{configPath}",
                "ZeroDeploy", MessageBoxButton.OK, MessageBoxImage.Error);
            return;
        }

        var json = File.ReadAllText(configPath);
        var config = JsonSerializer.Deserialize<DeployConfig>(json) ?? new DeployConfig();

        CompanyBadge.Text = config.Branding.CompanyName.ToUpperInvariant();
        TitleText.Text = config.Branding.Title;
        SubtitleText.Text = config.Branding.Subtitle;
        _defaultDomain = string.IsNullOrWhiteSpace(config.DefaultDomain) ? string.Empty : config.DefaultDomain;
        _emergencyPin = string.IsNullOrWhiteSpace(config.EmergencyExitPin) ? string.Empty : config.EmergencyExitPin;
        _emergencyPinHash = string.IsNullOrWhiteSpace(config.EmergencyExitPinHash) ? string.Empty : config.EmergencyExitPinHash.Trim().ToLowerInvariant();
        _edition = NormalizeEdition(config.License?.Edition);
        if (!string.IsNullOrWhiteSpace(config.UsbProfile?.Mode))
            _mode = config.UsbProfile.Mode.Trim().ToLowerInvariant();

        ApplyBranding(config.Branding);

        _apps.Clear();
        foreach (var app in config.Apps)
        {
            app.InitializeSelection();
            _apps.Add(app);
        }

        ApplyDeployMetaSelection();
        UpdateSelectionSummary();
    }

    private void ApplyDeployMetaSelection()
    {
        var metaPath = Path.Combine(AppContext.BaseDirectory, "usb-deploy-state.json");
        if (!File.Exists(metaPath)) return;

        try
        {
            using var doc = JsonDocument.Parse(File.ReadAllText(metaPath));
            var root = doc.RootElement;
            // El estado USB lo escribe WinPE desde el perfil firmado: es la
            // fuente fiable de modo/plan para decidir el salto sin red.
            if (root.TryGetProperty("usbMode", out var modeEl) && modeEl.GetString() is { Length: > 0 } metaMode)
                _mode = metaMode.Trim().ToLowerInvariant();
            if (root.TryGetProperty("edition", out var edEl) && edEl.GetString() is { Length: > 0 } metaEdition)
                _edition = NormalizeEdition(metaEdition);
            if (root.TryGetProperty("profileId", out var pidEl))
                _profileId = pidEl.GetString() ?? string.Empty;
            var profile = root.TryGetProperty("appsProfile", out var pEl) ? pEl.GetString() : "Default";
            var extraList = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (root.TryGetProperty("extraApps", out var eEl) && eEl.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in eEl.EnumerateArray())
                {
                    var s = item.GetString()?.Trim();
                    if (!string.IsNullOrEmpty(s)) extraList.Add(s);
                }
            }

            if (root.TryGetProperty("selectedAppIds", out var selectedEl) && selectedEl.ValueKind == JsonValueKind.Array)
            {
                var selectedIds = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (var item in selectedEl.EnumerateArray())
                {
                    var id = item.GetString()?.Trim();
                    if (!string.IsNullOrEmpty(id)) selectedIds.Add(id);
                }
                foreach (var app in _apps.Where(a => a.IsSelectable))
                {
                    app.IsSelected = selectedIds.Contains(app.Id);
                }
            }

            if (string.Equals(profile, "MandatoryOnly", StringComparison.OrdinalIgnoreCase))
            {
                foreach (var app in _apps.Where(a => a.IsSelectable))
                {
                    app.IsSelected = extraList.Contains(app.Id) || extraList.Contains(app.Name);
                }
            }
            else if (extraList.Count > 0)
            {
                foreach (var app in _apps.Where(a => a.IsSelectable && (extraList.Contains(a.Id) || extraList.Contains(a.Name))))
                {
                    app.IsSelected = true;
                }
            }

            if (root.TryGetProperty("appOverrides", out var ovEl) && ovEl.ValueKind == JsonValueKind.Object)
            {
                foreach (var prop in ovEl.EnumerateObject())
                {
                    if (prop.Value.ValueKind is JsonValueKind.True or JsonValueKind.False)
                    {
                        var val = prop.Value.GetBoolean();
                        foreach (var app in _apps.Where(a => a.IsSelectable && string.Equals(a.Id, prop.Name, StringComparison.OrdinalIgnoreCase)))
                        {
                            app.IsSelected = val;
                        }
                    }
                }
            }
        }
        catch { }
    }

    private void ApplyBranding(BrandingConfig branding)
    {
        string? fullLogoPath = null;
        if (!string.IsNullOrWhiteSpace(branding.LogoPath))
        {
            var candidate = Path.IsPathRooted(branding.LogoPath)
                ? branding.LogoPath
                : Path.Combine(AppContext.BaseDirectory, branding.LogoPath);
            if (File.Exists(candidate)) fullLogoPath = candidate;
        }

        if (fullLogoPath == null)
        {
            var defaultLogo = Path.Combine(AppContext.BaseDirectory, "Assets", "zerodeploy-default.png");
            if (File.Exists(defaultLogo)) fullLogoPath = defaultLogo;
        }

        if (fullLogoPath != null)
        {
            try
            {
                var bitmap = new BitmapImage();
                bitmap.BeginInit();
                bitmap.UriSource = new Uri(fullLogoPath, UriKind.Absolute);
                bitmap.CacheOption = BitmapCacheOption.OnLoad;
                bitmap.EndInit();
                CompanyLogo.Source = bitmap;
                CompanyLogo.Visibility = Visibility.Visible;
                CompanyBadge.Visibility = branding.ShowCompanyTextWithLogo
                    ? Visibility.Visible
                    : Visibility.Collapsed;
            }
            catch { }
        }

        if (!string.IsNullOrWhiteSpace(branding.AccentColor))
        {
            try
            {
                var brush = new SolidColorBrush((Color)ColorConverter.ConvertFromString(branding.AccentColor));
                MainProgressBar.Foreground = brush;
                ProgressPercentText.Foreground = brush;
                StartButton.Background = brush;
                TitleAccentLine.Background = brush;
            }
            catch { }
        }

        ApplyBrush(branding.SidebarColor, b => SidebarBorder.Background = b);
        ApplyBrush(branding.BackgroundColor, b => { Background = b; RootGrid.Background = b; });
        ApplyBrush(branding.CardColor, b => { ListCardBorder.Background = b; ProgressCardBorder.Background = b; });
    }

    private static void ApplyBrush(string? hex, Action<Brush> apply)
    {
        if (string.IsNullOrWhiteSpace(hex)) return;
        try
        {
            apply(new SolidColorBrush((Color)ColorConverter.ConvertFromString(hex)));
        }
        catch { }
    }

    private void CheckCommandLineArgs()
    {
        var args = Environment.GetCommandLineArgs();
        if (args.Contains("--real", StringComparer.OrdinalIgnoreCase))
        {
            SimulationCheckBox.IsChecked = false;
        }

        if (args.Contains("--locked", StringComparer.OrdinalIgnoreCase))
        {
            _isLockedMode = true;
            Topmost = true;
            WindowStyle = WindowStyle.None;
            ResizeMode = ResizeMode.NoResize;
            WindowState = WindowState.Maximized;
            SimulationCheckBox.Visibility = Visibility.Collapsed;
            ComputerSetupBtn.Visibility = Visibility.Collapsed;
            SelectDefaultBtn.Visibility = Visibility.Collapsed;
            OnlyMandatoryBtn.Visibility = Visibility.Collapsed;
            foreach (var app in _apps) app.ShowSelectionControls = false;
            AppsItemsControl.ItemsSource = _apps.Where(a => a.IsSelected).ToList();
            UpdateSelectionSummary();
        }

        if (args.Contains("--prompt-domain", StringComparer.OrdinalIgnoreCase))
        {
            _promptDomainOnFinish = true;
        }

        if (args.Contains("--prompt-name", StringComparer.OrdinalIgnoreCase))
        {
            Loaded += (_, _) => OpenComputerSetupDialog();
        }

        var isResume = args.Contains("--resume", StringComparer.OrdinalIgnoreCase);
        if (isResume)
        {
            // Reanudación tras cierre/reinicio sin red: mismo flujo bloqueado
            // y automático, saltando las apps ya instaladas según el estado.
            _isLockedMode = true;
            SimulationCheckBox.IsChecked = false;
        }

        if (args.Contains("--auto", StringComparer.OrdinalIgnoreCase) || isResume)
        {
            Loaded += async (_, _) =>
            {
                if (_resumeLimitReached)
                {
                    ProgressStepText.Text =
                        "Despliegue incompleto: se alcanzó el límite de reanudaciones automáticas. Pulsa «Reintentar pendientes».";
                    return;
                }
                await RunDeploymentAsync();
            };
        }
    }

    private void UpdateSelectionSummary()
    {
        var totalSelected = _apps.Count(a => a.IsSelected);
        var mandatoryCount = _apps.Count(a => a.IsMandatory);
        var optionalSelected = totalSelected - mandatoryCount;

        SelectionSummaryText.Text = _isLockedMode
            ? $"{totalSelected} aplicaciones a instalar"
            : $"{totalSelected} aplicaciones seleccionadas ({mandatoryCount} obligatorias, {optionalSelected} opcionales)";
        DeploymentModeText.Text = $"Modo {ModeLabel} · Plan {PlanLabel}";

        foreach (var app in _apps.Where(a => !_isRunning && !_isFinished
                                             && a.Status != AppInstallStatus.Completed))
        {
            app.StatusMessage = app.IsSelected ? "En espera" : "Omitida";
            app.Status = app.IsSelected ? AppInstallStatus.Pending : AppInstallStatus.Skipped;
        }
    }

    // Log estable en %ProgramData%\ZeroDeploy\postinstall.log: sobrevive a
    // reinicios y a la limpieza de C:\ZeroDeploy, y acumula red + apps de
    // todas las sesiones del mismo despliegue. Sin secretos.
    private readonly string _logFilePath = DeploymentStateStore.LogPath;

    private void OnEngineLog(string line)
    {
        try
        {
            var dir = Path.GetDirectoryName(_logFilePath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            File.AppendAllText(_logFilePath, $"[{DateTime.Now:yyyy-MM-dd}] {line}" + Environment.NewLine);
        }
        catch { }

        Dispatcher.Invoke(() =>
        {
            LogTextBox.AppendText(line + Environment.NewLine);
            LogTextBox.ScrollToEnd();
        });
    }

    private void AppCheckBox_Changed(object sender, RoutedEventArgs e)
    {
        if (!_isRunning) UpdateSelectionSummary();
    }

    private void ComputerSetupBtn_Click(object sender, RoutedEventArgs e)
    {
        OpenComputerSetupDialog();
    }

    private void OpenComputerSetupDialog(bool allowRename = true)
    {
        var lastDomain = _defaultDomain;
        var lastUser = string.Empty;

        while (true)
        {
            var dlg = new ComputerSetupDialog(lastDomain, allowRename) { Owner = this };
            if (!string.IsNullOrWhiteSpace(lastUser)) dlg.UsernameBox.Text = lastUser;
            if (dlg.ShowDialog() != true || !dlg.Confirmed) return;
            lastDomain = dlg.DomainName;
            lastUser = dlg.DomainUser;

            var isSim = SimulationCheckBox.IsChecked == true;
            if (isSim)
            {
                OnEngineLog($"[SIMULACIÓN] Se renombraría el equipo a '{dlg.TargetComputerName}'" +
                            (dlg.ShouldJoinDomain ? $" y se uniría al dominio '{dlg.DomainName}'." : "."));
                return;
            }

            try
            {
                var lines = new List<string> { "$ErrorActionPreference = 'Stop'" };
                string? domainUserEnv = null, domainPasswordEnv = null, domainNameEnv = null;
                var renameNeeded = !string.Equals(dlg.TargetComputerName, Environment.MachineName, StringComparison.OrdinalIgnoreCase);

                if (dlg.ShouldJoinDomain)
                {
                    var rawUser = dlg.DomainUser.Trim();
                    if (!rawUser.Contains('\\') && !rawUser.Contains('@'))
                    {
                        rawUser = $"{dlg.DomainName}\\{rawUser}";
                    }
                    var newNameArg = renameNeeded ? $" -NewName '{dlg.TargetComputerName.Replace("'", "''")}'" : "";
                    // Credenciales por entorno del proceso hijo, nunca en
                    // la linea de comandos (visible en lista de procesos).
                    domainUserEnv = rawUser;
                    domainPasswordEnv = dlg.DomainPassword;
                    domainNameEnv = dlg.DomainName;
                    lines.Add("$u = $env:ZD_DOMAIN_USER; $p = $env:ZD_DOMAIN_PASSWORD; $d = $env:ZD_DOMAIN_NAME");
                    lines.Add("$sec = ConvertTo-SecureString $p -AsPlainText -Force");
                    lines.Add("$cred = New-Object System.Management.Automation.PSCredential($u, $sec)");
                    lines.Add($"Add-Computer -DomainName $d -Credential $cred{newNameArg} -Force -ErrorAction Stop");

                    var regPhase2 = Path.Combine(AppContext.BaseDirectory, "Installers", "Security", "Register-Phase2.ps1");
                    if (File.Exists(regPhase2))
                    {
                        lines.Add($"& '{regPhase2.Replace("'", "''")}' -AddBitLocker");
                    }
                }
                else if (renameNeeded)
                {
                    lines.Add($"Rename-Computer -NewName '{dlg.TargetComputerName.Replace("'", "''")}' -Force -ErrorAction Stop");
                }
                else
                {
                    return;
                }

                var psScript = string.Join("\n", lines);
                var encoded = Convert.ToBase64String(System.Text.Encoding.Unicode.GetBytes(psScript));

                var psi = new System.Diagnostics.ProcessStartInfo
                {
                    FileName = "powershell.exe",
                    Arguments = $"-NoProfile -ExecutionPolicy Bypass -EncodedCommand {encoded}",
                    UseShellExecute = false,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    CreateNoWindow = true
                };

                if (domainPasswordEnv != null)
                {
                    psi.EnvironmentVariables["ZD_DOMAIN_USER"] = domainUserEnv;
                    psi.EnvironmentVariables["ZD_DOMAIN_PASSWORD"] = domainPasswordEnv;
                    psi.EnvironmentVariables["ZD_DOMAIN_NAME"] = domainNameEnv;
                }
                using var proc = System.Diagnostics.Process.Start(psi);
                var stdout = proc?.StandardOutput.ReadToEnd() ?? "";
                var stderr = proc?.StandardError.ReadToEnd() ?? "";
                proc?.WaitForExit();

                if (proc != null && proc.ExitCode == 0)
                {
                    OnEngineLog("Configuración de equipo/dominio aplicada correctamente. Tendrá efecto al reiniciar.");
                    return;
                }

                var errDetail = string.IsNullOrWhiteSpace(stderr) ? stdout : stderr;
                OnEngineLog($"Error en unión al dominio (código {proc?.ExitCode}): {errDetail}");
                MessageBox.Show(
                    $"No se pudo completar la unión al dominio:\n\n{errDetail}\n\nVerifica la conexión (VPN/red) y las credenciales e inténtalo de nuevo.",
                    "ZeroDeploy — Error de Dominio",
                    MessageBoxButton.OK,
                    MessageBoxImage.Error);
            }
            catch (Exception ex)
            {
                OnEngineLog($"Error configurando nombre/dominio: {ex.Message}");
                MessageBox.Show($"Error inesperado:\n{ex.Message}", "ZeroDeploy", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        }
    }

    private void SelectDefaultBtn_Click(object sender, RoutedEventArgs e)
    {
        foreach (var app in _apps.Where(a => a.IsSelectable))
        {
            app.IsSelected = app.IsDefaultSelected;
        }
        UpdateSelectionSummary();
    }

    private void OnlyMandatoryBtn_Click(object sender, RoutedEventArgs e)
    {
        foreach (var app in _apps.Where(a => a.IsSelectable))
        {
            app.IsSelected = false;
        }
        UpdateSelectionSummary();
    }

    private async void StartButton_Click(object sender, RoutedEventArgs e)
    {
        if (_isFinished)
        {
            Close();
            return;
        }

        // Si el final fue incompleto, el botón principal reintenta pendientes.
        await RunDeploymentAsync();
    }

    private void CancelButton_Click(object sender, RoutedEventArgs e)
    {
        _cts?.Cancel();
        _networkWaitTcs?.TrySetResult(NetworkWaitAction.Postpone);
        CancelButton.IsEnabled = false;
        ProgressStepText.Text = "Cancelando despliegue (quedará incompleto y se podrá reanudar)...";
    }

    // ------------------------------------------------------------------
    // Estado persistente y reanudación
    // ------------------------------------------------------------------

    private string DeploymentKey(IEnumerable<AppItem> selected)
        => $"{_profileId}|{_mode}|{_edition}|{string.Join(",", selected.Select(a => a.Id).OrderBy(id => id, StringComparer.OrdinalIgnoreCase))}";

    /// <summary>
    /// Al abrir, si hay un despliegue anterior sin terminar con la misma
    /// selección/perfil, restaura qué apps ya están instaladas para no
    /// repetirlas. Un estado completo también se respeta en modo bloqueado.
    /// </summary>
    private void RestorePersistedState()
    {
        var selected = _apps.Where(a => a.IsSelected).ToList();
        var saved = DeploymentStateStore.Load();
        if (saved == null || saved.DeploymentKey != DeploymentKey(selected)) return;

        _state = saved;
        var isResumeLaunch = Environment.GetCommandLineArgs()
            .Contains("--resume", StringComparer.OrdinalIgnoreCase);
        if (isResumeLaunch && !saved.IsTerminal)
        {
            saved.ResumeLaunchCount++;
            saved.LastResumeUtc = DateTime.UtcNow;
            if (saved.ResumeLaunchCount > DeploymentState.MaxResumeLaunches)
            {
                _resumeLimitReached = true;
                DeploymentStateStore.UnregisterResume();
                OnEngineLog($"[REANUDACIÓN] Límite de {DeploymentState.MaxResumeLaunches} reanudaciones automáticas alcanzado; se deja de autoarrancar para evitar bucles. El estado sigue en {DeploymentStateStore.StatePath}.");
            }
            DeploymentStateStore.Save(saved);
        }

        foreach (var app in selected)
        {
            var entry = saved.Apps.FirstOrDefault(a =>
                string.Equals(a.Id, app.Id, StringComparison.OrdinalIgnoreCase));
            if (entry?.IsInstalled == true)
            {
                app.Status = AppInstallStatus.Completed;
                app.StatusMessage = "Ya instalada (sesión anterior)";
            }
            else if (entry?.Status == AppDeploymentState.SkippedOffline)
            {
                app.Status = AppInstallStatus.Skipped;
                app.StatusMessage = "Saltada sin red (incompleto)";
            }
            else if (entry?.Status == AppDeploymentState.Failed)
            {
                app.Status = AppInstallStatus.Failed;
                app.StatusMessage = entry.LastError ?? "Falló en la sesión anterior";
            }
        }

        if (!saved.IsTerminal)
        {
            var pending = selected.Count(a => a.Status != AppInstallStatus.Completed);
            OnEngineLog($"[REANUDACIÓN] Despliegue anterior incompleto ({saved.Status}, modo {ModeLabel}, plan {PlanLabel}): {pending} app(s) pendientes. Estado: {DeploymentStateStore.StatePath}");
            ProgressStepText.Text = $"Despliegue incompleto anterior: {pending} aplicación(es) pendientes";
        }
        UpdateProgressFromState();
    }

    private DeploymentState EnsureState(List<AppItem> selected)
    {
        var key = DeploymentKey(selected);
        if (_state == null || _state.DeploymentKey != key || _state.IsTerminal && _state.Status == DeploymentState.StatusIncompleteSkipped)
        {
            if (_state != null && _state.DeploymentKey != key && !_state.IsTerminal)
                OnEngineLog("[ESTADO] La selección/perfil cambió respecto al despliegue incompleto anterior; se empieza un estado nuevo.");
            var previousApps = _state?.DeploymentKey == key ? _state.Apps : null;
            _state = new DeploymentState
            {
                DeploymentKey = key,
                ProfileId = _profileId,
                Mode = _mode,
                Edition = _edition,
                SelectedAppIds = selected.Select(a => a.Id).ToList(),
                Status = DeploymentState.StatusInProgress
            };
            // Reintentar tras un salto explícito no debe reinstalar lo ya hecho.
            if (previousApps != null)
                _state.Apps = previousApps.Where(a => a.IsInstalled).ToList();
        }
        _state.Mode = _mode;
        _state.Edition = _edition;
        _state.SelectedAppIds = selected.Select(a => a.Id).ToList();
        foreach (var app in selected) _state.ForApp(app.Id, app.Name);
        return _state;
    }

    private void SaveState(string? status = null)
    {
        if (_state == null) return;
        if (status != null) _state.Status = status;
        if (!DeploymentStateStore.Save(_state))
            OnEngineLog($"[ESTADO] AVISO: no se pudo guardar el estado en {DeploymentStateStore.StatePath}.");
    }

    /// <summary>Registra la reanudación al iniciar sesión mientras el despliegue no esté completo.</summary>
    private void RegisterResume()
    {
        var exe = Environment.ProcessPath;
        if (string.IsNullOrWhiteSpace(exe)) return;
        var promptDomain = _promptDomainOnFinish && !string.IsNullOrWhiteSpace(_defaultDomain)
            ? " --prompt-domain" : string.Empty;
        var command = $"\"{exe}\" --real --auto --locked --resume{promptDomain}";
        var where = DeploymentStateStore.RegisterResume(command);
        OnEngineLog(where != null
            ? $"[REANUDACIÓN] Registrada en {where}\\Run: si se cierra o reinicia sin terminar, ZeroDeploy continuará en el siguiente inicio de sesión."
            : "[REANUDACIÓN] AVISO: no se pudo registrar la reanudación automática (permisos). El estado queda guardado para reintentar manualmente.");
    }

    private void UpdateProgressFromState()
    {
        var selected = _apps.Where(a => a.IsSelected).ToList();
        if (selected.Count == 0) return;
        var done = selected.Count(a => a.Status is AppInstallStatus.Completed
                                        or AppInstallStatus.Failed or AppInstallStatus.Skipped);
        var percent = (int)Math.Round((double)done / selected.Count * 100);
        MainProgressBar.Value = percent;
        ProgressPercentText.Text = $"{percent}%";
    }

    // ------------------------------------------------------------------
    // Despliegue
    // ------------------------------------------------------------------

    private async Task RunDeploymentAsync()
    {
        var selected = _apps.Where(a => a.IsSelected).ToList();
        if (_isRunning) return;
        if (selected.Count == 0)
        {
            if (_isLockedMode)
            {
                // Sin apps seleccionadas el despliegue termina completo y
                // explicito, no colgado ni marcado a medias.
                EnsureState(selected);
                SaveState(DeploymentState.StatusComplete);
                DeploymentStateStore.UnregisterResume();
                _isFinished = true;
                ProgressStepText.Text = "Despliegue completo: no había aplicaciones seleccionadas.";
                OnEngineLog("Sin aplicaciones seleccionadas: despliegue marcado COMPLETO sin apps.");
                ShowFinalState(selected);
            }
            return;
        }

        var isSim = SimulationCheckBox.IsChecked == true;
        _isRunning = true;
        _isFinished = false;
        _finalIncomplete = false;
        _cts = new CancellationTokenSource();
        SetUiRunningState(true);
        HighlightNavStep(2);
        _startTime = DateTime.Now;
        _timer.Start();

        try
        {
            if (isSim)
            {
                await RunSimulationAsync(selected);
                return;
            }

            var state = EnsureState(selected);
            // Reanudar debe funcionar aunque se cierre/reinicie en el primer
            // minuto: registrar antes de tocar ninguna app.
            RegisterResume();
            SaveState(DeploymentState.StatusInProgress);
            OnEngineLog($"=== Postinstalación (modo {ModeLabel}, plan {PlanLabel}) ===");
            OnEngineLog($"Estado persistente: {DeploymentStateStore.StatePath} · Log: {_logFilePath}");

            foreach (var app in selected)
            {
                var entry = state.ForApp(app.Id, app.Name);
                if (entry.IsInstalled)
                {
                    app.Status = AppInstallStatus.Completed;
                    app.StatusMessage = "Ya instalada";
                }
            }

            // Primero las que no necesitan red (instalador local): avanzan
            // aunque no haya Wi-Fi. Después, las de red esperan conexión.
            var queue = selected
                .Where(a => !state.ForApp(a.Id, a.Name).IsInstalled)
                .OrderBy(a => InstallEngine.NeedsNetwork(a) ? 1 : 0)
                .ToList();
            var localCount = queue.Count(a => !InstallEngine.NeedsNetwork(a));
            if (localCount > 0 && queue.Count > localCount)
                OnEngineLog($"Orden: {localCount} app(s) locales primero; las de red esperarán conexión.");

            var networkRounds = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            var i = 0;
            while (i < queue.Count)
            {
                _cts.Token.ThrowIfCancellationRequested();
                var app = queue[i];
                var entry = state.ForApp(app.Id, app.Name);

                if (InstallEngine.NeedsNetwork(app))
                {
                    var action = await EnsureNetworkAsync(queue.Skip(i).ToList(), _cts.Token);
                    if (action != NetworkWaitAction.Online)
                    {
                        FinishWaiting(action, queue.Skip(i).ToList());
                        return;
                    }
                }

                app.Status = AppInstallStatus.Installing;
                app.StatusMessage = "Instalando...";
                ProgressStepText.Text = $"Instalando: {app.Name} ({selected.Count(a => a.Status == AppInstallStatus.Completed)} de {selected.Count} completadas)";
                entry.Status = AppDeploymentState.Installing;
                entry.Attempts++;
                entry.LastAttemptUtc = DateTime.UtcNow;
                SaveState();

                var result = await _engine.InstallAppAsync(app, isSimulation: false, _cts.Token);
                entry.Attempts += Math.Max(0, result.Attempts - 1);

                if (result.Success)
                {
                    entry.Status = AppDeploymentState.Installed;
                    entry.LastError = null;
                    entry.CompletedUtc = DateTime.UtcNow;
                    app.Status = AppInstallStatus.Completed;
                    app.StatusMessage = result.Message;
                    SaveState();
                    i++;
                }
                else if (result.Kind == InstallFailureKind.Network && InstallEngine.NeedsNetwork(app))
                {
                    // No es un fallo de la app: vuelve a pendiente y a la
                    // pantalla de espera, sin quemar el resto de la cola.
                    entry.NetworkAttempts++;
                    entry.LastError = result.Message;
                    _lastOnlineUtc = null;
                    var rounds = networkRounds.GetValueOrDefault(app.Id) + 1;
                    networkRounds[app.Id] = rounds;
                    OnEngineLog($"[RED] {app.Name}: fallo de red (ronda {rounds} de 3 en esta sesión). Se vuelve a esperar conexión; la app queda pendiente, no fallida.");
                    if (rounds >= 3)
                    {
                        entry.Status = AppDeploymentState.Failed;
                        app.Status = AppInstallStatus.Failed;
                        app.StatusMessage = "Error de red tras varios reintentos";
                        SaveState(DeploymentState.StatusIncomplete);
                        i++;
                    }
                    else
                    {
                        entry.Status = AppDeploymentState.WaitingNetwork;
                        app.Status = AppInstallStatus.WaitingNetwork;
                        app.StatusMessage = "Esperando conexión";
                        SaveState(DeploymentState.StatusWaitingNetwork);
                        // No avanzar i: tras recuperar red se reintenta esta app.
                    }
                }
                else
                {
                    entry.Status = AppDeploymentState.Failed;
                    entry.LastError = result.Message;
                    app.Status = AppInstallStatus.Failed;
                    app.StatusMessage = result.Message;
                    SaveState();
                    i++;
                }
                UpdateProgressFromState();
            }

            ShowFinalState(selected);
        }
        catch (OperationCanceledException)
        {
            SaveState(DeploymentState.StatusIncomplete);
            _finalIncomplete = true;
            Environment.ExitCode = 2;
            ProgressStepText.Text = "Despliegue interrumpido: queda INCOMPLETO y se reanudará en el siguiente inicio de sesión.";
            OnEngineLog("=== Despliegue interrumpido (incompleto, reanudable) ===");
            ShowIncompleteActions();
        }
        finally
        {
            _timer.Stop();
            _isRunning = false;
            NetworkWaitCard.Visibility = Visibility.Collapsed;
            SetUiRunningState(false);
        }
    }

    private async Task RunSimulationAsync(List<AppItem> selected)
    {
        OnEngineLog("=== Iniciando despliegue (MODO SIMULACIÓN, sin red ni estado persistente) ===");
        var completed = 0;
        for (var i = 0; i < selected.Count; i++)
        {
            _cts!.Token.ThrowIfCancellationRequested();
            var app = selected[i];
            app.Status = AppInstallStatus.Installing;
            app.StatusMessage = "Instalando...";
            ProgressStepText.Text = $"Instalando ({i + 1} de {selected.Count}): {app.Name}";
            var result = await _engine.InstallAppAsync(app, isSimulation: true, _cts.Token);
            app.Status = result.Success ? AppInstallStatus.Completed : AppInstallStatus.Failed;
            app.StatusMessage = result.Message;
            if (result.Success) completed++;
            UpdateProgressFromState();
        }
        _isFinished = true;
        HighlightNavStep(3);
        ProgressStepText.Text = $"Simulación completada ({completed} aplicaciones). No se instaló nada real.";
        OnEngineLog("=== Simulación finalizada ===");
    }

    /// <summary>
    /// Antes de cualquier app de red: si no hay conexión útil, pantalla de
    /// espera con diagnóstico y sondeo cada 5s hasta que vuelva la red, se
    /// posponga o (solo taller) se salte con confirmación explícita.
    /// </summary>
    private async Task<NetworkWaitAction> EnsureNetworkAsync(List<AppItem> remaining, CancellationToken ct)
    {
        var pendingNetwork = remaining.Where(InstallEngine.NeedsNetwork).ToList();
        // Si hace menos de un minuto que había red, no repetir el diagnóstico
        // antes de cada app; un fallo de red de una app invalida la caché.
        if (_lastOnlineUtc is { } lastOnline && DateTime.UtcNow - lastOnline < TimeSpan.FromSeconds(60))
            return NetworkWaitAction.Online;
        var snapshot = await NetworkDiagnostics.CheckAsync(ct);
        LogDiagnostics(snapshot);
        if (snapshot.HasUsableNetwork)
        {
            _lastOnlineUtc = DateTime.UtcNow;
            return NetworkWaitAction.Online;
        }

        SaveState(DeploymentState.StatusWaitingNetwork);
        foreach (var app in pendingNetwork)
        {
            app.Status = AppInstallStatus.WaitingNetwork;
            app.StatusMessage = "Esperando conexión";
            if (_state != null) _state.ForApp(app.Id, app.Name).Status = AppDeploymentState.WaitingNetwork;
        }
        SaveState(DeploymentState.StatusWaitingNetwork);
        ShowNetworkWait(snapshot, pendingNetwork);

        try
        {
            while (true)
            {
                _networkWaitTcs = new TaskCompletionSource<NetworkWaitAction>(
                    TaskCreationOptions.RunContinuationsAsynchronously);
                var delay = Task.Delay(TimeSpan.FromSeconds(5), ct);
                var finished = await Task.WhenAny(_networkWaitTcs.Task, delay);

                if (finished == _networkWaitTcs.Task)
                {
                    var action = await _networkWaitTcs.Task;
                    if (action != NetworkWaitAction.Online) return action;
                    // "Reintentar ahora": comprobar ya, sin esperar al sondeo.
                }

                ct.ThrowIfCancellationRequested();
                snapshot = await NetworkDiagnostics.CheckAsync(ct);
                LogDiagnostics(snapshot);
                if (snapshot.HasUsableNetwork)
                {
                    _lastOnlineUtc = DateTime.UtcNow;
                    OnEngineLog("[RED] Conexión recuperada. Continuando con las aplicaciones de red.");
                    return NetworkWaitAction.Online;
                }
                ShowNetworkWait(snapshot, pendingNetwork);
            }
        }
        finally
        {
            _networkWaitTcs = null;
            NetworkWaitCard.Visibility = Visibility.Collapsed;
        }
    }

    private void ShowNetworkWait(NetworkDiagnosticSnapshot snapshot, List<AppItem> pendingNetwork)
    {
        NetworkWaitCard.Visibility = Visibility.Visible;
        NetworkWaitTitle.Text = "Esperando conexión a Internet";
        NetworkWaitText.Text =
            $"Sin conexión no se pueden descargar {pendingNetwork.Count} aplicación(es) pendiente(s): " +
            $"{string.Join(", ", pendingNetwork.Select(a => a.Name))}. " +
            "Conecta el Wi-Fi o el cable Ethernet. ZeroDeploy comprueba la red cada 5 segundos " +
            "y continuará solo; no dará el despliegue por terminado sin instalarlas." +
            (CanSkipOffline
                ? " En modo taller puedes saltarlas con confirmación, y el despliegue quedará marcado INCOMPLETO."
                : $" En modo {ModeLabel} no se puede saltar en silencio: conecta la red, reintenta o pospón para reanudar en el siguiente inicio de sesión.");
        NetworkDiagnosticsText.Text = snapshot.Summary + "\n" + string.Join("\n", snapshot.Lines);
        SkipOfflineBtn.Visibility = CanSkipOffline ? Visibility.Visible : Visibility.Collapsed;
        ProgressStepText.Text = $"Esperando conexión… ({pendingNetwork.Count} app(s) de red pendientes)";
        HighlightNavStep(2);
    }

    private string? _lastDiagnosticsLog;
    private DateTime? _lastOnlineUtc;
    private void LogDiagnostics(NetworkDiagnosticSnapshot snapshot)
    {
        var text = snapshot.Summary + " | " + string.Join(" | ", snapshot.Lines);
        if (text == _lastDiagnosticsLog) return; // no inundar el log en cada sondeo
        _lastDiagnosticsLog = text;
        OnEngineLog($"[RED] {text}");
    }

    /// <summary>Posponer o saltar desde la pantalla de espera: final honesto, nunca "completado".</summary>
    private void FinishWaiting(NetworkWaitAction action, List<AppItem> remaining)
    {
        var pendingNetwork = remaining.Where(InstallEngine.NeedsNetwork).ToList();
        _finalIncomplete = true;
        Environment.ExitCode = 2;
        HighlightNavStep(3);

        if (action == NetworkWaitAction.SkipOffline && CanSkipOffline)
        {
            foreach (var app in pendingNetwork)
            {
                app.Status = AppInstallStatus.Skipped;
                app.StatusMessage = "Saltada sin red (incompleto)";
                if (_state != null)
                {
                    var entry = _state.ForApp(app.Id, app.Name);
                    entry.Status = AppDeploymentState.SkippedOffline;
                    entry.LastError = "Saltada explícitamente sin conexión en modo taller";
                }
            }
            if (_state != null) _state.SkipReason = "Apps de red saltadas sin conexión (confirmación explícita, modo taller)";
            SaveState(DeploymentState.StatusIncompleteSkipped);
            DeploymentStateStore.UnregisterResume();
            ProgressStepText.Text =
                $"Despliegue INCOMPLETO: {pendingNetwork.Count} app(s) de red saltadas sin conexión. No están instaladas.";
            OnEngineLog($"=== Despliegue INCOMPLETO (saltadas sin red: {string.Join(", ", pendingNetwork.Select(a => a.Name))}) ===");
        }
        else
        {
            SaveState(DeploymentState.StatusWaitingNetwork);
            RegisterResume();
            ProgressStepText.Text =
                $"Despliegue INCOMPLETO por falta de red: {pendingNetwork.Count} app(s) pendientes. " +
                "Se reanudará automáticamente en el siguiente inicio de sesión cuando haya conexión.";
            OnEngineLog("=== Despliegue pospuesto sin red (incompleto, reanudable) ===");
        }
        UpdateProgressFromState();
        ShowIncompleteActions();
    }

    /// <summary>Pantalla final honesta: completo solo si todo lo seleccionado está instalado.</summary>
    private void ShowFinalState(List<AppItem> selected)
    {
        var installed = selected.Count(a => a.Status == AppInstallStatus.Completed);
        var failed = selected.Where(a => a.Status == AppInstallStatus.Failed).ToList();
        var pending = selected.Where(a => a.Status is AppInstallStatus.Pending
                                          or AppInstallStatus.WaitingNetwork
                                          or AppInstallStatus.Installing).ToList();
        var skipped = selected.Count(a => a.Status == AppInstallStatus.Skipped);
        HighlightNavStep(3);
        UpdateProgressFromState();

        var driversPending = false;
        try
        {
            var driverStatePath = Path.Combine(AppContext.BaseDirectory, "driver-state.json");
            if (File.Exists(driverStatePath))
            {
                using var doc = JsonDocument.Parse(File.ReadAllText(driverStatePath));
                driversPending = doc.RootElement.TryGetProperty("pendingOnline", out var po) &&
                                 po.ValueKind == JsonValueKind.True;
            }
        }
        catch { driversPending = true; }
        if (failed.Count == 0 && pending.Count == 0 && skipped == 0 && installed == selected.Count && driversPending)
        {
            _finalIncomplete = true;
            Environment.ExitCode = 2;
            SaveState(DeploymentState.StatusIncomplete);
            RegisterResume();
            ProgressStepText.Text = "Aplicaciones completas, pero quedan drivers pendientes de la fase online. Despliegue INCOMPLETO: se reanudará al iniciar sesión.";
            OnEngineLog("=== Despliegue INCOMPLETO: drivers pendientes (pendingOnline) ===");
            ShowIncompleteActions();
            return;
        }
        if (failed.Count == 0 && pending.Count == 0 && skipped == 0 && installed == selected.Count)
        {
            _isFinished = true;
            _finalIncomplete = false;
            Environment.ExitCode = 0;
            SaveState(DeploymentState.StatusComplete);
            DeploymentStateStore.UnregisterResume();
            ProgressStepText.Text = $"¡Despliegue completado! ({installed} aplicaciones instaladas)";
            OnEngineLog("=== Proceso finalizado: COMPLETO ===");

            // Dominio solo en Pro con dominio configurado y despliegue completo.
            if (_promptDomainOnFinish && !string.IsNullOrWhiteSpace(_defaultDomain))
            {
                OpenComputerSetupDialog(allowRename: false);
                Close();
            }
            return;
        }

        _isFinished = false;
        _finalIncomplete = true;
        Environment.ExitCode = 2;
        SaveState(DeploymentState.StatusIncomplete);
        RegisterResume();
        var reasons = new List<string>();
        if (pending.Count > 0) reasons.Add($"{pending.Count} pendiente(s)");
        if (failed.Count > 0) reasons.Add($"{failed.Count} fallida(s): {string.Join(", ", failed.Select(a => a.Name))}");
        if (skipped > 0) reasons.Add($"{skipped} saltada(s)");
        ProgressStepText.Text =
            $"Despliegue INCOMPLETO ({installed} instaladas, {string.Join(", ", reasons)}). " +
            "Reintenta ahora o cierra: se reanudará en el siguiente inicio de sesión.";
        OnEngineLog($"=== Proceso finalizado: INCOMPLETO ({string.Join(", ", reasons)}) ===");
        ShowIncompleteActions();
    }

    private void ShowIncompleteActions()
    {
        PostponeCloseBtn.Visibility = Visibility.Visible;
        FinishIncompleteBtn.Visibility = CanSkipOffline ? Visibility.Visible : Visibility.Collapsed;
    }

    // ------------------------------------------------------------------
    // Botones de la pantalla de espera / final incompleto
    // ------------------------------------------------------------------

    private void ConnectWifiHereBtn_Click(object sender, RoutedEventArgs e)
    {
        var dlg = new NetworkCheckDialog { Owner = this };
        dlg.ShowDialog();
        if (dlg.HasInternet)
            _networkWaitTcs?.TrySetResult(NetworkWaitAction.Online);
        if (_isLockedMode) Topmost = true;
    }

    private void OpenWifiSettingsBtn_Click(object sender, RoutedEventArgs e) => OpenNetworkSettings(wifi: true);
    private void OpenEthernetSettingsBtn_Click(object sender, RoutedEventArgs e) => OpenNetworkSettings(wifi: false);

    private void OpenNetworkSettings(bool wifi)
    {
        // Soltar el primer plano bloqueado para que Configuración se vea.
        Topmost = false;
        if (!NetworkDiagnostics.OpenWindowsNetworkSettings(wifi))
            OnEngineLog("[RED] No se pudo abrir la configuración de red de Windows.");
        else
            OnEngineLog($"[RED] Abierta la configuración {(wifi ? "Wi-Fi" : "Ethernet")} de Windows. Al conectar, ZeroDeploy lo detectará en el sondeo.");
    }

    private void RetryNetworkBtn_Click(object sender, RoutedEventArgs e)
        => _networkWaitTcs?.TrySetResult(NetworkWaitAction.Online);

    private void PostponeBtn_Click(object sender, RoutedEventArgs e)
        => _networkWaitTcs?.TrySetResult(NetworkWaitAction.Postpone);

    private void SkipOfflineBtn_Click(object sender, RoutedEventArgs e)
    {
        if (!CanSkipOffline) return;
        var pending = _apps.Where(a => a.IsSelected && InstallEngine.NeedsNetwork(a)
                                       && a.Status != AppInstallStatus.Completed).ToList();
        var answer = MessageBox.Show(
            "¿Saltar las aplicaciones que necesitan red?\n\n" +
            $"No se instalarán: {string.Join(", ", pending.Select(a => a.Name))}.\n\n" +
            "El despliegue quedará marcado como INCOMPLETO en el estado y en el log. " +
            "Solo hazlo si vas a instalarlas después por otro medio.",
            "ZeroDeploy — Saltar sin conexión (incompleto)",
            MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No);
        if (answer == MessageBoxResult.Yes)
            _networkWaitTcs?.TrySetResult(NetworkWaitAction.SkipOffline);
    }

    private void PostponeCloseBtn_Click(object sender, RoutedEventArgs e)
    {
        SaveState(_state?.Status == DeploymentState.StatusWaitingNetwork
            ? DeploymentState.StatusWaitingNetwork
            : DeploymentState.StatusIncomplete);
        RegisterResume();
        Environment.ExitCode = 2;
        OnEngineLog("[REANUDACIÓN] Cierre con despliegue incompleto: continuará en el siguiente inicio de sesión.");
        _isLockedMode = false;
        Close();
    }

    private void FinishIncompleteBtn_Click(object sender, RoutedEventArgs e)
    {
        if (!CanSkipOffline) return;
        var answer = MessageBox.Show(
            "¿Terminar el despliegue como INCOMPLETO?\n\n" +
            "Las aplicaciones pendientes/fallidas no se instalarán y ZeroDeploy no se reanudará automáticamente. " +
            "Quedará registrado como incompleto en el estado y en el log.",
            "ZeroDeploy — Terminar incompleto",
            MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No);
        if (answer != MessageBoxResult.Yes) return;

        if (_state != null) _state.SkipReason = "Terminado incompleto con confirmación explícita en modo taller";
        SaveState(DeploymentState.StatusIncompleteSkipped);
        DeploymentStateStore.UnregisterResume();
        Environment.ExitCode = 2;
        _isLockedMode = false;
        _isFinished = true;
        Close();
    }

    private void SetUiRunningState(bool running)
    {
        AppsItemsControl.IsEnabled = !running;
        SimulationCheckBox.IsEnabled = !running;
        SelectDefaultBtn.IsEnabled = !running;
        OnlyMandatoryBtn.IsEnabled = !running;
        CancelButton.Visibility = (running && !_isLockedMode) ? Visibility.Visible : Visibility.Collapsed;
        CancelButton.IsEnabled = running && !_isLockedMode;

        StartButton.IsEnabled = !running;
        StartButton.Content = _isFinished ? "Cerrar"
            : _finalIncomplete ? "Reintentar pendientes"
            : "Iniciar instalación";
        if (running)
        {
            PostponeCloseBtn.Visibility = Visibility.Collapsed;
            FinishIncompleteBtn.Visibility = Visibility.Collapsed;
        }
        else if (_finalIncomplete)
        {
            ShowIncompleteActions();
        }
    }


    private void EmergencyExitBtn_Click(object sender, RoutedEventArgs e)
    {
        var requirePin = !string.IsNullOrWhiteSpace(_emergencyPin) || !string.IsNullOrWhiteSpace(_emergencyPinHash);
        var prompt = new Window
        {
            Title = "Salida de Emergencia IT",
            Width = 370,
            Height = requirePin ? 175 : 135,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Owner = this,
            ResizeMode = ResizeMode.NoResize,
            Topmost = true,
            Background = new SolidColorBrush((Color)ColorConverter.ConvertFromString("#F8F9FA"))
        };
        var panel = new System.Windows.Controls.StackPanel { Margin = new Thickness(18) };
        panel.Children.Add(new System.Windows.Controls.TextBlock
        {
            Text = requirePin
                ? "Introduce la clave de técnico para cancelar:"
                : "¿Deseas cancelar la instalación y salir?",
            Margin = new Thickness(0, 0, 0, 10),
            FontSize = 12
        });
        var pwdBox = new System.Windows.Controls.PasswordBox
        {
            Height = 30,
            Margin = new Thickness(0, 0, 0, 12),
            Visibility = requirePin ? Visibility.Visible : Visibility.Collapsed
        };
        var btnRow = new System.Windows.Controls.StackPanel
        {
            Orientation = System.Windows.Controls.Orientation.Horizontal,
            HorizontalAlignment = HorizontalAlignment.Right
        };
        bool joinDomainAfterExit = false;

        bool ValidatePin()
        {
            if (!requirePin) return true;
            if (!string.IsNullOrWhiteSpace(_emergencyPinHash))
            {
                var hash = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(
                    System.Text.Encoding.UTF8.GetBytes("zerodeploy-pin-v1:" + pwdBox.Password))).ToLowerInvariant();
                return string.Equals(hash, _emergencyPinHash, StringComparison.Ordinal);
            }
            return pwdBox.Password == _emergencyPin;
        }

        var exitOnlyBtn = new System.Windows.Controls.Button
        {
            Content = "Solo salir",
            Height = 32,
            Padding = new Thickness(14, 4, 14, 4),
            Margin = new Thickness(0, 0, 8, 0)
        };
        exitOnlyBtn.Click += (_, _) =>
        {
            if (ValidatePin())
            {
                joinDomainAfterExit = false;
                prompt.DialogResult = true;
                prompt.Close();
            }
            else
            {
                MessageBox.Show("Clave incorrecta.", "ZeroDeploy", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
        };

        var joinAndExitBtn = new System.Windows.Controls.Button
        {
            Content = "Unir al dominio",
            Height = 32,
            Padding = new Thickness(14, 4, 14, 4),
            Visibility = _promptDomainOnFinish ? Visibility.Visible : Visibility.Collapsed
        };
        joinAndExitBtn.Click += (_, _) =>
        {
            if (ValidatePin())
            {
                joinDomainAfterExit = true;
                prompt.DialogResult = true;
                prompt.Close();
            }
            else
            {
                MessageBox.Show("Clave incorrecta.", "ZeroDeploy", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
        };

        btnRow.Children.Add(exitOnlyBtn);
        btnRow.Children.Add(joinAndExitBtn);
        panel.Children.Add(pwdBox);
        panel.Children.Add(btnRow);
        prompt.Content = panel;

        if (prompt.ShowDialog() == true)
        {
            OnEngineLog("[IT] Salida de emergencia autorizada por técnico. El despliegue queda INCOMPLETO y se reanudará en el siguiente inicio de sesión.");
            SaveState(DeploymentState.StatusIncomplete);
            RegisterResume();
            Environment.ExitCode = 2;
            _finalIncomplete = true;
            _cts?.Cancel();
            _networkWaitTcs?.TrySetResult(NetworkWaitAction.Postpone);
            if (joinDomainAfterExit)
            {
                OnEngineLog("[IT] Abriendo diálogo de unión al dominio y BitLocker antes de salir...");
                OpenComputerSetupDialog(allowRename: false);
            }
            _isLockedMode = false;
            Close();
        }
    }

    private void HighlightNavStep(int step)
    {
        var activeBg = new SolidColorBrush((Color)ColorConverter.ConvertFromString("#1F1F23"));
        var activeFg = Brushes.White;
        var mutedFg = new SolidColorBrush((Color)ColorConverter.ConvertFromString("#9CA3AF"));

        NavStep1.Background = step == 1 ? activeBg : Brushes.Transparent;
        NavStep2.Background = step == 2 ? activeBg : Brushes.Transparent;
        NavStep3.Background = step == 3 ? activeBg : Brushes.Transparent;

        NavStep2Text.Foreground = step == 2 ? activeFg : mutedFg;
        NavStep3Text.Foreground = step == 3 ? activeFg : mutedFg;
    }
}
