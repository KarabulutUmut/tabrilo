using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Win32;
using Microsoft.Win32.SafeHandles;
using Tabrilo.Processing;

namespace Tabrilo.Windows;

// NSIS reopens its image without delete sharing. A registry receipt bridges just
// the post-consent lifetime, when we know both the NTFS identity and signed digest.
internal sealed record InstallerReceipt(string Folder, string Identity, long Length, string Sha256)
{
    internal static string Key => @"Software\" + Desktop.InstallIdentity + @"\PendingInstallers";
    internal static string Identify(SafeFileHandle h)
    {
        if (!GetFileInformationByHandle(h, out var i) || i.Links != 1 ||
            (i.Attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
            throw new IOException("Cannot establish a single regular installer file.");
        return $"{i.Volume:X8}{i.IndexHigh:X8}{i.IndexLow:X8}{i.CreatedHigh:X8}{i.CreatedLow:X8}";
    }

    internal void Save(string leaf, string registryKey)
    {
        using var key = Registry.CurrentUser.CreateSubKey(registryKey);
        key.SetValue(leaf, JsonSerializer.Serialize(this));
        key.Flush();
    }

    internal static int Recover(string folder, string? registryKey = null, Action<string>? diagnostic = null)
    {
        using var key = Registry.CurrentUser.OpenSubKey(registryKey ?? Key, true);
        if (key == null) return 0;
        int retained = 0;
        foreach (var leaf in key.GetValueNames())
        {
            try
            {
                if (!Regex.IsMatch(leaf, @"\ATabrilo-setup-[a-f0-9]{32}\.exe\z") ||
                    key.GetValue(leaf) is not string value || value.Length > 8192) { retained++; continue; }
                var r = JsonSerializer.Deserialize<InstallerReceipt>(value);
                if (r?.Folder != folder) continue;
                using var pin = new DirectoryPin(folder);
                using var handle = OpenExclusive(Path.Combine(folder, leaf));
                if (handle.IsInvalid)
                {
                    if (Marshal.GetLastWin32Error() == 2) key.DeleteValue(leaf, false);
                    else { diagnostic?.Invoke($"Installer is unavailable ({Marshal.GetLastWin32Error()})."); retained++; }
                    continue;
                }
                using var stream = new FileStream(handle, FileAccess.Read);
                if (Identify(handle) != r.Identity || stream.Length != r.Length ||
                    !Convert.ToHexString(SHA256.HashData(stream)).Equals(r.Sha256, StringComparison.OrdinalIgnoreCase))
                { diagnostic?.Invoke("Installer identity, length or bytes changed."); retained++; continue; }
                uint remove = 1; // FileDispositionInfo on this exact, exclusively held file
                if (!SetFileInformationByHandle(handle, 4, ref remove, 4))
                { diagnostic?.Invoke($"Windows refused deletion ({Marshal.GetLastWin32Error()})."); retained++; continue; }
                stream.Dispose();
                key.DeleteValue(leaf, false);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException)
            { diagnostic?.Invoke($"Receipt inspection failed ({e.GetType().Name}, {e.HResult:X8})."); retained++; }
        }
        return retained;
    }

    internal static void Mark(SafeFileHandle h, uint flags)
    {
        if (!SetFileInformationByHandle(h, 21, ref flags, 4))
            throw new IOException("The filesystem refused the temporary installer disposition.",
                new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error()));
    }

    private static SafeFileHandle OpenExclusive(string path)
    {
        // Process teardown and a scanner can briefly hold the file after the owner has exited.
        // A persistent sharing violation retains the receipt for a later startup.
        for (int attempt = 0;; attempt++)
        {
            var h = InstallerDownload.CreateFileW(path, 0x80010000, 0, IntPtr.Zero, 3, 0x00200000, IntPtr.Zero);
            if (!h.IsInvalid || Marshal.GetLastWin32Error() != 32 || attempt == 5) return h;
            h.Dispose();
            System.Threading.Thread.Sleep(60 << attempt);
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Info
    {
        public FileAttributes Attributes;
        public uint CreatedLow, CreatedHigh, AccessLow, AccessHigh, WriteLow, WriteHigh, Volume,
            SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
    }
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle handle, out Info info);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetFileInformationByHandle(SafeFileHandle handle, int type, ref uint flags, uint size);
}
