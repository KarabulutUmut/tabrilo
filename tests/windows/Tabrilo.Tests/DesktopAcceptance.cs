using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Tabrilo.Core;
using Tabrilo.Processing;
using Tabrilo.Windows;

public sealed class DesktopAcceptance(string picture, string document, string evidence) : Application
{
    private static IEnumerable<SolidColorBrush> CaptionInks(DependencyObject node)
    {
        if (node is TextBlock { Foreground: SolidColorBrush text }) yield return text;
        if (node is System.Windows.Shapes.Path { Stroke: SolidColorBrush icon }) yield return icon;
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(node); i++)
            foreach (var child in CaptionInks(VisualTreeHelper.GetChild(node, i))) yield return child;
    }

    private static double Contrast(Color ink, SolidColorBrush backing, Color scene)
    {
        static double Linear(double channel) => channel <= .04045 ? channel / 12.92 : Math.Pow((channel + .055) / 1.055, 2.4);
        static double Lum(double r, double g, double b) => .2126 * Linear(r / 255) + .7152 * Linear(g / 255) + .0722 * Linear(b / 255);
        var a = backing.Opacity * backing.Color.A / 255;
        double Blend(byte fore, byte back) => a * fore + (1 - a) * back;
        var front = Lum(ink.R, ink.G, ink.B);
        var back = Lum(Blend(backing.Color.R, scene.R), Blend(backing.Color.G, scene.G), Blend(backing.Color.B, scene.B));
        return (Math.Max(front, back) + .05) / (Math.Min(front, back) + .05);
    }
    public static int RunOnMainThread(string picture, string document, string evidence)
    {
        if (Thread.CurrentThread.GetApartmentState() != ApartmentState.STA)
            throw new InvalidOperationException("Start the desktop driver from its STA entry point.");
        var app = new DesktopAcceptance(picture, document, evidence);
        var markup = System.Xml.Linq.XDocument.Load("apps/windows/Tabrilo.Windows/App.xaml").Root!;
        var ns = markup.Name.Namespace;
        var dictionary = new System.Xml.Linq.XElement(ns + "ResourceDictionary",
            markup.Attributes().Where(attribute => attribute.IsNamespaceDeclaration),
            markup.Element(ns + "Application.Resources")!.Elements());
        app.Resources = (ResourceDictionary)System.Windows.Markup.XamlReader.Parse(dictionary.ToString());
        app.ShutdownMode = ShutdownMode.OnExplicitShutdown;
        return app.Run();
    }

    protected override async void OnStartup(StartupEventArgs args)
    {
        try
        {
            var file = Path.Combine(evidence, "preferences.json");
            const string legacy = """{"version":2,"checkUpdatesOnStartup":true,"useTray":false,"jpegQuality":80}""";
            File.WriteAllText(file, legacy);
            var home = new Tabrilo.Windows.MainWindow(evidence);
            MainWindow = home;
            home.Show();
            var state = (ViewState)home.DataContext;
            state.Dispatch.Execute("settings");
            foreach (var theme in new[] { "Light", "Dark" })
            {
                Theme.Apply(theme);
                await Save(home, "settings-" + theme);
            }
            var scroll = ((Grid)home.Content).Children.OfType<ScrollViewer>().Single();
            scroll.ScrollToBottom();
            await Save(home, "settings-about");
            scroll.ScrollToTop();
            Theme.Apply("Dark", 1.5);
            state.Dispatch.Execute("settings");
            if (home.FontSize != 21) throw new InvalidOperationException("Text scale was not applied.");
            await Save(home, "settings-large-text");
            Theme.Apply("Dark");
            state.Dispatch.Execute("settings");
            var original = await Images.ReadEditorPreviewAsync(picture, default);
            foreach (var command in new[] { "image.edit", "image.redact" })
            {
                var editor = new ImageEditor(home, Commands.All.Single(c => c.Id == command).Label, command, picture,
                    original, (_, _) => false, default);
                editor.Show();
                await Save(editor, command);
                editor.Close();
            }
            var pdf = new Pdfs(Path.Combine(AppContext.BaseDirectory, "tools/qpdf/qpdf.exe"));
            await VerifyExportColor(pdf);
            var info = await pdf.InspectAsync(document, null, default);
            var pages = Enumerable.Range(1, info.Pages).Select(i => new PdfPageChoice(document, i)).ToArray();
            var rendered = 0;
            Exception? captureError = null;
            Dialogs.ArrangePages(home, "Organize pages", pages, (_, _) => false, () => null, _ => Task.FromResult(pages),
                async (page, token) =>
                {
                    using var pdfDocument = await pdf.OpenForRenderingAsync(page.Path, null, token);
                    var image = await Pdfs.RenderPageAsync(pdfDocument, page.Number, 48, ImageFormat.Png, token);
                    if (++rendered == Math.Min(6, pages.Length))
                        _ = Dispatcher.BeginInvoke(async () =>
                        {
                            var dialog = Windows.OfType<Window>().Single(w => w.Title.StartsWith("Organize pages"));
                            try { await Save(dialog, "pdf-organize"); }
                            catch (Exception ex) { captureError = ex; }
                            finally { dialog.Close(); }
                        }, DispatcherPriority.ApplicationIdle);
                    return image;
                });
            if (captureError != null) throw captureError;
            using var stop = new CancellationTokenSource();
            var count = 0;
            var workload = Task.Run(async () =>
            {
                while (count < 200 && !stop.IsCancellationRequested)
                {
                    await Images.ProcessAsync(picture, new(ImageFormat.Jpeg), stop.Token);
                    Interlocked.Increment(ref count);
                }
            });
            var expectSolid = SystemParameters.HighContrast || Environment.GetEnvironmentVariable("TABRILO_EXPECT_SOLID") == "1";
            var expectGlass = Environment.GetEnvironmentVariable("TABRILO_EXPECT_GLASS") == "1";
            if (expectSolid && expectGlass) throw new InvalidOperationException("Conflicting material requirements.");
            var treatments = new HashSet<string>();
            var timings = new List<double>();
            var displayDpi = new Dictionary<string, uint>();
            var memoryBefore = Environment.WorkingSet;
            for (var i = 0; i < 24; i++)
            {
                var mode = (WheelMode)(i % 3);
                var clock = Stopwatch.StartNew();
                var wheel = new Wheel([picture], new(), mode, (_, _) => { }, false);
                var screens = System.Windows.Forms.Screen.AllScreens;
                var area = screens[i % screens.Length].WorkingArea;
                wheel.PositionAt(area.Right - 1, area.Bottom - 1);
                wheel.Show();
                var hwnd = new System.Windows.Interop.WindowInteropHelper(wheel).Handle;
                displayDpi[screens[i % screens.Length].DeviceName] = GetDpiForWindow(hwnd);
                if (!GetWindowRect(hwnd, out var bounds) || bounds.Left < area.Left || bounds.Top < area.Top ||
                    bounds.Right > area.Right || bounds.Bottom > area.Bottom) throw new InvalidOperationException("Wheel extends past monitor work area.");
                await System.Windows.Threading.Dispatcher.Yield(DispatcherPriority.ApplicationIdle);
                timings.Add(clock.Elapsed.TotalMilliseconds);
                var treatment = System.Windows.Automation.AutomationProperties.GetHelpText(wheel);
                if (treatment is not ("System acrylic wheel" or "Solid wheel") || expectSolid && treatment != "Solid wheel" ||
                    expectGlass && treatment != "System acrylic wheel")
                    throw new InvalidOperationException("Wheel did not honor the effective material setting.");
                treatments.Add(treatment);
                if (Keyboard.FocusedElement is not Button) throw new InvalidOperationException("No focused wheel action.");
                var ring = (Canvas)((Viewbox)wheel.Content).Child;
                var buttons = ring.Children.OfType<Button>().Where(b => b.IsEnabled).ToArray();
                foreach (var b in buttons)
                {
                    if (!b.Focus()) throw new InvalidOperationException("Wheel sector did not acquire keyboard focus.");
                    var paths = buttons.Select(item => ((Canvas)item.Content).Children.OfType<System.Windows.Shapes.Path>().Single()).ToArray();
                    var selected = paths.Where(path => path.StrokeThickness > 1).ToArray();
                    if (selected.Length != 1 || treatment == "System acrylic wheel" && selected[0].Fill.Opacity > .2)
                        throw new InvalidOperationException("Wheel must show exactly one highlight and preserve the glass beneath it.");
                }
                if (treatment == "System acrylic wheel")
                {
                    var captions = ring.Children.OfType<Grid>().SelectMany(g => g.Children.OfType<Border>()).Concat(
                        buttons.SelectMany(b => ((Canvas)b.Content).Children.OfType<Grid>())
                            .SelectMany(g => g.Children.OfType<Border>())).ToArray();
                    if (captions.Length != buttons.Length + 1) throw new InvalidOperationException("Missing wheel caption.");
                    foreach (var caption in captions)
                    {
                        if (caption.IsHitTestVisible || caption.Background is not SolidColorBrush surface)
                            throw new InvalidOperationException("Caption should be noninteractive with a defined surface.");
                        foreach (var ink in CaptionInks(caption))
                            if (new[] { Colors.Black, Colors.White }.Any(under => Contrast(ink.Color, surface, under) < 4.5))
                                throw new InvalidOperationException("Caption contrast depends on the background.");
                    }
                }
                if (i < 3) await Save(wheel, "wheel-" + mode);
                wheel.Close();
            }
            using (var jobs = new JobResults())
            {
                var workArea = System.Windows.Forms.Screen.FromPoint(System.Windows.Forms.Cursor.Position).WorkingArea;
                var progress = jobs.Start("Compress image", stop.Cancel, workArea, false);
                var notice = Windows.OfType<Window>().Single(w => w.Title == "Tabrilo" && w.IsVisible);
                await Save(notice, "feedback");
                var cancelled = Stopwatch.StartNew();
                stop.Cancel();
                try { await workload; } catch (OperationCanceledException) when (stop.IsCancellationRequested) { }
                cancelled.Stop();
                progress.Finish("Cancelled");
                if (count is 0 or 200) throw new InvalidOperationException("The load did not overlap cancellation.");
                var report = new { build = App.BuildName, wheelCount = timings.Count, medianMs = timings.Order().ElementAt(12),
                treatments, maxMs = timings.Max(), completedEncodes = count, cancelMs = cancelled.Elapsed.TotalMilliseconds,
                workingSetBefore = memoryBefore, workingSetAfter = Environment.WorkingSet, highContrast = SystemParameters.HighContrast,
                displays = System.Windows.Forms.Screen.AllScreens.Select(s => new { s.DeviceName, s.Bounds.X, s.Bounds.Y, s.Bounds.Width, s.Bounds.Height, dpi = displayDpi[s.DeviceName] }) };
                File.WriteAllText(Path.Combine(evidence, "desktop.json"), JsonSerializer.Serialize(report, new JsonSerializerOptions { WriteIndented = true }));
            }
            if (File.ReadAllText(file) != legacy || Directory.Exists(Path.Combine(evidence, "Updates")))
                throw new IOException("Startup changed the legacy profile or created an update cache.");
            var quit = LogicalButtons(home).Single(button => Equals(button.Content, "Quit Tabrilo"));
            quit.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            await System.Windows.Threading.Dispatcher.Yield(DispatcherPriority.ApplicationIdle);
            if (Windows.OfType<Window>().Any(window => window.IsVisible)) throw new IOException("A test window remained open after Quit.");
            Console.WriteLine("Visible WPF windows, focus, real rendering, bounded load and native Quit passed. " + evidence);
            Shutdown(0);
        }
        catch (Exception ex) { Console.Error.WriteLine(ex); Shutdown(1); }
    }

    private static IEnumerable<Button> LogicalButtons(DependencyObject root)
    {
        if (root is Button button) yield return button;
        foreach (var child in LogicalTreeHelper.GetChildren(root).OfType<DependencyObject>())
            foreach (var descendant in LogicalButtons(child)) yield return descendant;
    }

    private async Task VerifyExportColor(Pdfs pdf)
    {
        var path = Path.Combine(evidence, "color-check.pdf");
        using (var fixture = new PdfSharp.Pdf.PdfDocument())
        {
            var page = fixture.AddPage();
            page.Width = PdfSharp.Drawing.XUnit.FromPoint(864);
            page.Height = PdfSharp.Drawing.XUnit.FromPoint(828);
            using (var graphics = PdfSharp.Drawing.XGraphics.FromPdfPage(page))
            {
                graphics.DrawRectangle(new PdfSharp.Drawing.XSolidBrush(PdfSharp.Drawing.XColor.FromArgb(40, 120, 185)), 0, 0, 864, 828);
                graphics.DrawRectangle(PdfSharp.Drawing.XBrushes.Red, 725, 725, 90, 90);
            }
            fixture.Save(path);
        }
        using var document = await pdf.OpenForRenderingAsync(path, null, default);
        var result = await Pdfs.RenderPageAsync(document, 1, 96, ImageFormat.Png, default);
        using var stream = new MemoryStream(result.Bytes);
        var png = new PngBitmapDecoder(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
        var bitmap = new FormatConvertedBitmap(png.Frames[0], PixelFormats.Bgra32, null, 0);
        var pixel = new byte[4];
        bitmap.CopyPixels(new Int32Rect(48, 48, 1, 1), pixel, 4, 0);
        if (Math.Abs(pixel[0] - 185) > 2 || Math.Abs(pixel[1] - 120) > 2 || Math.Abs(pixel[2] - 40) > 2 || pixel[3] != 255)
            throw new InvalidDataException($"Desktop appearance changed the exported PDF color: {Convert.ToHexString(pixel)}.");
        Console.WriteLine($"PDF export BGRA={Convert.ToHexString(pixel)}, high contrast={SystemParameters.HighContrast}.");
        if (bitmap.PixelWidth != 1152 || bitmap.PixelHeight != 1104) throw new IOException("Incorrect exported page geometry.");
        foreach (var x in new[] { 1023, 1024 })
        foreach (var y in new[] { 1023, 1024 })
        {
            bitmap.CopyPixels(new Int32Rect(x, y, 1, 1), pixel, 4, 0);
            if (pixel is not [0, 0, 255, 255]) throw new IOException("PDF color or geometry changed at a tile boundary.");
        }
    }

    [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
    private struct WindowBounds { public int Left, Top, Right, Bottom; }
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool GetWindowRect(IntPtr handle, out WindowBounds bounds);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(IntPtr handle);

    private async Task Save(Window window, string name)
    {
        await System.Windows.Threading.Dispatcher.Yield(DispatcherPriority.ApplicationIdle);
        if (!window.IsVisible || PresentationSource.FromVisual(window) is null) throw new IOException("Expected a visible native window.");
        // Capture the whole WPF client, including layout margins around its content.
        var visual = (FrameworkElement)VisualTreeHelper.GetChild(window, 0);
        var bitmap = new RenderTargetBitmap((int)Math.Ceiling(visual.ActualWidth), (int)Math.Ceiling(visual.ActualHeight),
            96, 96, PixelFormats.Pbgra32);
        var background = new DrawingVisual();
        using (var brush = background.RenderOpen())
        {
            var client = new Rect(0, 0, visual.ActualWidth, visual.ActualHeight);
            brush.DrawRectangle(window.Background, null, client);
            brush.DrawRectangle(new VisualBrush(visual) { ViewboxUnits = BrushMappingMode.Absolute, Viewbox = client }, null, client);
        }
        bitmap.Render(background);
        var png = new PngBitmapEncoder();
        png.Frames.Add(BitmapFrame.Create(bitmap));
        using var file = File.Create(Path.Combine(evidence, name + ".png"));
        png.Save(file);
    }
}
