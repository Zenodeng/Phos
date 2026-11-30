using Microsoft.UI.Xaml;
using System;

namespace Phos.App;

public partial class App : Application
{
    private MainWindow? _window;

    public App()
    {
        UnhandledException += (_, error) => Console.Error.WriteLine(error.Exception);
        InitializeComponent();
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        _window = new MainWindow();
        _window.Activate();

        if (Program.SmokeUiMode)
        {
            _window.DispatcherQueue.TryEnqueue(async () =>
            {
                await System.Threading.Tasks.Task.Delay(600);
                Program.SmokeUiExitCode = _window.SmokeStartupSucceeded ? 0 : 1;
                _window.Close();
                Exit();
            });
        }
    }
}
