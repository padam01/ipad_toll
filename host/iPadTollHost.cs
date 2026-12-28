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

        [DllImport("user32.dll")]
        private static extern uint MapVirtualKey(uint uCode, uint uMapType);

        private static readonly object _lock = new object();
        private static IntPtr _device = IntPtr.Zero;
        private static uint _frameId = 1;
        private static readonly List<RECT> _monitors = new List<RECT>();
        private static bool _wasDown = false;
        private static bool _inRange = false;
        private static uint _errCount = 0;
        private static double _lastPenNx = 0.5;
        private static double _lastPenNy = 0.5;
        private static int _lastPenMon = 0;
        private static bool _hasLastPen = false;

        public static void Init()
        {
            try { SetProcessDpiAwarenessContext(new IntPtr(-4)); } catch { }
            RefreshMonitors();
            _device = CreateSyntheticPointerDevice(PT_PEN, 1, POINTER_FEEDBACK_DEFAULT);
            if (_device == IntPtr.Zero)
            {
                int err = Marshal.GetLastWin32Error();
                Console.Error.WriteLine("[PenInjector] CreateSyntheticPointerDevice failed, Win32=" + err);
            }
        }

        public static string[] RefreshMonitors()
        {
            lock (_lock)
            {
                _monitors.Clear();
                EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr hMon, IntPtr hdc, ref RECT rect, IntPtr data) =>
                {
                    _monitors.Add(rect);
                    return true;
                }, IntPtr.Zero);

                var res = new string[_monitors.Count];
                for (int i = 0; i < _monitors.Count; i++)
                {
                    var r = _monitors[i];
                    res[i] = i + ":" + (r.Right - r.Left) + "x" + (r.Bottom - r.Top) + "@" + r.Left + "," + r.Top;
                }
                return res;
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
            return new POINT
            {
                X = mon.Left + (int)Math.Round(nx * (mon.Right - mon.Left - 1)),
                Y = mon.Top + (int)Math.Round(ny * (mon.Bottom - mon.Top - 1))
            };
        }

        public static void SendPen(string state, double nx, double ny, double pressure, int tiltX, int tiltY, int twist, bool barrel, bool eraser, int monitorIndex)
        {
            lock (_lock)
            {
                if (_device == IntPtr.Zero || _monitors.Count == 0) return;

                if (state != "leave")
                {
                    _lastPenNx = nx;
                    _lastPenNy = ny;
                    _lastPenMon = monitorIndex;
                    _hasLastPen = true;
                }

                POINT pt = MapToMonitor(nx, ny, monitorIndex);
                uint flags = POINTER_FLAG_PRIMARY | POINTER_FLAG_CONFIDENCE;
                uint pVal = 0;

                if (state == "hover")
                {
                    if (_wasDown)
                    {
                        flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_UP;
                        _wasDown = false;
                        _inRange = true;
                    }
                    else
                    {
                        if (!_inRange) flags |= POINTER_FLAG_NEW;
                        flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_UPDATE;
                        _inRange = true;
                    }
                }
                else if (state == "down" || (state == "move" && !_wasDown))
                {
                    if (!_inRange) flags |= POINTER_FLAG_NEW;
                    flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT | POINTER_FLAG_FIRSTBUTTON | POINTER_FLAG_DOWN;
                    _wasDown = true;
                    _inRange = true;
                    pVal = (uint)Math.Max(1, Math.Min(1024, (int)Math.Round(pressure * 1024.0)));
                }
                else if (state == "move")
                {
                    flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT | POINTER_FLAG_FIRSTBUTTON | POINTER_FLAG_UPDATE;
                    pVal = (uint)Math.Max(1, Math.Min(1024, (int)Math.Round(pressure * 1024.0)));
                }
                else if (state == "up")
                {
                    if (!_wasDown) return;
                    flags |= POINTER_FLAG_INRANGE | POINTER_FLAG_UP;
                    _wasDown = false;
                    _inRange = true;
                }
                else // "leave"
                {
                    if (!_inRange && !_wasDown) return;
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
                }

                uint pFlags = PEN_FLAG_NONE;
                if (barrel) pFlags |= PEN_FLAG_BARREL;
                if (eraser) pFlags |= (PEN_FLAG_INVERTED | PEN_FLAG_ERASER);

                var info = new POINTER_TYPE_INFO[1];
                info[0].type = PT_PEN;
                info[0].penInfo.pointerInfo.pointerType = PT_PEN;
                info[0].penInfo.pointerInfo.pointerId = 0;
                info[0].penInfo.pointerInfo.frameId = _frameId++;
                info[0].penInfo.pointerInfo.pointerFlags = flags;
                info[0].penInfo.pointerInfo.ptPixelLocation = pt;
                info[0].penInfo.pointerInfo.ptPixelLocationRaw = pt;
                info[0].penInfo.pointerInfo.dwTime = 0;
                info[0].penInfo.pointerInfo.PerformanceCount = 0;
                info[0].penInfo.pointerInfo.ButtonChangeType = 0;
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
                        Console.Error.WriteLine("[PenInjector] InjectSyntheticPointerInput failed, Win32=" + Marshal.GetLastWin32Error());
                    }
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
            inp[0].ki.wScan = (ushort)MapVirtualKey(vk, 0);
            inp[0].ki.dwFlags = (isUp ? KEYEVENTF_KEYUP : 0) | (IsExtendedKey(vk) ? KEYEVENTF_EXTENDEDKEY : 0);
            SendInput(1, inp, Marshal.SizeOf(typeof(INPUT)));
        }

        public static void SendKeyCombo(ushort[] vks)
        {
            if (vks == null || vks.Length == 0) return;
            Task.Run(() =>
            {
                if (_hasLastPen)
                {
                    SendMouse("move", "", _lastPenNx, _lastPenNy, _lastPenMon, 0);
                    Thread.Sleep(10);
                }
                for (int i = 0; i < vks.Length; i++)
                {
                    SendKey(vks[i], false);
                    Thread.Sleep(15);
                }
                Thread.Sleep(25);
                for (int i = vks.Length - 1; i >= 0; i--)
                {
                    SendKey(vks[i], true);
                    Thread.Sleep(15);
                }
            });
        }

        public static void SendMouse(string action, string button, double nx, double ny, int monitorIndex, int wheelDelta)
        {
            lock (_lock)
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
    }

    internal sealed class WsClient
    {
        public TcpClient Tcp;
        public NetworkStream Stream;
        public string Role = "";
        private readonly object _writeLock = new object();

        public void SendText(string text)
        {
            SendFrame(0x81, Encoding.UTF8.GetBytes(text));
        }

        public void SendBinary(byte[] payload)
        {
            SendFrame(0x82, payload);
        }

        private void SendFrame(byte opcodeByte, byte[] payload)
        {
            int len = payload.Length;
            byte[] header;
            if (len < 126)
            {
                header = new byte[] { opcodeByte, (byte)len };
            }
            else if (len < 65536)
            {
                header = new byte[] { opcodeByte, 126, (byte)(len >> 8), (byte)(len & 0xFF) };
            }
            else
            {
                header = new byte[10];
                header[0] = opcodeByte;
                header[1] = 127;
                ulong ulen = (ulong)len;
                for (int i = 0; i < 8; i++) header[9 - i] = (byte)((ulen >> (8 * i)) & 0xFF);
            }

            lock (_writeLock)
            {
                if (!Tcp.Connected) return;
                try
                {
                    Stream.Write(header, 0, header.Length);
                    Stream.Write(payload, 0, payload.Length);
                    Stream.Flush();
                }
                catch { }
            }
        }
    }

    internal static class Program
    {
        private static readonly ConcurrentDictionary<WsClient, byte> _clients = new ConcurrentDictionary<WsClient, byte>();
        private static string _publicDir;
        private static string[] _monitors = new string[0];
        private static readonly CultureInfo _inv = CultureInfo.InvariantCulture;

        // Native DXGI (ddagrab) + H.264 Cascade (NVENC -> MediaFoundation -> libx264) OR BitBlt+JPEG
        private static readonly object _ffmpegLock = new object();
        private static Process _ffmpegProc;
        private static volatile bool _ffmpegWanted = false;
        private static volatile bool _jpegRunning = false;
        private static int _lastEncodeMs = 0;
        private static int _currentFps = 0;
        private static byte[] _lastSps;
        private static byte[] _lastPps;

        [DllImport("gdi32.dll")]
        private static extern bool BitBlt(IntPtr hdcDest, int xDest, int yDest, int wDest, int hDest, IntPtr hdcSrc, int xSrc, int ySrc, int rop);

        [DllImport("user32.dll")]
        private static extern IntPtr GetDC(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);

        private static ImageCodecInfo GetJpegCodec()
        {
            foreach (ImageCodecInfo c in ImageCodecInfo.GetImageEncoders())
            {
                if (c.FormatID == ImageFormat.Jpeg.Guid) return c;
            }
            return null;
        }

        private static void StartJpegStream(int monitorIndex, int fps, int quality)
        {
            _jpegRunning = true;
            Task.Run(() =>
            {
                ImageCodecInfo jpegCodec = GetJpegCodec();
                var encParams = new EncoderParameters(1);
                encParams.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, (long)Math.Max(30, Math.Min(95, quality)));
                int frameDelayMs = Math.Max(8, 1000 / Math.Max(10, Math.Min(60, fps)));

                Console.WriteLine("[PortableVideo] Built-in BitBlt+JPEG stream started (monitor=" + monitorIndex + ", fps=" + fps + ", q=" + quality + ")");

                int frameCount = 0;
                var fpsTimer = Stopwatch.StartNew();
                Bitmap srcBmp = null;
                Bitmap dstBmp = null;
                int cachedW = 0, cachedH = 0, cachedDstW = 0, cachedDstH = 0;
                var ms = new MemoryStream(131072);

                while (_jpegRunning)
                {
                    var sw = Stopwatch.StartNew();
                    bool hasViewer = false;
                    foreach (var c in _clients.Keys) { if (c.Role == "ipad-video") { hasViewer = true; break; } }
                    if (!hasViewer) { Thread.Sleep(100); continue; }

                    try
                    {
                        NativeWin32.RECT mon = NativeWin32.GetMonitorRect(monitorIndex);
                        int srcW = Math.Max(1, mon.Right - mon.Left);
                        int srcH = Math.Max(1, mon.Bottom - mon.Top);
                        int maxW = 1280;
                        int dstW = srcW > maxW ? maxW : srcW;
                        int dstH = srcW > maxW ? (int)Math.Round(srcH * ((double)maxW / srcW)) : srcH;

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
                            IntPtr hdcDest = gSrc.GetHdc();
                            IntPtr hdcSrc = GetDC(IntPtr.Zero);
                            BitBlt(hdcDest, 0, 0, srcW, srcH, hdcSrc, mon.Left, mon.Top, 0x00CC0020);
                            ReleaseDC(IntPtr.Zero, hdcSrc);
                            gSrc.ReleaseHdc(hdcDest);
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
                            if (c.Role == "ipad-video") c.SendBinary(packet);
                        }
                    }
                    catch { }

                    int wait = frameDelayMs - (int)sw.ElapsedMilliseconds;
                    if (wait > 0) Thread.Sleep(wait);
                }

                if (srcBmp != null) srcBmp.Dispose();
                if (dstBmp != null) dstBmp.Dispose();
                ms.Dispose();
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
                    string cand = Path.Combine(dir.Trim(), "ffmpeg.exe");
                    if (File.Exists(cand)) return cand;
                }
                catch { }
            }
            return null;
        }

        private static void StartNvencStream(int monitorIndex, int fps, int bitrateMbps, int tier = 0)
        {
            lock (_ffmpegLock)
            {
                StopNvencStream();
                _ffmpegWanted = true;
                string ffmpeg = FindFfmpeg();
                if (ffmpeg == null || tier > 2)
                {
                    Console.WriteLine("[PortableVideo] Optimalizalt BitBlt+JPEG stream indul (fallback).");
                    StartJpegStream(monitorIndex, Math.Min(fps, 60), 60);
                    return;
                }

                _lastSps = null;
                _lastPps = null;
                string tierName;
                string args;
                if (tier == 0)
                {
                    tierName = "h264_nvenc";
                    args = string.Format(
                        "-hide_banner -loglevel error -f lavfi -i ddagrab=output_idx={0}:framerate={1}:draw_mouse=0 " +
                        "-c:v h264_nvenc -preset p1 -tune ull -zerolatency 1 -profile:v high -b:v {2}M -maxrate {3}M -bufsize 10M -g {1} -bf 0 -f h264 -",
                        monitorIndex, fps, bitrateMbps, bitrateMbps + 5);
                }
                else if (tier == 1)
                {
                    tierName = "h264_mf";
                    args = string.Format(
                        "-hide_banner -loglevel error -f lavfi -i ddagrab=output_idx={0}:framerate={1}:draw_mouse=0,hwdownload,format=bgra,format=nv12 " +
                        "-c:v h264_mf -rate_control cbr -b:v {2}M -g {1} -f h264 -",
                        monitorIndex, fps, bitrateMbps);
                }
                else
                {
                    tierName = "libx264";
                    args = string.Format(
                        "-hide_banner -loglevel error -f lavfi -i ddagrab=output_idx={0}:framerate={1}:draw_mouse=0,hwdownload,format=bgra,format=yuv420p " +
                        "-c:v libx264 -preset ultrafast -tune zerolatency -profile:v high -b:v {2}M -maxrate {3}M -bufsize 8M -g {1} -bf 0 -f h264 -",
                        monitorIndex, fps, bitrateMbps, bitrateMbps + 5);
                }

                var psi = new ProcessStartInfo(ffmpeg, args)
                {
                    UseShellExecute = false,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    CreateNoWindow = true
                };
                _ffmpegProc = Process.Start(psi);
                Console.WriteLine("[Video] Started " + tierName + ": monitor=" + monitorIndex + " fps=" + fps + " bitrate=" + bitrateMbps + "M");

                Task.Run(() => ReadFfmpegStderr(_ffmpegProc));
                Task.Run(() => StreamAnnexBNals(_ffmpegProc, monitorIndex, fps, bitrateMbps, tier));
            }
        }

        private static void StopNvencStream()
        {
            _ffmpegWanted = false;
            _jpegRunning = false;
            lock (_ffmpegLock)
            {
                if (_ffmpegProc != null)
                {
                    try { if (!_ffmpegProc.HasExited) _ffmpegProc.Kill(); } catch { }
                    _ffmpegProc = null;
                }
            }
        }

        private static void ReadFfmpegStderr(Process proc)
        {
            try
            {
                string err;
                while ((err = proc.StandardError.ReadLine()) != null)
                {
                    Console.Error.WriteLine("[FFmpeg] " + err);
                }
            }
            catch { }
        }

        private static void StreamAnnexBNals(Process proc, int monitorIndex, int fps, int bitrateMbps, int tier)
        {
            bool gotAnyBytes = false;
            try
            {
                Stream stdout = proc.StandardOutput.BaseStream;
                byte[] buf = new byte[65536];
                var acc = new List<byte>(262144);
                int read;
                while ((read = stdout.Read(buf, 0, buf.Length)) > 0)
                {
                    gotAnyBytes = true;
                    for (int i = 0; i < read; i++) acc.Add(buf[i]);
                    EmitCompleteNals(acc);
                }
            }
            catch { }

            if (!gotAnyBytes && _ffmpegWanted)
            {
                Console.WriteLine("[Video] Encoder tier " + tier + " sikertelen -> valtas kovetkezo enkoderrre...");
                StartNvencStream(monitorIndex, fps, bitrateMbps, tier + 1);
            }
        }

        private static int _nvencFrameCount = 0;
        private static Stopwatch _nvencFpsTimer = Stopwatch.StartNew();

        private static void EmitCompleteNals(List<byte> acc)
        {
            int firstStart = FindStartCode(acc, 0);
            if (firstStart < 0) return;
            if (firstStart > 0) acc.RemoveRange(0, firstStart);

            while (true)
            {
                int scLen = (acc.Count >= 4 && acc[0] == 0 && acc[1] == 0 && acc[2] == 0 && acc[3] == 1) ? 4 : 3;
                int next = FindStartCode(acc, scLen);
                if (next < 0) break;

                int nalLen = next - scLen;
                if (nalLen > 0)
                {
                    byte[] nal = new byte[nalLen];
                    acc.CopyTo(scLen, nal, 0, nalLen);
                    int nalType = nal[0] & 0x1F;
                    if (nalType == 7) _lastSps = nal;
                    else if (nalType == 8) _lastPps = nal;
                    else if (nalType == 1 || nalType == 5)
                    {
                        _lastEncodeMs = 2; // NVENC hardware zero-latency ~2ms
                        _nvencFrameCount++;
                        if (_nvencFpsTimer.ElapsedMilliseconds >= 1000)
                        {
                            _currentFps = (int)Math.Round(_nvencFrameCount * 1000.0 / _nvencFpsTimer.ElapsedMilliseconds);
                            _nvencFrameCount = 0;
                            _nvencFpsTimer.Restart();
                        }
                    }

                    foreach (var c in _clients.Keys)
                    {
                        if (c.Role == "ipad-video")
                        {
                            byte[] pkt = new byte[1 + nal.Length];
                            pkt[0] = 0x01; // 0x01 = H.264 NAL
                            Buffer.BlockCopy(nal, 0, pkt, 1, nal.Length);
                            c.SendBinary(pkt);
                        }
                    }
                }
                acc.RemoveRange(0, next);
            }
        }

        private static int FindStartCode(List<byte> data, int startIndex)
        {
            int limit = data.Count - 3;
            for (int i = startIndex; i <= limit; i++)
            {
                if (data[i] == 0 && data[i + 1] == 0)
                {
                    if (data[i + 2] == 1) return i;
                    if (i + 3 < data.Count && data[i + 2] == 0 && data[i + 3] == 1) return i;
                }
            }
            return -1;
        }

        private delegate bool ConsoleCtrlDelegate(int ctrlType);

        [DllImport("kernel32.dll")]
        private static extern bool SetConsoleCtrlHandler(ConsoleCtrlDelegate handler, bool add);

        private static ConsoleCtrlDelegate _ctrlHandler;
        private static TcpListener _listener;

        private static void Shutdown()
        {
            _jpegRunning = false;
            StopNvencStream();
            try { if (_listener != null) _listener.Stop(); } catch { }
            foreach (var c in _clients.Keys)
            {
                try { c.Tcp.Close(); } catch { }
            }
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
            if (args.Length > 0) int.TryParse(args[0], out port);

            string baseDir = AppDomain.CurrentDomain.BaseDirectory;
            _publicDir = Path.Combine(baseDir, "public");
            if (!Directory.Exists(_publicDir))
            {
                _publicDir = Path.Combine(Directory.GetCurrentDirectory(), "public");
            }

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
                Console.ReadLine();
                return;
            }

            Console.WriteLine("==================================================");
            Console.WriteLine(" iPad Toll Portable Host (100% Nativ, 0 Bongeszo)");
            Console.WriteLine("==================================================");
            Console.WriteLine(" Port: " + port);
            foreach (var ip in GetLanIps())
            {
                Console.WriteLine(" iPad App IP: " + ip);
            }
            Console.WriteLine(" Kilepeshez nyomd meg a 'Q' vagy 'Esc' billentyut, vagy zard be az ablakot.");
            Console.WriteLine("==================================================");

            // Listen for Q / Esc in background for clean exit
            Task.Run(() =>
            {
                try
                {
                    while (true)
                    {
                        var key = Console.ReadKey(true);
                        if (key.Key == ConsoleKey.Q || key.Key == ConsoleKey.Escape)
                        {
                            Console.WriteLine("Leallitas...");
                            Shutdown();
                            Environment.Exit(0);
                        }
                    }
                }
                catch { }
            });

            while (true)
            {
                try
                {
                    TcpClient tcp = _listener.AcceptTcpClient();
                    tcp.NoDelay = true;
                    Task.Run(() => HandleConnection(tcp));
                }
                catch
                {
                    break;
                }
            }
        }

        private static List<string> GetLanIps()
        {
            var ips = new List<string>();
            foreach (NetworkInterface ni in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != OperationalStatus.Up) continue;
                foreach (UnicastIPAddressInformation ua in ni.GetIPProperties().UnicastAddresses)
                {
                    if (ua.Address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(ua.Address))
                    {
                        ips.Add(ua.Address.ToString());
                    }
                }
            }
            return ips;
        }

        private static void HandleConnection(TcpClient tcp)
        {
            NetworkStream stream = tcp.GetStream();
            try
            {
                string headerText = ReadHttpHeader(stream);
                if (string.IsNullOrEmpty(headerText))
                {
                    tcp.Close();
                    return;
                }

                string[] lines = headerText.Split(new[] { "\r\n" }, StringSplitOptions.None);
                string requestLine = lines[0];
                string[] reqParts = requestLine.Split(' ');
                string rawUrl = reqParts.Length >= 2 ? reqParts[1] : "/";
                string urlPath = rawUrl.Split('?')[0];

                string wsKey = null;
                foreach (string line in lines)
                {
                    if (line.StartsWith("Sec-WebSocket-Key:", StringComparison.OrdinalIgnoreCase))
                    {
                        wsKey = line.Substring(18).Trim();
                    }
                }

                if (wsKey != null)
                {
                    HandleWebSocket(tcp, stream, wsKey);
                }
                else
                {
                    ServeHttpFile(stream, urlPath);
                    tcp.Close();
                }
            }
            catch
            {
                try { tcp.Close(); } catch { }
            }
        }

        private static string ReadHttpHeader(NetworkStream stream)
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

        private static void ServeHttpFile(NetworkStream stream, string urlPath)
        {
            byte[] body = Encoding.UTF8.GetBytes("iPad Toll Portable Host fut. Csatlakozz a nativ iPad appbol!");
            byte[] head = Encoding.UTF8.GetBytes(
                "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: " + body.Length + "\r\nConnection: close\r\n\r\n");
            stream.Write(head, 0, head.Length);
            stream.Write(body, 0, body.Length);
            stream.Flush();
        }

        private static void HandleWebSocket(TcpClient tcp, NetworkStream stream, string wsKey)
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

            var client = new WsClient { Tcp = tcp, Stream = stream };
            _clients.TryAdd(client, 0);

            try
            {
                while (tcp.Connected)
                {
                    int b0 = stream.ReadByte();
                    int b1 = stream.ReadByte();
                    if (b0 < 0 || b1 < 0) break;

                    int opcode = b0 & 0x0F;
                    bool masked = (b1 & 0x80) != 0;
                    long len = b1 & 0x7F;
                    if (len == 126)
                    {
                        byte[] ext = ReadExact(stream, 2);
                        len = (ext[0] << 8) | ext[1];
                    }
                    else if (len == 127)
                    {
                        byte[] ext = ReadExact(stream, 8);
                        len = 0;
                        for (int i = 0; i < 8; i++) len = (len << 8) | ext[i];
                    }

                    byte[] mask = masked ? ReadExact(stream, 4) : null;
                    byte[] payload = len > 0 ? ReadExact(stream, (int)len) : new byte[0];
                    if (masked && mask != null)
                    {
                        for (int i = 0; i < payload.Length; i++) payload[i] ^= mask[i & 3];
                    }

                    if (opcode == 0x8) break;
                    if (opcode == 0x9)
                    {
                        byte[] pong = new byte[2 + payload.Length];
                        pong[0] = 0x8A;
                        pong[1] = (byte)payload.Length;
                        Buffer.BlockCopy(payload, 0, pong, 2, payload.Length);
                        stream.Write(pong, 0, pong.Length);
                        continue;
                    }
                    if (opcode == 0x1 || opcode == 0x0)
                    {
                        string msg = Encoding.UTF8.GetString(payload);
                        ProcessWsMessage(client, msg);
                    }
                }
            }
            catch { }
            finally
            {
                byte _;
                _clients.TryRemove(client, out _);
                try { tcp.Close(); } catch { }
            }
        }

        private static byte[] ReadExact(NetworkStream stream, int count)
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

        private static void ProcessWsMessage(WsClient client, string raw)
        {
            if (raw.StartsWith("p,"))
            {
                string[] p = raw.Split(',');
                if (p.Length >= 10)
                {
                    string st = p[1];
                    double nx = double.Parse(p[2], _inv);
                    double ny = double.Parse(p[3], _inv);
                    double pr = double.Parse(p[4], _inv);
                    int tx = int.Parse(p[5], _inv);
                    int ty = int.Parse(p[6], _inv);
                    int tw = int.Parse(p[7], _inv);
                    bool br = p[8] == "1";
                    int mi = int.Parse(p[9], _inv);
                    bool er = p.Length >= 11 && p[10] == "1";
                    NativeWin32.SendPen(st, nx, ny, pr, tx, ty, tw, br, er, mi);
                }
                return;
            }

            if (raw.StartsWith("k,"))
            {
                string[] p = raw.Split(',');
                if (p.Length >= 3)
                {
                    if (p[1] == "down") NativeWin32.SendKey(ushort.Parse(p[2], _inv), false);
                    else if (p[1] == "up") NativeWin32.SendKey(ushort.Parse(p[2], _inv), true);
                    else if (p[1] == "tap")
                    {
                        string[] rawVks = p[2].Split('+');
                        var vks = new ushort[rawVks.Length];
                        for (int i = 0; i < rawVks.Length; i++) vks[i] = ushort.Parse(rawVks[i], _inv);
                        NativeWin32.SendKeyCombo(vks);
                    }
                }
                return;
            }

            if (raw.StartsWith("m,"))
            {
                string[] p = raw.Split(',');
                if (p.Length >= 3 && p[1] == "wheel")
                {
                    NativeWin32.SendMouse("wheel", "", 0, 0, 0, int.Parse(p[2], _inv));
                }
                else if (p.Length >= 5 && p[1] == "move")
                {
                    NativeWin32.SendMouse("move", "", double.Parse(p[2], _inv), double.Parse(p[3], _inv), int.Parse(p[4], _inv), 0);
                }
                else if (p.Length >= 6 && (p[1] == "down" || p[1] == "up"))
                {
                    NativeWin32.SendMouse(p[1], p[2], double.Parse(p[3], _inv), double.Parse(p[4], _inv), int.Parse(p[5], _inv), 0);
                }
                return;
            }

            // JSON signaling (register, offer, answer, ice)
            Match mType = Regex.Match(raw, "\"type\"\\s*:\\s*\"([^\"]+)\"");
            if (!mType.Success) return;
            string type = mType.Groups[1].Value;

            if (type == "register")
            {
                Match mRole = Regex.Match(raw, "\"role\"\\s*:\\s*\"([^\"]+)\"");
                if (mRole.Success) client.Role = mRole.Groups[1].Value;
                client.SendText("{\"type\":\"monitors\",\"monitors\":[\"" + string.Join("\",\"", _monitors) + "\"]}");
                Console.WriteLine("[WS] Registered: " + client.Role);
                if (client.Role == "ipad-video")
                {
                    if (_lastSps != null) { var p = new byte[1 + _lastSps.Length]; p[0] = 0x01; Buffer.BlockCopy(_lastSps, 0, p, 1, _lastSps.Length); client.SendBinary(p); }
                    if (_lastPps != null) { var p = new byte[1 + _lastPps.Length]; p[0] = 0x01; Buffer.BlockCopy(_lastPps, 0, p, 1, _lastPps.Length); client.SendBinary(p); }
                }
                foreach (var c in _clients.Keys)
                {
                    if (c != client) c.SendText("{\"type\":\"peer-ready\",\"role\":\"" + client.Role + "\"}");
                }
            }
            else if (type == "start-nvenc")
            {
                int mon = 0;
                int fps = 60;
                int mbps = 30;
                Match mMon = Regex.Match(raw, "\"monitor\"\\s*:\\s*(\\d+)");
                Match mFps = Regex.Match(raw, "\"fps\"\\s*:\\s*(\\d+)");
                Match mMbps = Regex.Match(raw, "\"mbps\"\\s*:\\s*(\\d+)");
                if (mMon.Success) int.TryParse(mMon.Groups[1].Value, out mon);
                if (mFps.Success) int.TryParse(mFps.Groups[1].Value, out fps);
                if (mMbps.Success) int.TryParse(mMbps.Groups[1].Value, out mbps);
                StartNvencStream(mon, fps, mbps);
            }
            else if (type == "stop-nvenc")
            {
                StopNvencStream();
            }
            else if (type == "ping")
            {
                Match mT = Regex.Match(raw, "\"t\"\\s*:\\s*([0-9.]+)");
                string tVal = mT.Success ? mT.Groups[1].Value : "0";
                client.SendText("{\"type\":\"pong\",\"t\":" + tVal + ",\"encMs\":" + _lastEncodeMs + ",\"fps\":" + _currentFps + "}");
            }
        }
    }
}
