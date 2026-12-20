using System.Diagnostics;
using System.IO.Compression;
using System.Xml;
using System.Security.Cryptography;

namespace Tabrilo.Processing;

public sealed class OfficeRenderer
{
    private static readonly SemaphoreSlim Queue = new(1);
    private static string Bundled => Path.Combine(AppContext.BaseDirectory, "tools", "office", "program", "soffice.com");
    private readonly string engine;
    private readonly Pdfs pdf;

    public OfficeRenderer(Pdfs pdf) : this(Bundled, pdf) { }
    internal OfficeRenderer(string engine, Pdfs pdf) { this.engine = engine; this.pdf = pdf; }
    public static bool Available => File.Exists(Bundled);
    public static void ValidateBundle()
    {
        using var launcher = VerifiedFile(Bundled, LauncherHash);
        using var worker = VerifiedFile(Path.ChangeExtension(Bundled, ".bin"), WorkerHash);
        using var library = VerifiedFile(Path.Combine(Path.GetDirectoryName(Bundled)!, "mergedlo.dll"), LibraryHash);
    }

    // Digests from the administrative image of the pinned Windows x64 MSI.
    private const string LauncherHash = "BE068E2A4C5B1F33D8D1562E5B367938329548C13EC42AED89B916005D7B1768";
    private const string WorkerHash = "B96AA13D0BF7569A28FBA0E50350679E2D9C3632593FC04382390F0D0C41F7E4";
    private const string LibraryHash = "40A5E60882A382578E9FEDDAD0094E52FC1C6BC9F1550F97DB01F918D23C2BFE";

    private static FileStream VerifiedFile(string path, string digest)
    {
        var file = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        try
        {
            if (Convert.ToHexString(SHA256.HashData(file)) != digest)
                throw new InvalidDataException("The bundled Word & PowerPoint converter needs repair. Follow the recovery steps in the README.");
            return file;
        }
        catch { file.Dispose(); throw; }
    }

    public async Task<string> RenderAsync(string input, Func<string, Task<string>> consume, CancellationToken token)
    {
        if (!File.Exists(engine)) throw new NotSupportedException("The bundled converter is missing. Follow the recovery steps in the README.");
        await Queue.WaitAsync(token);
        try
        {
            var root = Directory.CreateTempSubdirectory("tabrilo-office-");
            try { return await RenderIn(root.FullName, input, consume, token); }
            finally { root.Delete(recursive: true); }
        }
        finally { Queue.Release(); }
    }

    private async Task<string> RenderIn(string root, string input, Func<string, Task<string>> consume, CancellationToken token)
    {
        var extension = Path.GetExtension(input).ToLowerInvariant();
        if (extension is not (".docx" or ".pptx")) throw new NotSupportedException("Choose a DOCX or PPTX document.");
        var local = Path.Combine(root, "source" + extension);
        using (var source = new FileStream(input, FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            if (source.Length > 128L << 20) throw new InvalidDataException("Office documents are limited to 128 MiB.");
            using var copy = File.Create(local);
            await source.CopyToAsync(copy, token);
        }
        await Task.Run(() => InspectPackage(local, extension, token), token);
        var profile = Directory.CreateDirectory(Path.Combine(root, "profile", "user"));
        await File.WriteAllTextAsync(Path.Combine(profile.FullName, "registrymodifications.xcu"), """
            <oor:items xmlns:oor="http://openoffice.org/2001/registry">
              <item oor:path="/org.openoffice.Office.Common/Security/Scripting">
                <prop oor:name="DisableMacrosExecution" oor:op="fuse"><value>true</value></prop>
                <prop oor:name="DisableActiveContent" oor:op="fuse"><value>true</value></prop>
                <prop oor:name="BlockUntrustedRefererLinks" oor:op="fuse"><value>true</value></prop>
              </item>
            </oor:items>
            """, token);
        using var launcher = VerifiedFile(engine, LauncherHash);
        using var worker = VerifiedFile(Path.ChangeExtension(engine, ".bin"), WorkerHash);
        var start = new ProcessStartInfo(engine) { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = root };
        start.Environment["TEMP"] = root;
        start.Environment["TMP"] = root;
        start.Environment["PYTHONDONTWRITEBYTECODE"] = "1";
        start.Environment["PYTHONPYCACHEPREFIX"] = Path.Combine(root, "pycache");
        foreach (var value in new[] { "-env:UserInstallation=" + new Uri(profile.Parent!.FullName).AbsoluteUri,
            "--headless", "--nologo", "--norestore", "--nodefault", "--convert-to",
            extension == ".docx" ? "pdf:writer_pdf_Export" : "pdf:impress_pdf_Export", "--outdir", root, local })
            start.ArgumentList.Add(value);
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
        timeout.CancelAfter(TimeSpan.FromSeconds(120));
        using var process = Process.Start(start) ?? throw new IOException("Could not start LibreOffice.");
        try { await process.WaitForExitAsync(timeout.Token); }
        catch (OperationCanceledException) when (!token.IsCancellationRequested)
        { throw new TimeoutException("LibreOffice exceeded the two-minute render limit."); }
        finally
        {
            if (!process.HasExited) { process.Kill(entireProcessTree: true); await process.WaitForExitAsync(); }
        }
        var rendered = Path.Combine(root, "source.pdf");
        if (process.ExitCode != 0 || !File.Exists(rendered)) throw new InvalidDataException("LibreOffice could not render this document.");
        await pdf.ValidateRenderedAsync(rendered, token);
        return await consume(rendered);
    }

    internal static void InspectPackage(string path, string extension, CancellationToken token)
    {
        using var archive = ZipFile.OpenRead(path);
        if (archive.Entries.Count > 6000 || archive.GetEntry(extension == ".docx" ? "word/document.xml" : "ppt/presentation.xml") is null)
            throw new InvalidDataException("Invalid or oversized Office package.");
        var markup = new OfficeMarkup();
        long bytes = 0;
        var parts = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var entry in archive.Entries)
        {
            token.ThrowIfCancellationRequested();
            if (!parts.Add(entry.FullName)) throw new InvalidDataException("The Office package has duplicate parts.");
            bytes = checked(bytes + entry.Length);
            if (bytes > 384L << 20 || entry.Length > 64L << 20)
                throw new InvalidDataException("Office package content exceeds the render limit.");
            var printerSettings = System.Text.RegularExpressions.Regex.IsMatch(entry.FullName,
                @"^(word|ppt)/printerSettings/printerSettings[0-9]+\.bin$", System.Text.RegularExpressions.RegexOptions.CultureInvariant);
            if (entry.FullName.EndsWith(".bin", StringComparison.OrdinalIgnoreCase) && !printerSettings ||
                entry.FullName.Contains("/embeddings/", StringComparison.OrdinalIgnoreCase))
                throw new NotSupportedException("Embedded programs and binary Office objects are unsupported.");
            var relationships = entry.FullName.EndsWith(".rels", StringComparison.OrdinalIgnoreCase);
            if (!relationships && !entry.FullName.EndsWith(".xml", StringComparison.OrdinalIgnoreCase)) continue;
            using var content = entry.Open();
            using var xml = XmlReader.Create(content, new XmlReaderSettings { DtdProcessing = DtdProcessing.Prohibit,
                XmlResolver = null, MaxCharactersInDocument = relationships ? 2_000_000 : 64L << 20 });
            try
            {
                markup.Inspect(xml, entry.FullName, relationships, token);
            }
            catch (XmlException) { throw new InvalidDataException("Invalid Office relationships."); }
        }
        markup.Finish();
    }
}
