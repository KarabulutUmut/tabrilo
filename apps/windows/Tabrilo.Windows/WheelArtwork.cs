using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Windows;
using System.Windows.Media;

namespace Tabrilo.Windows;

internal static class WheelArtwork
{
    private sealed record Artwork(Dictionary<string,string> Commands, Dictionary<string,string> Labels,
        Dictionary<string,double[][][]> Paths);
    private static readonly Artwork Art;
    private static readonly Dictionary<string,Geometry> Shapes;
    static WheelArtwork()
    {
        using var stream = typeof(WheelArtwork).Assembly.GetManifestResourceStream("Tabrilo.WheelIcons.json")!;
        Art = JsonSerializer.Deserialize<Artwork>(stream, JsonSerializerOptions.Web)!;
        Shapes = Art.Paths.ToDictionary(pair => pair.Key, pair => Draw(pair.Value));
    }

    private static Geometry Draw(double[][][] lines)
    {
        var shape = new StreamGeometry();
        using (var context = shape.Open())
            foreach (var line in lines)
            {
                context.BeginFigure(new Point(line[0][0], line[0][1]), false, false);
                foreach (var p in line.Skip(1)) context.LineTo(new Point(p[0], p[1]), true, true);
            }
        shape.Freeze();
        return shape;
    }

    internal static Geometry Icon(string id) => Shapes[Art.Commands[id]];
    internal static string Label(string id, string name) => Art.Labels.GetValueOrDefault(id, name);
}
