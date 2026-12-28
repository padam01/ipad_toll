using System.Buffers.Binary;
using System.Runtime.InteropServices;
using System.Threading.Channels;

namespace iPadTollHost;

public readonly record struct CropRect(double X, double Y, double W, double H)
{
    public static readonly CropRect Full = new(0.0, 0.0, 1.0, 1.0);

    public static CropRect Sanitize(double x, double y, double w, double h)
    {
        if (!double.IsFinite(x) || !double.IsFinite(y) || !double.IsFinite(w) || !double.IsFinite(h))
            return Full;
        x = Math.Clamp(x, 0.0, 0.95);
        y = Math.Clamp(y, 0.0, 0.95);
        w = Math.Clamp(w, 0.05, 1.0 - x);
        h = Math.Clamp(h, 0.05, 1.0 - y);
        return new CropRect(x, y, w, h);
    }
}

public sealed record MonitorInfo(int Index, int AdapterIndex, int OutputIndex, int Left, int Top, int Right, int Bottom, string DeviceName, long AdapterLuid = 0)
{
    public int Width => Math.Max(1, Right - Left);
    public int Height => Math.Max(1, Bottom - Top);
    public string WireDescriptor => $"{Index}:{Width}x{Height}@{Left},{Top}";
}

public static class NativeInput
{
    private const uint PT_PEN = 3;
    private const uint POINTER_FEEDBACK_DEFAULT = 1;

    private const uint POINTER_FLAG_NEW = 0x00000001;
    private const uint POINTER_FLAG_INRANGE = 0x00000002;
    private const uint POINTER_FLAG_INCONTACT = 0x00000004;
    private const uint POINTER_FLAG_FIRSTBUTTON = 0x00000010;
    private const uint POINTER_FLAG_PRIMARY = 0x00002000;
    private const uint POINTER_FLAG_CONFIDENCE = 0x00004000;
    private const uint POINTER_FLAG_DOWN = 0x00010000;
    private const uint POINTER_FLAG_UPDATE = 0x00020000;
    private const uint POINTER_FLAG_UP = 0x00040000;

    private const uint PEN_FLAG_NONE = 0x00000000;
    private const uint PEN_FLAG_BARREL = 0x00000001;
    private const uint PEN_FLAG_INVERTED = 0x00000002;
    private const uint PEN_FLAG_ERASER = 0x00000004;

    private const uint PEN_MASK_PRESSURE = 0x00000001;
    private const uint PEN_MASK_ROTATION = 0x00000002;
    private const uint PEN_MASK_TILT_X = 0x00000004;
    private const uint PEN_MASK_TILT_Y = 0x00000008;

    private const uint INPUT_MOUSE = 0;
    private const uint INPUT_KEYBOARD = 1;

    private const uint KEYEVENTF_EXTENDEDKEY = 0x0001;
    private const uint KEYEVENTF_KEYUP = 0x0002;
    private const uint KEYEVENTF_UNICODE = 0x0004;

    private const uint MOUSEEVENTF_MOVE = 0x0001;
    private const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
    private const uint MOUSEEVENTF_LEFTUP = 0x0004;
    private const uint MOUSEEVENTF_RIGHTDOWN = 0x0008;
    private const uint MOUSEEVENTF_RIGHTUP = 0x0010;
    private const uint MOUSEEVENTF_MIDDLEDOWN = 0x0020;
    private const uint MOUSEEVENTF_MIDDLEUP = 0x0040;
    private const uint MOUSEEVENTF_WHEEL = 0x0800;
    private const uint MOUSEEVENTF_VIRTUALDESK = 0x4000;
    private const uint MOUSEEVENTF_ABSOLUTE = 0x8000;

    private const int SM_XVIRTUALSCREEN = 76;
    private const int SM_YVIRTUALSCREEN = 77;
    private const int SM_CXVIRTUALSCREEN = 78;
    private const int SM_CYVIRTUALSCREEN = 79;

    private const uint MONITORINFOF_PRIMARY = 0x00000001;
    private const int CURSOR_SHOWING = 0x00000001;
    private const uint DI_NORMAL = 0x0003;

