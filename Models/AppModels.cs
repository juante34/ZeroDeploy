using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Text.Json.Serialization;
using System.Windows.Media;

namespace ZeroDeploy.UI.Models;

public enum AppInstallStatus
{
    Pending,
    Installing,
    Completed,
    Failed,
    Skipped,
    WaitingNetwork
}

public class BrandingConfig
{
    [JsonPropertyName("companyName")]
    public string CompanyName { get; set; } = "Empresa IT";

    [JsonPropertyName("logoPath")]
    public string LogoPath { get; set; } = "Assets\\zerodeploy-default.png";

    [JsonPropertyName("showCompanyTextWithLogo")]
    public bool ShowCompanyTextWithLogo { get; set; } = false;

    [JsonPropertyName("accentColor")]
    public string AccentColor { get; set; } = "#D93829";

    [JsonPropertyName("sidebarColor")]
    public string SidebarColor { get; set; } = "#000000";

    [JsonPropertyName("backgroundColor")]
    public string BackgroundColor { get; set; } = "#F8F9FA";

    [JsonPropertyName("cardColor")]
    public string CardColor { get; set; } = "#FFFFFF";

    [JsonPropertyName("title")]
    public string Title { get; set; } = "Configuración Automática del Equipo";

    [JsonPropertyName("subtitle")]
    public string Subtitle { get; set; } = "Estamos preparando tu ordenador. Por favor, no lo apagues.";
}

public class LicenseConfig
{
    /// <summary>"free" (defecto) o "pro-lab" (prueba local, sin pago real).</summary>
    [JsonPropertyName("edition")]
    public string Edition { get; set; } = "free";

    [JsonPropertyName("source")]
    public string Source { get; set; } = "default";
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
    public string DefaultDomain { get; set; } = string.Empty;

    [JsonPropertyName("emergencyExitPin")]
    public string EmergencyExitPin { get; set; } = string.Empty;

    /// <summary>SHA256("zerodeploy-pin-v1:" + PIN). Es lo único que viaja en el USB.</summary>
    [JsonPropertyName("emergencyExitPinHash")]
    public string EmergencyExitPinHash { get; set; } = string.Empty;

    [JsonPropertyName("usbProfile")]
    public UsbProfileConfig? UsbProfile { get; set; }

    [JsonPropertyName("apps")]
    public List<AppItem> Apps { get; set; } = new();
}

public class UsbProfileConfig
{
    [JsonPropertyName("mode")]
    public string Mode { get; set; } = "workshop";

    [JsonPropertyName("maxInstallations")]
    public int? MaxInstallations { get; set; }

    [JsonPropertyName("expiresOn")]
    public string? ExpiresOn { get; set; }
}

public class AppItem : INotifyPropertyChanged
{
    private bool _isSelected;
    private AppInstallStatus _status = AppInstallStatus.Pending;
    private string _statusMessage = "En espera";

    [JsonPropertyName("id")]
    public string Id { get; set; } = string.Empty;

    [JsonPropertyName("name")]
    public string Name { get; set; } = string.Empty;

    [JsonPropertyName("description")]
    public string Description { get; set; } = string.Empty;

    [JsonPropertyName("category")]
    public string Category { get; set; } = "Optional";

    [JsonPropertyName("isDefaultSelected")]
    public bool IsDefaultSelected { get; set; } = true;

    [JsonPropertyName("installerType")]
    public string InstallerType { get; set; } = "Winget";

    [JsonPropertyName("localPath")]
    public string LocalPath { get; set; } = string.Empty;

    [JsonPropertyName("arguments")]
    public string Arguments { get; set; } = string.Empty;

    [JsonPropertyName("wingetId")]
    public string WingetId { get; set; } = string.Empty;

    [JsonPropertyName("chocoId")]
    public string ChocoId { get; set; } = string.Empty;

    [JsonPropertyName("estimatedSeconds")]
    public int EstimatedSeconds { get; set; } = 15;

    [JsonPropertyName("timeoutSeconds")]
    public int TimeoutSeconds { get; set; } = 900;

    /// <summary>
    /// Si la app necesita red para instalarse. Null = automático: winget/choco
    /// sin instalador local presente necesitan red; un instalador local no.
    /// </summary>
    [JsonPropertyName("requiresNetwork")]
    public bool? RequiresNetwork { get; set; }

