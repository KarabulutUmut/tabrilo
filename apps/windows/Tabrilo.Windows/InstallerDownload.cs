using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using Tabrilo.Processing;

namespace Tabrilo.Windows;

// Windows closes this file on process termination, including while consent is pending.
// No restart scan has to guess whether an old name or a different process's file is ours.
internal sealed class InstallerDownload : IDisposable, IAsyncDisposable
{
    private readonly DirectoryPin directory;
    private readonly SafeFileHandle owner;
    private readonly string registryKey;
    private FileStream? sealedFile;
    internal string Path { get; }
    internal FileStream Contents => sealedFile ?? throw new InvalidOperationException("Download has not been sealed.");

    internal InstallerDownload(string folder, string? registryKey = null)
    {
        directory = new DirectoryPin(folder);
        this.registryKey = registryKey ?? InstallerReceipt.Key;
        Path = System.IO.Path.Combine(folder, $"Tabrilo-setup-{Guid.NewGuid():N}.exe");
        // CREATE_NEW, read + DELETE, share read/write but never rename/delete.
        // The separate writer can close before Windows creates an executable image section.
        owner = CreateFileW(Path, 0x80010000, 3, IntPtr.Zero, 1, 0x04000000, IntPtr.Zero);
        if (owner.IsInvalid)
        {
            var error = new Win32Exception(Marshal.GetLastWin32Error());
            Dispose();
            throw new IOException("Could not create an owned temporary installer.", error);
        }
        // Remove the name when this owner closes even if a scanner is still reading.
        // The scanner retains its existing handle. NSIS launch explicitly clears this state.
        try { InstallerReceipt.Mark(owner, 11); } // DELETE | POSIX_SEMANTICS | ON_CLOSE
        catch { Dispose(); throw; }
    }

    internal FileStream OpenWriter() => new(Path, FileMode.Open, FileAccess.Write, FileShare.Read | FileShare.Delete,
        65536, FileOptions.Asynchronous);

    // Excludes further writers until the installer has exited. The owner pins the name throughout.
    internal void Seal() => sealedFile = new(Path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);

    private bool recorded;
    internal void PrepareLaunch(UpdateCandidate candidate)
    {
        var id = InstallerReceipt.Identify(owner);
        new InstallerReceipt(System.IO.Path.GetDirectoryName(Path)!, id, candidate.Length, candidate.Sha256)
            .Save(System.IO.Path.GetFileName(Path), registryKey);
        recorded = true;
        InstallerReceipt.Mark(owner, 8); // clear on-close before relinquishing DELETE access
        owner.Dispose();
        var pin = new FileStream(Path, FileMode.Open, FileAccess.Read, FileShare.Read);
        var previous = sealedFile;
        sealedFile = pin;
        previous?.Dispose();
        if (InstallerReceipt.Identify(pin.SafeFileHandle) != id) throw new IOException("Installer was replaced.");
    }

    public void Dispose()
    {
        sealedFile?.Dispose();
        owner.Dispose();
        if (recorded) InstallerReceipt.Recover(System.IO.Path.GetDirectoryName(Path)!, registryKey);
        directory.Dispose();
    }
    public System.Threading.Tasks.ValueTask DisposeAsync() => recorded
        ? new(System.Threading.Tasks.Task.Run(Dispose))
        : DisposeImmediate();
    private System.Threading.Tasks.ValueTask DisposeImmediate() { Dispose(); return default; }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    internal static extern SafeFileHandle CreateFileW(string path, uint access, uint share, IntPtr security,
        uint disposition, uint flags, IntPtr template);
}
