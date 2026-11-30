using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Phos.App.Interop;
using System;
using System.Linq;
using System.Threading;
using WinRT;

namespace Phos.App;

public static class Program
{
    internal static bool SmokeUiMode { get; private set; }

    internal static int SmokeUiExitCode { get; set; } = 1;
    internal static string[] FilesToOpen { get; private set; } = [];

    [STAThread]
    public static int Main(string[] args)
    {
        if (args.Contains("--self-test"))
        {
            using var engine = new NativeEngine();
            var (ok, report) = engine.SelfTest();
            Console.WriteLine($"Phos {Phos.Core.PhosAppInfo.Version} self-test: {report}");
            return ok ? 0 : 1;
        }

        SmokeUiMode = args.Contains("--smoke-ui");
        FilesToOpen = args.Where(arg => !arg.StartsWith("--", StringComparison.Ordinal))
            .Where(arg => Phos.Core.Services.WorkspaceStateModel.SupportedExtensions.Contains(System.IO.Path.GetExtension(arg)))
            .Select(System.IO.Path.GetFullPath).ToArray();
        AppDomain.CurrentDomain.UnhandledException += (_, error) => Console.Error.WriteLine(error.ExceptionObject);
        ComWrappersSupport.InitializeComWrappers();

        Application.Start((p) =>
        {
            var context = new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread());
            SynchronizationContext.SetSynchronizationContext(context);
            new App();
        });
        return SmokeUiMode ? SmokeUiExitCode : 0;
    }
}
