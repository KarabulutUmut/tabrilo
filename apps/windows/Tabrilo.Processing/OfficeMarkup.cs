using System.Text;
using System.Xml;

namespace Tabrilo.Processing;

// Only passive web hyperlinks may refer outside the document. Resolve IDs in the
// owning part so a relationship declared as a hyperlink cannot supply image data.
internal sealed class OfficeMarkup
{
    private readonly Dictionary<string, HashSet<string>> links = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, HashSet<string>> resources = new(StringComparer.OrdinalIgnoreCase);
    private const string Relations = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
    private const string Strict = "http://purl.oclc.org/ooxml/officeDocument/relationships";
    private const string Word = "http://schemas.openxmlformats.org/wordprocessingml/2006/main";
    private const string Drawing = "http://schemas.openxmlformats.org/drawingml/2006/main";
    private const string StrictWord = "http://purl.oclc.org/ooxml/wordprocessingml/main";
    private const string StrictDrawing = "http://purl.oclc.org/ooxml/drawingml/main";
    private static readonly HashSet<string> LocalFields = new(StringComparer.OrdinalIgnoreCase) {
        "PAGE","NUMPAGES","SECTION","SECTIONPAGES","DATE","TIME","CREATEDATE","SAVEDATE","PRINTDATE","TITLE",
        "AUTHOR","SUBJECT","KEYWORDS","COMMENTS","LASTSAVEDBY","REVNUM","NUMCHARS","NUMWORDS","FILENAME",
        "FILESIZE","DOCPROPERTY","REF","PAGEREF","NOTEREF","STYLEREF","SEQ","TOC","TC","INDEX","XE",
        "TOA","TA","IF","QUOTE","SYMBOL","LISTNUM","AUTONUM","MERGEFIELD","="
    };

    private static NotSupportedException Unsupported() => new("This document contains linked or active content. Use a static copy.");
    private static bool WebLink(string target) => !target.Any(c => char.IsWhiteSpace(c) || char.IsControl(c) || c is '\\' or '"') &&
        Uri.TryCreate(target, UriKind.Absolute, out var url) && url.Scheme is "http" or "https" && url.Host.Length != 0 && url.UserInfo.Length == 0;

    private static void Remember(Dictionary<string, HashSet<string>> map, string part, string id)
    {
        if (!map.TryGetValue(part, out var ids)) map.Add(part, ids = []);
        if (ids.Count >= 100000) throw Unsupported();
        ids.Add(id);
    }

    private static void CheckField(string? code)
    {
        if (string.IsNullOrWhiteSpace(code) || code.Length > 16384) throw Unsupported();
        var parts = code.Trim().Split((char[]?)null, 2, StringSplitOptions.RemoveEmptyEntries);
        if (LocalFields.Contains(parts[0])) return;
        if (!parts[0].Equals("HYPERLINK", StringComparison.OrdinalIgnoreCase) || parts.Length != 2) throw Unsupported();
        var address = parts[1].Trim();
        if (address.StartsWith('"') && address.EndsWith('"') && address.Length >= 2) address = address[1..^1];
        if (!WebLink(address)) throw Unsupported();
    }

    internal void Inspect(XmlReader xml, string part, bool relationships, CancellationToken token)
    {
        var fields = new Stack<StringBuilder?>();
        var inCode = false;
        while (xml.Read())
        {
            token.ThrowIfCancellationRequested();
            if (inCode && xml.NodeType is XmlNodeType.Text or XmlNodeType.CDATA or XmlNodeType.Whitespace or XmlNodeType.SignificantWhitespace)
            {
                if (!fields.TryPeek(out var field) || field == null || xml.Value.Length > 16384 - field.Length) throw Unsupported();
                field.Append(xml.Value);
            }
            if (xml.NodeType == XmlNodeType.EndElement && xml.LocalName is "instrText" or "delInstrText") inCode = false;
            if (xml.NodeType != XmlNodeType.Element) continue;
            var name = xml.LocalName;
            var ns = xml.NamespaceURI;
            if (name is "altChunk" or "oleObject" or "OLEObject" or "control" or "ddeLink" or "attachedTemplate" or "subDoc" or "objectEmbed" or "objectLink")
                throw Unsupported();
            if (relationships && name == "Relationship")
            {
                var target = xml.GetAttribute("Target") ?? throw Unsupported();
                if (string.Equals(xml.GetAttribute("TargetMode"), "External", StringComparison.OrdinalIgnoreCase))
                {
                    if (xml.GetAttribute("Type") is not (Relations + "/hyperlink" or Strict + "/hyperlink") || !WebLink(target)) throw Unsupported();
                    var owner = part.Replace("/_rels/", "/", StringComparison.OrdinalIgnoreCase)[..^5];
                    Remember(links, owner, xml.GetAttribute("Id") ?? throw Unsupported());
                }
                else if (target.StartsWith("//", StringComparison.Ordinal) || target.Contains('\\') ||
                    Uri.TryCreate(target, UriKind.Absolute, out _) && !target.StartsWith('/')) throw Unsupported();
                continue;
            }
            if (ns is Word or StrictWord)
            {
                if (name == "fldSimple") CheckField(xml.GetAttribute("instr", ns));
                if (name == "fldChar")
                {
                    switch (xml.GetAttribute("fldCharType", ns))
                    {
                        case "begin" when fields.Count < 32: fields.Push(new()); break;
                        case "separate" when fields.TryPop(out var code) && code != null:
                            CheckField(code.ToString()); fields.Push(null); break;
                        case "end" when fields.TryPop(out var code):
                            if (code != null) CheckField(code.ToString()); break;
                        default: throw Unsupported();
                    }
                }
                if (name is "instrText" or "delInstrText")
                {
                    if (!fields.TryPeek(out var field) || field == null) throw Unsupported();
                    inCode = !xml.IsEmptyElement;
                }
            }
            var passive = ns is Word or StrictWord && name == "hyperlink" ||
                ns is Drawing or StrictDrawing && name is "hlinkClick" or "hlinkMouseOver";
            while (xml.MoveToNextAttribute())
            {
                if (xml.Value.Contains("macroEnabled", StringComparison.OrdinalIgnoreCase)) throw Unsupported();
                if (xml.NamespaceURI is Relations or Strict && !(passive && xml.LocalName == "id"))
                    Remember(resources, part, xml.Value);
            }
            xml.MoveToElement();
        }
        if (fields.Count != 0) throw Unsupported();
    }

    internal void Finish()
    {
        foreach (var (part, ids) in links)
            if (resources.TryGetValue(part, out var used) && used.Overlaps(ids)) throw Unsupported();
    }
}
