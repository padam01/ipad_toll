# Reads normalized pen events from stdin and injects them as native Windows Ink (PT_PEN)
# events via CreateSyntheticPointerDevice / InjectSyntheticPointerInput.
# Line format: state,nx,ny,pressure,tiltX,tiltY,twist,barrel,monitorIndex
#   state: hover | down | move | up | leave

$ErrorActionPreference = "Stop"

$csharp = @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class PenInjector
{
    private const uint PT_PEN = 3;
    private const uint POINTER_FEEDBACK_DEFAULT = 1;

    private const uint POINTER_FLAG_NEW          = 0x00000001;
    private const uint POINTER_FLAG_INRANGE      = 0x00000002;
    private const uint POINTER_FLAG_INCONTACT    = 0x00000004;
    private const uint POINTER_FLAG_FIRSTBUTTON  = 0x00000010;
    private const uint POINTER_FLAG_SECONDBUTTON = 0x00000020;
    private const uint POINTER_FLAG_PRIMARY      = 0x00002000;
    private const uint POINTER_FLAG_CONFIDENCE   = 0x00004000;
    private const uint POINTER_FLAG_DOWN         = 0x00010000;
    private const uint POINTER_FLAG_UPDATE       = 0x00020000;
    private const uint POINTER_FLAG_UP           = 0x00040000;

    private const uint PEN_FLAG_NONE   = 0x00000000;
    private const uint PEN_FLAG_BARREL = 0x00000001;

    private const uint PEN_MASK_PRESSURE = 0x00000001;
    private const uint PEN_MASK_ROTATION = 0x00000002;
    private const uint PEN_MASK_TILT_X   = 0x00000004;
    private const uint PEN_MASK_TILT_Y   = 0x00000008;

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT
    {
        public int X;
        public int Y;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct POINTER_INFO
    {
        public uint pointerType;
        public uint pointerId;
        public uint frameId;
        public uint pointerFlags;
        public IntPtr sourceDevice;
        public IntPtr hwndTarget;
        public POINT ptPixelLocation;
        public POINT ptHimetricLocation;
        public POINT ptPixelLocationRaw;
        public POINT ptHimetricLocationRaw;
        public uint dwTime;
        public uint historyCount;
        public int InputData;
        public uint dwKeyStates;
        public ulong PerformanceCount;
        public int ButtonChangeType;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct POINTER_PEN_INFO
    {
        public POINTER_INFO pointerInfo;
        public uint penFlags;
        public uint penMask;
        public uint pressure;
        public uint rotation;
        public int tiltX;
        public int tiltY;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct POINTER_TOUCH_INFO
    {
        public POINTER_INFO pointerInfo;
        public uint touchFlags;
        public uint touchMask;
        public RECT rcContact;
        public RECT rcContactRaw;
        public uint orientation;
        public uint pressure;
    }

    // Union size on x64: 8-byte aligned header + largest union member (POINTER_TOUCH_INFO = 144 bytes) = 152 bytes
    [StructLayout(LayoutKind.Explicit)]
    public struct POINTER_TYPE_INFO
    {
        [FieldOffset(0)]
        public uint type;
        [FieldOffset(8)]
        public POINTER_TOUCH_INFO touchInfo;
        [FieldOffset(8)]
        public POINTER_PEN_INFO penInfo;
    }

    private delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdcMonitor, ref RECT lprcMonitor, IntPtr dwData);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr CreateSyntheticPointerDevice(uint pointerType, uint maxCount, uint mode);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool InjectSyntheticPointerInput(IntPtr device, [In] POINTER_TYPE_INFO[] pointerInfo, uint count);

    [DllImport("user32.dll")]
    private static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr lprcClip, MonitorEnumProc lpfnEnum, IntPtr dwData);

    [DllImport("user32.dll")]
    private static extern bool SetProcessDpiAwarenessContext(IntPtr value);

    private static IntPtr _device = IntPtr.Zero;
    private static uint _frameId = 1;
    private static List<RECT> _monitors = new List<RECT>();
    private static bool _wasDown = false;
    private static bool _inRange = false;
    private static uint _errCount = 0;

    public static void Init()
    {
        try { SetProcessDpiAwarenessContext(new IntPtr(-4)); } catch { }
        RefreshMonitors();
        _device = CreateSyntheticPointerDevice(PT_PEN, 1, POINTER_FEEDBACK_DEFAULT);
        if (_device == IntPtr.Zero)
        {
            int err = Marshal.GetLastWin32Error();
            string hint = err == 5 ? " (ERROR_ACCESS_DENIED: Futtasd normal/admin felhasznaloi desktop munkamenetben, ne sandboxban; UIPI miatt egyezzen a jogosultsag a celalkalmazaseval.)" : "";
            throw new InvalidOperationException("CreateSyntheticPointerDevice failed, Win32=" + err + hint);
        }
    }

    public static void RefreshMonitors()
    {
        _monitors.Clear();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr hMon, IntPtr hdc, ref RECT rect, IntPtr data) =>
        {
            _monitors.Add(rect);
            return true;
        }, IntPtr.Zero);
    }

    public static string GetMonitorSummary()
    {
        RefreshMonitors();
        var parts = new List<string>();
        for (int i = 0; i < _monitors.Count; i++)
        {
            var r = _monitors[i];
            parts.Add(i + ":" + (r.Right - r.Left) + "x" + (r.Bottom - r.Top) + "@" + r.Left + "," + r.Top);
        }
        return string.Join(";", parts);
    }

    public static void Send(string state, double nx, double ny, double pressure, int tiltX, int tiltY, int twist, bool barrel, int monitorIndex)
    {
        if (_device == IntPtr.Zero || _monitors.Count == 0) return;

        int idx = Math.Max(0, Math.Min(monitorIndex, _monitors.Count - 1));
        RECT mon = _monitors[idx];

        nx = Math.Max(0.0, Math.Min(1.0, nx));
        ny = Math.Max(0.0, Math.Min(1.0, ny));

        int px = mon.Left + (int)Math.Round(nx * (mon.Right - mon.Left - 1));
        int py = mon.Top + (int)Math.Round(ny * (mon.Bottom - mon.Top - 1));

        uint flags = POINTER_FLAG_PRIMARY | POINTER_FLAG_CONFIDENCE;
        uint pVal = 0;

        if (state == "hover")
        {
            if (!_inRange) flags |= POINTER_FLAG_NEW;
            if (_wasDown)
            {
                flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_UP;
                _wasDown = false;
            }
            else
            {
                flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_UPDATE;
            }
            _inRange = true;
            pVal = 0;
        }
        else if (state == "down")
        {
            if (!_inRange) flags |= POINTER_FLAG_NEW;
            flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT | POINTER_FLAG_FIRSTBUTTON | POINTER_FLAG_DOWN;
            _wasDown = true;
            _inRange = true;
            pVal = (uint)Math.Max(1, Math.Min(1024, (int)Math.Round(pressure * 1024.0)));
        }
        else if (state == "move")
        {
            if (!_inRange) flags |= POINTER_FLAG_NEW;
            flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT | POINTER_FLAG_FIRSTBUTTON | POINTER_FLAG_UPDATE;
            _wasDown = true;
            _inRange = true;
            pVal = (uint)Math.Max(1, Math.Min(1024, (int)Math.Round(pressure * 1024.0)));
        }
        else if (state == "up")
        {
            flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_UP;
            _wasDown = false;
            _inRange = true;
            pVal = 0;
        }
        else // "leave"
        {
            if (_wasDown)
            {
                flags |= POINTER_FLAG_UP;
                _wasDown = false;
            }
            else
            {
                flags |= POINTER_FLAG_UPDATE;
            }
            _inRange = false;
            pVal = 0;
        }

        var info = new POINTER_TYPE_INFO[1];
        info[0].type = PT_PEN;
        info[0].penInfo.pointerInfo.pointerType = PT_PEN;
        info[0].penInfo.pointerInfo.pointerId = 1;
        info[0].penInfo.pointerInfo.frameId = _frameId++;
        info[0].penInfo.pointerInfo.pointerFlags = flags;
        info[0].penInfo.pointerInfo.ptPixelLocation = new POINT { X = px, Y = py };
        info[0].penInfo.pointerInfo.ptPixelLocationRaw = new POINT { X = px, Y = py };
        info[0].penInfo.penFlags = barrel ? PEN_FLAG_BARREL : PEN_FLAG_NONE;
        info[0].penInfo.penMask = PEN_MASK_PRESSURE | PEN_MASK_ROTATION | PEN_MASK_TILT_X | PEN_MASK_TILT_Y;
        info[0].penInfo.pressure = pVal;
        info[0].penInfo.rotation = (uint)((twist % 360 + 360) % 360);
        info[0].penInfo.tiltX = Math.Max(-90, Math.Min(90, tiltX));
        info[0].penInfo.tiltY = Math.Max(-90, Math.Min(90, tiltY));

        if (!InjectSyntheticPointerInput(_device, info, 1))
        {
            _errCount++;
            if (_errCount <= 5 || (_errCount % 100 == 0))
            {
                Console.Error.WriteLine("InjectSyntheticPointerInput failed, Win32=" + Marshal.GetLastWin32Error() + " state=" + state + " flags=" + flags);
            }
        }
    }
}
"@

Add-Type -TypeDefinition $csharp -Language CSharp
[PenInjector]::Init()
[Console]::Out.WriteLine("READY:" + [PenInjector]::GetMonitorSummary())
[Console]::Out.Flush()

$inv = [System.Globalization.CultureInfo]::InvariantCulture
while ($null -ne ($line = [Console]::In.ReadLine())) {
    if ($line -eq "REFRESH_MONITORS") {
        [Console]::Out.WriteLine("MONITORS:" + [PenInjector]::GetMonitorSummary())
        [Console]::Out.Flush()
        continue
    }
    $parts = $line.Split(',')
    if ($parts.Length -lt 9) { continue }
    $state = $parts[0]
    $nx = [double]::Parse($parts[1], $inv)
    $ny = [double]::Parse($parts[2], $inv)
    $pr = [double]::Parse($parts[3], $inv)
    $tx = [int]::Parse($parts[4], $inv)
    $ty = [int]::Parse($parts[5], $inv)
    $tw = [int]::Parse($parts[6], $inv)
    $br = ($parts[7] -eq "1")
    $mi = [int]::Parse($parts[8], $inv)
    [PenInjector]::Send($state, $nx, $ny, $pr, $tx, $ty, $tw, $br, $mi)
}
