using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Text.Json;
using System.Windows.Automation;

internal static class InterruptedUpdateUi
{
    // Called only for a newly installed, receipt-checked isolated identity and its synthetic profile.
    public static async Task Run(string original, string settings, string feed, bool baseline = false)
    {
        if (!Path.GetFileName(settings).StartsWith("Tabrilo-Isolated-", StringComparison.Ordinal) ||
            !File.Exists(Path.Combine(feed,"setup.exe"))) throw new IOException("Fresh isolated fixture required.");
        string cache = Directory.CreateDirectory(Path.Combine(settings,"Updates")).FullName;
        string evidence = Directory.GetParent(feed)!.FullName;
        var markers = new[] { "owner-sentinel.txt", $"Tabrilo-setup-{Guid.NewGuid():N}.exe" };
        foreach (var name in markers)
            using (var f = new FileStream(Path.Combine(cache,name),FileMode.CreateNew,FileAccess.Write)) f.Write("keep"u8);
        var rows = new List<object>();
        var source = Path.Combine(evidence,"interruption.heic");
        File.Copy(Path.GetFullPath("tests/fixtures/color.heic"),source);
        var sourceHash = SHA256.HashData(File.ReadAllBytes(source));
        var setupBytes = new FileInfo(Path.Combine(feed,"setup.exe")).Length;
        var prior = Directory.GetFiles(cache).Select(Path.GetFullPath).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var marker = Path.Combine(feed,"transferring");
        File.WriteAllText(Path.Combine(feed,"exercise-overlap"),"");
        File.WriteAllText(Path.Combine(feed,"interruption-matrix"),"");
        var hold = Path.Combine(feed,"hold-transfer");
        var tests = baseline ? new[] { "quit-partial","kill-partial","quit-verified","kill-verified" } :
            new[] { "quit-partial","kill-partial","cancel-partial","quit-verified","kill-verified","editor","decline","kill-partial" };
        foreach (var test in tests)
        {
            File.WriteAllText(hold,"");
            File.Delete(marker);
            File.Delete(Path.Combine(feed,"verified-download"));
            var info = new ProcessStartInfo(original) { UseShellExecute=false };
            info.ArgumentList.Add("--isolated-feed"); info.ArgumentList.Add(feed); info.ArgumentList.Add(source);
            using var app = Process.Start(info) ?? throw new IOException("Could not launch isolated updater.");
            AutomationElement Home() { app.Refresh(); return AutomationElement.FromHandle(app.MainWindowHandle); }
            static Condition Name(string text) => new PropertyCondition(AutomationElement.NameProperty,text);
            AutomationElement? Dialog(string title) => AutomationElement.RootElement.FindFirst(TreeScope.Children,
                new AndCondition(new PropertyCondition(AutomationElement.ProcessIdProperty,app.Id),Name(title))) ??
                Home().FindFirst(TreeScope.Descendants,Name(title));
            using var time = new CancellationTokenSource(TimeSpan.FromMinutes(6));
            async Task Wait(Func<bool> ready)
            {
                while (!app.HasExited)
                {
                    try { if (ready()) return; } catch (ElementNotAvailableException) { }
                    await Task.Delay(80,time.Token);
                }
                throw new IOException("Isolated window exited during " + test);
            }
            async Task Press(Func<AutomationElement?> window, Condition which)
            {
                AutomationElement? button=null;
                await Wait(() => (button=window()?.FindFirst(TreeScope.Descendants,which))?.Current.IsEnabled == true);
                ((InvokePattern)button!.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
            }
            string[] Transfers() => Directory.GetFiles(cache).Where(p=>!prior.Contains(p)).ToArray();
            long Size(string path)
            {
                using var f=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.ReadWrite|FileShare.Delete);
                return f.Length;
            }
            try
            {
                await Wait(() => {app.Refresh();return app.MainWindowHandle!=IntPtr.Zero;});
                await Press(()=>Dialog("Signed update"),new PropertyCondition(AutomationElement.AutomationIdProperty,"6"));
                await Wait(()=>File.Exists(marker));
                await Press(Home,Name("Settings"));
                long peak=0;
                await Wait(() => {
                    var path=Transfers().SingleOrDefault();
                    if(path == null) return false;
                    // The old writer used FileShare.None. Its bytes become measurable after process exit.
                    try {peak=Size(path);} catch(IOException) when(baseline) { return true; }
                    return peak>0 && peak<setupBytes;
                });
                if(test.Contains("verified"))
                {
                    // With Home minimized the normal idle gate postpones the install question.
                    ((WindowPattern)Home().GetCurrentPattern(WindowPattern.Pattern)).SetWindowVisualState(WindowVisualState.Minimized);
                    File.Delete(hold);
                    await Wait(()=>Home().FindFirst(TreeScope.Descendants,Name("Verified download. Waiting for Home to be idle.")) != null);
                    peak=setupBytes;
                    if(Dialog("Install update")!=null) throw new IOException("Offered replacement while Home was minimized.");
                }
                if(test=="editor")
                {
                    await Press(Home,Name("Home"));
                    await Press(Home,Name("Edit image"));
                    const string editor="Edit image – Tabrilo";
                    await Wait(()=>Dialog(editor)?.FindFirst(TreeScope.Descendants,Name("Flip horizontally"))!=null);
                    var edit=Dialog(editor)!.FindFirst(TreeScope.Descendants,Name("Flip horizontally"));
                    ((TogglePattern)edit.GetCurrentPattern(TogglePattern.Pattern)).Toggle();
                    File.Delete(hold);
                    await Wait(()=>File.Exists(Path.Combine(feed,"verified-download")));
                    if(Dialog("Install update")!=null || ((TogglePattern)edit.GetCurrentPattern(TogglePattern.Pattern)).Current.ToggleState!=ToggleState.On)
                        throw new IOException("Replacement interrupted an unsaved editor.");
                    await Press(()=>Dialog(editor),Name("Cancel"));
                    await Press(()=>Dialog("Install update"),new PropertyCondition(AutomationElement.AutomationIdProperty,"7"));
                    await Press(Home,Name("Settings"));
                    peak=setupBytes;
                }
                if(test.StartsWith("kill")) {app.Kill(); await app.WaitForExitAsync(time.Token);}
                else
                {
                    if(test=="decline")
                    {
                        File.Delete(hold);
                        await Press(()=>Dialog("Install update"),new PropertyCondition(AutomationElement.AutomationIdProperty,"7"));
                        peak=setupBytes;
                    }
                    if(test=="cancel-partial")
                    {
                        await Press(Home,Name("Cancel update check or download"));
                        await Wait(()=>Home().FindFirst(TreeScope.Descendants,Name("Update cancelled.")) != null);
                    }
                    await Press(Home,Name("Quit Tabrilo")); await app.WaitForExitAsync(time.Token);
                }
                var leftovers=Transfers();
                var immediate=leftovers.Length;
                // Observe actual OS process teardown separately from the result on relaunch.
                // No file is deleted by the harness. A persistent name still fails the check.
                var settle=Stopwatch.StartNew();
                while(!baseline && leftovers.Length>0 && settle.Elapsed<TimeSpan.FromSeconds(5))
                { await Task.Delay(100); leftovers=Transfers(); }
                long after=leftovers.Sum(p=>new FileInfo(p).Length);
                rows.Add(new {test,observedTransferBytes=peak,immediateFilesAfterExit=immediate,settleMs=settle.ElapsedMilliseconds,
                    newCacheBytesAfterExit=after,filesAfterExit=leftovers.Length,
                    wholeCacheBytes=Directory.GetFiles(cache).Sum(p=>new FileInfo(p).Length),sourceSHA256=Convert.ToHexString(sourceHash)});
                File.WriteAllText(Path.Combine(evidence,"interruptions.json"),JsonSerializer.Serialize(rows));
                Console.WriteLine($"{test}: observed transfer {peak}, retained {after} bytes.");
                if(!baseline && leftovers.Length!=0) throw new IOException("Abandoned update download.");
                foreach(var path in leftovers) prior.Add(path);
                if(markers.Any(n=>File.ReadAllText(Path.Combine(cache,n))!="keep") ||
                   !SHA256.HashData(File.ReadAllBytes(source)).SequenceEqual(sourceHash)) throw new IOException("Fixture changed.");
            }
            finally { if(!app.HasExited){app.Kill();await app.WaitForExitAsync();} }
        }
        foreach(var name in markers) File.Delete(Path.Combine(cache,name));
        foreach(var name in new[]{"interruption-matrix","exercise-overlap","checking","hold-transfer","transferring","verified-download"})
            File.Delete(Path.Combine(feed,name));
    }
}
