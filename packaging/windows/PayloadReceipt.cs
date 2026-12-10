using System;
using System.Collections.Generic;
using System.IO;
using Microsoft.Win32;
using System.Linq;
using System.Security.Cryptography;
using System.Text.RegularExpressions;

// Compiled for the Windows inbox .NET Framework. Both installer and uninstaller
// extract their own copy of this helper into the NSIS private plugin directory.
internal static class PayloadReceipt
{
    private static string Hash(string path)
    {
        using (var sha = SHA256.Create())
        using (var file = File.OpenRead(path))
            return BitConverter.ToString(sha.ComputeHash(file)).Replace("-", "");
    }

    private static void CheckAncestors(string path)
    {
        for (var dir = new DirectoryInfo(path); dir != null; dir = dir.Parent)
            if (dir.Exists && (dir.Attributes & FileAttributes.ReparsePoint) != 0)
                throw new IOException("Linked installation directories are unsupported.");
    }

    private static string Entry(string root, string relative)
    {
        if (relative.Split('\\').Any(s => s.Length == 0 || s == "." || s == ".." ||
            s.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 || s.EndsWith(".") || s.EndsWith(" ")))
            throw new InvalidDataException("Invalid payload entry.");
        var path = Path.Combine(root, relative);
        CheckAncestors(Path.GetDirectoryName(path));
        if ((File.Exists(path) || Directory.Exists(path)) && (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
            throw new IOException("Linked payload entries are unsupported.");
        return path;
    }

    private static bool Numeric(string value)
    {
        return value != null && Regex.IsMatch(value, @"\A(0|[1-9][0-9]{0,4})(\.(0|[1-9][0-9]{0,4})){2}\z");
    }

    private static bool Verified(string directory, string digest)
    {
        return digest != null && Main(new[] { "check", directory, digest }) == 0;
    }

    // Only prune a complete receipt tree, including an independently registered uninstaller.
    // Unknown files or empty directories, links, altered bits and missing entries all preserve the tree.
    private static bool Prune(string directory, string digest, string uninstaller)
    {
        if (!Verified(directory, digest) || uninstaller == null) return false;
        var receipt = Entry(directory, "payload.receipt");
        var uninstall = Entry(directory, "Uninstall.exe");
        if (Hash(uninstall) != uninstaller) return false;
        var known = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { receipt, uninstall };
        foreach (var line in File.ReadAllLines(receipt).Skip(1))
            if (!known.Add(Entry(directory, line.Split('\t')[1]))) return false;
        var stack = new Stack<string>();
        stack.Push(directory);
        while (stack.Count != 0)
        {
            foreach (var path in Directory.EnumerateFileSystemEntries(stack.Pop()))
            {
                if (!known.Remove(path)) return false;
                var attributes = File.GetAttributes(path);
                if ((attributes & (FileAttributes.ReparsePoint | FileAttributes.ReadOnly)) != 0) return false;
                if ((attributes & FileAttributes.Directory) != 0) stack.Push(path);
                else using (File.Open(path, FileMode.Open, FileAccess.Read, FileShare.None)) { }
            }
        }
        if (known.Count != 0) return false;
        // A crash cannot affect the active or recovery paths. Interrupted retirements stay for inspection.
        var retired = Path.Combine(Path.GetDirectoryName(directory), ".retiring-" + Guid.NewGuid().ToString("N"));
        Directory.Move(directory, retired);
        if (Main(new[] { "remove", retired, digest }) != 0) throw new IOException("Incomplete retirement.");
        var finalUninstaller = Entry(retired, "Uninstall.exe");
        if (Hash(finalUninstaller) == uninstaller) File.Delete(finalUninstaller);
        Directory.Delete(retired, false);
        return true;
    }

    private static int Retain(string identity, string active, string previous)
    {
        if (!Regex.IsMatch(identity, @"\ATabrilo(?:-[a-zA-Z0-9-]+)?\z") || !Numeric(active)) return 2;
        var root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", identity, "versions");
        CheckAncestors(root);
        using (var user = RegistryKey.OpenBaseKey(RegistryHive.CurrentUser, RegistryView.Registry64))
        using (var app = user.OpenSubKey(@"Software\" + identity, true))
        using (var versions = app.OpenSubKey("Versions", true))
        using (var helpers = app.CreateSubKey("Uninstallers"))
        {
            if ((string)app.GetValue("Version") != active || !Verified(Entry(root, active), versions.GetValue(active) as string)) return 2;
            helpers.SetValue(active, Hash(Entry(Entry(root, active), "Uninstall.exe")));
            var saved = app.GetValue("Recovery") as string;
            var older = versions.GetValueNames().Where(v => Numeric(v) && new Version(v) < new Version(active))
                .OrderByDescending(v => new Version(v)).ToArray();
            string keep = null;
            foreach (var v in new[] { previous, saved }.Concat(older).Distinct())
            {
                if (!older.Contains(v) || !Verified(Entry(root, v), versions.GetValue(v) as string)) continue;
                keep = v;
                break;
            }
            if (keep == null) app.DeleteValue("Recovery", false);
            else app.SetValue("Recovery", keep);
            int held = 0, removed = 0;
            foreach (var v in older.Where(v => v != keep))
            {
                try
                {
                    if (keep == null || !Prune(Entry(root, v), versions.GetValue(v) as string, helpers.GetValue(v) as string))
                    { held++; continue; }
                    versions.DeleteValue(v);
                    helpers.DeleteValue(v);
                    removed++;
                }
                catch (IOException) { held++; }
                catch (UnauthorizedAccessException) { held++; }
            }
            app.SetValue("RetentionReport", "Removed " + removed + ", retained for inspection " + held);
        }
        return 0;
    }

    private static int Main(string[] args)
    {
        try
        {
            if (args.Length == 2 && args[0] == "guard") { CheckAncestors(Path.GetFullPath(args[1])); return 0; }
            if (args.Length == 4 && args[0] == "retain") return Retain(args[1], args[2], args[3]);
            if (args.Length < 3 || !new[] { "check", "repair", "remove" }.Contains(args[0])) return 2;
            var root = Path.GetFullPath(args[1]);
            var receipt = Entry(root, "payload.receipt");
            if (!Regex.IsMatch(args[2], "^[0-9A-F]{64}$") || Hash(receipt) != args[2]) return 2;
            var lines = File.ReadAllLines(receipt);
            if (lines.Length < 2 || (lines[0] != "core" && lines[0] != "office")) return 2;
            var directories = new List<string>();
            var missing = new List<string>();
            foreach (var line in lines.Skip(1))
            {
                var parts = line.Split('\t');
                if (parts.Length != 2) return 2;
                var path = Entry(root, parts[1]);
                if (parts[0] == "dir") { directories.Add(path); continue; }
                if (!Regex.IsMatch(parts[0], "^[0-9A-F]{64}$")) return 2;
                if (!File.Exists(path)) { missing.Add(parts[1]); continue; }
                if (Hash(path) != parts[0])
                {
                    if (args[0] == "remove") continue; // preserve user-modified files
                    return 3;
                }
                if (args[0] == "remove") File.Delete(path);
            }
            if (args[0] == "remove")
            {
                foreach (var dir in directories.OrderByDescending(p => p.Length))
                    if (Directory.Exists(dir) && !Directory.EnumerateFileSystemEntries(dir).Any()) Directory.Delete(dir);
                File.Delete(receipt);
                return 0;
            }
            if (args[0] == "check")
                return missing.Count == 0 && directories.All(Directory.Exists) ? 0 : 3;
            if (args.Length != 4) return 2;
            // Preflight all existing entries before restoring any missing ones. A retry is idempotent.
            foreach (var dir in directories) Directory.CreateDirectory(dir);
            foreach (var relative in missing)
            {
                var path = Entry(root, relative);
                var temp = Path.Combine(Path.GetDirectoryName(path), ".repair-" + Guid.NewGuid().ToString("N"));
                File.Copy(Entry(args[3], relative), temp, false);
                try { File.Move(temp, path); }
                finally { File.Delete(temp); }
            }
            return 0;
        }
        catch (Exception error) { Console.Error.WriteLine(error.Message); return 1; }
    }
}