    [StructLayout(LayoutKind.Sequential)]
    public struct Win32Point { public int X; public int Y; }

    [StructLayout(LayoutKind.Sequential)]
    public struct Win32Rect { public int Left; public int Top; public int Right; public int Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    private struct MONITORINFO
    {
        public uint cbSize;
        public Win32Rect rcMonitor;
        public Win32Rect rcWork;
        public uint dwFlags;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct POINTER_INFO
    {
        public uint pointerType;
        public uint pointerId;
        public uint frameId;
        public uint pointerFlags;
        public IntPtr sourceDevice;
        public IntPtr hwndTarget;
        public Win32Point ptPixelLocation;
        public Win32Point ptHimetricLocation;
        public Win32Point ptPixelLocationRaw;
        public Win32Point ptHimetricLocationRaw;
        public uint dwTime;
        public uint historyCount;
        public int InputData;
        public uint dwKeyStates;
        public ulong PerformanceCount;
        public int ButtonChangeType;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct POINTER_PEN_INFO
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
    private struct POINTER_TOUCH_INFO
    {
        public POINTER_INFO pointerInfo;
        public uint touchFlags;
        public uint touchMask;
        public Win32Rect rcContact;
        public Win32Rect rcContactRaw;
        public uint orientation;
        public uint pressure;
    }

    [StructLayout(LayoutKind.Explicit)]
    private struct POINTER_TYPE_INFO_UNION
    {
        [FieldOffset(0)] public POINTER_TOUCH_INFO touchInfo;
        [FieldOffset(0)] public POINTER_PEN_INFO penInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct POINTER_TYPE_INFO
    {
        public uint type;
        public POINTER_TYPE_INFO_UNION u;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MOUSEINPUT
    {
        public int dx;
        public int dy;
        public uint mouseData;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct KEYBDINPUT
    {
        public ushort wVk;
        public ushort wScan;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct HARDWAREINPUT
    {
        public uint uMsg;
        public ushort wParamL;
        public ushort wParamH;
    }

    [StructLayout(LayoutKind.Explicit)]
    private struct INPUTUNION
    {
        [FieldOffset(0)] public MOUSEINPUT mi;
        [FieldOffset(0)] public KEYBDINPUT ki;
        [FieldOffset(0)] public HARDWAREINPUT hi;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct INPUT
    {
        public uint type;
        public INPUTUNION u;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct CURSORINFO
    {
        public int cbSize;
        public int flags;
        public IntPtr hCursor;
        public Win32Point ptScreenPos;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ICONINFO
    {
        public bool fIcon;
        public int xHotspot;
        public int yHotspot;
        public IntPtr hbmMask;
        public IntPtr hbmColor;
    }

    private delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdcMonitor, ref Win32Rect lprcMonitor, IntPtr dwData);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr CreateSyntheticPointerDevice(uint pointerType, uint maxCount, uint mode);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool DestroySyntheticPointerDevice(IntPtr device);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool InjectSyntheticPointerInput(IntPtr device, [In] POINTER_TYPE_INFO[] pointerInfo, uint count);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint SendInput(uint nInputs, [In] INPUT[] pInputs, int cbSize);

    [DllImport("user32.dll")]
    private static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr lprcClip, MonitorEnumProc lpfnEnum, IntPtr dwData);

    [DllImport("user32.dll")]
    private static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO lpmi);

    [DllImport("user32.dll")]
    private static extern bool SetProcessDpiAwarenessContext(IntPtr value);

    [DllImport("shcore.dll")]
    private static extern int SetProcessDpiAwareness(int value);

    [DllImport("user32.dll")]
    private static extern bool SetProcessDPIAware();

    [DllImport("user32.dll")]
    private static extern int GetSystemMetrics(int nIndex);

    [DllImport("user32.dll")]
    private static extern uint MapVirtualKey(uint uCode, uint uMapType);

    [DllImport("user32.dll")]
    private static extern bool GetCursorInfo(ref CURSORINFO pci);

    [DllImport("user32.dll")]
    private static extern bool GetIconInfo(IntPtr hIcon, out ICONINFO piconinfo);

    [DllImport("user32.dll")]
    private static extern bool DrawIconEx(IntPtr hdc, int xLeft, int yTop, IntPtr hIcon, int cxWidth, int cyHeight, uint istepIfAniCur, IntPtr hbrFlickerFreeDraw, uint diFlags);

    [DllImport("gdi32.dll")]
    private static extern bool DeleteObject(IntPtr hObject);

    private static readonly object _lock = new();
    private static IntPtr _device = IntPtr.Zero;
    private static uint _frameId = 1;
    private static List<MonitorInfo> _monitors = new();
    private static CropRect _activeCrop = CropRect.Full;
    private static bool _wasDown;
    private static bool _inRange;
    private static double _lastPenNx = 0.5;
    private static double _lastPenNy = 0.5;
    private static int _lastPenMon;
    private static bool _hasLastPen;
    private static long _lastUipiNotifyTick;

    private static Channel<Action>? _comboChannel;
    private static CancellationTokenSource? _comboCts;

    public static event Action<string>? UipiBlocked;

    public static void Init()
    {
        InitDpiAwareness();
        RefreshMonitors();

        _device = CreateSyntheticPointerDevice(PT_PEN, 1, POINTER_FEEDBACK_DEFAULT);
        if (_device == IntPtr.Zero)
        {
            HostLog.Error($"[PenInjector] CreateSyntheticPointerDevice failed, Win32={Marshal.GetLastWin32Error()}");
        }

        _comboCts = new CancellationTokenSource();
        _comboChannel = Channel.CreateBounded<Action>(new BoundedChannelOptions(64)
        {
            FullMode = BoundedChannelFullMode.DropOldest,
            SingleReader = true,
            SingleWriter = false
        });
        CancellationToken ct = _comboCts.Token;
        _ = Task.Run(async () =>
        {
            try
            {
                await foreach (Action act in _comboChannel.Reader.ReadAllAsync(ct))
                {
                    try { act(); } catch { }
                }
            }
            catch (OperationCanceledException) { }
        }, ct);
    }

    public static void Shutdown()
    {
        try { ReleasePen(); } catch { }
        try { _comboChannel?.Writer.TryComplete(); _comboCts?.Cancel(); } catch { }

        lock (_lock)
        {
            if (_device != IntPtr.Zero)
            {
                try { DestroySyntheticPointerDevice(_device); } catch { }
                _device = IntPtr.Zero;
                _wasDown = false;
                _inRange = false;
            }
        }
    }

    private static void InitDpiAwareness()
    {
        try { if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return; } catch { }
        try { if (SetProcessDpiAwareness(2) == 0) return; } catch { }
        try { SetProcessDPIAware(); } catch { }
    }

    public static void SetCrop(CropRect crop)
    {
        lock (_lock)
        {
            _activeCrop = crop;
        }
    }

    public static CropRect GetCrop()
    {
        lock (_lock) return _activeCrop;
    }

    public static List<MonitorInfo> RefreshMonitors()
    {
        List<MonitorInfo> dxgiList = VideoPipeline.EnumerateDxgiMonitors();
        if (dxgiList.Count == 0)
        {
            dxgiList = EnumerateGdiMonitorsFallback();
        }

        MonitorInfo? virtualMon = VirtualDisplay.CurrentMonitor;
        if (virtualMon != null)
        {
            int nextIndex = dxgiList.Count;
            dxgiList.Add(virtualMon with { Index = nextIndex });
        }

        lock (_lock)
        {
            _monitors = dxgiList;
            return new List<MonitorInfo>(_monitors);
        }
    }

    public static MonitorInfo? FindMonitorByDeviceHint(int width, int height)
    {
        lock (_lock)
        {
            foreach (MonitorInfo mon in _monitors)
            {
                if (mon.Width == width && mon.Height == height && mon.Index != 0)
                    return mon;
            }
            foreach (MonitorInfo mon in _monitors)
            {
                if (mon.Left != 0 || mon.Top != 0)
                    return mon;
            }
        }
        return null;
    }

    public static MonitorInfo GetMonitor(int monitorIndex)
    {
        lock (_lock)
        {
            SyncSyntheticMonitorLocked();
            if (_monitors.Count == 0)
                return new MonitorInfo(0, 0, 0, 0, 0, 1920, 1080, "DISPLAY1");
            int idx = Math.Clamp(monitorIndex, 0, _monitors.Count - 1);
            return _monitors[idx];
        }
    }

    private static void SyncSyntheticMonitorLocked()
    {
        MonitorInfo? live = VirtualDisplay.CurrentMonitor;
        if (live == null) return;
        for (int i = 0; i < _monitors.Count; i++)
        {
            if (_monitors[i].DeviceName.Equals(VirtualDisplay.SyntheticDeviceName, StringComparison.OrdinalIgnoreCase))
            {
                _monitors[i] = live with { Index = i };
                return;
            }
        }
    }

    public static int GetMonitorCount()
    {
        lock (_lock) return _monitors.Count;
    }

    public static string[] GetMonitorWireDescriptors()
    {
        lock (_lock)
        {
            var arr = new string[_monitors.Count];
            for (int i = 0; i < _monitors.Count; i++) arr[i] = _monitors[i].WireDescriptor;
            return arr;
        }
    }

    private static List<MonitorInfo> EnumerateGdiMonitorsFallback()
    {
        var primary = new List<Win32Rect>();
        var others = new List<Win32Rect>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr hMon, IntPtr hdc, ref Win32Rect rect, IntPtr data) =>
        {
            bool isPrimary = false;
            try
            {
                var mi = new MONITORINFO { cbSize = (uint)Marshal.SizeOf<MONITORINFO>() };
                if (GetMonitorInfo(hMon, ref mi))
                    isPrimary = (mi.dwFlags & MONITORINFOF_PRIMARY) != 0;
            }
            catch { }

            if (isPrimary) primary.Add(rect);
            else others.Add(rect);
            return true;
        }, IntPtr.Zero);

        var result = new List<MonitorInfo>();
        int idx = 0;
        foreach (Win32Rect r in primary.Concat(others))
        {
            result.Add(new MonitorInfo(idx, 0, idx, r.Left, r.Top, r.Right, r.Bottom, $"GDI{idx}"));
            idx++;
        }
        return result;
    }

    private static Win32Point MapToMonitorLocked(double nx, double ny, int monitorIndex)
    {
        SyncSyntheticMonitorLocked();
        if (_monitors.Count == 0) return new Win32Point { X = 0, Y = 0 };
        int idx = Math.Clamp(monitorIndex, 0, _monitors.Count - 1);
        MonitorInfo mon = _monitors[idx];

        nx = Math.Clamp(nx, 0.0, 1.0);
        ny = Math.Clamp(ny, 0.0, 1.0);

        // Use the exact same rounded even-pixel crop rectangle as VideoPipeline so pen/mouse stay pixel-aligned.
        (int cropX, int cropY, int cropW, int cropH) = VideoPipeline.ComputeEvenCropPixels(mon, _activeCrop);

        return new Win32Point
        {
            X = mon.Left + cropX + (int)Math.Round(nx * Math.Max(0, cropW - 1)),
            Y = mon.Top + cropY + (int)Math.Round(ny * Math.Max(0, cropH - 1))
        };
    }

    private static void NotifyUipiIfNeeded(string context)
    {
        long now = Environment.TickCount64;
        if (now - Interlocked.Read(ref _lastUipiNotifyTick) < 10_000) return;
        Interlocked.Exchange(ref _lastUipiNotifyTick, now);
        HostLog.Error($"[UIPI] {context} blokkolva (rendszergazdaként futó ablak aktív).");
        UipiBlocked?.Invoke("A Windows UIPI blokkolja a bevitelt, mert az aktív ablak rendszergazdaként fut. Futtasd a hostot is azonos jogosultsággal, vagy válts normál ablakra.");
    }

    /// <summary>
    /// Decodes a v2.0 0x10 batched 240Hz binary pen frame (2-byte header + count * 24-byte LE records).
    /// </summary>
    public static void ProcessBinaryPenPacket(ReadOnlySpan<byte> data, Action<bool>? onPenActiveChanged)
    {
        if (data.Length < 2 || data[0] != 0x10) return;
        int count = data[1];
        if (count <= 0 || count > 32) return;
        if (data.Length < 2 + count * 24) return;

        for (int i = 0; i < count; i++)
        {
            ReadOnlySpan<byte> rec = data.Slice(2 + i * 24, 24);
            byte stateCode = rec[0];
            byte flags = rec[1];
            byte monitor = rec[2];

            string? state = stateCode switch
            {
                0 => "hover",
                1 => "down",
                2 => "move",
                3 => "up",
                4 => "leave",
                _ => null
            };
            if (state == null) continue;

            bool eraser = (flags & 0x01) != 0;
            bool barrel = (flags & 0x02) != 0;
            bool isFinger = (flags & 0x04) != 0;

            float nx = BinaryPrimitives.ReadSingleLittleEndian(rec.Slice(4, 4));
            float ny = BinaryPrimitives.ReadSingleLittleEndian(rec.Slice(8, 4));
            float pressure = BinaryPrimitives.ReadSingleLittleEndian(rec.Slice(12, 4));
            short tiltXRaw = BinaryPrimitives.ReadInt16LittleEndian(rec.Slice(16, 2));
            short tiltYRaw = BinaryPrimitives.ReadInt16LittleEndian(rec.Slice(18, 2));
            ushort twistRaw = BinaryPrimitives.ReadUInt16LittleEndian(rec.Slice(20, 2));

            if (!float.IsFinite(nx) || !float.IsFinite(ny) || !float.IsFinite(pressure)) continue;

            int tiltX = isFinger ? 0 : (int)Math.Round(tiltXRaw / 100.0);
            int tiltY = isFinger ? 0 : (int)Math.Round(tiltYRaw / 100.0);
            int twist = (int)Math.Round(twistRaw / 10.0);

            if (state is "down" or "move" or "hover") onPenActiveChanged?.Invoke(true);
            else if (state == "leave") onPenActiveChanged?.Invoke(false);

            SendPen(state, nx, ny, pressure, tiltX, tiltY, twist, barrel, eraser, monitor);
        }
    }

    public static void SendPen(string state, double nx, double ny, double pressure, int tiltX, int tiltY, int twist, bool barrel, bool eraser, int monitorIndex)
    {
        if (state is not ("hover" or "down" or "move" or "up" or "leave")) return;

        lock (_lock)
        {
            if (_device == IntPtr.Zero || _monitors.Count == 0) return;

            if (state != "leave")
            {
                _lastPenNx = Math.Clamp(nx, 0.0, 1.0);
                _lastPenNy = Math.Clamp(ny, 0.0, 1.0);
                _lastPenMon = Math.Clamp(monitorIndex, 0, _monitors.Count - 1);
                _hasLastPen = true;
            }

            Win32Point pt = MapToMonitorLocked(nx, ny, monitorIndex);

            // If a new "down" arrives while the previous stroke was still logically down
            // (e.g. dropped "up"), lift the previous stroke first so lines do not fuse.
            if (state == "down" && _wasDown)
            {
                InjectPenPacketLocked(
                    pt,
                    POINTER_FLAG_PRIMARY | POINTER_FLAG_CONFIDENCE | POINTER_FLAG_INRANGE | POINTER_FLAG_UP,
                    0, 0, twist, tiltX, tiltY);
                _wasDown = false;
                _inRange = true;
            }

            uint flags = POINTER_FLAG_PRIMARY | POINTER_FLAG_CONFIDENCE;
            uint pVal = 0;

            bool nextWasDown = _wasDown;
            bool nextInRange = _inRange;

            if (state == "hover")
            {
                if (_wasDown)
                {
                    flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_UP;
                    nextWasDown = false;
                    nextInRange = true;
                }
                else
                {
                    if (!_inRange) flags |= POINTER_FLAG_NEW;
                    flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_UPDATE;
                    nextInRange = true;
                }
            }
            else if (state == "down")
            {
                if (!_inRange) flags |= POINTER_FLAG_NEW;
                flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT | POINTER_FLAG_FIRSTBUTTON | POINTER_FLAG_DOWN;
                nextWasDown = true;
                nextInRange = true;
                pVal = (uint)Math.Clamp((int)Math.Round(pressure * 1024.0), 1, 1024);
            }
            else if (state == "move")
            {
                if (!_wasDown)
                {
                    if (!_inRange) flags |= POINTER_FLAG_NEW;
                    flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT | POINTER_FLAG_FIRSTBUTTON | POINTER_FLAG_DOWN;
                    nextWasDown = true;
                    nextInRange = true;
                }
                else
                {
                    flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT | POINTER_FLAG_FIRSTBUTTON | POINTER_FLAG_UPDATE;
                }
                pVal = (uint)Math.Clamp((int)Math.Round(pressure * 1024.0), 1, 1024);
            }
            else if (state == "up")
            {
                if (!_wasDown) return;
                flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_UP;
                nextWasDown = false;
                nextInRange = true;
            }
            else // leave
            {
                if (!_inRange && !_wasDown) return;
                if (_wasDown)
                {
                    flags |= POINTER_FLAG_UP;
                    nextWasDown = false;
                }
                else
                {
                    flags |= POINTER_FLAG_UPDATE;
                }
                nextInRange = false;
            }

            uint pFlags = PEN_FLAG_NONE;
            if (barrel) pFlags |= PEN_FLAG_BARREL;
            if (eraser) pFlags |= PEN_FLAG_INVERTED | PEN_FLAG_ERASER;

            if (InjectPenPacketLocked(pt, flags, pFlags, pVal, twist, tiltX, tiltY))
            {
                _wasDown = nextWasDown;
                _inRange = nextInRange;
            }
            else
            {
                int err = Marshal.GetLastWin32Error();
                if (err == 5) NotifyUipiIfNeeded("InjectSyntheticPointerInput");
                // Always allow up/leave to reset state even if blocked by an elevated window.
                if (state is "up" or "leave")
                {
                    _wasDown = nextWasDown;
                    _inRange = nextInRange;
                }
            }
        }
    }

    private static bool InjectPenPacketLocked(
        Win32Point pt,
        uint pointerFlags,
        uint penFlags,
        uint pressure,
        int twist,
        int tiltX,
        int tiltY)
    {
        var info = new POINTER_TYPE_INFO[1];
        info[0].type = PT_PEN;
        info[0].u.penInfo.pointerInfo.pointerType = PT_PEN;
        info[0].u.penInfo.pointerInfo.pointerId = 0;
        info[0].u.penInfo.pointerInfo.frameId = _frameId++;
        info[0].u.penInfo.pointerInfo.pointerFlags = pointerFlags;
        info[0].u.penInfo.pointerInfo.ptPixelLocation = pt;
        info[0].u.penInfo.pointerInfo.ptPixelLocationRaw = pt;
        info[0].u.penInfo.penFlags = penFlags;
        info[0].u.penInfo.penMask = PEN_MASK_PRESSURE | PEN_MASK_ROTATION | PEN_MASK_TILT_X | PEN_MASK_TILT_Y;
        info[0].u.penInfo.pressure = pressure;
        info[0].u.penInfo.rotation = (uint)((twist % 360 + 360) % 360);
        info[0].u.penInfo.tiltX = Math.Clamp(tiltX, -90, 90);
        info[0].u.penInfo.tiltY = Math.Clamp(tiltY, -90, 90);
        return InjectSyntheticPointerInput(_device, info, 1);
    }

    public static void ReleasePen()
    {
        double nx, ny;
        int mon;
        bool need;
        lock (_lock)
        {
            need = _wasDown || _inRange;
            nx = _lastPenNx;
            ny = _lastPenNy;
            mon = _lastPenMon;
        }
        if (need) SendPen("leave", nx, ny, 0.0, 0, 0, 0, false, false, mon);
    }

    private static bool IsExtendedKey(ushort vk) =>
        (vk >= 0x21 && vk <= 0x28) ||
        vk is 0x2C or 0x2D or 0x2E or 0x5B or 0x5C or 0x5D or 0x6F or 0x90 or 0xA3 or 0xA5;

    public static void SendKey(ushort vk, bool isUp)
    {
        var inp = new INPUT[1];
        inp[0].type = INPUT_KEYBOARD;
        inp[0].u.ki.wVk = vk;
        inp[0].u.ki.wScan = (ushort)MapVirtualKey(vk, 0);
        inp[0].u.ki.dwFlags = (isUp ? KEYEVENTF_KEYUP : 0) | (IsExtendedKey(vk) ? KEYEVENTF_EXTENDEDKEY : 0);
        uint sent = SendInput(1, inp, Marshal.SizeOf<INPUT>());
        if (sent == 0) NotifyUipiIfNeeded("SendInput(key)");
    }

    public static void SendUnicodeText(string text)
    {
        if (string.IsNullOrEmpty(text) || text.Length > 512) return;
        var inputs = new List<INPUT>(text.Length * 2);
        foreach (char ch in text)
        {
            if (ch == '\r') continue;
            if (ch == '\n')
            {
                inputs.Add(new INPUT { type = INPUT_KEYBOARD, u = new INPUTUNION { ki = new KEYBDINPUT { wVk = 0x0D } } });
                inputs.Add(new INPUT { type = INPUT_KEYBOARD, u = new INPUTUNION { ki = new KEYBDINPUT { wVk = 0x0D, dwFlags = KEYEVENTF_KEYUP } } });
                continue;
            }
            inputs.Add(new INPUT
            {
                type = INPUT_KEYBOARD,
                u = new INPUTUNION { ki = new KEYBDINPUT { wVk = 0, wScan = ch, dwFlags = KEYEVENTF_UNICODE } }
            });
            inputs.Add(new INPUT
            {
                type = INPUT_KEYBOARD,
                u = new INPUTUNION { ki = new KEYBDINPUT { wVk = 0, wScan = ch, dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP } }
            });
        }
        if (inputs.Count == 0) return;
        INPUT[] arr = inputs.ToArray();
        uint sent = SendInput((uint)arr.Length, arr, Marshal.SizeOf<INPUT>());
        if (sent < arr.Length) NotifyUipiIfNeeded("SendInput(unicode)");
    }

    public static void SendKeyCombo(ushort[] vks, bool warpToLastPen)
    {
        if (vks.Length == 0 || _comboChannel == null) return;
        ushort[] copy = (ushort[])vks.Clone();

        bool hasPen = false;
        double penNx = 0.5, penNy = 0.5;
        int penMon = 0;
        if (warpToLastPen)
        {
            lock (_lock)
            {
                hasPen = _hasLastPen;
                penNx = _lastPenNx;
                penNy = _lastPenNy;
                penMon = _lastPenMon;
            }
        }

        _comboChannel.Writer.TryWrite(() =>
        {
            if (warpToLastPen && hasPen)
            {
                SendMouse("move", "", penNx, penNy, penMon, 0);
                Thread.Sleep(10);
            }
            for (int i = 0; i < copy.Length; i++)
            {
                SendKey(copy[i], false);
                Thread.Sleep(15);
            }
            Thread.Sleep(25);
            for (int i = copy.Length - 1; i >= 0; i--)
            {
                SendKey(copy[i], true);
                Thread.Sleep(15);
            }
        });
    }

    public static void ReleaseMouseButton(string button)
    {
        uint flag = button switch
        {
            "left" => MOUSEEVENTF_LEFTUP,
            "right" => MOUSEEVENTF_RIGHTUP,
            "middle" => MOUSEEVENTF_MIDDLEUP,
            _ => 0
        };
        if (flag == 0) return;

        lock (_lock)
        {
            var inp = new INPUT[1];
            inp[0].type = INPUT_MOUSE;
            inp[0].u.mi.dwFlags = flag;
            uint sent = SendInput(1, inp, Marshal.SizeOf<INPUT>());
            if (sent == 0) NotifyUipiIfNeeded("SendInput(mouse-release)");
        }
    }

    public static void SendMouseWheel(int wheelDelta, bool hasTarget, double nx, double ny, int monitorIndex)
    {
        lock (_lock)
        {
            if (hasTarget)
            {
                Win32Point pt = MapToMonitorLocked(nx, ny, monitorIndex);
                (int absX, int absY) = ToAbsoluteVirtualCoords(pt);

                var inp = new INPUT[2];
                inp[0].type = INPUT_MOUSE;
                inp[0].u.mi.dx = absX;
                inp[0].u.mi.dy = absY;
                inp[0].u.mi.dwFlags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK;

                inp[1].type = INPUT_MOUSE;
                inp[1].u.mi.dwFlags = MOUSEEVENTF_WHEEL;
                inp[1].u.mi.mouseData = unchecked((uint)wheelDelta);

                uint sent = SendInput(2, inp, Marshal.SizeOf<INPUT>());
                if (sent < 2) NotifyUipiIfNeeded("SendInput(wheel-at)");
            }
            else
            {
                var inp = new INPUT[1];
                inp[0].type = INPUT_MOUSE;
                inp[0].u.mi.dwFlags = MOUSEEVENTF_WHEEL;
                inp[0].u.mi.mouseData = unchecked((uint)wheelDelta);
                uint sent = SendInput(1, inp, Marshal.SizeOf<INPUT>());
                if (sent == 0) NotifyUipiIfNeeded("SendInput(wheel)");
            }
        }
    }

    public static void SendMouse(string action, string button, double nx, double ny, int monitorIndex, int wheelDelta)
    {
        if (action == "wheel")
        {
            SendMouseWheel(wheelDelta, false, 0, 0, 0);
            return;
        }

        lock (_lock)
        {
            Win32Point pt = MapToMonitorLocked(nx, ny, monitorIndex);
            (int absX, int absY) = ToAbsoluteVirtualCoords(pt);

            uint flags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK;
            if (action == "down")
            {
                flags |= button switch
                {
                    "left" => MOUSEEVENTF_LEFTDOWN,
                    "right" => MOUSEEVENTF_RIGHTDOWN,
                    "middle" => MOUSEEVENTF_MIDDLEDOWN,
                    _ => 0
                };
            }
            else if (action == "up")
            {
                flags |= button switch
                {
                    "left" => MOUSEEVENTF_LEFTUP,
                    "right" => MOUSEEVENTF_RIGHTUP,
                    "middle" => MOUSEEVENTF_MIDDLEUP,
                    _ => 0
                };
            }

            var inp = new INPUT[1];
            inp[0].type = INPUT_MOUSE;
            inp[0].u.mi.dx = absX;
            inp[0].u.mi.dy = absY;
            inp[0].u.mi.dwFlags = flags;
            uint sent = SendInput(1, inp, Marshal.SizeOf<INPUT>());
            if (sent == 0) NotifyUipiIfNeeded("SendInput(mouse)");
        }
    }

    private static (int AbsX, int AbsY) ToAbsoluteVirtualCoords(Win32Point pt)
    {
        int vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
        int vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
        int vw = Math.Max(1, GetSystemMetrics(SM_CXVIRTUALSCREEN));
        int vh = Math.Max(1, GetSystemMetrics(SM_CYVIRTUALSCREEN));
        int absX = Math.Clamp((int)Math.Round(((pt.X - vx) * 65535.0) / Math.Max(1, vw - 1)), 0, 65535);
        int absY = Math.Clamp((int)Math.Round(((pt.Y - vy) * 65535.0) / Math.Max(1, vh - 1)), 0, 65535);
        return (absX, absY);
    }

    public static void DrawSystemCursor(IntPtr hdcDest, int originX, int originY)
    {
        try
        {
            var ci = new CURSORINFO { cbSize = Marshal.SizeOf<CURSORINFO>() };
            if (!GetCursorInfo(ref ci) || (ci.flags & CURSOR_SHOWING) == 0 || ci.hCursor == IntPtr.Zero) return;

            int x = ci.ptScreenPos.X - originX;
            int y = ci.ptScreenPos.Y - originY;
            if (GetIconInfo(ci.hCursor, out ICONINFO ii))
            {
                x -= ii.xHotspot;
                y -= ii.yHotspot;
                if (ii.hbmMask != IntPtr.Zero) DeleteObject(ii.hbmMask);
                if (ii.hbmColor != IntPtr.Zero) DeleteObject(ii.hbmColor);
            }
            DrawIconEx(hdcDest, x, y, ci.hCursor, 0, 0, 0, IntPtr.Zero, DI_NORMAL);
        }
        catch { }
    }
}
