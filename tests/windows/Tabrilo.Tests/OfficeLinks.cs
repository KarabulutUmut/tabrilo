using System.IO;
using Tabrilo.Processing;

internal static class OfficeLinks
{
    internal static Task CheckPackages(string repository)
    {
        foreach (var name in new[] { "hyperlink.docx", "hyperlink.pptx", "office-strict-web.docx", "office-word-fields.docx" })
        {
            var path = Path.Combine(repository, "tests", "fixtures", name);
            OfficeRenderer.InspectPackage(path, Path.GetExtension(path), default);
        }
        foreach (var name in new[] { "linked-image", "linked-template", "embedded-control", "file-link", "custom-link", "mismatched-use" })
        {
            var path = Path.Combine(repository, "tests", "fixtures", "office-" + name + ".docx");
            var original = File.ReadAllBytes(path);
            try { OfficeRenderer.InspectPackage(path, ".docx", default); }
            catch (NotSupportedException) when (original.AsSpan().SequenceEqual(File.ReadAllBytes(path))) { continue; }
            throw new InvalidDataException("Accepted unsupported Office fixture " + name);
        }
        return Task.CompletedTask;
    }

    internal static void CheckExport(string path, string extension)
    {
        using var pdf = PdfSharp.Pdf.IO.PdfReader.Open(path);
        if (pdf.PageCount != 2) throw new InvalidDataException("The Office export lost its second page.");
        var annotations = pdf.Pages[1].Annotations;
        var expected = (extension == "docx" ? "http" : "https") + "://example.invalid/tabrilo/" + extension;
        if (!Enumerable.Range(0, annotations.Count).Any(i =>
            annotations[i].Elements.GetDictionary("/A")?.Elements.GetString("/URI") == expected))
            throw new InvalidDataException("The Office export lost its passive page-two hyperlink.");
    }
}
