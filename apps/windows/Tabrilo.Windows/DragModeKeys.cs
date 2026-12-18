using System;

namespace Tabrilo.Windows;

// One session per Explorer/Desktop press. Return the physical binding index,
// so remapping Actions never changes how the Windows Alt key is recognized.
internal sealed class DragModeKeys(Func<int, bool> isDown)
{
    private const int LeftShift = 0xa0, LeftControl = 0xa2, LeftAlt = 0xa4, RightAlt = 0xa5;
    private const int Tab = 0x09, LeftWindows = 0x5b, RightWindows = 0x5c;
    private const int AltGrControlScan = 0x200 | 0x1d; // SCANCODE_SIMULATED + left Ctrl
    private readonly bool[] held = new bool[6]; // L/R Shift, L/R Ctrl, L/R Alt
    private int pendingAlt;

    public void Begin()
    {
        pendingAlt = 0;
        for (var i = 0; i < held.Length; i++) held[i] = isDown(LeftShift + i);
    }

    public int Observe(int key, bool down, bool eligible, int scanCode = 0)
    {
        // Any other key, including Tab, disqualifies this press until Alt is
        // released. Auto-repeat of the same Alt must never re-arm a chord.
        if (key != pendingAlt) pendingAlt = 0;
        if (key < LeftShift || key > RightAlt) return -1;

        var side = key - LeftShift;
        var fresh = down && !held[side] && !held[side ^ 1];
        held[side] = down;
        // Windows sends this Ctrl before right Alt on AltGr layouts. Keep it
        // held to disqualify Alt, but never treat it as a Tools gesture.
        if (key == LeftControl && scanCode == AltGrControlScan) return -1;
        if (key < LeftAlt)
            return fresh && eligible && !held[4] && !held[5] ? side / 2 : -1;

        if (down)
        {
            if (fresh && eligible && !held[0] && !held[1] && !held[2] && !held[3] &&
                !isDown(Tab) && !isDown(LeftWindows) && !isDown(RightWindows))
                pendingAlt = key;
            return -1;
        }

        var solo = pendingAlt == key;
        pendingAlt = 0;
        return solo ? 2 : -1;
    }
}
