using System.Diagnostics;
using System.IO;
using System.Windows.Automation;

internal static class InstalledUpdateUi
{
    public static async Task Run(string original, string upgraded, string feed)
    {
        var evidence = Directory.GetParent(feed)!.FullName;
        var source = Path.Combine(evidence, "overlap.heic");
        File.Copy(Path.GetFullPath("tests/fixtures/color.heic"), source, false);
        var originalHash = System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(source));
        File.WriteAllText(Path.Combine(feed, "exercise-overlap"), "");
        File.WriteAllText(Path.Combine(feed, "hold-feed"), "");
        var start = new ProcessStartInfo(original) { UseShellExecute = false };
        start.ArgumentList.Add("--isolated-feed");
        start.ArgumentList.Add(feed);
        start.ArgumentList.Add(source);
        using var old = Process.Start(start) ?? throw new IOException("Could not start the installed review window.");
        var hosted = Environment.GetEnvironmentVariable("RUNNER_ENVIRONMENT") == "github-hosted";
        async Task Held(string phase, Func<Task>? beginCheck = null)
        {
            if (!hosted)
            {
                if (beginCheck != null) await beginCheck();
                return;
            }
            var psi = new ProcessStartInfo("pwsh") {UseShellExecute=false,CreateNoWindow=true,
                RedirectStandardOutput=true,RedirectStandardError=true};
            foreach(var a in new[]{"-NoProfile","-STA","-File",Path.GetFullPath("scripts/test-update-held.ps1"),
                "-AppPid",old.Id.ToString(),"-Work",evidence,"-Phase",phase}) psi.ArgumentList.Add(a);
            using var driver=Process.Start(psi)!;
            var output = driver.StandardOutput.ReadToEndAsync();
            var errors = driver.StandardError.ReadToEndAsync();
            using var deadline=new CancellationTokenSource(TimeSpan.FromMinutes(2));
            try
            {
                if (beginCheck != null)
                {
                    // Shell startup must not consume the app's signed-feed timeout.
                    while (!File.Exists(Path.Combine(evidence, "held-checking", "ready")))
                    {
                        if (driver.HasExited) throw new IOException("Explorer preparation failed.");
                        await Task.Delay(75, deadline.Token);
                    }
                    await beginCheck();
                }
                await driver.WaitForExitAsync(deadline.Token);
            }
            finally
            {
                if(!driver.HasExited){driver.Kill(true);await driver.WaitForExitAsync();}
                Console.Write(await output);
                Console.Error.Write(await errors);
            }
            File.WriteAllText(Path.Combine(evidence,"held-"+phase+".result"),driver.ExitCode.ToString());
            if (driver.ExitCode != 0) throw new IOException("Explorer failed during " + phase);
            Console.WriteLine($"Verified hosted Explorer cancellation during {phase}.");
        }
        long peakPrivate = 0;
        using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(10));
        async Task Wait(Func<bool> done)
        {
            while (!done()) { if (old.HasExited) throw new IOException("Unexpected restart."); await Task.Delay(75, timeout.Token); }
        }
        Condition Named(string name) => new AndCondition(new PropertyCondition(AutomationElement.ProcessIdProperty, old.Id),
            new PropertyCondition(AutomationElement.NameProperty,name));
        await Wait(() => { old.Refresh(); return old.MainWindowHandle != IntPtr.Zero; });
        var homeHandle = old.MainWindowHandle;
        AutomationElement Home() => AutomationElement.FromHandle(homeHandle);
        async Task Invoke(string window, string name)
        {
            Console.WriteLine($"Waiting for {window} / {name}.");
            AutomationElement? button = null;
            var search = Stopwatch.StartNew();
            await Wait(() => {
                var parent = window == "Home" ? Home() :
                    AutomationElement.RootElement.FindFirst(TreeScope.Children, Named(window)) ??
                    Home().FindFirst(TreeScope.Descendants, Named(window));
                button = parent?.FindFirst(TreeScope.Descendants, new AndCondition(Named(name),
                    new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)));
                if (search.Elapsed > TimeSpan.FromSeconds(20) && button?.Current.IsEnabled != true)
                    throw new IOException($"Unavailable {window} / {name}. Window found: {parent != null}, button found: {button != null}.");
                return button?.Current.IsEnabled == true;
            });
            ((InvokePattern)button!.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
        }
        await Wait(() => File.Exists(Path.Combine(feed,"checking")));
        // Use the startup check for the modal keyboard wheel and its manual retry for Explorer.
        // The acquired OLE window and the modal wheel share the same accessibility name.
        await Invoke("Home","Actions wheel · Ctrl+Shift+Space");
        await Invoke("Tabrilo actions","JPG");
        await Wait(() => Directory.GetFiles(evidence,"overlap*.jpg").Length == 1);
        using (var jpg = new System.Drawing.Bitmap(Directory.GetFiles(evidence,"overlap*.jpg").Single()))
            if (jpg.Width < 1 || jpg.Height < 1) throw new IOException("Wheel result unreadable.");
        Console.WriteLine("Installed keyboard wheel published one decoded JPEG during a stalled signed-feed check.");
        if (hosted)
        {
            // The final job notice stays above other apps at the bottom right, over the receiver.
            // Wait for Details so Dismiss cannot target the preceding in-progress notification.
            AutomationElement? Notice() => AutomationElement.RootElement.FindFirst(TreeScope.Children, Named("Tabrilo"));
            await Wait(() => {
                try { return Notice()?.FindFirst(TreeScope.Descendants, Named("Details")) != null; }
                catch (ElementNotAvailableException) { return false; } // Progress notice just closed.
            });
            await Invoke("Tabrilo", "Dismiss");
            await Wait(() => Notice() == null);
        }
        await Invoke("Home","Settings");
        await Invoke("Home","Cancel update check or download");
        await Wait(() => Home().FindFirst(TreeScope.Descendants, Named("Update cancelled.")) != null);
        File.Delete(Path.Combine(feed,"checking"));
        await Held("checking", () => Invoke("Home","Check for updates…"));
        await Wait(() => File.Exists(Path.Combine(feed,"checking")));
        if (Home().FindFirst(TreeScope.Descendants, Named("Checking the signed Windows update channel…")) == null)
            throw new IOException("The feed was no longer stalled after Explorer cancellation.");
        await Invoke("Home","Home");
        if(hosted) File.WriteAllText(Path.Combine(feed,"hold-overlap"),"");
        File.Delete(Path.Combine(feed,"hold-feed"));
        Console.WriteLine("Cancelled the stalled update independently and retried from Settings.");
        foreach (var title in new[] { "Signed update", "Install update" })
        {
            var match = new AndCondition(new PropertyCondition(AutomationElement.ProcessIdProperty, old.Id),
                new PropertyCondition(AutomationElement.NameProperty, title));
            while (true)
            {
                await Task.Delay(150, timeout.Token);
                if (old.HasExited) throw new IOException("The installed app exited before update consent.");
                old.Refresh();
                peakPrivate = Math.Max(peakPrivate, old.PeakPagedMemorySize64);
                var dialog = Home().FindFirst(TreeScope.Descendants, match) ??
                    AutomationElement.RootElement.FindFirst(TreeScope.Children, match);
                var yes = dialog?.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, "6"));
                if (yes is null) continue;
                ((InvokePattern)yes.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
                Console.WriteLine($"Accepted installed application's {title} dialog.");
                if (title == "Signed update")
                {
                    await Wait(() => File.Exists(Path.Combine(feed,"transferring")));
                    try { await Held("transferring"); } finally { File.Delete(Path.Combine(feed,"hold-overlap")); }
                    await Invoke("Home","PNG");
                    await Wait(() => Directory.GetFiles(evidence,"overlap*.png").Length == 1);
                    if (File.Exists(upgraded) || !originalHash.SequenceEqual(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(source))))
                        throw new IOException("Premature installation or source change.");
                    Console.WriteLine("Home published PNG during throttled transfer. Source SHA-256 unchanged, no replacement started.");
                }
                break;
            }
        }
        while (!old.HasExited)
        {
            old.Refresh();
            if (!old.HasExited) peakPrivate = Math.Max(peakPrivate, old.PeakPagedMemorySize64);
            await Task.Delay(100, timeout.Token);
        }
        await old.WaitForExitAsync(timeout.Token);
        Console.WriteLine($"Installed interactive updater peak private commit: {peakPrivate} bytes.");
        if (peakPrivate is <= 0 or >= (400L << 20))
            throw new InvalidDataException("Installed interactive update exceeded the private memory budget.");
        while (true)
        {
            await Task.Delay(150, timeout.Token);
            foreach (var candidate in Process.GetProcessesByName("Tabrilo"))
            {
                using (candidate)
                {
                    if (candidate.MainWindowHandle == IntPtr.Zero ||
                        !string.Equals(candidate.MainModule?.FileName, upgraded, StringComparison.OrdinalIgnoreCase)) continue;
                    if (!candidate.CloseMainWindow()) throw new IOException("Could not close the upgraded review window.");
                    await candidate.WaitForExitAsync(timeout.Token);
                    Console.WriteLine("Verified relaunched newer installed window.");
                    return;
                }
            }
        }
    }
}
