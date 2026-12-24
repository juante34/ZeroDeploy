using System.Diagnostics;
using System.IO;
using System.Security;
using System.Text.RegularExpressions;
using System.Windows;

using ZeroDeploy.UI.Services;

namespace ZeroDeploy.UI;

/// <summary>
/// Conexión Wi-Fi integrada + diagnóstico. Solo se cierra con conexión
/// confirmada o volviendo a la pantalla de espera de la ventana principal:
/// ya no existe un "continuar sin internet" que diera el despliegue por
/// bueno sin instalar las apps de red.
/// </summary>
public partial class NetworkCheckDialog : Window
{
    public bool HasInternet { get; private set; }
    public NetworkDiagnosticSnapshot? LastDiagnostics { get; private set; }

    public NetworkCheckDialog()
    {
        InitializeComponent();
        LoadWifiNetworks();
        Loaded += async (_, _) => await RefreshDiagnosticsAsync();
    }

    public static async Task<bool> CheckInternetAsync()
        => (await NetworkDiagnostics.CheckAsync()).HasUsableNetwork;

    private async Task RefreshDiagnosticsAsync()
    {
        var snapshot = await NetworkDiagnostics.CheckAsync();
        LastDiagnostics = snapshot;
        DiagnosticsText.Text = snapshot.Summary + "\n" + string.Join("\n", snapshot.Lines);
        if (snapshot.HasUsableNetwork)
        {
            HasInternet = true;
            StatusText.Text = "Conexión detectada. Continuando la instalación…";
            DialogResult = true;
            Close();
        }
    }

    private void OpenWifiSettings_Click(object sender, RoutedEventArgs e)
        => OpenSettings(wifi: true);

    private void OpenEthernetSettings_Click(object sender, RoutedEventArgs e)
        => OpenSettings(wifi: false);

    private void OpenSettings(bool wifi)
    {
        // La ventana principal bloqueada va en primer plano: soltar el
        // Topmost para que Configuración de Windows no quede detrás.
        Topmost = false;
        if (Owner != null) Owner.Topmost = false;
        if (!NetworkDiagnostics.OpenWindowsNetworkSettings(wifi))
            StatusText.Text = "No se pudo abrir la configuración de Windows. Usa el selector Wi-Fi de arriba o conecta un cable.";
    }

    private void ShowPassword_Changed(object sender, RoutedEventArgs e)
    {
        if (ShowPasswordCheck.IsChecked == true)
        {
            WifiPasswordVisibleBox.Text = WifiPasswordBox.Password;
            WifiPasswordVisibleBox.Visibility = Visibility.Visible;
            WifiPasswordBox.Visibility = Visibility.Collapsed;
        }
        else
        {
            WifiPasswordBox.Password = WifiPasswordVisibleBox.Text;
            WifiPasswordBox.Visibility = Visibility.Visible;
            WifiPasswordVisibleBox.Visibility = Visibility.Collapsed;
        }
    }

    private void LoadWifiNetworks()
    {
        WifiListBox.Items.Clear();
        try
        {
            var output = RunNetsh("wlan show networks");
            var matches = Regex.Matches(output, @"SSID\s+\d+\s*:\s*(.+)");
            foreach (Match m in matches)
            {
                var ssid = m.Groups[1].Value.Trim();
                if (!string.IsNullOrWhiteSpace(ssid) && !WifiListBox.Items.Contains(ssid))
                {
                    WifiListBox.Items.Add(ssid);
                }
            }
            if (WifiListBox.Items.Count > 0)
            {
                WifiListBox.SelectedIndex = 0;
                ConnectWifiBtn.IsEnabled = true;
            }
            else
            {
                WifiListBox.Items.Add("(No se detectaron redes Wi-Fi)");
                WifiListBox.SelectedIndex = 0;
                ConnectWifiBtn.IsEnabled = false;
            }
        }
        catch
        {
            WifiListBox.Items.Add("(Adaptador Wi-Fi no disponible)");
            WifiListBox.SelectedIndex = 0;
            ConnectWifiBtn.IsEnabled = false;
        }
    }

    private void RefreshWifi_Click(object sender, RoutedEventArgs e) => LoadWifiNetworks();

