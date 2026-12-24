using System.Diagnostics;
using System.Net;
using System.Net.Http;
using System.Net.NetworkInformation;
using System.Net.Sockets;

namespace ZeroDeploy.UI.Services;

/// <summary>
/// Diagnóstico básico de red para la pantalla de espera de la postinstalación.
/// No recoge SSID ni contraseñas: solo adaptadores, IP, puerta de enlace, DNS
/// y si HTTPS / la fuente de winget responden. Pensado para que el técnico (o
/// el usuario final) vea por qué ZeroDeploy está esperando sin abrir un log.
/// </summary>
public sealed class NetworkDiagnosticSnapshot
{
    public DateTime CheckedAtUtc { get; init; } = DateTime.UtcNow;
    public bool HasAdapterUp { get; init; }
    public bool HasUsableIp { get; init; }
    public bool HasGateway { get; init; }
    public bool DnsOk { get; init; }
    public bool HttpsOk { get; init; }
    public bool WingetSourceOk { get; init; }
    public IReadOnlyList<string> Lines { get; init; } = Array.Empty<string>();

    /// <summary>
    /// Hay red suficiente para intentar winget/choco/descargas. Basta con que
    /// responda HTTPS genérico o la CDN de winget (un proxy puede bloquear uno
    /// de los dos y aun así permitir instalar).
    /// </summary>
    public bool HasUsableNetwork => HttpsOk || WingetSourceOk;

    public string Summary => HasUsableNetwork
        ? "Conexión detectada: se puede continuar con las aplicaciones de red."
        : !HasAdapterUp
            ? "Sin conexión: ningún adaptador de red está activo. Conecta el cable Ethernet o activa el Wi-Fi."
            : !HasUsableIp
                ? "Sin conexión útil: el adaptador está activo pero no tiene una IP válida (¿DHCP?). Revisa el Wi-Fi/Ethernet."
                : !HasGateway
                    ? "Sin conexión útil: hay IP pero no puerta de enlace. Revisa el router o la configuración de red."
                    : !DnsOk
                        ? "Sin conexión útil: hay IP y puerta de enlace, pero DNS no resuelve. Revisa la red/DNS."
                        : "Sin conexión útil: DNS resuelve pero HTTPS/winget no responden (¿portal cautivo, proxy o firewall?).";
}

public static class NetworkDiagnostics
{
    private static readonly TimeSpan ProbeTimeout = TimeSpan.FromSeconds(5);

