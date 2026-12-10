using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using System.Reflection;
using Drawing = System.Drawing;

// Native rendering fixture. This measures a keyboard wheel over controlled content.
// No synthetic OLE event or input injection is used, and this cannot approve a held drag.
public sealed class GlassScene(string folder) : Application
{
    [DllImport("dwmapi.dll")] private static extern int DwmFlush();
    [DllImport("user32.dll")] private static extern bool GetWindowRect(nint h, out Bounds r);
    [StructLayout(LayoutKind.Sequential)] private struct Bounds { public int Left, Top, Right, Bottom; }
    public static int RunTest(string folder) => new GlassScene(folder) { ShutdownMode = ShutdownMode.OnExplicitShutdown }.Run();

    protected override async void OnStartup(StartupEventArgs args)
    {
        try
        {
            Directory.CreateDirectory(folder);
            var results = new List<object>();
            // Resolve against the supplied package so a newer harness can measure an older release.
            var assembly = Assembly.LoadFrom(Path.Combine(AppContext.BaseDirectory, "Tabrilo.dll"));
            var core = Assembly.LoadFrom(Path.Combine(AppContext.BaseDirectory, "Tabrilo.Core.dll"));
            var wheelType = assembly.GetType("Tabrilo.Windows.Wheel", true)!;
            var applyTheme = assembly.GetType("Tabrilo.Windows.Theme", true)!.GetMethod("Apply")!;
            var preferences = core.GetType("Tabrilo.Core.Preferences", true)!;
            var mode = Enum.Parse(core.GetType("Tabrilo.Core.WheelMode", true)!, "Convert");
            var screen = System.Windows.Forms.Screen.PrimaryScreen!.WorkingArea;
            var center = new Drawing.Point(screen.Left + screen.Width / 2, screen.Top + screen.Height / 2);
            foreach (var scene in new[] { "light", "dark", "color", "wallpaper", "dark-wall-light-app", "white-wall-dark-app" })
            {
                applyTheme.Invoke(null, [scene is "dark" or "white-wall-dark-app" ? "Dark" : "Light", 1.0]);
                var pane = new Canvas { Width = 480, Height = 480, Background = scene == "dark" ? Brushes.DimGray : Brushes.WhiteSmoke };
                var bg = new Window { Content = pane, SizeToContent = SizeToContent.WidthAndHeight,
                    ResizeMode = ResizeMode.NoResize, WindowStyle = WindowStyle.None, ShowInTaskbar = false, Topmost = true };
                for (int col = 0; col < 12; col++)
                    for (int row = 0; row < 30; row++)
                    {
                        var color = scene switch {
                            "color" => col < 6 ? Color.FromRgb(54, 138, 187) : Color.FromRgb(224, 149, 62),
                            "dark" => col < 6 ? Color.FromRgb(42, 52, 70) : Color.FromRgb(94, 105, 121),
                            _ => col < 6 ? Color.FromRgb(192, 208, 220) : Color.FromRgb(245, 239, 213) };
                        var stripe = new System.Windows.Shapes.Rectangle { Width = 40, Height = 16, Fill = new SolidColorBrush(color) };
                        Canvas.SetLeft(stripe, col * 40); Canvas.SetTop(stripe, row * 16); pane.Children.Add(stripe);
                        var line = new System.Windows.Shapes.Rectangle { Width = 30, Height = 2,
                            Fill = scene == "dark" ? Brushes.LightSlateGray : Brushes.SlateGray };
                        Canvas.SetLeft(line, col * 40 + 4); Canvas.SetTop(line, row * 16 + 6); pane.Children.Add(line);
                    }
                if (scene == "wallpaper")
                {
                    var path = Environment.GetEnvironmentVariable("TABRILO_TEST_PHOTO");
                    if (string.IsNullOrEmpty(path)) continue;
                    pane.Children.Clear();
                    var photo = new System.Windows.Media.Imaging.BitmapImage(new Uri(Path.GetFullPath(path)));
                    pane.Background = new ImageBrush(photo) { Stretch = Stretch.UniformToFill };
                }
                if (scene is "dark-wall-light-app" or "white-wall-dark-app")
                {
                    pane.Children.Clear();
                    pane.Background = scene == "dark-wall-light-app" ? new SolidColorBrush(Color.FromRgb(25, 30, 43)) : Brushes.White;
                }
                bg.Show();
                var start = bg.PointFromScreen(new Point(center.X, center.Y));
                bg.Left += start.X - 240; bg.Top += start.Y - 240;
                await Task.Delay(180);
                var wheel = (Window)Activator.CreateInstance(wheelType, [new[] { Path.GetFullPath("tests/fixtures/color.heic") },
                    Activator.CreateInstance(preferences), mode, (Action<string,string[]>)((_,_)=>{}), false])!;
                wheelType.GetMethod("PositionAt")!.Invoke(wheel,[center.X,center.Y]);
                var hwnd = new WindowInteropHelper(wheel).EnsureHandle();
                if (!GetWindowRect(hwnd, out var rect)) throw new IOException("Missing wheel bounds");
                using var background = Capture(rect);
                var clock = Stopwatch.StartNew(); wheel.Show();
                await Dispatcher.Yield(DispatcherPriority.Render);
                using var first = Capture(rect); var firstMs = clock.Elapsed.TotalMilliseconds;
                await Task.Delay(500);
                using var glass = Capture(rect);
                var points = new[] {new Drawing.Point(4,4), new Drawing.Point(glass.Width-5,4),
                    new Drawing.Point(4,glass.Height-5),new Drawing.Point(glass.Width-5,glass.Height-5)};
                if (points.Any(p => Difference(background.GetPixel(p.X,p.Y),glass.GetPixel(p.X,p.Y)) > 12))
                    throw new IOException("The composed corners changed during the fixture.");
                foreach (var (name, bitmap) in new[] { ("background",background), ("first",first), ("settled",glass) })
                    bitmap.Save(Path.Combine(folder, scene + "-" + name + ".png"), Drawing.Imaging.ImageFormat.Png);
                results.Add(new { scene, firstMs, decision = wheelType.GetProperty("LastMaterial", BindingFlags.Static | BindingFlags.NonPublic)?.GetValue(null), attachment = AutomationProperties.GetHelpText(wheel), width=glass.Width });
                wheel.Close(); bg.Close();
            }
            var binary=assembly.Location;
            File.WriteAllText(Path.Combine(folder,"scenes.json"), JsonSerializer.Serialize(new { keyboard=true,
                dllSHA256=Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(binary))), results }));
            Shutdown(0);
        }
        catch (Exception e) { Console.Error.WriteLine(e); Shutdown(1); }
    }

    private static Drawing.Bitmap Capture(Bounds r)
    {
        DwmFlush();
        var bitmap = new Drawing.Bitmap(r.Right-r.Left, r.Bottom-r.Top);
        using var graphics = Drawing.Graphics.FromImage(bitmap);
        graphics.CopyFromScreen(r.Left,r.Top,0,0,bitmap.Size);
        return bitmap;
    }

    private static int Difference(Drawing.Color a, Drawing.Color b) =>
        Math.Abs(a.R-b.R)+Math.Abs(a.G-b.G)+Math.Abs(a.B-b.B);
}