    private async void ConnectWifi_Click(object sender, RoutedEventArgs e)
    {
        var ssid = WifiListBox.SelectedItem?.ToString();
        if (string.IsNullOrWhiteSpace(ssid) || ssid.StartsWith("(")) return;

        var pwd = ShowPasswordCheck.IsChecked == true
            ? WifiPasswordVisibleBox.Text
            : WifiPasswordBox.Password;

        ConnectWifiBtn.IsEnabled = false;
        StatusText.Text = $"Conectando a {ssid}...";

        try
        {
            var escapedSsid = SecurityElement.Escape(ssid);
            var escapedPwd = SecurityElement.Escape(pwd);
            var xml = $@"<?xml version=""1.0""?>
<WLANProfile xmlns=""http://www.microsoft.com/networking/WLAN/profile/v1"">
  <name>{escapedSsid}</name>
  <SSIDConfig><SSID><name>{escapedSsid}</name></SSID></SSIDConfig>
  <connectionType>ESS</connectionType>
  <connectionMode>auto</connectionMode>
  <MSM><security>
    <authEncryption><authentication>WPA2PSK</authentication><encryption>AES</encryption><useOneX>false</useOneX></authEncryption>
    <sharedKey><keyType>passPhrase</keyType><protected>false</protected><keyMaterial>{escapedPwd}</keyMaterial></sharedKey>
  </security></MSM>
</WLANProfile>";
            var tmpXml = Path.Combine(Path.GetTempPath(), "zd_wifi-" + Guid.NewGuid().ToString("N") + ".xml");
            try
            {
                File.WriteAllText(tmpXml, xml);
                RunNetsh($"wlan add profile filename=\"{tmpXml}\"");
            }
            finally
            {
                // El XML contiene la contraseña Wi-Fi: borrarlo siempre y
                // nunca escribirlo en logs ni en el estado persistente.
                try { File.Delete(tmpXml); } catch { }
            }

            RunNetsh($"wlan connect name=\"{ssid.Replace("\"", "")}\"");

            // Polling hasta 20s esperando asociación Wi-Fi + DHCP + Internet
            for (int sec = 2; sec <= 20; sec += 2)
            {
                await Task.Delay(2000);
                var iface = RunNetsh("wlan show interfaces");
                var connected = Regex.IsMatch(iface, @"State\s*:\s*connected|Estado\s*:\s*conectado", RegexOptions.IgnoreCase);

                if (connected)
                {
                    StatusText.Text = $"Asociado a {ssid}. Verificando IP / Internet ({sec}s/20s)...";
                    if (await CheckInternetAsync())
                    {
                        HasInternet = true;
                        DialogResult = true;
                        Close();
                        return;
                    }
                }
                else
                {
                    StatusText.Text = $"Esperando conexión con {ssid} ({sec}s/20s)...";
                }
            }

            var finalIface = RunNetsh("wlan show interfaces");
            var finalConnected = Regex.IsMatch(finalIface, @"State\s*:\s*connected|Estado\s*:\s*conectado", RegexOptions.IgnoreCase);
            StatusText.Text = finalConnected
                ? $"Conectado a {ssid}, pero sigue sin acceso a Internet (revisa DHCP/DNS)."
                : $"No se pudo conectar a {ssid}. Verifica la contraseña marcada arriba.";
            await RefreshDiagnosticsAsync();
        }
        catch (Exception ex)
        {
            StatusText.Text = $"Error conectando Wi-Fi: {ex.Message}";
        }
        finally
        {
            ConnectWifiBtn.IsEnabled = true;
        }
    }

    private async void Retry_Click(object sender, RoutedEventArgs e)
    {
        RetryBtn.IsEnabled = false;
        StatusText.Text = "Comprobando conexión a Internet...";
        await RefreshDiagnosticsAsync();
        if (HasInternet) return;
        StatusText.Text = "Sigue sin haber conexión. Revisa el cable o el Wi-Fi; ZeroDeploy seguirá esperando.";
        RetryBtn.IsEnabled = true;
    }

    /// <summary>Vuelve a la pantalla de espera: NO continúa la instalación sin red.</summary>
    private void Back_Click(object sender, RoutedEventArgs e)
    {
        HasInternet = false;
        DialogResult = false;
        Close();
    }

    private static string RunNetsh(string args)
    {
        var psi = new ProcessStartInfo
        {
            FileName = "netsh.exe",
            Arguments = args,
            UseShellExecute = false,
            RedirectStandardOutput = true,
            CreateNoWindow = true
        };
        using var p = Process.Start(psi);
        var outStr = p?.StandardOutput.ReadToEnd() ?? string.Empty;
        p?.WaitForExit();
        return outStr;
    }
}
