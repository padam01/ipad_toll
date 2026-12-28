using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace iPadTollHost
{
    internal static class NativeWin32
    {
        private const uint PT_PEN = 3;
        private const uint POINTER_FEEDBACK_DEFAULT = 1;

        private const uint POINTER_FLAG_NEW          = 0x00000001;
        private const uint POINTER_FLAG_INRANGE      = 0x00000002;
        private const uint POINTER_FLAG_INCONTACT    = 0x00000004;
        private const uint POINTER_FLAG_FIRSTBUTTON  = 0x00000010;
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

        private const uint MONITORINFOF_PRIMARY = 0x00000001;
        private const uint JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x00002000;
        private const int JobObjectExtendedLimitInformation = 9;
        private const int CURSOR_SHOWING = 0x00000001;
        private const uint DI_NORMAL = 0x0003;

        [StructLayout(LayoutKind.Sequential)]
        public struct POINT { public int X; public int Y; }

        [StructLayout(LayoutKind.Sequential)]
        public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }

        [StructLayout(LayoutKind.Sequential)]
        private struct MONITORINFO
        {
            public uint cbSize;
            public RECT rcMonitor;
            public RECT rcWork;
            public uint dwFlags;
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

        [StructLayout(LayoutKind.Explicit)]
        public struct POINTER_TYPE_INFO_UNION
        {
            [FieldOffset(0)] public POINTER_TOUCH_INFO touchInfo;
            [FieldOffset(0)] public POINTER_PEN_INFO penInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct POINTER_TYPE_INFO
        {
            public uint type;
            public POINTER_TYPE_INFO_UNION u;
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
        public struct INPUTUNION
        {
            [FieldOffset(0)] public MOUSEINPUT mi;
            [FieldOffset(0)] public KEYBDINPUT ki;
            [FieldOffset(0)] public HARDWAREINPUT hi;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct INPUT
        {
            public uint type;
            public INPUTUNION u;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct JOBOBJECT_BASIC_LIMIT_INFORMATION
        {
            public long PerProcessUserTimeLimit;
            public long PerJobUserTimeLimit;
            public uint LimitFlags;
            public UIntPtr MinimumWorkingSetSize;
            public UIntPtr MaximumWorkingSetSize;
            public uint ActiveProcessLimit;
            public UIntPtr Affinity;
            public uint PriorityClass;
            public uint SchedulingClass;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct IO_COUNTERS
        {
            public ulong ReadOperationCount;
            public ulong WriteOperationCount;
            public ulong OtherOperationCount;
            public ulong ReadTransferCount;
            public ulong WriteTransferCount;
            public ulong OtherTransferCount;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION
        {
            public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
            public IO_COUNTERS IoInfo;
            public UIntPtr ProcessMemoryLimit;
            public UIntPtr JobMemoryLimit;
            public UIntPtr PeakProcessMemoryUsed;
            public UIntPtr PeakJobMemoryUsed;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct CURSORINFO
        {
            public int cbSize;
            public int flags;
            public IntPtr hCursor;
            public POINT ptScreenPos;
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

        private delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdcMonitor, ref RECT lprcMonitor, IntPtr dwData);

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

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern IntPtr CreateJobObject(IntPtr lpJobAttributes, string lpName);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetInformationJobObject(IntPtr hJob, int infoType, ref JOBOBJECT_EXTENDED_LIMIT_INFORMATION lpJobObjectInfo, uint cbJobObjectInfoLength);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool AssignProcessToJobObject(IntPtr hJob, IntPtr hProcess);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool CloseHandle(IntPtr hObject);

        [DllImport("user32.dll")]
        private static extern bool GetCursorInfo(ref CURSORINFO pci);

        [DllImport("user32.dll")]
        private static extern bool GetIconInfo(IntPtr hIcon, out ICONINFO piconinfo);

        [DllImport("user32.dll")]
        private static extern bool DrawIconEx(IntPtr hdc, int xLeft, int yTop, IntPtr hIcon, int cxWidth, int cyHeight, uint istepIfAniCur, IntPtr hbrFlickerFreeDraw, uint diFlags);

        [DllImport("gdi32.dll")]
        private static extern bool DeleteObject(IntPtr hObject);

        private static readonly object _lock = new object();
        private static IntPtr _device = IntPtr.Zero;
        private static IntPtr _jobHandle = IntPtr.Zero;
        private static uint _frameId = 1;
        private static readonly List<RECT> _monitors = new List<RECT>();
        private static bool _wasDown = false;
        private static bool _inRange = false;
        private static uint _penErrCount = 0;
        private static uint _sendInputErrCount = 0;
        private static double _lastPenNx = 0.5;
        private static double _lastPenNy = 0.5;
        private static int _lastPenMon = 0;
        private static bool _hasLastPen = false;

        private static BlockingCollection<Action> _comboQueue;
        private static Thread _comboThread;

        public static void Init()
        {
            InitDpiAwareness();
            InitJobObject();
            InitComboWorker();
            RefreshMonitors();

            _device = CreateSyntheticPointerDevice(PT_PEN, 1, POINTER_FEEDBACK_DEFAULT);
            if (_device == IntPtr.Zero)
            {
                int err = Marshal.GetLastWin32Error();
                Console.Error.WriteLine("[PenInjector] CreateSyntheticPointerDevice failed, Win32=" + err);
            }
        }

        private static void InitDpiAwareness()
        {
            try
            {
                if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return; // PER_MONITOR_AWARE_V2 (Win10 1703+)
            }
            catch { }

            try
            {
                if (SetProcessDpiAwareness(2) == 0) return; // PROCESS_PER_MONITOR_DPI_AWARE (Win8.1+)
            }
            catch { }

            try
            {
                SetProcessDPIAware();
            }
            catch { }
        }

        private static void InitJobObject()
        {
            try
            {
                IntPtr job = CreateJobObject(IntPtr.Zero, null);
                if (job == IntPtr.Zero) return;

                var info = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION();
                info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
                uint size = (uint)Marshal.SizeOf(typeof(JOBOBJECT_EXTENDED_LIMIT_INFORMATION));

                if (SetInformationJobObject(job, JobObjectExtendedLimitInformation, ref info, size))
                {
                    _jobHandle = job;
                }
                else
                {
                    CloseHandle(job);
                }
            }
            catch { }
        }

        public static void AssignProcessToJob(Process proc)
        {
            if (proc == null) return;
            IntPtr job = _jobHandle;
            if (job == IntPtr.Zero) return;
            try
            {
                if (!AssignProcessToJobObject(job, proc.Handle))
                {
                    int err = Marshal.GetLastWin32Error();
                    Console.Error.WriteLine("[JobObject] AssignProcessToJobObject failed, Win32=" + err);
                }
            }
            catch { }
        }

        private static void InitComboWorker()
        {
            _comboQueue = new BlockingCollection<Action>(64);
            _comboThread = new Thread(() =>
            {
                try
                {
                    foreach (Action act in _comboQueue.GetConsumingEnumerable())
                    {
                        try { act(); } catch { }
                    }
                }
                catch { }
            });
            _comboThread.IsBackground = true;
            _comboThread.Name = "KeyComboWorker";
            _comboThread.Start();
        }

        public static void Shutdown()
        {
            try { ReleasePen(); } catch { }

            try
            {
                if (_comboQueue != null) _comboQueue.CompleteAdding();
            }
            catch { }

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

            IntPtr job = Interlocked.Exchange(ref _jobHandle, IntPtr.Zero);
            if (job != IntPtr.Zero)
            {
                try { CloseHandle(job); } catch { }
            }
        }

        public static string[] RefreshMonitors()
        {
            lock (_lock)
            {
                var primary = new List<RECT>();
                var others = new List<RECT>();

                EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr hMon, IntPtr hdc, ref RECT rect, IntPtr data) =>
                {
                    bool isPrimary = false;
                    try
                    {
                        var mi = new MONITORINFO();
                        mi.cbSize = (uint)Marshal.SizeOf(typeof(MONITORINFO));
                        if (GetMonitorInfo(hMon, ref mi))
                        {
                            isPrimary = (mi.dwFlags & MONITORINFOF_PRIMARY) != 0;
                        }
                    }
                    catch { }

                    if (isPrimary) primary.Add(rect);
                    else others.Add(rect);
                    return true;
                }, IntPtr.Zero);

                _monitors.Clear();
                _monitors.AddRange(primary);
                _monitors.AddRange(others);

                var res = new string[_monitors.Count];
                for (int i = 0; i < _monitors.Count; i++)
                {
                    var r = _monitors[i];
                    res[i] = i + ":" + (r.Right - r.Left) + "x" + (r.Bottom - r.Top) + "@" + r.Left + "," + r.Top;
                }
                return res;
            }
        }

        public static int GetMonitorCount()
        {
            lock (_lock)
            {
                return _monitors.Count;
            }
        }

        public static RECT GetMonitorRect(int monitorIndex)
        {
            lock (_lock)
            {
                if (_monitors.Count == 0) return new RECT { Left = 0, Top = 0, Right = 1920, Bottom = 1080 };
                int idx = Math.Max(0, Math.Min(monitorIndex, _monitors.Count - 1));
                return _monitors[idx];
            }
        }

        private static POINT MapToMonitor(double nx, double ny, int monitorIndex)
        {
            if (_monitors.Count == 0) return new POINT { X = 0, Y = 0 };
            int idx = Math.Max(0, Math.Min(monitorIndex, _monitors.Count - 1));
            RECT mon = _monitors[idx];
            nx = Math.Max(0.0, Math.Min(1.0, nx));
            ny = Math.Max(0.0, Math.Min(1.0, ny));
            int w = Math.Max(1, mon.Right - mon.Left);
            int h = Math.Max(1, mon.Bottom - mon.Top);
            return new POINT
            {
                X = mon.Left + (int)Math.Round(nx * (w - 1)),
                Y = mon.Top + (int)Math.Round(ny * (h - 1))
            };
        }

        public static void SendPen(string state, double nx, double ny, double pressure, int tiltX, int tiltY, int twist, bool barrel, bool eraser, int monitorIndex)
        {
            if (state != "hover" && state != "down" && state != "move" && state != "up" && state != "leave") return;

            lock (_lock)
            {
                if (_device == IntPtr.Zero || _monitors.Count == 0) return;

                if (state != "leave")
                {
                    _lastPenNx = Math.Max(0.0, Math.Min(1.0, nx));
                    _lastPenNy = Math.Max(0.0, Math.Min(1.0, ny));
                    _lastPenMon = Math.Max(0, Math.Min(monitorIndex, _monitors.Count - 1));
                    _hasLastPen = true;
                }

                POINT pt = MapToMonitor(nx, ny, monitorIndex);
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
                    if (_wasDown)
                    {
                        // Avoid duplicate DOWN while already in contact
                        flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT | POINTER_FLAG_FIRSTBUTTON | POINTER_FLAG_UPDATE;
                    }
                    else
                    {
                        if (!_inRange) flags |= POINTER_FLAG_NEW;
                        flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT | POINTER_FLAG_FIRSTBUTTON | POINTER_FLAG_DOWN;
                        nextWasDown = true;
                        nextInRange = true;
                    }
                    pVal = (uint)Math.Max(1, Math.Min(1024, (int)Math.Round(pressure * 1024.0)));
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
                    pVal = (uint)Math.Max(1, Math.Min(1024, (int)Math.Round(pressure * 1024.0)));
                }
                else if (state == "up")
                {
                    if (!_wasDown) return;
                    flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_UP;
                    nextWasDown = false;
                    nextInRange = true;
                }
                else // "leave"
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
                if (eraser) pFlags |= (PEN_FLAG_INVERTED | PEN_FLAG_ERASER);

                var info = new POINTER_TYPE_INFO[1];
                info[0].type = PT_PEN;
                info[0].u.penInfo.pointerInfo.pointerType = PT_PEN;
                info[0].u.penInfo.pointerInfo.pointerId = 0;
                info[0].u.penInfo.pointerInfo.frameId = _frameId++;
                info[0].u.penInfo.pointerInfo.pointerFlags = flags;
                info[0].u.penInfo.pointerInfo.ptPixelLocation = pt;
                info[0].u.penInfo.pointerInfo.ptPixelLocationRaw = pt;
                info[0].u.penInfo.pointerInfo.dwTime = 0;
                info[0].u.penInfo.pointerInfo.PerformanceCount = 0;
                info[0].u.penInfo.pointerInfo.ButtonChangeType = 0;
                info[0].u.penInfo.penFlags = pFlags;
                info[0].u.penInfo.penMask = PEN_MASK_PRESSURE | PEN_MASK_ROTATION | PEN_MASK_TILT_X | PEN_MASK_TILT_Y;
                info[0].u.penInfo.pressure = pVal;
                info[0].u.penInfo.rotation = (uint)((twist % 360 + 360) % 360);
                info[0].u.penInfo.tiltX = Math.Max(-90, Math.Min(90, tiltX));
                info[0].u.penInfo.tiltY = Math.Max(-90, Math.Min(90, tiltY));

                if (InjectSyntheticPointerInput(_device, info, 1))
                {
                    _wasDown = nextWasDown;
                    _inRange = nextInRange;
                }
                else
                {
                    _penErrCount++;
                    if (_penErrCount <= 5 || (_penErrCount % 100 == 0))
                    {
                        Console.Error.WriteLine("[PenInjector] InjectSyntheticPointerInput failed, Win32=" + Marshal.GetLastWin32Error() + " (UIPI/UAC?)");
                    }
                }
            }
        }

        public static void ReleasePen()
        {
            double nx;
            double ny;
            int mon;
            bool needRelease;
            lock (_lock)
            {
                needRelease = _wasDown || _inRange;
                nx = _lastPenNx;
                ny = _lastPenNy;
                mon = _lastPenMon;
            }
            if (needRelease)
            {
                SendPen("leave", nx, ny, 0.0, 0, 0, 0, false, false, mon);
            }
        }

        private static bool IsExtendedKey(ushort vk)
        {
            return (vk >= 0x21 && vk <= 0x28) ||
                   vk == 0x2C || vk == 0x2D || vk == 0x2E ||
                   vk == 0x5B || vk == 0x5C || vk == 0x5D ||
                   vk == 0x6F || vk == 0x90 ||
                   vk == 0xA3 || vk == 0xA5;
        }

        private static void CheckSendInputResult(uint sent, uint expected, string kind)
        {
            if (sent < expected)
            {
                _sendInputErrCount++;
                if (_sendInputErrCount <= 5 || (_sendInputErrCount % 100 == 0))
                {
                    int err = Marshal.GetLastWin32Error();
                    Console.Error.WriteLine("[Input] SendInput(" + kind + ") sent " + sent + "/" + expected +
                        ", Win32=" + err + " (blocked by UIPI if target window runs as Administrator)");
                }
            }
        }

        public static void SendKey(ushort vk, bool isUp)
        {
            var inp = new INPUT[1];
            inp[0].type = INPUT_KEYBOARD;
            inp[0].u.ki.wVk = vk;
            inp[0].u.ki.wScan = (ushort)MapVirtualKey(vk, 0);
            inp[0].u.ki.dwFlags = (isUp ? KEYEVENTF_KEYUP : 0) | (IsExtendedKey(vk) ? KEYEVENTF_EXTENDEDKEY : 0);
            uint sent = SendInput(1, inp, Marshal.SizeOf(typeof(INPUT)));
            CheckSendInputResult(sent, 1, "key");
        }

        public static void SendKeyCombo(ushort[] vks, bool warpToLastPen)
        {
            if (vks == null || vks.Length == 0 || _comboQueue == null) return;
            ushort[] copy = new ushort[vks.Length];
            Array.Copy(vks, copy, vks.Length);

            bool hasPen = false;
            double penNx = 0.5;
            double penNy = 0.5;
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

            try
            {
                if (_comboQueue.IsAddingCompleted) return;
                _comboQueue.TryAdd(() =>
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
            catch { }
        }

        public static void ReleaseMouseButton(string button)
        {
            uint flag = 0;
            if (button == "left") flag = MOUSEEVENTF_LEFTUP;
            else if (button == "right") flag = MOUSEEVENTF_RIGHTUP;
            else if (button == "middle") flag = MOUSEEVENTF_MIDDLEUP;
            if (flag == 0) return;

            lock (_lock)
            {
                var inp = new INPUT[1];
                inp[0].type = INPUT_MOUSE;
                inp[0].u.mi.dwFlags = flag;
                uint sent = SendInput(1, inp, Marshal.SizeOf(typeof(INPUT)));
                CheckSendInputResult(sent, 1, "mouse-release");
            }
        }

        public static void SendMouseWheel(int wheelDelta, bool hasTarget, double nx, double ny, int monitorIndex)
        {
            lock (_lock)
            {
                if (hasTarget)
                {
                    POINT pt = MapToMonitor(nx, ny, monitorIndex);
                    int vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
                    int vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
                    int vw = Math.Max(1, GetSystemMetrics(SM_CXVIRTUALSCREEN));
                    int vh = Math.Max(1, GetSystemMetrics(SM_CYVIRTUALSCREEN));

                    int absX = (int)Math.Round(((pt.X - vx) * 65535.0) / Math.Max(1, vw - 1));
                    int absY = (int)Math.Round(((pt.Y - vy) * 65535.0) / Math.Max(1, vh - 1));

                    var inp = new INPUT[2];
                    inp[0].type = INPUT_MOUSE;
                    inp[0].u.mi.dx = Math.Max(0, Math.Min(65535, absX));
                    inp[0].u.mi.dy = Math.Max(0, Math.Min(65535, absY));
                    inp[0].u.mi.dwFlags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK;

                    inp[1].type = INPUT_MOUSE;
                    inp[1].u.mi.dwFlags = MOUSEEVENTF_WHEEL;
                    inp[1].u.mi.mouseData = unchecked((uint)wheelDelta);

                    uint sent = SendInput(2, inp, Marshal.SizeOf(typeof(INPUT)));
                    CheckSendInputResult(sent, 2, "mouse-wheel-at");
                }
                else
                {
                    var inp = new INPUT[1];
                    inp[0].type = INPUT_MOUSE;
                    inp[0].u.mi.dwFlags = MOUSEEVENTF_WHEEL;
                    inp[0].u.mi.mouseData = unchecked((uint)wheelDelta);
                    uint sent = SendInput(1, inp, Marshal.SizeOf(typeof(INPUT)));
                    CheckSendInputResult(sent, 1, "mouse-wheel");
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

                var inp = new INPUT[1];
                inp[0].type = INPUT_MOUSE;
                inp[0].u.mi.dx = Math.Max(0, Math.Min(65535, absX));
                inp[0].u.mi.dy = Math.Max(0, Math.Min(65535, absY));
                inp[0].u.mi.dwFlags = flags;
                uint sent = SendInput(1, inp, Marshal.SizeOf(typeof(INPUT)));
                CheckSendInputResult(sent, 1, "mouse");
            }
        }

        public static void DrawSystemCursor(IntPtr hdcDest, int monLeft, int monTop)
        {
            try
            {
                var ci = new CURSORINFO();
                ci.cbSize = Marshal.SizeOf(typeof(CURSORINFO));
                if (!GetCursorInfo(ref ci) || (ci.flags & CURSOR_SHOWING) == 0 || ci.hCursor == IntPtr.Zero) return;

                int x = ci.ptScreenPos.X - monLeft;
                int y = ci.ptScreenPos.Y - monTop;
                ICONINFO ii;
                if (GetIconInfo(ci.hCursor, out ii))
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

    internal static class BonjourAdvertiser
    {
        private const uint DNS_QUERY_REQUEST_VERSION1 = 1;
        private const uint DNS_REQUEST_PENDING = 9506;

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate void DNS_SERVICE_REGISTER_COMPLETE(uint Status, IntPtr pQueryContext, IntPtr pInstance);

        [StructLayout(LayoutKind.Sequential)]
        private struct DNS_SERVICE_REGISTER_REQUEST
        {
            public uint Version;
            public uint InterfaceIndex;
            public IntPtr pServiceInstance;
            public IntPtr pRegisterCompletionCallback;
            public IntPtr pQueryContext;
            public IntPtr hCredentials;
            public int unicastEnabled;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct DNS_SERVICE_CANCEL
        {
            public IntPtr reserved;
        }

        [DllImport("dnsapi.dll", CharSet = CharSet.Unicode)]
        private static extern IntPtr DnsServiceConstructInstance(
            string pServiceName,
            string pHostName,
            IntPtr pIp4,
            IntPtr pIp6,
            ushort wPort,
            ushort wPriority,
            ushort wWeight,
            uint dwPropertiesCount,
            string[] keys,
            string[] values);

        [DllImport("dnsapi.dll")]
        private static extern void DnsServiceFreeInstance(IntPtr pInstance);

        [DllImport("dnsapi.dll")]
        private static extern uint DnsServiceRegister(ref DNS_SERVICE_REGISTER_REQUEST pRequest, ref DNS_SERVICE_CANCEL pCancel);

        [DllImport("dnsapi.dll")]
        private static extern uint DnsServiceDeRegister(ref DNS_SERVICE_REGISTER_REQUEST pRequest, ref DNS_SERVICE_CANCEL pCancel);

        private static readonly object _sync = new object();
        private static bool _registered = false;
        private static IntPtr _serviceInstance = IntPtr.Zero;
        private static DNS_SERVICE_REGISTER_REQUEST _req;
        private static DNS_SERVICE_CANCEL _cancel;
        private static DNS_SERVICE_REGISTER_COMPLETE _regCb;
        private static DNS_SERVICE_REGISTER_COMPLETE _deregCb;

        private static void OnRegisterComplete(uint status, IntPtr ctx, IntPtr instance)
        {
            try
            {
                if (instance != IntPtr.Zero) DnsServiceFreeInstance(instance);
            }
            catch { }
        }

        private static void OnDeRegisterComplete(uint status, IntPtr ctx, IntPtr instance)
        {
            try
            {
                if (instance != IntPtr.Zero) DnsServiceFreeInstance(instance);
            }
            catch { }
        }

        public static void Start(int port)
        {
            lock (_sync)
            {
                if (_registered) return;
                try
                {
                    string host = Regex.Replace(Environment.MachineName ?? "WindowsPC", @"[^A-Za-z0-9\-]", "-");
                    if (string.IsNullOrEmpty(host)) host = "WindowsPC";
                    string serviceName = host + "._ipadtoll._tcp.local";
                    string hostName = host + ".local";

                    _serviceInstance = DnsServiceConstructInstance(
                        serviceName, hostName, IntPtr.Zero, IntPtr.Zero,
                        (ushort)port, 0, 0, 0, null, null);
                    if (_serviceInstance == IntPtr.Zero) return;

                    _regCb = new DNS_SERVICE_REGISTER_COMPLETE(OnRegisterComplete);
                    _deregCb = new DNS_SERVICE_REGISTER_COMPLETE(OnDeRegisterComplete);

                    _req = new DNS_SERVICE_REGISTER_REQUEST
                    {
                        Version = DNS_QUERY_REQUEST_VERSION1,
                        InterfaceIndex = 0,
                        pServiceInstance = _serviceInstance,
                        pRegisterCompletionCallback = Marshal.GetFunctionPointerForDelegate(_regCb),
                        pQueryContext = IntPtr.Zero,
                        hCredentials = IntPtr.Zero,
                        unicastEnabled = 0
                    };
                    _cancel = new DNS_SERVICE_CANCEL();

                    uint status = DnsServiceRegister(ref _req, ref _cancel);
                    if (status == 0 || status == DNS_REQUEST_PENDING)
                    {
                        _registered = true;
                        Console.WriteLine(" Bonjour/mDNS: " + serviceName + " (port " + port + ")");
                    }
                    else
                    {
                        DnsServiceFreeInstance(_serviceInstance);
                        _serviceInstance = IntPtr.Zero;
                    }
                }
                catch
                {
                    // Best-effort only: non-fatal on unsupported Windows versions or disabled mDNS
                    if (_serviceInstance != IntPtr.Zero)
                    {
                        try { DnsServiceFreeInstance(_serviceInstance); } catch { }
                        _serviceInstance = IntPtr.Zero;
                    }
                }
            }
        }

        public static void Stop()
        {
            lock (_sync)
            {
                if (!_registered) return;
                _registered = false;
                try
                {
                    var deregReq = _req;
                    deregReq.pRegisterCompletionCallback = Marshal.GetFunctionPointerForDelegate(_deregCb);
                    var cancel = new DNS_SERVICE_CANCEL();
                    DnsServiceDeRegister(ref deregReq, ref cancel);
                }
                catch { }
            }
        }
    }

    internal sealed class WsClient
    {
        private const int MAX_VIDEO_QUEUE = 6;
        private const int MAX_CONTROL_QUEUE = 64;

        private struct QueuedFrame
        {
            public byte OpcodeByte;
            public byte[] Payload;
            public int Priority; // 0 = P-frame/JPEG, 1 = IDR, 2 = SPS/PPS
        }

        public readonly TcpClient Tcp;
        public readonly NetworkStream Stream;
        public volatile string Role = "";
        public volatile bool Authenticated = false;
        public int FailedAuthAttempts = 0;

        public readonly object InputStateLock = new object();
        public readonly HashSet<ushort> HeldKeys = new HashSet<ushort>();
        public readonly HashSet<string> HeldMouseButtons = new HashSet<string>();
        public bool PenActive = false;

        private readonly object _writeLock = new object();
        private readonly object _queueLock = new object();
        private readonly Queue<QueuedFrame> _controlQueue = new Queue<QueuedFrame>();
        private readonly LinkedList<QueuedFrame> _videoQueue = new LinkedList<QueuedFrame>();
        private readonly Action<WsClient> _onWriteError;
        private int _closedFlag = 0;

        public WsClient(TcpClient tcp, NetworkStream stream, bool preAuthenticated, Action<WsClient> onWriteError)
        {
            Tcp = tcp;
            Stream = stream;
            Authenticated = preAuthenticated;
            _onWriteError = onWriteError;
            Task.Run(() => WriterLoop());
        }

        public bool IsClosed { get { return Volatile.Read(ref _closedFlag) != 0; } }

        public void SendText(string text)
        {
            EnqueueControl(0x81, Encoding.UTF8.GetBytes(text));
        }

        public void SendPong(byte[] payload)
        {
            EnqueueControl(0x8A, payload ?? new byte[0]);
        }

        public void SendClose(ushort statusCode, string reason)
        {
            byte[] reasonBytes = string.IsNullOrEmpty(reason) ? new byte[0] : Encoding.UTF8.GetBytes(reason);
            int maxReason = Math.Min(reasonBytes.Length, 123);
            byte[] payload = new byte[2 + maxReason];
            payload[0] = (byte)(statusCode >> 8);
            payload[1] = (byte)(statusCode & 0xFF);
            if (maxReason > 0) Buffer.BlockCopy(reasonBytes, 0, payload, 2, maxReason);
            SendFrame(0x88, payload);
        }

        public void SendBinary(byte[] payload, int priority)
        {
            if (IsClosed || payload == null) return;
            lock (_queueLock)
            {
                if (IsClosed) return;
                if (_videoQueue.Count >= MAX_VIDEO_QUEUE)
                {
                    DropOldestVideoFrameLocked();
                }
                _videoQueue.AddLast(new QueuedFrame { OpcodeByte = 0x82, Payload = payload, Priority = priority });
                Monitor.Pulse(_queueLock);
            }
        }

        private void DropOldestVideoFrameLocked()
        {
            // Prefer dropping oldest P-frame / JPEG (priority 0), then oldest IDR (priority 1), preserving SPS/PPS (priority 2)
            for (int targetPrio = 0; targetPrio <= 2; targetPrio++)
            {
                LinkedListNode<QueuedFrame> node = _videoQueue.First;
                while (node != null)
                {
                    if (node.Value.Priority == targetPrio)
                    {
                        _videoQueue.Remove(node);
                        return;
                    }
                    node = node.Next;
                }
            }
            if (_videoQueue.First != null) _videoQueue.RemoveFirst();
        }

        private void EnqueueControl(byte opcodeByte, byte[] payload)
        {
            if (IsClosed) return;
            bool overflow = false;
            lock (_queueLock)
            {
                if (IsClosed) return;
                if (_controlQueue.Count >= MAX_CONTROL_QUEUE)
                {
                    overflow = true;
                }
                else
                {
                    _controlQueue.Enqueue(new QueuedFrame { OpcodeByte = opcodeByte, Payload = payload, Priority = 3 });
                    Monitor.Pulse(_queueLock);
                }
            }
            if (overflow)
            {
                Close();
                if (_onWriteError != null) _onWriteError(this);
            }
        }

        private void WriterLoop()
        {
            try
            {
                while (!IsClosed)
                {
                    QueuedFrame item;
                    lock (_queueLock)
                    {
                        while (!IsClosed && _controlQueue.Count == 0 && _videoQueue.Count == 0)
                        {
                            Monitor.Wait(_queueLock);
                        }
                        if (IsClosed) break;

                        if (_controlQueue.Count > 0)
                        {
                            item = _controlQueue.Dequeue();
                        }
                        else
                        {
                            item = _videoQueue.First.Value;
                            _videoQueue.RemoveFirst();
                        }
                    }

                    if (!SendFrame(item.OpcodeByte, item.Payload))
                    {
                        Close();
                        if (_onWriteError != null) _onWriteError(this);
                        break;
                    }
                }
            }
            catch
            {
                Close();
                if (_onWriteError != null) _onWriteError(this);
            }
        }

        public bool SendFrame(byte opcodeByte, byte[] payload)
        {
            int len = payload != null ? payload.Length : 0;
            int headerLen = len < 126 ? 2 : (len < 65536 ? 4 : 10);
            byte[] frame = new byte[headerLen + len];
            frame[0] = opcodeByte;
            if (len < 126)
            {
                frame[1] = (byte)len;
            }
            else if (len < 65536)
            {
                frame[1] = 126;
                frame[2] = (byte)(len >> 8);
                frame[3] = (byte)(len & 0xFF);
            }
            else
            {
                frame[1] = 127;
                ulong ulen = (ulong)len;
                for (int i = 0; i < 8; i++) frame[9 - i] = (byte)((ulen >> (8 * i)) & 0xFF);
            }
            if (len > 0) Buffer.BlockCopy(payload, 0, frame, headerLen, len);

            lock (_writeLock)
            {
                if (IsClosed || !Tcp.Connected) return false;
                try
                {
                    Stream.Write(frame, 0, frame.Length);
                    return true;
                }
                catch
                {
                    return false;
                }
            }
        }

        public void Close()
        {
            if (Interlocked.Exchange(ref _closedFlag, 1) != 0) return;
            lock (_queueLock)
            {
                _controlQueue.Clear();
                _videoQueue.Clear();
                Monitor.PulseAll(_queueLock);
            }
            try { Tcp.Close(); } catch { }
        }
    }

    internal static class Program
    {
        private const int MAX_CONNECTIONS = 8;
        private const int MAX_WS_PAYLOAD = 65536;
        private const int HANDSHAKE_TIMEOUT_MS = 5000;
        private const int SEND_TIMEOUT_MS = 3000;
        private const int MAX_ANNEXB_BUFFER = 8 * 1024 * 1024;
        private const int SRCCOPY_CAPTUREBLT = 0x00CC0020 | 0x40000000;

        private static readonly ConcurrentDictionary<WsClient, byte> _clients = new ConcurrentDictionary<WsClient, byte>();
        private static int _activeConnections = 0;
        private static string[] _monitors = new string[0];
        private static readonly CultureInfo _inv = CultureInfo.InvariantCulture;

        private static string _sessionPin = "";
        private static bool _noPin = false;

        // Native DXGI (ddagrab) + H.264 Cascade (NVENC -> AMF -> QSV -> MF -> libx264) OR BitBlt+JPEG
        private static readonly object _ffmpegLock = new object();
        private static Process _ffmpegProc;
        private static volatile bool _ffmpegWanted = false;
        private static volatile bool _jpegRunning = false;
        private static long _streamGen = 0;
        private static long _jpegGen = 0;
        private static volatile int _lastEncodeMs = 0;
        private static volatile int _currentFps = 0;
        private static volatile string _activeEncoder = "none";
        private static volatile byte[] _lastSps;
        private static volatile byte[] _lastPps;

        private delegate bool ConsoleCtrlDelegate(int ctrlType);

        [DllImport("kernel32.dll")]
        private static extern bool SetConsoleCtrlHandler(ConsoleCtrlDelegate handler, bool add);

        [DllImport("gdi32.dll")]
        private static extern bool BitBlt(IntPtr hdcDest, int xDest, int yDest, int wDest, int hDest, IntPtr hdcSrc, int xSrc, int ySrc, int rop);

        [DllImport("user32.dll")]
        private static extern IntPtr GetDC(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);

        private static ConsoleCtrlDelegate _ctrlHandler;
        private static TcpListener _listener;
        private static volatile bool _shuttingDown = false;
        private static int _shutdownDone = 0;

        private static bool IsFinite(double v)
        {
            return !double.IsNaN(v) && !double.IsInfinity(v);
        }

        private static string JsonEscape(string s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            var sb = new StringBuilder(s.Length + 8);
            for (int i = 0; i < s.Length; i++)
            {
                char c = s[i];
                if (c == '\\') sb.Append("\\\\");
                else if (c == '"') sb.Append("\\\"");
                else if (c == '\r') sb.Append("\\r");
                else if (c == '\n') sb.Append("\\n");
                else if (c == '\t') sb.Append("\\t");
                else if (c < 0x20) sb.AppendFormat("\\u{0:X4}", (int)c);
                else sb.Append(c);
            }
            return sb.ToString();
        }

        private static string GeneratePin()
        {
            byte[] buf = new byte[4];
            using (var rng = new RNGCryptoServiceProvider())
            {
                while (true)
                {
                    rng.GetBytes(buf);
                    uint val = BitConverter.ToUInt32(buf, 0);
                    if (val < 4294000000u)
                    {
                        return (val % 1000000u).ToString("D6", _inv);
                    }
                }
            }
        }

        private static bool FixedTimeEquals(string a, string b)
        {
            if (a == null || b == null) return false;
            byte[] ba = Encoding.UTF8.GetBytes(a);
            byte[] bb = Encoding.UTF8.GetBytes(b);
            int diff = ba.Length ^ bb.Length;
            int minLen = Math.Min(ba.Length, bb.Length);
            for (int i = 0; i < minLen; i++)
            {
                diff |= ba[i] ^ bb[i];
            }
            return diff == 0;
        }

        private static bool HasVideoViewer()
        {
            foreach (var c in _clients.Keys)
            {
                if (!c.IsClosed && c.Authenticated && c.Role == "ipad-video") return true;
            }
            return false;
        }

        private static void BroadcastStreamError(string msg)
        {
            string json = "{\"type\":\"stream-error\",\"msg\":\"" + JsonEscape(msg) + "\"}";
            foreach (var c in _clients.Keys)
            {
                if (!c.IsClosed && c.Authenticated && c.Role == "ipad-video")
                {
                    c.SendText(json);
                }
            }
        }

        private static ImageCodecInfo GetJpegCodec()
        {
            foreach (ImageCodecInfo c in ImageCodecInfo.GetImageEncoders())
            {
                if (c.FormatID == ImageFormat.Jpeg.Guid) return c;
            }
            return null;
        }

        private static void StartJpegStream(int monitorIndex, int fps, int quality, int cursor)
        {
            long myJpegGen = Interlocked.Increment(ref _jpegGen);
            _jpegRunning = true;
            _activeEncoder = "jpeg";

            Task.Run(() =>
            {
                ImageCodecInfo jpegCodec = GetJpegCodec();
                if (jpegCodec == null)
                {
                    Console.Error.WriteLine("[PortableVideo] JPEG codec nem talalhato.");
                    BroadcastStreamError("JPEG encoder not available on host");
                    if (Interlocked.Read(ref _jpegGen) == myJpegGen)
                    {
                        _jpegRunning = false;
                        _currentFps = 0;
                        _activeEncoder = "none";
                    }
                    return;
                }

                int clampedFps = Math.Max(10, Math.Min(60, fps));
                int frameDelayMs = Math.Max(8, 1000 / clampedFps);

                Console.WriteLine("[PortableVideo] Built-in BitBlt+JPEG stream started (monitor=" + monitorIndex +
                    ", fps=" + clampedFps + ", q=" + quality + ", cursor=" + cursor + ")");

                int frameCount = 0;
                var fpsTimer = Stopwatch.StartNew();
                Bitmap srcBmp = null;
                Bitmap dstBmp = null;
                int cachedW = 0, cachedH = 0, cachedDstW = 0, cachedDstH = 0;

                using (var encParams = new EncoderParameters(1))
                using (var qualityParam = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, (long)Math.Max(30, Math.Min(95, quality))))
                using (var ms = new MemoryStream(131072))
                {
                    encParams.Param[0] = qualityParam;

                    try
                    {
                        while (_jpegRunning && Interlocked.Read(ref _jpegGen) == myJpegGen && !_shuttingDown)
                        {
                            var sw = Stopwatch.StartNew();
                            if (!HasVideoViewer())
                            {
                                Thread.Sleep(100);
                                continue;
                            }

                            try
                            {
                                NativeWin32.RECT mon = NativeWin32.GetMonitorRect(monitorIndex);
                                int srcW = Math.Max(1, mon.Right - mon.Left);
                                int srcH = Math.Max(1, mon.Bottom - mon.Top);
                                int maxW = 1280;
                                int dstW = srcW > maxW ? maxW : srcW;
                                int dstH = srcW > maxW ? Math.Max(1, (int)Math.Round(srcH * ((double)maxW / srcW))) : srcH;

                                if (srcBmp == null || cachedW != srcW || cachedH != srcH)
                                {
                                    if (srcBmp != null) srcBmp.Dispose();
                                    srcBmp = new Bitmap(srcW, srcH, PixelFormat.Format24bppRgb);
                                    cachedW = srcW;
                                    cachedH = srcH;
                                }
                                if (dstW != srcW && (dstBmp == null || cachedDstW != dstW || cachedDstH != dstH))
                                {
                                    if (dstBmp != null) dstBmp.Dispose();
                                    dstBmp = new Bitmap(dstW, dstH, PixelFormat.Format24bppRgb);
                                    cachedDstW = dstW;
                                    cachedDstH = dstH;
                                }

                                using (var gSrc = Graphics.FromImage(srcBmp))
                                {
                                    IntPtr hdcDest = IntPtr.Zero;
                                    IntPtr hdcSrc = IntPtr.Zero;
                                    try
                                    {
                                        hdcDest = gSrc.GetHdc();
                                        hdcSrc = GetDC(IntPtr.Zero);
                                        if (hdcDest != IntPtr.Zero && hdcSrc != IntPtr.Zero)
                                        {
                                            BitBlt(hdcDest, 0, 0, srcW, srcH, hdcSrc, mon.Left, mon.Top, SRCCOPY_CAPTUREBLT);
                                            if (cursor != 0)
                                            {
                                                NativeWin32.DrawSystemCursor(hdcDest, mon.Left, mon.Top);
                                            }
                                        }
                                    }
                                    finally
                                    {
                                        if (hdcSrc != IntPtr.Zero) ReleaseDC(IntPtr.Zero, hdcSrc);
                                        if (hdcDest != IntPtr.Zero) gSrc.ReleaseHdc(hdcDest);
                                    }
                                }

                                ms.SetLength(0);
                                ms.WriteByte(0x02); // 0x02 = JPEG frame
                                if (dstW != srcW)
                                {
                                    using (var gDst = Graphics.FromImage(dstBmp))
                                    {
                                        gDst.CompositingMode = CompositingMode.SourceCopy;
                                        gDst.InterpolationMode = InterpolationMode.Low;
                                        gDst.DrawImage(srcBmp, 0, 0, dstW, dstH);
                                    }
                                    dstBmp.Save(ms, jpegCodec, encParams);
                                }
                                else
                                {
                                    srcBmp.Save(ms, jpegCodec, encParams);
                                }

                                byte[] packet = ms.ToArray();
                                _lastEncodeMs = (int)sw.ElapsedMilliseconds;
                                frameCount++;
                                if (fpsTimer.ElapsedMilliseconds >= 1000)
                                {
                                    _currentFps = (int)Math.Round(frameCount * 1000.0 / fpsTimer.ElapsedMilliseconds);
                                    frameCount = 0;
                                    fpsTimer.Restart();
                                }

                                foreach (var c in _clients.Keys)
                                {
                                    if (!c.IsClosed && c.Authenticated && c.Role == "ipad-video")
                                    {
                                        c.SendBinary(packet, 0);
                                    }
                                }
                            }
                            catch { }

                            int wait = frameDelayMs - (int)sw.ElapsedMilliseconds;
                            if (wait > 0) Thread.Sleep(wait);
                        }
                    }
                    finally
                    {
                        if (srcBmp != null) srcBmp.Dispose();
                        if (dstBmp != null) dstBmp.Dispose();
                        if (Interlocked.Read(ref _jpegGen) == myJpegGen)
                        {
                            _currentFps = 0;
                            _lastEncodeMs = 0;
                            if (_activeEncoder == "jpeg") _activeEncoder = "none";
                        }
                    }
                }
            });
        }

        private static string FindFfmpeg()
        {
            string local = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "ffmpeg.exe");
            if (File.Exists(local)) return local;

            string wingetLink = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "Microsoft\\WinGet\\Links\\ffmpeg.exe");
            if (File.Exists(wingetLink)) return wingetLink;

            string pathEnv = Environment.GetEnvironmentVariable("PATH") ?? "";
            foreach (string dir in pathEnv.Split(';'))
            {
                if (string.IsNullOrWhiteSpace(dir)) continue;
                try
                {
                    string cleaned = dir.Trim().Trim('"').Trim();
                    if (string.IsNullOrEmpty(cleaned)) continue;
                    string cand = Path.Combine(cleaned, "ffmpeg.exe");
                    if (File.Exists(cand)) return cand;
                }
                catch { }
            }
            return null;
        }

        private static void StartNvencStream(int monitorIndex, int fps, int bitrateMbps, int cursor, int tier, int restartAttempt)
        {
            fps = Math.Max(10, Math.Min(120, fps));
            bitrateMbps = Math.Max(2, Math.Min(100, bitrateMbps));
            cursor = cursor != 0 ? 1 : 0;

            if (tier == 0 && restartAttempt == 0)
            {
                _monitors = NativeWin32.RefreshMonitors();
            }
            int monCount = NativeWin32.GetMonitorCount();
            if (monCount > 0)
            {
                monitorIndex = Math.Max(0, Math.Min(monitorIndex, monCount - 1));
            }
            else
            {
                monitorIndex = Math.Max(0, monitorIndex);
            }

            lock (_ffmpegLock)
            {
                if (_shuttingDown) return;

                StopNvencStreamLocked();
                long gen = Interlocked.Increment(ref _streamGen);
                _ffmpegWanted = true;

                string ffmpeg = FindFfmpeg();
                if (ffmpeg == null || tier > 5)
                {
                    Console.WriteLine("[PortableVideo] Optimalizalt BitBlt+JPEG stream indul (fallback).");
                    StartJpegStream(monitorIndex, Math.Min(fps, 60), 65, cursor);
                    return;
                }

                string tierName;
                string args;
                int maxrate = Math.Min(120, bitrateMbps + 5);
                int bufsize = Math.Max(10, bitrateMbps);

                if (tier == 0)
                {
                    tierName = "h264_nvenc";
                    args = string.Format(_inv,
                        "-hide_banner -loglevel error -fflags nobuffer " +
                        "-f lavfi -i ddagrab=output_idx={0}:framerate={1}:draw_mouse={4} " +
                        "-c:v h264_nvenc -preset p1 -tune ull -zerolatency 1 -rc cbr -profile:v high " +
                        "-b:v {2}M -maxrate {3}M -bufsize {5}M -g {1} -bf 0 -flush_packets 1 -f h264 -",
                        monitorIndex, fps, bitrateMbps, maxrate, cursor, bufsize);
                }
                else if (tier == 1)
                {
                    tierName = "h264_nvenc-cpu";
                    args = string.Format(_inv,
                        "-hide_banner -loglevel error -fflags nobuffer " +
                        "-f lavfi -i ddagrab=output_idx={0}:framerate={1}:draw_mouse={4},hwdownload,format=bgra,format=nv12 " +
                        "-c:v h264_nvenc -preset p1 -tune ull -zerolatency 1 -rc cbr -profile:v high " +
                        "-b:v {2}M -maxrate {3}M -bufsize {5}M -g {1} -bf 0 -flush_packets 1 -f h264 -",
                        monitorIndex, fps, bitrateMbps, maxrate, cursor, bufsize);
                }
                else if (tier == 2)
                {
                    tierName = "h264_mf";
                    args = string.Format(_inv,
                        "-hide_banner -loglevel error -fflags nobuffer " +
                        "-f lavfi -i ddagrab=output_idx={0}:framerate={1}:draw_mouse={4},hwdownload,format=bgra,format=nv12 " +
                        "-c:v h264_mf -rate_control cbr -b:v {2}M -g {1} -flush_packets 1 -f h264 -",
                        monitorIndex, fps, bitrateMbps, maxrate, cursor, bufsize);
                }
                else if (tier == 3)
                {
                    tierName = "h264_qsv";
                    args = string.Format(_inv,
                        "-hide_banner -loglevel error -fflags nobuffer " +
                        "-f lavfi -i ddagrab=output_idx={0}:framerate={1}:draw_mouse={4},hwdownload,format=bgra,format=nv12 " +
                        "-c:v h264_qsv -preset veryfast -b:v {2}M -maxrate {3}M -g {1} -bf 0 -flush_packets 1 -f h264 -",
                        monitorIndex, fps, bitrateMbps, maxrate, cursor, bufsize);
                }
                else if (tier == 4)
                {
                    tierName = "h264_amf";
                    args = string.Format(_inv,
                        "-hide_banner -loglevel error -fflags nobuffer " +
                        "-f lavfi -i ddagrab=output_idx={0}:framerate={1}:draw_mouse={4},hwdownload,format=bgra,format=nv12 " +
                        "-c:v h264_amf -usage ultralowlatency -rc cbr -b:v {2}M -maxrate {3}M -g {1} -bf 0 -flush_packets 1 -f h264 -",
                        monitorIndex, fps, bitrateMbps, maxrate, cursor, bufsize);
                }
                else
                {
                    tierName = "libx264";
                    args = string.Format(_inv,
                        "-hide_banner -loglevel error -fflags nobuffer " +
                        "-f lavfi -i ddagrab=output_idx={0}:framerate={1}:draw_mouse={4},hwdownload,format=bgra,format=yuv420p " +
                        "-c:v libx264 -preset ultrafast -tune zerolatency -b:v {2}M -maxrate {3}M -bufsize {5}M -g {1} -bf 0 -flush_packets 1 -f h264 -",
                        monitorIndex, fps, bitrateMbps, maxrate, cursor, bufsize);
                }

                var psi = new ProcessStartInfo(ffmpeg, args)
                {
                    UseShellExecute = false,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    CreateNoWindow = true
                };

                Process proc = null;
                try
                {
                    proc = Process.Start(psi);
                }
                catch (Exception ex)
                {
                    Console.Error.WriteLine("[Video] FFmpeg start failed (" + tierName + "): " + ex.Message);
                    proc = null;
                }

                if (proc == null)
                {
                    StartJpegStream(monitorIndex, Math.Min(fps, 60), 65, cursor);
                    return;
                }

                NativeWin32.AssignProcessToJob(proc);
                _ffmpegProc = proc;
                _activeEncoder = tierName;
                Console.WriteLine("[Video] Started " + tierName + ": monitor=" + monitorIndex +
                    " fps=" + fps + " bitrate=" + bitrateMbps + "M cursor=" + cursor);

                Task.Run(() => ReadFfmpegStderr(proc, gen));
                Task.Run(() => StreamAnnexBNals(proc, gen, tierName, monitorIndex, fps, bitrateMbps, cursor, tier, restartAttempt));
            }
        }

        private static void StopNvencStreamLocked()
        {
            Interlocked.Increment(ref _streamGen);
            Interlocked.Increment(ref _jpegGen);
            _ffmpegWanted = false;
            _jpegRunning = false;
            _currentFps = 0;
            _lastEncodeMs = 0;
            _activeEncoder = "none";
            _lastSps = null;
            _lastPps = null;

            Process proc = _ffmpegProc;
            _ffmpegProc = null;
            if (proc != null)
            {
                try
                {
                    if (!proc.HasExited)
                    {
                        proc.Kill();
                        proc.WaitForExit(1000);
                    }
                }
                catch { }
                try { proc.Dispose(); } catch { }
            }
        }

        private static void StopNvencStream()
        {
            lock (_ffmpegLock)
            {
                StopNvencStreamLocked();
            }
        }

        private static void ReadFfmpegStderr(Process proc, long gen)
        {
            try
            {
                string err;
                while ((err = proc.StandardError.ReadLine()) != null)
                {
                    if (Interlocked.Read(ref _streamGen) == gen)
                    {
                        Console.Error.WriteLine("[FFmpeg] " + err);
                    }
                }
            }
            catch { }
        }

        private static void StreamAnnexBNals(Process proc, long gen, string tierName, int monitorIndex, int fps, int bitrateMbps, int cursor, int tier, int restartAttempt)
        {
            bool gotAnyBytes = false;
            var runTimer = Stopwatch.StartNew();
            int frameCount = 0;
            var fpsTimer = Stopwatch.StartNew();

            try
            {
                Stream stdout = proc.StandardOutput.BaseStream;
                byte[] readBuf = new byte[65536];
                byte[] accBuf = new byte[262144];
                int accStart = 0;
                int accEnd = 0;
                int read;

                while (Interlocked.Read(ref _streamGen) == gen && (read = stdout.Read(readBuf, 0, readBuf.Length)) > 0)
                {
                    gotAnyBytes = true;

                    // Ensure room in accBuf using compaction + bounded growth
                    if (accEnd + read > accBuf.Length)
                    {
                        int unread = accEnd - accStart;
                        if (accStart > 0)
                        {
                            if (unread > 0) Buffer.BlockCopy(accBuf, accStart, accBuf, 0, unread);
                            accStart = 0;
                            accEnd = unread;
                        }

                        if (accEnd + read > accBuf.Length)
                        {
                            if (accEnd + read > MAX_ANNEXB_BUFFER)
                            {
                                Console.Error.WriteLine("[Video] Annex-B buffer exceeded 8 MB cap; resetting parser buffer.");
                                accStart = 0;
                                accEnd = 0;
                                if (read > accBuf.Length) continue;
                            }
                            else
                            {
                                int target = accBuf.Length;
                                while (target < accEnd + read && target < MAX_ANNEXB_BUFFER)
                                {
                                    target = Math.Min(MAX_ANNEXB_BUFFER, target * 2);
                                }
                                byte[] bigger = new byte[target];
                                if (accEnd > 0) Buffer.BlockCopy(accBuf, 0, bigger, 0, accEnd);
                                accBuf = bigger;
                            }
                        }
                    }

                    Buffer.BlockCopy(readBuf, 0, accBuf, accEnd, read);
                    accEnd += read;

                    EmitCompleteNals(accBuf, ref accStart, ref accEnd, gen, tierName, ref frameCount, fpsTimer);

                    if (accStart == accEnd)
                    {
                        accStart = 0;
                        accEnd = 0;
                    }
                    else if (accStart > accBuf.Length / 2)
                    {
                        int unread = accEnd - accStart;
                        Buffer.BlockCopy(accBuf, accStart, accBuf, 0, unread);
                        accStart = 0;
                        accEnd = unread;
                    }
                }
            }
            catch { }
            finally
            {
                try
                {
                    if (!proc.HasExited)
                    {
                        proc.Kill();
                        proc.WaitForExit(1000);
                    }
                }
                catch { }
                try { proc.Dispose(); } catch { }
            }

            if (Interlocked.Read(ref _streamGen) != gen || !_ffmpegWanted || _shuttingDown)
            {
                return;
            }

            _currentFps = 0;
            _lastEncodeMs = 0;

            if (!HasVideoViewer())
            {
                StopNvencStream();
                return;
            }

            if (!gotAnyBytes)
            {
                Console.WriteLine("[Video] Encoder tier " + tier + " (" + tierName + ") sikertelen -> valtas kovetkezo enkoderre...");
                StartNvencStream(monitorIndex, fps, bitrateMbps, cursor, tier + 1, 0);
                return;
            }

            // Mid-stream crash (e.g. UAC, display mode change, GPU reset): auto-restart with short backoff
            int nextAttempt = runTimer.ElapsedMilliseconds > 10000 ? 1 : (restartAttempt + 1);
            if (nextAttempt <= 5)
            {
                int backoffMs = Math.Min(3000, 250 * (1 << (nextAttempt - 1)));
                Console.WriteLine("[Video] " + tierName + " megszakadt stream kozben -> ujrainditas " + backoffMs + "ms mulva (#" + nextAttempt + ")...");
                int slept = 0;
                while (slept < backoffMs)
                {
                    if (Interlocked.Read(ref _streamGen) != gen || !_ffmpegWanted || _shuttingDown) return;
                    Thread.Sleep(50);
                    slept += 50;
                }
                if (Interlocked.Read(ref _streamGen) == gen && _ffmpegWanted && !_shuttingDown && HasVideoViewer())
                {
                    StartNvencStream(monitorIndex, fps, bitrateMbps, cursor, tier, nextAttempt);
                }
            }
            else
            {
                Console.Error.WriteLine("[Video] " + tierName + " tobbszor megszakadt -> valtas kovetkezo enkoderre.");
                BroadcastStreamError("Encoder " + tierName + " crashed repeatedly; switching fallback");
                StartNvencStream(monitorIndex, fps, bitrateMbps, cursor, tier + 1, 0);
            }
        }

        private static void EmitCompleteNals(byte[] acc, ref int accStart, ref int accEnd, long gen, string tierName, ref int frameCount, Stopwatch fpsTimer)
        {
            int firstStart = FindStartCode(acc, accStart, accEnd);
            if (firstStart < 0)
            {
                if (accEnd - accStart > 3) accStart = accEnd - 3;
                return;
            }
            accStart = firstStart;

            while (Interlocked.Read(ref _streamGen) == gen)
            {
                int avail = accEnd - accStart;
                if (avail < 4) break;

                int scLen = (acc[accStart] == 0 && acc[accStart + 1] == 0 && acc[accStart + 2] == 0 && acc[accStart + 3] == 1) ? 4 : 3;
                int next = FindStartCode(acc, accStart + scLen, accEnd);
                if (next < 0) break;

                int nalStart = accStart + scLen;
                int nalLen = next - nalStart;
                if (nalLen > 0)
                {
                    byte[] pkt = new byte[1 + nalLen];
                    pkt[0] = 0x01; // 0x01 = H.264 NAL
                    Buffer.BlockCopy(acc, nalStart, pkt, 1, nalLen);

                    int nalType = pkt[1] & 0x1F;
                    int priority = 0;
                    if (nalType == 7)
                    {
                        _lastSps = pkt;
                        priority = 2;
                    }
                    else if (nalType == 8)
                    {
                        _lastPps = pkt;
                        priority = 2;
                    }
                    else if (nalType == 5)
                    {
                        priority = 1;
                    }

                    if (nalType == 1 || nalType == 5)
                    {
                        _lastEncodeMs = tierName == "libx264" ? 6 : 2;
                        frameCount++;
                        if (fpsTimer.ElapsedMilliseconds >= 1000)
                        {
                            _currentFps = (int)Math.Round(frameCount * 1000.0 / fpsTimer.ElapsedMilliseconds);
                            frameCount = 0;
                            fpsTimer.Restart();
                        }
                    }

                    foreach (var c in _clients.Keys)
                    {
                        if (!c.IsClosed && c.Authenticated && c.Role == "ipad-video")
                        {
                            c.SendBinary(pkt, priority);
                        }
                    }
                }
                accStart = next;
            }
        }

        private static int FindStartCode(byte[] data, int startIndex, int endExclusive)
        {
            int limit = endExclusive - 3;
            for (int i = startIndex; i <= limit; i++)
            {
                if (data[i] == 0 && data[i + 1] == 0)
                {
                    if (data[i + 2] == 1) return i;
                    if (i + 3 < endExclusive && data[i + 2] == 0 && data[i + 3] == 1) return i;
                }
            }
            return -1;
        }

        private static void ReleaseClientInputs(WsClient client)
        {
            ushort[] keysToRelease;
            string[] buttonsToRelease;
            bool penWasActive;

            lock (client.InputStateLock)
            {
                keysToRelease = new ushort[client.HeldKeys.Count];
                client.HeldKeys.CopyTo(keysToRelease);
                client.HeldKeys.Clear();

                buttonsToRelease = new string[client.HeldMouseButtons.Count];
                client.HeldMouseButtons.CopyTo(buttonsToRelease);
                client.HeldMouseButtons.Clear();

                penWasActive = client.PenActive;
                client.PenActive = false;
            }

            for (int i = 0; i < keysToRelease.Length; i++)
            {
                try { NativeWin32.SendKey(keysToRelease[i], true); } catch { }
            }
            for (int i = 0; i < buttonsToRelease.Length; i++)
            {
                try { NativeWin32.ReleaseMouseButton(buttonsToRelease[i]); } catch { }
            }
            if (penWasActive)
            {
                try { NativeWin32.ReleasePen(); } catch { }
            }
        }

        private static void RemoveAndCleanupClient(WsClient client)
        {
            byte unused;
            bool removed = _clients.TryRemove(client, out unused);
            client.Close();
            ReleaseClientInputs(client);

            if (removed && client.Role == "ipad-video" && !HasVideoViewer())
            {
                Console.WriteLine("[Video] Utolso ipad-video kliens lecsatlakozott -> video stream leallitasa.");
                StopNvencStream();
            }
        }

        private static void Shutdown()
        {
            if (Interlocked.Exchange(ref _shutdownDone, 1) != 0) return;
            _shuttingDown = true;

            try { BonjourAdvertiser.Stop(); } catch { }
            try { StopNvencStream(); } catch { }
            try { if (_listener != null) _listener.Stop(); } catch { }

            foreach (var c in _clients.Keys)
            {
                try { ReleaseClientInputs(c); } catch { }
                try { c.Close(); } catch { }
            }
            _clients.Clear();

            try { NativeWin32.Shutdown(); } catch { }
        }

        private static void Main(string[] args)
        {
            _ctrlHandler = (ctrlType) =>
            {
                Shutdown();
                Environment.Exit(0);
                return true;
            };
            SetConsoleCtrlHandler(_ctrlHandler, true);
            AppDomain.CurrentDomain.ProcessExit += (s, e) => Shutdown();

            int port = 8080;
            string customPin = null;

            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i] ?? "";
                if (a.Equals("--no-pin", StringComparison.OrdinalIgnoreCase))
                {
                    _noPin = true;
                }
                else if (a.StartsWith("--pin=", StringComparison.OrdinalIgnoreCase))
                {
                    string p = a.Substring(6).Trim();
                    if (!string.IsNullOrEmpty(p)) customPin = p;
                }
                else if (a.StartsWith("--port=", StringComparison.OrdinalIgnoreCase))
                {
                    int parsed;
                    if (int.TryParse(a.Substring(7).Trim(), out parsed) && parsed >= 1 && parsed <= 65535)
                    {
                        port = parsed;
                    }
                    else
                    {
                        Console.Error.WriteLine("[CLI] Ervenytelen --port ertek, marad: " + port);
                    }
                }
                else if (i == 0 && !a.StartsWith("-"))
                {
                    int parsed;
                    if (int.TryParse(a.Trim(), out parsed) && parsed >= 1 && parsed <= 65535)
                    {
                        port = parsed;
                    }
                    else
                    {
                        Console.Error.WriteLine("[CLI] Ervenytelen port argumentum (" + a + "), marad: " + port);
                    }
                }
            }

            _sessionPin = _noPin ? "" : (!string.IsNullOrEmpty(customPin) ? customPin : GeneratePin());

            NativeWin32.Init();
            _monitors = NativeWin32.RefreshMonitors();

            _listener = new TcpListener(IPAddress.Any, port);
            try
            {
                _listener.Start();
            }
            catch (SocketException)
            {
                Console.Error.WriteLine("[HIBA] A(z) " + port + " port mar foglalt (valoszinuleg fut egy korabbi iPadTollPortable.exe).");
                Console.Error.WriteLine("Leallitashoz futtasd: taskkill /F /IM iPadTollPortable.exe");
                Shutdown();
                if (!Console.IsInputRedirected) Console.ReadLine();
                return;
            }

            Console.WriteLine("==================================================");
            Console.WriteLine(" iPad Toll Portable Host (100% Nativ, 0 Bongeszo)");
            Console.WriteLine("==================================================");
            Console.WriteLine(" Port: " + port);
            if (_noPin)
            {
                Console.WriteLine(" Parositasi PIN: KIKAPCSOLVA (--no-pin)");
            }
            else
            {
                Console.WriteLine(" Parositasi PIN: " + _sessionPin);
            }
            foreach (var ip in GetLanIps())
            {
                Console.WriteLine(" iPad App IP: " + ip);
            }
            BonjourAdvertiser.Start(port);
            Console.WriteLine(" Kilepeshez nyomd meg a Ctrl+C vagy Ctrl+Q kombinaciot, vagy zard be az ablakot.");
            Console.WriteLine("==================================================");

            // Listen for Ctrl+Q only in background (never bare Q or Esc, so iPad shortcuts cannot self-kill host)
            if (!Console.IsInputRedirected)
            {
                Task.Run(() =>
                {
                    try
                    {
                        while (!_shuttingDown)
                        {
                            var key = Console.ReadKey(true);
                            if (key.Key == ConsoleKey.Q && (key.Modifiers & ConsoleModifiers.Control) != 0)
                            {
                                Console.WriteLine("Leallitas...");
                                Shutdown();
                                Environment.Exit(0);
                            }
                        }
                    }
                    catch { }
                });
            }

            while (!_shuttingDown)
            {
                try
                {
                    TcpClient tcp = _listener.AcceptTcpClient();
                    tcp.NoDelay = true;
                    Task.Run(() => HandleConnection(tcp));
                }
                catch (ObjectDisposedException)
                {
                    if (_shuttingDown) break;
                }
                catch (SocketException ex)
                {
                    if (_shuttingDown) break;
                    Console.Error.WriteLine("[Net] AcceptTcpClient hiba: " + ex.Message);
                    Thread.Sleep(50);
                }
                catch (Exception ex)
                {
                    if (_shuttingDown) break;
                    Console.Error.WriteLine("[Net] Accept hiba: " + ex.Message);
                    Thread.Sleep(50);
                }
            }

            Shutdown();
        }

        private static bool IsVirtualOrFilteredAdapter(NetworkInterface ni)
        {
            if (ni.NetworkInterfaceType == NetworkInterfaceType.Loopback ||
                ni.NetworkInterfaceType == NetworkInterfaceType.Tunnel)
            {
                return true;
            }
            string text = ((ni.Name ?? "") + " " + (ni.Description ?? "")).ToLowerInvariant();
            string[] virtualMarkers = new[]
            {
                "virtual", "vmware", "vbox", "virtualbox", "hyper-v", "vethernet",
                "wsl", "docker", "tailscale", "zerotier", "loopback", "pseudo",
                "tap-windows", "wintun", "wireguard", "bluetooth", "teredo", "isatap"
            };
            for (int i = 0; i < virtualMarkers.Length; i++)
            {
                if (text.Contains(virtualMarkers[i])) return true;
            }
            return false;
        }

        private static bool IsApipa(IPAddress addr)
        {
            byte[] b = addr.GetAddressBytes();
            return b.Length == 4 && b[0] == 169 && b[1] == 254;
        }

        private static List<string> GetLanIps()
        {
            var physical = new List<string>();
            var fallback = new List<string>();
            try
            {
                foreach (NetworkInterface ni in NetworkInterface.GetAllNetworkInterfaces())
                {
                    try
                    {
                        if (ni.OperationalStatus != OperationalStatus.Up) continue;
                        if (ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                        bool isVirtual = IsVirtualOrFilteredAdapter(ni);

                        foreach (UnicastIPAddressInformation ua in ni.GetIPProperties().UnicastAddresses)
                        {
                            if (ua.Address.AddressFamily != AddressFamily.InterNetwork || IPAddress.IsLoopback(ua.Address)) continue;
                            string ip = ua.Address.ToString();
                            if (!isVirtual && !IsApipa(ua.Address))
                            {
                                if (!physical.Contains(ip)) physical.Add(ip);
                            }
                            else
                            {
                                if (!fallback.Contains(ip)) fallback.Add(ip);
                            }
                        }
                    }
                    catch { }
                }
            }
            catch { }

            return physical.Count > 0 ? physical : fallback;
        }

        private static void WriteHttpResponse(Stream stream, string statusLine, string body)
        {
            byte[] bodyBytes = Encoding.UTF8.GetBytes(body);
            byte[] headBytes = Encoding.UTF8.GetBytes(
                "HTTP/1.1 " + statusLine + "\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: " +
                bodyBytes.Length + "\r\nConnection: close\r\n\r\n");
            byte[] combined = new byte[headBytes.Length + bodyBytes.Length];
            Buffer.BlockCopy(headBytes, 0, combined, 0, headBytes.Length);
            Buffer.BlockCopy(bodyBytes, 0, combined, headBytes.Length, bodyBytes.Length);
            stream.Write(combined, 0, combined.Length);
            stream.Flush();
        }

        private static bool IsValidWebSocketKey(string wsKey)
        {
            if (string.IsNullOrEmpty(wsKey)) return false;
            try
            {
                byte[] decoded = Convert.FromBase64String(wsKey);
                return decoded.Length == 16;
            }
            catch
            {
                return false;
            }
        }

        private static void HandleConnection(TcpClient tcp)
        {
            if (Interlocked.Increment(ref _activeConnections) > MAX_CONNECTIONS)
            {
                Interlocked.Decrement(ref _activeConnections);
                try
                {
                    using (NetworkStream s = tcp.GetStream())
                    {
                        s.WriteTimeout = 1000;
                        WriteHttpResponse(s, "503 Service Unavailable", "Too many concurrent connections.");
                    }
                }
                catch { }
                try { tcp.Close(); } catch { }
                return;
            }

            try
            {
                tcp.ReceiveTimeout = HANDSHAKE_TIMEOUT_MS;
                tcp.SendTimeout = SEND_TIMEOUT_MS;
                NetworkStream stream = tcp.GetStream();
                stream.ReadTimeout = HANDSHAKE_TIMEOUT_MS;
                stream.WriteTimeout = SEND_TIMEOUT_MS;

                var readStream = new BufferedStream(stream, 8192);
                string headerText = ReadHttpHeader(readStream);
                if (string.IsNullOrEmpty(headerText))
                {
                    tcp.Close();
                    return;
                }

                string[] lines = headerText.Split(new[] { "\r\n" }, StringSplitOptions.None);
                if (lines.Length == 0 || !lines[0].StartsWith("GET ", StringComparison.Ordinal))
                {
                    WriteHttpResponse(stream, "405 Method Not Allowed", "Method Not Allowed");
                    tcp.Close();
                    return;
                }

                string wsKey = null;
                string upgradeHdr = null;
                string connectionHdr = null;
                string wsVersion = null;
                bool hasOrigin = false;

                for (int i = 1; i < lines.Length; i++)
                {
                    string line = lines[i];
                    int colon = line.IndexOf(':');
                    if (colon <= 0) continue;
                    string name = line.Substring(0, colon).Trim();
                    string val = line.Substring(colon + 1).Trim();

                    if (name.Equals("Origin", StringComparison.OrdinalIgnoreCase))
                    {
                        hasOrigin = true;
                    }
                    else if (name.Equals("Sec-WebSocket-Key", StringComparison.OrdinalIgnoreCase))
                    {
                        wsKey = val;
                    }
                    else if (name.Equals("Upgrade", StringComparison.OrdinalIgnoreCase))
                    {
                        upgradeHdr = val;
                    }
                    else if (name.Equals("Connection", StringComparison.OrdinalIgnoreCase))
                    {
                        connectionHdr = val;
                    }
                    else if (name.Equals("Sec-WebSocket-Version", StringComparison.OrdinalIgnoreCase))
                    {
                        wsVersion = val;
                    }
                }

                bool wantsUpgrade = wsKey != null ||
                    (upgradeHdr != null && upgradeHdr.IndexOf("websocket", StringComparison.OrdinalIgnoreCase) >= 0);

                if (wantsUpgrade)
                {
                    if (hasOrigin)
                    {
                        Console.Error.WriteLine("[Security] Rejected WebSocket upgrade with Origin header (CSWSH blocked).");
                        WriteHttpResponse(stream, "403 Forbidden", "Forbidden: browser Origin header is not permitted.");
                        tcp.Close();
                        return;
                    }

                    bool upgradeOk = upgradeHdr != null && upgradeHdr.Equals("websocket", StringComparison.OrdinalIgnoreCase);
                    bool connOk = connectionHdr != null && connectionHdr.IndexOf("upgrade", StringComparison.OrdinalIgnoreCase) >= 0;
                    bool versionOk = wsVersion == null || wsVersion == "13";

                    if (!upgradeOk || !connOk || !IsValidWebSocketKey(wsKey) || !versionOk)
                    {
                        WriteHttpResponse(stream, "400 Bad Request", "Invalid WebSocket upgrade headers.");
                        tcp.Close();
                        return;
                    }

                    // Clear handshake read timeout for live WebSocket session
                    tcp.ReceiveTimeout = 0;
                    stream.ReadTimeout = Timeout.Infinite;
                    HandleWebSocket(tcp, stream, readStream, wsKey);
                }
                else
                {
                    WriteHttpResponse(stream, "200 OK", "iPad Toll Portable Host fut. Csatlakozz a nativ iPad appbol!");
                    tcp.Close();
                }
            }
            catch
            {
                try { tcp.Close(); } catch { }
            }
            finally
            {
                Interlocked.Decrement(ref _activeConnections);
            }
        }

        private static string ReadHttpHeader(Stream stream)
        {
            var buf = new List<byte>(1024);
            int b;
            while ((b = stream.ReadByte()) != -1)
            {
                buf.Add((byte)b);
                int n = buf.Count;
                if (n >= 4 && buf[n - 4] == '\r' && buf[n - 3] == '\n' && buf[n - 2] == '\r' && buf[n - 1] == '\n')
                {
                    return Encoding.UTF8.GetString(buf.ToArray());
                }
                if (n > 16384) break;
            }
            return null;
        }

        private static void HandleWebSocket(TcpClient tcp, NetworkStream stream, Stream readStream, string wsKey)
        {
            byte[] hash;
            using (SHA1 sha1 = SHA1.Create())
            {
                hash = sha1.ComputeHash(Encoding.UTF8.GetBytes(wsKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"));
            }
            string accept = Convert.ToBase64String(hash);
            byte[] resp = Encoding.UTF8.GetBytes(
                "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept + "\r\n\r\n");
            stream.Write(resp, 0, resp.Length);
            stream.Flush();

            var client = new WsClient(tcp, stream, _noPin, RemoveAndCleanupClient);
            _clients.TryAdd(client, 0);

            MemoryStream fragBuf = null;
            int fragOpcode = 0;

            try
            {
                while (!client.IsClosed && tcp.Connected)
                {
                    int b0 = readStream.ReadByte();
                    int b1 = readStream.ReadByte();
                    if (b0 < 0 || b1 < 0) break;

                    bool fin = (b0 & 0x80) != 0;
                    int rsv = b0 & 0x70;
                    int opcode = b0 & 0x0F;
                    bool masked = (b1 & 0x80) != 0;
                    ulong ulen = (ulong)(b1 & 0x7F);

                    if (rsv != 0 || !masked)
                    {
                        client.SendClose(1002, "Protocol error");
                        break;
                    }

                    if (ulen == 126)
                    {
                        byte[] ext = ReadExact(readStream, 2);
                        ulen = (ulong)((ext[0] << 8) | ext[1]);
                    }
                    else if (ulen == 127)
                    {
                        byte[] ext = ReadExact(readStream, 8);
                        if ((ext[0] & 0x80) != 0)
                        {
                            client.SendClose(1002, "Invalid 64-bit length");
                            break;
                        }
                        ulen = 0;
                        for (int i = 0; i < 8; i++) ulen = (ulen << 8) | ext[i];
                    }

                    bool isControl = (opcode & 0x08) != 0;
                    if (isControl)
                    {
                        if (!fin || ulen > 125)
                        {
                            client.SendClose(1002, "Invalid control frame");
                            break;
                        }
                        if (opcode != 0x8 && opcode != 0x9 && opcode != 0xA)
                        {
                            client.SendClose(1002, "Unknown control opcode");
                            break;
                        }
                    }
                    else
                    {
                        if (opcode != 0x0 && opcode != 0x1 && opcode != 0x2)
                        {
                            client.SendClose(1002, "Unknown data opcode");
                            break;
                        }
                        if (ulen > (ulong)MAX_WS_PAYLOAD)
                        {
                            client.SendClose(1009, "Payload too large");
                            break;
                        }
                    }

                    byte[] mask = ReadExact(readStream, 4);
                    int len = (int)ulen;
                    byte[] payload = len > 0 ? ReadExact(readStream, len) : new byte[0];
                    for (int i = 0; i < payload.Length; i++) payload[i] ^= mask[i & 3];

                    if (opcode == 0x8)
                    {
                        client.SendClose(1000, "");
                        break;
                    }
                    if (opcode == 0x9)
                    {
                        client.SendPong(payload);
                        continue;
                    }
                    if (opcode == 0xA)
                    {
                        continue;
                    }

                    // Data frame handling with RFC 6455 fragmentation reassembly
                    if (opcode == 0x0)
                    {
                        if (fragBuf == null)
                        {
                            client.SendClose(1002, "Unexpected continuation frame");
                            break;
                        }
                        if (fragBuf.Length + payload.Length > MAX_WS_PAYLOAD)
                        {
                            client.SendClose(1009, "Fragmented message too large");
                            break;
                        }
                        if (payload.Length > 0) fragBuf.Write(payload, 0, payload.Length);
                        if (fin)
                        {
                            byte[] assembled = fragBuf.ToArray();
                            int assembledOpcode = fragOpcode;
                            fragBuf.Dispose();
                            fragBuf = null;
                            fragOpcode = 0;

                            if (assembledOpcode == 0x1)
                            {
                                string msg = Encoding.UTF8.GetString(assembled);
                                SafeProcessWsMessage(client, msg);
                            }
                        }
                    }
                    else
                    {
                        if (fragBuf != null)
                        {
                            client.SendClose(1002, "Interleaved data frame");
                            break;
                        }
                        if (!fin)
                        {
                            fragOpcode = opcode;
                            fragBuf = new MemoryStream(Math.Max(256, payload.Length));
                            if (payload.Length > 0) fragBuf.Write(payload, 0, payload.Length);
                        }
                        else if (opcode == 0x1)
                        {
                            string msg = Encoding.UTF8.GetString(payload);
                            SafeProcessWsMessage(client, msg);
                        }
                    }
                }
            }
            catch { }
            finally
            {
                if (fragBuf != null)
                {
                    try { fragBuf.Dispose(); } catch { }
                }
                RemoveAndCleanupClient(client);
            }
        }

        private static byte[] ReadExact(Stream stream, int count)
        {
            byte[] buf = new byte[count];
            int read = 0;
            while (read < count)
            {
                int n = stream.Read(buf, read, count - read);
                if (n <= 0) throw new EndOfStreamException();
                read += n;
            }
            return buf;
        }

        private static void SafeProcessWsMessage(WsClient client, string raw)
        {
            try
            {
                ProcessWsMessage(client, raw);
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine("[WS] Message error: " + ex.Message);
            }
        }

        private static void ProcessWsMessage(WsClient client, string raw)
        {
            if (string.IsNullOrEmpty(raw)) return;

            if (raw.StartsWith("p,", StringComparison.Ordinal))
            {
                if (!client.Authenticated) return;
                string[] p = raw.Split(',');
                if (p.Length >= 10)
                {
                    string st = p[1];
                    double nx, ny, pr;
                    int tx, ty, tw, mi;
                    if (!double.TryParse(p[2], NumberStyles.Float, _inv, out nx) || !IsFinite(nx)) return;
                    if (!double.TryParse(p[3], NumberStyles.Float, _inv, out ny) || !IsFinite(ny)) return;
                    if (!double.TryParse(p[4], NumberStyles.Float, _inv, out pr) || !IsFinite(pr)) return;
                    if (!int.TryParse(p[5], NumberStyles.Integer, _inv, out tx)) return;
                    if (!int.TryParse(p[6], NumberStyles.Integer, _inv, out ty)) return;
                    if (!int.TryParse(p[7], NumberStyles.Integer, _inv, out tw)) return;
                    bool br = p[8] == "1";
                    if (!int.TryParse(p[9], NumberStyles.Integer, _inv, out mi)) return;
                    bool er = p.Length >= 11 && p[10] == "1";

                    if (st == "down" || st == "move" || st == "hover")
                    {
                        lock (client.InputStateLock) { client.PenActive = true; }
                    }
                    else if (st == "leave")
                    {
                        lock (client.InputStateLock) { client.PenActive = false; }
                    }

                    NativeWin32.SendPen(st, nx, ny, pr, tx, ty, tw, br, er, mi);
                }
                return;
            }

            if (raw.StartsWith("k,", StringComparison.Ordinal))
            {
                if (!client.Authenticated) return;
                string[] p = raw.Split(',');
                if (p.Length >= 3)
                {
                    if (p[1] == "down")
                    {
                        ushort vk;
                        if (!ushort.TryParse(p[2], NumberStyles.Integer, _inv, out vk)) return;
                        lock (client.InputStateLock) { client.HeldKeys.Add(vk); }
                        NativeWin32.SendKey(vk, false);
                    }
                    else if (p[1] == "up")
                    {
                        ushort vk;
                        if (!ushort.TryParse(p[2], NumberStyles.Integer, _inv, out vk)) return;
                        lock (client.InputStateLock) { client.HeldKeys.Remove(vk); }
                        NativeWin32.SendKey(vk, true);
                    }
                    else if (p[1] == "tap" || p[1] == "tap_at")
                    {
                        string[] rawVks = p[2].Split('+');
                        if (rawVks.Length == 0 || rawVks.Length > 8) return;
                        var vks = new ushort[rawVks.Length];
                        for (int i = 0; i < rawVks.Length; i++)
                        {
                            ushort vk;
                            if (!ushort.TryParse(rawVks[i], NumberStyles.Integer, _inv, out vk)) return;
                            vks[i] = vk;
                        }
                        NativeWin32.SendKeyCombo(vks, p[1] == "tap_at");
                    }
                }
                return;
            }

            if (raw.StartsWith("m,", StringComparison.Ordinal))
            {
                if (!client.Authenticated) return;
                string[] p = raw.Split(',');
                if (p.Length >= 3 && p[1] == "wheel")
                {
                    int delta;
                    if (!int.TryParse(p[2], NumberStyles.Integer, _inv, out delta)) return;
                    if (p.Length >= 6)
                    {
                        double nx, ny;
                        int mon;
                        if (!double.TryParse(p[3], NumberStyles.Float, _inv, out nx) || !IsFinite(nx)) return;
                        if (!double.TryParse(p[4], NumberStyles.Float, _inv, out ny) || !IsFinite(ny)) return;
                        if (!int.TryParse(p[5], NumberStyles.Integer, _inv, out mon)) return;
                        NativeWin32.SendMouseWheel(delta, true, nx, ny, mon);
                    }
                    else
                    {
                        NativeWin32.SendMouseWheel(delta, false, 0, 0, 0);
                    }
                }
                else if (p.Length >= 5 && p[1] == "move")
                {
                    double nx, ny;
                    int mon;
                    if (!double.TryParse(p[2], NumberStyles.Float, _inv, out nx) || !IsFinite(nx)) return;
                    if (!double.TryParse(p[3], NumberStyles.Float, _inv, out ny) || !IsFinite(ny)) return;
                    if (!int.TryParse(p[4], NumberStyles.Integer, _inv, out mon)) return;
                    NativeWin32.SendMouse("move", "", nx, ny, mon, 0);
                }
                else if (p.Length >= 6 && (p[1] == "down" || p[1] == "up"))
                {
                    string btn = p[2];
                    if (btn != "left" && btn != "right" && btn != "middle") return;
                    double nx, ny;
                    int mon;
                    if (!double.TryParse(p[3], NumberStyles.Float, _inv, out nx) || !IsFinite(nx)) return;
                    if (!double.TryParse(p[4], NumberStyles.Float, _inv, out ny) || !IsFinite(ny)) return;
                    if (!int.TryParse(p[5], NumberStyles.Integer, _inv, out mon)) return;

                    lock (client.InputStateLock)
                    {
                        if (p[1] == "down") client.HeldMouseButtons.Add(btn);
                        else client.HeldMouseButtons.Remove(btn);
                    }
                    NativeWin32.SendMouse(p[1], btn, nx, ny, mon, 0);
                }
                return;
            }

            // JSON signaling (auth, register, start-nvenc, stop-nvenc, ping)
            Match mType = Regex.Match(raw, "\"type\"\\s*:\\s*\"([^\"]+)\"");
            if (!mType.Success) return;
            string type = mType.Groups[1].Value;

            if (type == "auth")
            {
                if (_noPin || client.Authenticated)
                {
                    client.Authenticated = true;
                    client.FailedAuthAttempts = 0;
                    client.SendText("{\"type\":\"auth-ok\"}");
                    return;
                }

                Match mPin = Regex.Match(raw, "\"pin\"\\s*:\\s*\"([^\"]*)\"");
                string provided = mPin.Success ? mPin.Groups[1].Value.Trim() : "";

                if (FixedTimeEquals(provided, _sessionPin))
                {
                    client.Authenticated = true;
                    client.FailedAuthAttempts = 0;
                    client.SendText("{\"type\":\"auth-ok\"}");
                    Console.WriteLine("[Auth] Kliens hitelesitve.");
                }
                else
                {
                    client.FailedAuthAttempts++;
                    Console.Error.WriteLine("[Auth] Hibas PIN probalkozas (" + client.FailedAuthAttempts + "/5).");
                    if (client.FailedAuthAttempts >= 5)
                    {
                        client.SendFrame(0x81, Encoding.UTF8.GetBytes("{\"type\":\"auth-fail\",\"msg\":\"Invalid PIN\"}"));
                        client.SendClose(1008, "Too many failed auth attempts");
                        client.Close();
                    }
                    else
                    {
                        client.SendText("{\"type\":\"auth-fail\",\"msg\":\"Invalid PIN\"}");
                    }
                }
                return;
            }

            if (!client.Authenticated)
            {
                client.SendText("{\"type\":\"auth-fail\",\"msg\":\"Authentication required\"}");
                return;
            }

            if (type == "register")
            {
                Match mRole = Regex.Match(raw, "\"role\"\\s*:\\s*\"([^\"]+)\"");
                if (mRole.Success) client.Role = mRole.Groups[1].Value;

                _monitors = NativeWin32.RefreshMonitors();
                var escapedMons = new string[_monitors.Length];
                for (int i = 0; i < _monitors.Length; i++) escapedMons[i] = JsonEscape(_monitors[i]);
                client.SendText("{\"type\":\"monitors\",\"monitors\":[\"" + string.Join("\",\"", escapedMons) + "\"]}");
                Console.WriteLine("[WS] Registered: " + client.Role);

                if (client.Role == "ipad-video" && _ffmpegWanted)
                {
                    byte[] sps = _lastSps;
                    byte[] pps = _lastPps;
                    if (sps != null) client.SendBinary(sps, 2);
                    if (pps != null) client.SendBinary(pps, 2);
                }
            }
            else if (type == "start-nvenc")
            {
                int mon = 0;
                int fps = 60;
                int mbps = 30;
                int cursor = 0;

                Match mMon = Regex.Match(raw, "\"monitor\"\\s*:\\s*(-?\\d+)");
                Match mFps = Regex.Match(raw, "\"fps\"\\s*:\\s*(-?\\d+)");
                Match mMbps = Regex.Match(raw, "\"mbps\"\\s*:\\s*(-?\\d+)");
                Match mCur = Regex.Match(raw, "\"cursor\"\\s*:\\s*(0|1|true|false)", RegexOptions.IgnoreCase);

                if (mMon.Success) int.TryParse(mMon.Groups[1].Value, NumberStyles.Integer, _inv, out mon);
                if (mFps.Success) int.TryParse(mFps.Groups[1].Value, NumberStyles.Integer, _inv, out fps);
                if (mMbps.Success) int.TryParse(mMbps.Groups[1].Value, NumberStyles.Integer, _inv, out mbps);
                if (mCur.Success)
                {
                    string cv = mCur.Groups[1].Value;
                    cursor = (cv == "1" || cv.Equals("true", StringComparison.OrdinalIgnoreCase)) ? 1 : 0;
                }

                StartNvencStream(mon, fps, mbps, cursor, 0, 0);
            }
            else if (type == "stop-nvenc")
            {
                StopNvencStream();
            }
            else if (type == "ping")
            {
                Match mT = Regex.Match(raw, "\"t\"\\s*:\\s*([0-9]+(?:\\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)");
                string tVal = "0";
                double tNum;
                if (mT.Success && double.TryParse(mT.Groups[1].Value, NumberStyles.Float, _inv, out tNum) && IsFinite(tNum))
                {
                    tVal = mT.Groups[1].Value;
                }
                client.SendText("{\"type\":\"pong\",\"t\":" + tVal +
                    ",\"encMs\":" + _lastEncodeMs +
                    ",\"fps\":" + _currentFps +
                    ",\"encoder\":\"" + JsonEscape(_activeEncoder) + "\"}");
            }
        }
    }
}
