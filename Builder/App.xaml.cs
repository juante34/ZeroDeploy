using System.IO;
using System.Windows;
using System.Windows.Threading;

namespace ZeroDeploy.Builder;

public partial class App : Application
{
    public App()
    {
        DispatcherUnhandledException += OnDispatcherUnhandledException;
        AppDomain.CurrentDomain.UnhandledException += OnUnhandledException;
        TaskScheduler.UnobservedTaskException += OnUnobservedTaskException;
        StartupLog.Write("Builder starting.");
    }

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        try
        {
            var window = new MainWindow();
            MainWindow = window;
            window.Show();
            StartupLog.Write("MainWindow shown.");
        }
        catch (Exception ex)
        {
            // Arranque degradado: ventana mínima con causa real y log,
            // nunca un cierre mudo ni un TargetInvocationException opaco.
            StartupLog.Write("MainWindow creation failed: " + StartupLog.Describe(ex));
            try
            {
                var fallback = new Window
                {
                    Title = "ZeroDeploy Builder — modo de diagnóstico",
                    Width = 720, Height = 420,
                    WindowStartupLocation = WindowStartupLocation.CenterScreen,
                    Content = new System.Windows.Controls.TextBox
                    {
                        Text = "ZeroDeploy Builder no pudo cargar la ventana principal.\n\n" +
                               StartupLog.Describe(ex) +
                               "\n\nLog de diagnóstico:\n" + StartupLog.LogPath +
                               "\n\nEnvía una foto de esta ventana y el archivo de log.",
                        IsReadOnly = true, TextWrapping = TextWrapping.Wrap,
                        VerticalScrollBarVisibility = System.Windows.Controls.ScrollBarVisibility.Auto,
                        Margin = new Thickness(16), FontSize = 13
                    }
                };
                MainWindow = fallback;
                fallback.Show();
            }
            catch
            {
                StartupLog.ShowFatal("Error al abrir ZeroDeploy Builder", ex);
                Shutdown(1);
            }
        }
    }

    private void OnDispatcherUnhandledException(object sender, DispatcherUnhandledExceptionEventArgs e)
    {
        StartupLog.ShowFatal("Error al abrir ZeroDeploy Builder", e.Exception);
        e.Handled = true;
        Shutdown(1);
    }

    private void OnUnhandledException(object sender, UnhandledExceptionEventArgs e)
    {
        if (e.ExceptionObject is Exception ex)
            StartupLog.ShowFatal("Error grave al abrir ZeroDeploy Builder", ex);
    }

    private void OnUnobservedTaskException(object? sender, UnobservedTaskExceptionEventArgs e)
    {
        StartupLog.Write("Unobserved task exception: " + e.Exception);
        e.SetObserved();
    }
}

internal static class StartupLog
{
    public static string LogPath { get; } = ResolveLogPath();

    private static string ResolveLogPath()
    {
        foreach (var root in new[]
        {
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            AppContext.BaseDirectory
        })
        {
            try
            {
                if (string.IsNullOrWhiteSpace(root)) continue;
                var dir = Path.Combine(root, "ZeroDeploy", "logs");
                Directory.CreateDirectory(dir);
                return Path.Combine(dir, "builder-startup.log");
            }
            catch { }
        }
        return Path.Combine(Path.GetTempPath(), "zerodeploy-builder-startup.log");
    }

    public static void Write(string message)
    {
        try
        {
            File.AppendAllText(LogPath,
                $"[{DateTime.Now:yyyy-MM-dd HH:mm:ss}] {message}{Environment.NewLine}");
        }
        catch { }
    }

    /// <summary>Causa real: desenvuelve TargetInvocation/XamlParse y
    /// muestra tipo + mensaje de cada excepción interna.</summary>
    public static string Describe(Exception ex)
    {
        var parts = new System.Collections.Generic.List<string>();
        for (Exception? cur = ex; cur != null; cur = cur.InnerException)
            parts.Add(cur.GetType().Name + ": " + cur.Message);
        return string.Join("\n→ ", parts) + "\n\n" + ex;
    }

    public static void ShowFatal(string title, Exception ex)
    {
        Write(title + Environment.NewLine + Describe(ex));
        try
        {
            MessageBox.Show(
                "ZeroDeploy Builder no pudo abrirse.\n\n" +
                Describe(ex).Split("\n\n")[0] +
                "\n\nLog de diagnóstico:\n" + LogPath +
                "\n\nHaz una foto de este mensaje y envía también ese archivo de log.",
                title, MessageBoxButton.OK, MessageBoxImage.Error);
        }
        catch { }
    }
}
