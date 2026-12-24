using System.Diagnostics;
using System.IO;
using System.Windows;

namespace ZeroDeploy.UI;

public partial class ComputerSetupDialog : Window
{
    // Ruta al cliente VPN del cliente final. Se configura por perfil mediante
    // la variable de entorno ZERODEPLOY_VPN_EXE; sin ella, el botón se oculta.
    private static string VpnExe => Environment.GetEnvironmentVariable("ZERODEPLOY_VPN_EXE") ?? string.Empty;
    public string TargetComputerName { get; private set; } = Environment.MachineName;
    public bool ShouldJoinDomain { get; private set; }
    public string DomainName { get; private set; } = string.Empty;
    public string DomainUser { get; private set; } = string.Empty;
    public string DomainPassword { get; private set; } = string.Empty;
    public bool Confirmed { get; private set; }

    public ComputerSetupDialog(string defaultDomain, bool allowComputerRename = true)
    {
        InitializeComponent();
        ComputerNameBox.Text = Environment.MachineName;
        DomainName = defaultDomain;
        DomainNameBox.Text = defaultDomain;
        if (!allowComputerRename)
        {
            ComputerNamePanel.Visibility = Visibility.Collapsed;
            SaveBtn.Content = "Unir al dominio";
            SkipBtn.Content = "Omitir unión";
        }
        else
        {
            SaveBtn.Content = "Aplicar y continuar";
            SkipBtn.Content = "Omitir";
        }
        if (!string.IsNullOrWhiteSpace(VpnExe) && File.Exists(VpnExe))
        {
            OpenVpnBtn.Visibility = Visibility.Visible;
        }
    }

    private void OpenVpn_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            if (Owner != null) Owner.Topmost = false;
            Topmost = false;
            Process.Start(new ProcessStartInfo { FileName = VpnExe, UseShellExecute = true });
        }
        catch (Exception ex)
        {
            MessageBox.Show($"No se pudo abrir la VPN:\n{ex.Message}", "ZeroDeploy", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
    }

    private void JoinDomainCheckBox_Changed(object sender, RoutedEventArgs e)
    {
        if (DomainFieldsPanel == null) return;
        var enabled = JoinDomainCheckBox.IsChecked == true;
        DomainFieldsPanel.IsEnabled = enabled;
        DomainFieldsPanel.Opacity = enabled ? 1.0 : 0.5;
    }

    private void SkipButton_Click(object sender, RoutedEventArgs e)
    {
        Confirmed = false;
        DialogResult = false;
        Close();
    }

    private void SaveButton_Click(object sender, RoutedEventArgs e)
    {
        var name = ComputerNameBox.Text.Trim();
        if (string.IsNullOrWhiteSpace(name))
        {
            MessageBox.Show("Introduce un nombre de equipo válido.", "ZeroDeploy", MessageBoxButton.OK, MessageBoxImage.Warning);
            return;
        }

        if (JoinDomainCheckBox.IsChecked == true)
        {
            var dom = DomainNameBox.Text.Trim();
            if (string.IsNullOrWhiteSpace(dom))
            {
                MessageBox.Show("Introduce el nombre del dominio Active Directory.", "ZeroDeploy", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
            if (string.IsNullOrWhiteSpace(UsernameBox.Text) ||
                string.IsNullOrWhiteSpace(PasswordBox.Password))
            {
                MessageBox.Show("Introduce usuario y contraseña para unir el equipo al dominio.", "ZeroDeploy", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
            DomainName = dom;
        }

        TargetComputerName = name;
        ShouldJoinDomain = JoinDomainCheckBox.IsChecked == true;
        DomainUser = UsernameBox.Text.Trim();
        DomainPassword = PasswordBox.Password;
        Confirmed = true;
        DialogResult = true;
        Close();
    }
}