    public static async Task<NetworkDiagnosticSnapshot> CheckAsync(CancellationToken ct = default)
    {
        var lines = new List<string>();
        var hasAdapterUp = false;
        var hasUsableIp = false;
        var hasGateway = false;

        try
        {
            foreach (var nic in NetworkInterface.GetAllNetworkInterfaces()
                         .Where(n => n.NetworkInterfaceType is not NetworkInterfaceType.Loopback
                                     and not NetworkInterfaceType.Tunnel)
                         .OrderByDescending(n => n.OperationalStatus == OperationalStatus.Up))
            {
                var up = nic.OperationalStatus == OperationalStatus.Up;
                hasAdapterUp |= up;
                var props = nic.GetIPProperties();
                var ipv4 = props.UnicastAddresses
                    .Where(a => a.Address.AddressFamily == AddressFamily.InterNetwork)
                    .Select(a => a.Address)
                    .ToList();
                var gateways = props.GatewayAddresses
                    .Where(g => g.Address.AddressFamily == AddressFamily.InterNetwork
                                && !g.Address.Equals(IPAddress.Any))
                    .Select(g => g.Address.ToString())
                    .ToList();
                var dns = props.DnsAddresses
                    .Where(d => d.AddressFamily == AddressFamily.InterNetwork)
                    .Select(d => d.ToString())
                    .ToList();

                foreach (var ip in ipv4)
                {
                    // 169.254.x.x = APIPA: el adaptador no recibió DHCP.
                    var apipa = ip.GetAddressBytes() is [169, 254, ..];
                    if (up && !apipa) hasUsableIp = true;
                }
                if (up && gateways.Count > 0) hasGateway = true;

                var kind = nic.NetworkInterfaceType == NetworkInterfaceType.Wireless80211 ? "Wi-Fi" : "Ethernet/otro";
                lines.Add(
                    $"{kind} «{nic.Name}»: {(up ? "activo" : "inactivo")}" +
                    $", IP {(ipv4.Count > 0 ? string.Join(", ", ipv4) : "—")}" +
                    $", puerta de enlace {(gateways.Count > 0 ? string.Join(", ", gateways) : "—")}" +
                    $", DNS {(dns.Count > 0 ? string.Join(", ", dns) : "—")}");
            }
        }
        catch (Exception ex)
        {
            lines.Add($"No se pudieron enumerar los adaptadores: {ex.Message}");
        }

        if (lines.Count == 0)
            lines.Add("No se detectó ningún adaptador de red (¿faltan drivers de red/Wi-Fi?).");

        var dnsTask = ProbeDnsAsync(ct);
        var httpsTask = ProbeHttpsAsync("https://www.msftconnecttest.com/connecttest.txt", expectSuccess: true, ct);
        // Cualquier respuesta HTTP de la CDN (incluso 403/404 en la raíz)
        // demuestra que DNS+TLS+HTTPS hasta la fuente de winget funcionan.
        var wingetTask = ProbeHttpsAsync("https://cdn.winget.microsoft.com/cache/", expectSuccess: false, ct);
        await Task.WhenAll(dnsTask, httpsTask, wingetTask);
        var dnsOk = dnsTask.Result;
        var httpsOk = httpsTask.Result;
        var wingetOk = wingetTask.Result;
        lines.Add($"DNS (cdn.winget.microsoft.com): {(dnsOk ? "resuelve" : "NO resuelve")}");
        lines.Add($"HTTPS (msftconnecttest): {(httpsOk ? "responde" : "NO responde")}");
        lines.Add($"Fuente winget (cdn.winget.microsoft.com): {(wingetOk ? "alcanzable" : "NO alcanzable")}");

        return new NetworkDiagnosticSnapshot
        {
            HasAdapterUp = hasAdapterUp,
            HasUsableIp = hasUsableIp,
            HasGateway = hasGateway,
            DnsOk = dnsOk,
            HttpsOk = httpsOk,
            WingetSourceOk = wingetOk,
            Lines = lines
        };
    }

    private static async Task<bool> ProbeDnsAsync(CancellationToken ct)
    {
        try
        {
            var addresses = await Dns.GetHostAddressesAsync("cdn.winget.microsoft.com", ct)
                .WaitAsync(ProbeTimeout, ct);
            return addresses.Length > 0;
        }
        catch
        {
            return false;
        }
    }

    private static async Task<bool> ProbeHttpsAsync(string url, bool expectSuccess, CancellationToken ct)
    {
        try
        {
            using var client = new HttpClient { Timeout = ProbeTimeout };
            using var request = new HttpRequestMessage(HttpMethod.Get, url);
            using var response = await client.SendAsync(
                request, HttpCompletionOption.ResponseHeadersRead, ct);
            if (!expectSuccess) return (int)response.StatusCode < 500;
            if (!response.IsSuccessStatusCode) return false;
            // Verificar el cuerpo: un portal cautivo puede devolver 200 con
            // su página de login y no debe contar como conexión útil.
            var body = await response.Content.ReadAsStringAsync(ct);
            return body.Contains("Microsoft Connect Test", StringComparison.OrdinalIgnoreCase);
        }
        catch
        {
            return false;
        }
    }

    /// <summary>Abre la configuración de Wi-Fi o Ethernet de Windows.</summary>
    public static bool OpenWindowsNetworkSettings(bool wifi)
    {
        try
        {
            Process.Start(new ProcessStartInfo
            {
                FileName = wifi ? "ms-settings:network-wifi" : "ms-settings:network-ethernet",
                UseShellExecute = true
            });
            return true;
        }
        catch
        {
            return false;
        }
    }
}
