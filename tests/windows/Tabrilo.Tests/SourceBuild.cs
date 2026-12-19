using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Windows.Automation;
using System.Windows.Media.Imaging;

internal static class SourceBuild
{
    // Home uses the real user's profile. Only run this on a fresh hosted desktop.
    public static async Task Exercise(string repository, string evidence)
    {
        if (Environment.GetEnvironmentVariable("GITHUB_ACTIONS") != "true" ||
            Environment.GetEnvironmentVariable("RUNNER_ENVIRONMENT") != "github-hosted" ||
            Directory.Exists(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Tabrilo")))
            throw new InvalidOperationException("Expected a disposable hosted user without a Tabrilo profile.");

        var exe = Path.Combine(repository, "artifacts/local/windows-x64/Tabrilo.exe");
        foreach (var ext in new[] { "heic", "docx", "pptx" })
        {
            var fixture = ext == "heic" ? "color.heic" : "hyperlink." + ext;
            var input = Path.Combine(evidence, ext + "." + ext);
            File.Copy(Path.Combine(repository, "tests/fixtures", fixture), input);
            var original = SHA256.HashData(File.ReadAllBytes(input));
            var format = ext == "heic" ? "JPG" : "PDF";
            var output = Path.ChangeExtension(input, format.ToLowerInvariant());
            var start = new ProcessStartInfo(exe) { UseShellExecute = false };
            start.ArgumentList.Add(input);
            using var app = Process.Start(start) ?? throw new IOException("Unable to start Tabrilo.");
            using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(3));
            async Task Wait()
            {
                if (app.HasExited) throw new IOException($"Home exited during {ext} conversion.");
                await Task.Delay(150, timeout.Token);
                app.Refresh();
            }
            try
            {
                var condition = new AndCondition(new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button),
                    new PropertyCondition(AutomationElement.NameProperty, format));
                AutomationElement? button = null;
                while (button?.Current.IsEnabled != true)
                {
                    await Wait();
                    if (app.MainWindowHandle != IntPtr.Zero)
                        button = AutomationElement.FromHandle(app.MainWindowHandle).FindFirst(TreeScope.Descendants, condition);
                }
                using var owner = Mutex.OpenExisting(@"Local\Tabrilo-Wheel");
                if (owner.WaitOne(0)) throw new IOException("Home did not hold the single-instance lock.");
                ((InvokePattern)button.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
                while (!File.Exists(output)) await Wait();
                if (ext == "heic")
                {
                    using var file = File.OpenRead(output);
                    var jpg = new JpegBitmapDecoder(file, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
                    if (jpg.Frames.Single() is not { PixelWidth: 451, PixelHeight: 461 })
                        throw new InvalidDataException("Unexpected HEIC to JPEG output.");
                }
                else OfficeLinks.CheckExport(output, ext);
                if (!SHA256.HashData(File.ReadAllBytes(input)).SequenceEqual(original))
                    throw new InvalidDataException("Input changed.");
                if (!app.CloseMainWindow()) throw new IOException("Cannot close Home.");
                while (app.MainWindowHandle != IntPtr.Zero) await Wait();
                await Wait();
                Console.WriteLine($"PASS Home {ext} to {format}, decoded output and unchanged source: {output}");
            }
            finally
            {
                // Only the test's own disposable instance. Closing Home leaves the tray process alive.
                if (!app.HasExited) app.Kill(entireProcessTree: true);
                await app.WaitForExitAsync();
            }
        }
    }
}
