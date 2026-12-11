using System;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using Microsoft.UI.Composition;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Content;
using Microsoft.UI.Dispatching;
using Microsoft.Win32;

namespace Tabrilo.Windows;

// A composition island draws only the material. The layered WPF wheel above it
// receives OLE input, with the independent monitor shields directly underneath.
internal sealed class WheelBackdrop : IDisposable
{
    private static DispatcherQueueController? dispatcher;
    private static Compositor? compositor;
    private readonly HwndSource host;
    private ContentIsland? island;
    private DesktopChildSiteBridge? bridge;
    private DesktopAcrylicController? acrylic;

    private WheelBackdrop(Rect area)
    {
        host = new HwndSource(new HwndSourceParameters("Tabrilo wheel material") {
            WindowStyle = unchecked((int)0x88000000), // WS_POPUP | WS_DISABLED
            ExtendedWindowStyle = 0x082000A8, // noactivate, no redirection bitmap, toolwindow, transparent, topmost
            PositionX = area.Left, PositionY = area.Top, Width = area.Right-area.Left, Height = area.Bottom-area.Top
        });
    }

    internal static WheelBackdrop? TryShow(IntPtr foreground, bool dark, out string reason)
    {
        reason = "High contrast";
        WheelBackdrop? result = null;
        var shown = false;
        try
        {
            if (SystemParameters.HighContrast) return null;
            reason = "Windows transparency disabled";
            using var settings = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            if (Equals(settings?.GetValue("EnableTransparency"), 0)) return null;
            reason = "Windows advanced effects disabled";
            if (!new global::Windows.UI.ViewManagement.UISettings().AdvancedEffectsEnabled) return null;
            reason = "Desktop acrylic unsupported";
            if (!DesktopAcrylicController.IsSupported()) return null;
            reason = "Wheel rectangle unavailable";
            if (!GetWindowRect(foreground, out var area) || area.Right <= area.Left || area.Bottom <= area.Top) return null;
            reason = "Initializing composition island";
            if (DispatcherQueue.GetForCurrentThread() == null)
                dispatcher = DispatcherQueueController.CreateOnCurrentThread();
            compositor ??= new Compositor();
            result = new WheelBackdrop(area);
            shown = result.Attach(foreground, area, dark, out reason);
            return shown ? result : null;
        }
        catch (Exception e) when (e is COMException or InvalidOperationException or NotSupportedException or DllNotFoundException or UnauthorizedAccessException or TypeInitializationException)
        { reason = $"{reason} ({e.GetType().Name}, 0x{e.HResult:X8})"; return null; }
        finally { if (!shown) result?.Dispose(); }
    }

    private bool Attach(IntPtr foreground, Rect area, bool dark, out string reason)
    {
        reason = "Clipping the native circle failed";
        var width = area.Right - area.Left;
        var height = area.Bottom - area.Top;
        var region = CreateEllipticRgn(1, 1, width - 1, height - 1);
        if (region == IntPtr.Zero) return false;
        if (SetWindowRgn(host.Handle, region, false) == 0) { DeleteObject(region); return false; }
        reason = "Connecting the composition island failed";
        island = ContentIsland.Create(compositor!.CreateContainerVisual());
        bridge = DesktopChildSiteBridge.Create(compositor, Microsoft.UI.Win32Interop.GetWindowIdFromWindow(host.Handle));
        bridge.Connect(island);
        bridge.MoveAndResize(new global::Windows.Graphics.RectInt32(0, 0, width, height));
        bridge.Show();
        acrylic = new DesktopAcrylicController();
        acrylic.SetSystemBackdropConfiguration(new SystemBackdropConfiguration { IsInputActive = true,
            Theme = dark ? SystemBackdropTheme.Dark : SystemBackdropTheme.Light });
        acrylic.TintColor = dark ? global::Windows.UI.Color.FromArgb(255, 25, 35, 45)
            : global::Windows.UI.Color.FromArgb(255, 247, 248, 250);
        acrylic.TintOpacity = (float)((1 - Theme.Material.BackdropAlpha) * .4);
        acrylic.LuminosityOpacity = dark ? .14f : .10f;
        reason = "Native backdrop target refused";
        if (!acrylic.AddSystemBackdropTarget(island)) return false;
        reason = "Native material positioning failed";
        if (!SetWindowPos(host.Handle, foreground, area.Left, area.Top, width, height, 0x0050)) return false;
        reason = "Desktop acrylic attached";
        return true;
    }

    public void Dispose()
    {
        acrylic?.Dispose();
        bridge?.Dispose();
        island?.Dispose();
        host.Dispose();
    }

    [StructLayout(LayoutKind.Sequential)] private struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("gdi32.dll")] private static extern IntPtr CreateEllipticRgn(int left, int top, int right, int bottom);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr obj);
    [DllImport("user32.dll")] private static extern int SetWindowRgn(IntPtr hwnd, IntPtr region, bool redraw);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int width, int height, int flags);
}
