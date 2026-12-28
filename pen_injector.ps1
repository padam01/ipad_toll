# Reads pen, keyboard, and mouse events from stdin and injects them as native Windows Ink (PT_PEN)
# and Win32 SendInput (keyboard shortcuts + mouse orbit/pan/scroll) events.
#
# Line formats:
#   p,state,nx,ny,pressure,tiltX,tiltY,twist,barrel,monitorIndex
#   k,down,<vkCode>
#   k,up,<vkCode>
#   k,tap,<vk1>+<vk2>+...
#   m,down,<left|right|middle>,nx,ny,monitorIndex
#   m,move,nx,ny,monitorIndex
#   m,up,<left|right|middle>,nx,ny,monitorIndex
#   m,wheel,<delta>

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

    private const uint PEN_FLAG_NONE     = 0x00000000;
    private const uint PEN_FLAG_BARREL   = 0x00000001;
    private const uint PEN_FLAG_INVERTED = 0x00000002;
    private const uint PEN_FLAG_ERASER   = 0x00000004;

    private const uint PEN_MASK_PRESSURE = 0x00000001;
    private const uint PEN_MASK_ROTATION = 0x00000002;
    private const uint PEN_MASK_TILT_X   = 0x00000004;
    private const uint PEN_MASK_TILT_Y   = 0x00000008;

    private const uint INPUT_MOUSE    = 0;
    private const uint INPUT_KEYBOARD = 1;

    private const uint KEYEVENTF_EXTENDEDKEY = 0x0001;
    private const uint KEYEVENTF_KEYUP       = 0x0002;

    private const uint MOUSEEVENTF_MOVE        = 0x0001;
    private const uint MOUSEEVENTF_LEFTDOWN    = 0x0002;
    private const uint MOUSEEVENTF_LEFTUP      = 0x0004;
    private const uint MOUSEEVENTF_RIGHTDOWN   = 0x0008;
    private const uint MOUSEEVENTF_RIGHTUP     = 0x0010;
    private const uint MOUSEEVENTF_MIDDLEDOWN  = 0x0020;
    private const uint MOUSEEVENTF_MIDDLEUP    = 0x0040;
    private const uint MOUSEEVENTF_WHEEL       = 0x0800;
    private const uint MOUSEEVENTF_VIRTUALDESK = 0x4000;
    private const uint MOUSEEVENTF_ABSOLUTE    = 0x8000;

    private const int SM_XVIRTUALSCREEN  = 76;
    private const int SM_YVIRTUALSCREEN  = 77;
    private const int SM_CXVIRTUALSCREEN = 78;
    private const int SM_CYVIRTUALSCREEN = 79;

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X; public int Y; }

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }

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

    [StructLayout(LayoutKind.Explicit)]
    public struct POINTER_TYPE_INFO
    {
        [FieldOffset(0)] public uint type;
        [FieldOffset(8)] public POINTER_TOUCH_INFO touchInfo;
        [FieldOffset(8)] public POINTER_PEN_INFO penInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT
    {
        public int dx;
        public int dy;
        public uint mouseData;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct KEYBDINPUT
    {
        public ushort wVk;
        public ushort wScan;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct HARDWAREINPUT
    {
        public uint uMsg;
        public ushort wParamL;
        public ushort wParamH;
    }

    [StructLayout(LayoutKind.Explicit)]
    public struct INPUT
    {
        [FieldOffset(0)] public uint type;
        [FieldOffset(8)] public MOUSEINPUT mi;
        [FieldOffset(8)] public KEYBDINPUT ki;
        [FieldOffset(8)] public HARDWAREINPUT hi;
    }

    private delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdcMonitor, ref RECT lprcMonitor, IntPtr dwData);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr CreateSyntheticPointerDevice(uint pointerType, uint maxCount, uint mode);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool InjectSyntheticPointerInput(IntPtr device, [In] POINTER_TYPE_INFO[] pointerInfo, uint count);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint SendInput(uint nInputs, [In] INPUT[] pInputs, int cbSize);

    [DllImport("user32.dll")]
    private static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr lprcClip, MonitorEnumProc lpfnEnum, IntPtr dwData);

    [DllImport("user32.dll")]
    private static extern bool SetProcessDpiAwarenessContext(IntPtr value);

    [DllImport("user32.dll")]
    private static extern int GetSystemMetrics(int nIndex);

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

    private static POINT MapToMonitor(double nx, double ny, int monitorIndex)
    {
        if (_monitors.Count == 0) return new POINT { X = 0, Y = 0 };
        int idx = Math.Max(0, Math.Min(monitorIndex, _monitors.Count - 1));
        RECT mon = _monitors[idx];
        nx = Math.Max(0.0, Math.Min(1.0, nx));
        ny = Math.Max(0.0, Math.Min(1.0, ny));
        return new POINT
        {
            X = mon.Left + (int)Math.Round(nx * (mon.Right - mon.Left - 1)),
            Y = mon.Top + (int)Math.Round(ny * (mon.Bottom - mon.Top - 1))
        };
    }

    public static void SendPen(string state, double nx, double ny, double pressure, int tiltX, int tiltY, int twist, bool barrel, bool eraser, int monitorIndex)
    {
        if (_device == IntPtr.Zero || _monitors.Count == 0) return;

        POINT pt = MapToMonitor(nx, ny, monitorIndex);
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

        uint pFlags = PEN_FLAG_NONE;
        if (barrel) pFlags |= PEN_FLAG_BARREL;
        if (eraser) pFlags |= (PEN_FLAG_INVERTED | PEN_FLAG_ERASER);

        var info = new POINTER_TYPE_INFO[1];
        info[0].type = PT_PEN;
        info[0].penInfo.pointerInfo.pointerType = PT_PEN;
        info[0].penInfo.pointerInfo.pointerId = 1;
        info[0].penInfo.pointerInfo.frameId = _frameId++;
        info[0].penInfo.pointerInfo.pointerFlags = flags;
        info[0].penInfo.pointerInfo.ptPixelLocation = pt;
        info[0].penInfo.pointerInfo.ptPixelLocationRaw = pt;
        info[0].penInfo.penFlags = pFlags;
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

    private static bool IsExtendedKey(ushort vk)
    {
        return vk == 0x21 || vk == 0x22 || vk == 0x23 || vk == 0x24 ||
               vk == 0x25 || vk == 0x26 || vk == 0x27 || vk == 0x28 ||
               vk == 0x2D || vk == 0x2E || vk == 0xA3 || vk == 0xA5;
    }

    public static void SendKey(ushort vk, bool isUp)
    {
        var inp = new INPUT[1];
        inp[0].type = INPUT_KEYBOARD;
        inp[0].ki.wVk = vk;
        inp[0].ki.dwFlags = (isUp ? KEYEVENTF_KEYUP : 0) | (IsExtendedKey(vk) ? KEYEVENTF_EXTENDEDKEY : 0);
        SendInput(1, inp, Marshal.SizeOf(typeof(INPUT)));
    }

    public static void SendKeyCombo(ushort[] vks)
    {
        if (vks == null || vks.Length == 0) return;
        var inputs = new List<INPUT>();
        for (int i = 0; i < vks.Length; i++)
        {
            var inp = new INPUT();
            inp.type = INPUT_KEYBOARD;
            inp.ki.wVk = vks[i];
            inp.ki.dwFlags = IsExtendedKey(vks[i]) ? KEYEVENTF_EXTENDEDKEY : 0;
            inputs.Add(inp);
        }
        for (int i = vks.Length - 1; i >= 0; i--)
        {
            var inp = new INPUT();
            inp.type = INPUT_KEYBOARD;
            inp.ki.wVk = vks[i];
            inp.ki.dwFlags = KEYEVENTF_KEYUP | (IsExtendedKey(vks[i]) ? KEYEVENTF_EXTENDEDKEY : 0);
            inputs.Add(inp);
        }
        SendInput((uint)inputs.Count, inputs.ToArray(), Marshal.SizeOf(typeof(INPUT)));
    }

    public static void SendMouse(string action, string button, double nx, double ny, int monitorIndex, int wheelDelta)
    {
        var inp = new INPUT[1];
        inp[0].type = INPUT_MOUSE;

        if (action == "wheel")
        {
            inp[0].mi.dwFlags = MOUSEEVENTF_WHEEL;
            inp[0].mi.mouseData = unchecked((uint)wheelDelta);
            SendInput(1, inp, Marshal.SizeOf(typeof(INPUT)));
            return;
        }

        POINT pt = MapToMonitor(nx, ny, monitorIndex);
        int vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
        int vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
        int vw = Math.Max(1, GetSystemMetrics(SM_CXVIRTUALSCREEN));
        int vh = Math.Max(1, GetSystemMetrics(SM_CYVIRTUALSCREEN));

        int absX = (int)Math.Round(((pt.X - vx) * 65535.0) / Math.Max(1, vw - 1));
        int absY = (int)Math.Round(((pt.Y - vy) * 65535.0) / Math.Max(1, vh - 1));

        uint flags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK;
        if (action == "down")
        {
            if (button == "left") flags |= MOUSEEVENTF_LEFTDOWN;
            else if (button == "right") flags |= MOUSEEVENTF_RIGHTDOWN;
            else if (button == "middle") flags |= MOUSEEVENTF_MIDDLEDOWN;
        }
        else if (action == "up")
        {
            if (button == "left") flags |= MOUSEEVENTF_LEFTUP;
            else if (button == "right") flags |= MOUSEEVENTF_RIGHTUP;
            else if (button == "middle") flags |= MOUSEEVENTF_MIDDLEUP;
        }

        inp[0].mi.dx = Math.Max(0, Math.Min(65535, absX));
        inp[0].mi.dy = Math.Max(0, Math.Min(65535, absY));
        inp[0].mi.dwFlags = flags;
        SendInput(1, inp, Marshal.SizeOf(typeof(INPUT)));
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
    if ($parts.Length -lt 2) { continue }
    $cmd = $parts[0]

    if ($cmd -eq "k") {
        # k,down,16 | k,up,16 | k,tap,17+90
        $act = $parts[1]
        if ($act -eq "down" -and $parts.Length -ge 3) {
            [PenInjector]::SendKey([ushort]::Parse($parts[2], $inv), $false)
        } elseif ($act -eq "up" -and $parts.Length -ge 3) {
            [PenInjector]::SendKey([ushort]::Parse($parts[2], $inv), $true)
        } elseif ($act -eq "tap" -and $parts.Length -ge 3) {
            $rawVks = $parts[2].Split('+')
            $vks = New-Object ushort[] $rawVks.Length
            for ($i = 0; $i -lt $rawVks.Length; $i++) {
                $vks[$i] = [ushort]::Parse($rawVks[$i], $inv)
            }
            [PenInjector]::SendKeyCombo($vks)
        }
        continue
    }

    if ($cmd -eq "m") {
        # m,wheel,120 | m,move,nx,ny,mon | m,down,middle,nx,ny,mon | m,up,middle,nx,ny,mon
        $act = $parts[1]
        if ($act -eq "wheel" -and $parts.Length -ge 3) {
            [PenInjector]::SendMouse("wheel", "", 0, 0, 0, [int]::Parse($parts[2], $inv))
        } elseif ($act -eq "move" -and $parts.Length -ge 5) {
            [PenInjector]::SendMouse("move", "", [double]::Parse($parts[2], $inv), [double]::Parse($parts[3], $inv), [int]::Parse($parts[4], $inv), 0)
        } elseif (($act -eq "down" -or $act -eq "up") -and $parts.Length -ge 6) {
            [PenInjector]::SendMouse($act, $parts[2], [double]::Parse($parts[3], $inv), [double]::Parse($parts[4], $inv), [int]::Parse($parts[5], $inv), 0)
        }
        continue
    }

    # Backward-compatible pen packet: either "p,state,..." or "state,..."
    $offset = 0
    if ($cmd -eq "p") { $offset = 1 }
    if ($parts.Length -lt ($offset + 9)) { continue }

    $state = $parts[$offset]
    $nx = [double]::Parse($parts[$offset + 1], $inv)
    $ny = [double]::Parse($parts[$offset + 2], $inv)
    $pr = [double]::Parse($parts[$offset + 3], $inv)
    $tx = [int]::Parse($parts[$offset + 4], $inv)
    $ty = [int]::Parse($parts[$offset + 5], $inv)
    $tw = [int]::Parse($parts[$offset + 6], $inv)
    $br = ($parts[$offset + 7] -eq "1")
    $mi = [int]::Parse($parts[$offset + 8], $inv)
    $er = ($parts.Length -ge ($offset + 10)) -and ($parts[$offset + 9] -eq "1")
    [PenInjector]::SendPen($state, $nx, $ny, $pr, $tx, $ty, $tw, $br, $er, $mi)
}
