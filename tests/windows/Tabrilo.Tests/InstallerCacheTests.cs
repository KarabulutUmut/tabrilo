using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using Microsoft.Win32;
using Tabrilo.Windows;

internal static class InstallerCacheTests
{
    private static readonly byte[] Bytes = "signed fixture bytes"u8.ToArray();
    public static void Hold(string dir,string key,bool consent)
    {
        if (!Regex.IsMatch(key, @"\ASoftware\\Tabrilo-Cache-Test-[a-f0-9]{32}\z")) throw new IOException("Not a test identity.");
        using var f = new InstallerDownload(dir,key);
        using (var stream=f.OpenWriter()) stream.Write(Bytes);
        f.Seal();
        var c=new UpdateCandidate(new Version(1,0,1),new Version(10,0),new Uri("https://example.invalid/test.exe"),
            Bytes.Length,"","core",Convert.ToHexString(SHA256.HashData(Bytes)));
        if(consent) f.PrepareLaunch(c);
        Console.WriteLine(f.Path);
        Console.Out.Flush();
        Console.ReadLine();
    }

    public static async Task Run(string root)
    {
        var dir=Directory.CreateDirectory(Path.Combine(root,"cache")).FullName;
        var key=@"Software\Tabrilo-Cache-Test-"+Guid.NewGuid().ToString("N");
        var sentinel=Path.Combine(dir,$"Tabrilo-setup-{Guid.NewGuid():N}.exe");
        File.WriteAllBytes(sentinel,Bytes);
        foreach (var scenario in new[]{"reader","normal","crash","replacement","altered","hard-link"})
        {
            var psi=new ProcessStartInfo(Environment.ProcessPath!) {UseShellExecute=false,CreateNoWindow=true,
                RedirectStandardOutput=true,RedirectStandardInput=true};
            foreach(var arg in new[]{"--cache-holder",dir,key,scenario=="reader"?"transfer":"consent"}) psi.ArgumentList.Add(arg);
            using var child=Process.Start(psi)!;
            try
            {
                var file=await child.StandardOutput.ReadLineAsync().WaitAsync(TimeSpan.FromSeconds(20));
                if(file==null || Path.GetDirectoryName(file)!=dir || InstallerReceipt.Recover(dir,key)!=(scenario=="reader"?0:1) ||
                    !File.Exists(file)) throw new IOException("Lost a live installer.");
                using var scanner=scenario=="reader" ? new FileStream(file,FileMode.Open,FileAccess.Read,FileShare.ReadWrite|FileShare.Delete) : null;
                if(scenario=="normal") child.StandardInput.Close();
                else child.Kill();
                await child.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(20));
                if(scanner!=null)
                {
                    var teardown=Stopwatch.StartNew();
                    while(File.Exists(file) && teardown.Elapsed<TimeSpan.FromSeconds(5)) await Task.Delay(50);
                }
                if(scanner!=null && scanner.ReadByte()!=Bytes[0]) throw new IOException("Lost a live reader's data.");
                if(scenario=="replacement"){await AfterClose(()=>File.Move(file,file+".original")); File.WriteAllBytes(file,Bytes);}
                if(scenario=="altered") await AfterClose(()=>File.WriteAllBytes(file,"other"u8.ToArray()));
                if(scenario=="hard-link") await AfterClose(()=>
                {
                    if(!CreateHardLinkW(file+".linked",file,IntPtr.Zero))
                        throw new IOException("Unable to create the test hard link.",System.Runtime.InteropServices.Marshal.GetHRForLastWin32Error());
                });
                var held=InstallerReceipt.Recover(dir,key,Console.WriteLine);
                var preserve=scenario is "replacement" or "altered" or "hard-link";
                if((held!=0)!=preserve || File.Exists(file)!=preserve || !Bytes.SequenceEqual(File.ReadAllBytes(sentinel)))
                    throw new IOException($"Installer ownership mismatch: {scenario}, held {held}, file present {File.Exists(file)}.");
                using var receipts=Registry.CurrentUser.OpenSubKey(key,true);
                if(preserve) receipts!.DeleteValue(Path.GetFileName(file));
            }
            finally { if(!child.HasExited){child.Kill();await child.WaitForExitAsync();} }
        }
        Registry.CurrentUser.DeleteSubKey(key);
    }

    private static async Task AfterClose(Action action)
    {
        for(int i=0;;i++)
        {
            try { action(); return; }
            catch(IOException e) when ((e.HResult & 0xffff)==32 && i<20) { await Task.Delay(150); }
        }
    }

    [System.Runtime.InteropServices.DllImport("kernel32.dll",CharSet=System.Runtime.InteropServices.CharSet.Unicode,
        ExactSpelling=true,SetLastError=true)]
    private static extern bool CreateHardLinkW(string link,string target,IntPtr security);
}
