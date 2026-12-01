using System;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using Microsoft.Win32;

namespace Tabrilo.Windows;

// The foreground remains the layered WPF OLE target. This display-only HWND
// sits immediately below it and above the existing cancellation shields.
internal static class WheelBackdrop
{
    internal static HwndSource? TryShow(IntPtr foreground, bool dark)
    {
        if (!OperatingSystem.IsWindowsVersionAtLeast(10, 0, 22621) || SystemParameters.HighContrast ||
            !new global::Windows.UI.ViewManagement.UISettings().AdvancedEffectsEnabled ||
            DwmIsCompositionEnabled(out var enabled) != 0 || !enabled ||
            !GetWindowRect(foreground, out var rect)) return null;
        using var settings = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
        if (Equals(settings?.GetValue("EnableTransparency"), 0)) return null;
        var width = rect.Right - rect.Left;
        var height = rect.Bottom - rect.Top;
        if (width <= 0 || height <= 0) return null;
        const int disabledPopup = unchecked((int)0x88000000); // WS_POPUP | WS_DISABLED
        var source = new HwndSource(new HwndSourceParameters("Tabrilo wheel material") {
            WindowStyle = disabledPopup, ExtendedWindowStyle = 0x080000A8, // noactivate, toolwindow, transparent, topmost
            PositionX = rect.Left, PositionY = rect.Top, Width = width, Height = height
        });
        var shown = false;
        try
        {
            source.CompositionTarget.BackgroundColor = Colors.Transparent;
            var margins = new Margins(-1, -1, -1, -1);
            int appearance = dark ? 1 : 0, transient = 3;
            var hwnd = source.Handle;
            DwmSetWindowAttribute(hwnd, 20, ref appearance, sizeof(int));
            if (DwmExtendFrameIntoClientArea(hwnd, ref margins) != 0 ||
                DwmSetWindowAttribute(hwnd, 38, ref transient, sizeof(int)) != 0) return null;
            var region = CreateEllipticRgn(1, 1, width - 1, height - 1);
            if (region == IntPtr.Zero) return null;
            if (SetWindowRgn(hwnd, region, false) == 0) { DeleteObject(region); return null; }
            // SetWindowRgn transfers ownership of the region on success.
            shown = SetWindowPos(hwnd, foreground, rect.Left, rect.Top, width, height, 0x0050);
            return shown ? source : null;
        }
        finally { if (!shown) source.Dispose(); }
    }

    [StructLayout(LayoutKind.Sequential)] private struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] private readonly record struct Margins(int Left, int Right, int Top, int Bottom);
    [DllImport("dwmapi.dll")] private static extern int DwmIsCompositionEnabled(out bool enabled);
    [DllImport("dwmapi.dll")] private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int bytes);
    [DllImport("dwmapi.dll")] private static extern int DwmExtendFrameIntoClientArea(IntPtr hwnd, ref Margins margins);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateEllipticRgn(int left, int top, int right, int bottom);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr obj);
    [DllImport("user32.dll")] private static extern int SetWindowRgn(IntPtr hwnd, IntPtr region, bool redraw);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int width, int height, int flags);
}