    [JsonIgnore]
    public bool IsMandatory => string.Equals(Category, "Mandatory", StringComparison.OrdinalIgnoreCase);

    [JsonIgnore]
    public bool IsSelectable => !IsMandatory;

    [JsonIgnore]
    public string CategoryBadge => IsMandatory ? "OBLIGATORIA" : "OPCIONAL";

    private bool _showSelectionControls = true;

    [JsonIgnore]
    public bool ShowSelectionControls
    {
        get => _showSelectionControls;
        set
        {
            if (_showSelectionControls != value)
            {
                _showSelectionControls = value;
                OnPropertyChanged();
            }
        }
    }

    [JsonIgnore]
    public bool IsSelected
    {
        get => IsMandatory || _isSelected;
        set
        {
            if (IsMandatory) return;
            if (_isSelected != value)
            {
                _isSelected = value;
                OnPropertyChanged();
            }
        }
    }

    [JsonIgnore]
    public AppInstallStatus Status
    {
        get => _status;
        set
        {
            if (_status != value)
            {
                _status = value;
                OnPropertyChanged();
                OnPropertyChanged(nameof(StatusIcon));
                OnPropertyChanged(nameof(StatusBackground));
                OnPropertyChanged(nameof(StatusForeground));
            }
        }
    }

    [JsonIgnore]
    public string StatusMessage
    {
        get => _statusMessage;
        set
        {
            if (_statusMessage != value)
            {
                _statusMessage = value;
                OnPropertyChanged();
            }
        }
    }

    [JsonIgnore]
    public string StatusIcon => Status switch
    {
        AppInstallStatus.Pending => "○",
        AppInstallStatus.Installing => "◐",
        AppInstallStatus.Completed => "✓",
        AppInstallStatus.Failed => "✕",
        AppInstallStatus.Skipped => "—",
        AppInstallStatus.WaitingNetwork => "◌",
        _ => "○"
    };

    [JsonIgnore]
    public Brush StatusBackground => Status switch
    {
        AppInstallStatus.Pending => new SolidColorBrush((Color)ColorConverter.ConvertFromString("#F1F5F9")),
        AppInstallStatus.Installing => new SolidColorBrush((Color)ColorConverter.ConvertFromString("#FEF3C7")),
        AppInstallStatus.Completed => new SolidColorBrush((Color)ColorConverter.ConvertFromString("#ECFDF5")),
        AppInstallStatus.Failed => new SolidColorBrush((Color)ColorConverter.ConvertFromString("#FEF2F2")),
        AppInstallStatus.Skipped => new SolidColorBrush((Color)ColorConverter.ConvertFromString("#F3F4F6")),
        AppInstallStatus.WaitingNetwork => new SolidColorBrush((Color)ColorConverter.ConvertFromString("#FEF3C7")),
        _ => Brushes.Transparent
    };

    [JsonIgnore]
    public Brush StatusForeground => Status switch
    {
        AppInstallStatus.Pending => new SolidColorBrush((Color)ColorConverter.ConvertFromString("#64748B")),
        AppInstallStatus.Installing => new SolidColorBrush((Color)ColorConverter.ConvertFromString("#B45309")),
        AppInstallStatus.Completed => new SolidColorBrush((Color)ColorConverter.ConvertFromString("#059669")),
        AppInstallStatus.Failed => new SolidColorBrush((Color)ColorConverter.ConvertFromString("#DC2626")),
        AppInstallStatus.Skipped => new SolidColorBrush((Color)ColorConverter.ConvertFromString("#9CA3AF")),
        AppInstallStatus.WaitingNetwork => new SolidColorBrush((Color)ColorConverter.ConvertFromString("#B45309")),
        _ => Brushes.Black
    };

    public void InitializeSelection()
    {
        _isSelected = IsMandatory || IsDefaultSelected;
        Status = AppInstallStatus.Pending;
        StatusMessage = IsSelected ? "En espera" : "No seleccionada";
        OnPropertyChanged(nameof(IsSelected));
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    protected void OnPropertyChanged([CallerMemberName] string? propertyName = null)
        => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(propertyName));
}
