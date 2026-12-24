using System.IO;
using System.Threading;
using System.Windows;

namespace ZeroDeploy.UI;

public partial class App : Application
{
    private Mutex? _singleInstanceMutex;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        // En despliegue bloqueado/reanudación, una sola instancia: la
        // reanudación al iniciar sesión y el primer inicio no deben instalar
        // en paralelo ni duplicar apps.
        var guarded = e.Args.Any(a => a.Equals("--locked", StringComparison.OrdinalIgnoreCase)
                                      || a.Equals("--resume", StringComparison.OrdinalIgnoreCase)
                                      || a.Equals("--auto", StringComparison.OrdinalIgnoreCase));
        if (guarded)
        {
            bool createdNew;
            try
            {
                _singleInstanceMutex = new Mutex(initiallyOwned: true,
                    "Global\\ZeroDeployPostInstall", out createdNew);
            }
            catch (UnauthorizedAccessException)
            {
                _singleInstanceMutex = new Mutex(initiallyOwned: true,
                    "ZeroDeployPostInstall", out createdNew);
            }
            if (!createdNew)
            {
                // Ya hay una instancia trabajando: codigo 3, nunca 0
                // (0 significa despliegue completo y dispararia limpieza).
                Shutdown(3);
                return;
            }
        }

        DispatcherUnhandledException += (_, args) =>
        {
            LogAndShowError(args.Exception);
            args.Handled = true;
            Shutdown(1);
        };

        AppDomain.CurrentDomain.UnhandledException += (_, args) =>
        {
            if (args.ExceptionObject is Exception ex)
                LogAndShowError(ex);
        };
    }

    private static void LogAndShowError(Exception ex)
    {
        var msg = $"Error inesperado al iniciar ZeroDeploy:\n\n{ex.Message}\n\n{ex.StackTrace}";
        try
        {
            var dir = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "ZeroDeploy");
            Directory.CreateDirectory(dir);
            var logPath = Path.Combine(dir, "ZeroDeploy_crash.log");
            File.WriteAllText(logPath, msg);
        }
        catch { }

        MessageBox.Show(msg, "ZeroDeploy - Error", MessageBoxButton.OK, MessageBoxImage.Error);
    }
}
