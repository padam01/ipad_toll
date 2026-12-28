using System.Buffers.Binary;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

namespace iPadTollHost;

public sealed class StreamSettings
{
    public int Monitor { get; init; }
    public int Fps { get; init; } = 60;
    public int Mbps { get; init; } = 30;
    public bool ShowCursor { get; init; }
    public string Codec { get; init; } = "auto"; // "auto" | "hevc" | "h264"
    public string Preset { get; init; } = "balanced"; // "fast" | "balanced" | "sharp"
    public CropRect Crop { get; init; } = CropRect.Full;
}

public sealed class VideoPipeline : IDisposable
{
    private const int SRCCOPY_CAPTUREBLT = 0x00CC0020 | 0x40000000;

    [DllImport("gdi32.dll")]
    private static extern bool BitBlt(IntPtr hdcDest, int xDest, int yDest, int wDest, int hDest, IntPtr hdcSrc, int xSrc, int ySrc, int rop);

    [DllImport("gdi32.dll")]
    private static extern bool StretchBlt(IntPtr hdcDest, int xDest, int yDest, int wDest, int hDest, IntPtr hdcSrc, int xSrc, int ySrc, int wSrc, int hSrc, int rop);

    [DllImport("user32.dll")]
    private static extern IntPtr GetDC(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);

    [DllImport("winmm.dll")]
    private static extern uint timeBeginPeriod(uint uPeriod);

    [DllImport("winmm.dll")]
    private static extern uint timeEndPeriod(uint uPeriod);

    private const uint CREATE_WAITABLE_TIMER_HIGH_RESOLUTION = 0x00000002;
    private const uint TIMER_ALL_ACCESS = 0x001F0003;

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateWaitableTimerEx(IntPtr lpTimerAttributes, string? lpTimerName, uint dwFlags, uint dwDesiredAccess);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetWaitableTimer(IntPtr hTimer, ref long pDueTime, int lPeriod, IntPtr pfnCompletionRoutine, IntPtr lpArgToCompletionRoutine, bool fResume);

    [DllImport("kernel32.dll")]
    private static extern uint WaitForSingleObject(IntPtr hHandle, uint dwMilliseconds);

    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr hObject);

    private static void PaceFrame(Stopwatch frameSw, int frameIntervalMs, IntPtr timer)
    {
        long remainMs = frameIntervalMs - frameSw.ElapsedMilliseconds;
        if (remainMs <= 0) return;

        if (timer != IntPtr.Zero)
        {
            // Negative due time is relative, in 100 ns units.
            long due = -remainMs * 10_000L;
            if (SetWaitableTimer(timer, ref due, 0, IntPtr.Zero, IntPtr.Zero, false))
            {
                WaitForSingleObject(timer, (uint)remainMs + 2);
                return;
            }
        }

        while (frameSw.ElapsedMilliseconds < frameIntervalMs)
            Thread.SpinWait(32);
    }

    private readonly Action<byte[], bool> _broadcastFrame;
    private readonly Func<bool> _hasViewers;
    private readonly Action<string, string> _emitDiagnostic;

    private readonly object _lock = new();
    private CancellationTokenSource? _cts;
    private Task? _workerTask;
    private StreamSettings _currentSettings = new();
    private int _forceKeyframeFlag;
    private int _droppedFramesWindow;

    public volatile int CurrentFps;
    public volatile int LastEncodeMs;
    public volatile int LastCapToSendMs;
    public volatile string ActiveEncoder = "none";
    public volatile string ActiveCodec = "none";
    public double ActiveBitrateMbps;

    public VideoPipeline(
        Action<byte[], bool> broadcastFrame,
        Func<bool> hasViewers,
        Action<string, string> emitDiagnostic)
    {
        _broadcastFrame = broadcastFrame;
        _hasViewers = hasViewers;
        _emitDiagnostic = emitDiagnostic;
    }

    public static unsafe List<MonitorInfo> EnumerateDxgiMonitors()
    {
        var list = new List<MonitorInfo>();
        IntPtr factory = IntPtr.Zero;
        try
        {
            Guid iidFactory1 = DxgiCom.IID_IDXGIFactory1;
            if (DxgiCom.CreateDXGIFactory1(&iidFactory1, &factory) != DxgiCom.S_OK || factory == IntPtr.Zero)
                return list;

            int globalIdx = 0;
            for (uint a = 0; ; a++)
            {
                int hrA = DxgiCom.Factory1_EnumAdapters1(factory, a, out IntPtr adapter);
                if (hrA == DxgiCom.DXGI_ERROR_NOT_FOUND || hrA != DxgiCom.S_OK || adapter == IntPtr.Zero)
                    break;

                try
                {
                    for (uint o = 0; ; o++)
                    {
                        int hrO = DxgiCom.Adapter_EnumOutputs(adapter, o, out IntPtr output);
                        if (hrO == DxgiCom.DXGI_ERROR_NOT_FOUND || hrO != DxgiCom.S_OK || output == IntPtr.Zero)
                            break;

                        try
                        {
                            if (DxgiCom.Output_GetDesc(output, out DxgiCom.DXGI_OUTPUT_DESC desc) == DxgiCom.S_OK &&
                                desc.AttachedToDesktop != 0)
                            {
                                string devName = new string(desc.DeviceName).TrimEnd('\0');
                                list.Add(new MonitorInfo(
                                    globalIdx++,
                                    (int)a,
                                    (int)o,
                                    desc.DesktopCoordinates.Left,
                                    desc.DesktopCoordinates.Top,
                                    desc.DesktopCoordinates.Right,
                                    desc.DesktopCoordinates.Bottom,
                                    devName));
                            }
                        }
                        finally
                        {
                            DxgiCom.Release(output);
                        }
                    }
                }
                finally
                {
                    DxgiCom.Release(adapter);
                }
            }
        }
        catch { }
        finally
        {
            DxgiCom.SafeRelease(ref factory);
        }
        return list;
    }

    public void ReportFrameDrop()
    {
        Interlocked.Increment(ref _droppedFramesWindow);
    }

    public void RequestKeyframe()
    {
        Interlocked.Exchange(ref _forceKeyframeFlag, 1);
    }

    public void UpdateCrop(CropRect crop)
    {
        StreamSettings next;
        lock (_lock)
        {
            if (_cts == null) return;
            next = new StreamSettings
            {
                Monitor = _currentSettings.Monitor,
                Fps = _currentSettings.Fps,
                Mbps = _currentSettings.Mbps,
                ShowCursor = _currentSettings.ShowCursor,
                Codec = _currentSettings.Codec,
                Preset = _currentSettings.Preset,
                Crop = crop
            };
        }
        Start(next);
    }

    public void Start(StreamSettings settings)
    {
        lock (_lock)
        {
            // USB connect sends start-stream twice. Restarting the encoder for the
            // same settings stalls the picture for about a second and drops FPS.
            if (_cts != null && _workerTask is { IsCompleted: false } && SameSettings(_currentSettings, settings))
            {
                RequestKeyframe();
                return;
            }

            StopLocked();
            _currentSettings = settings;
            NativeInput.SetCrop(settings.Crop);
            _cts = new CancellationTokenSource();
            CancellationToken ct = _cts.Token;
            ActiveBitrateMbps = settings.Mbps;
            _workerTask = Task.Run(() => RunPipelineLoop(settings, ct), ct);
        }
    }

    private static bool SameSettings(StreamSettings current, StreamSettings next)
    {
        return current.Monitor == next.Monitor
            && current.Fps == next.Fps
            && current.Mbps == next.Mbps
            && current.ShowCursor == next.ShowCursor
            && current.Crop == next.Crop
            && string.Equals(current.Codec, next.Codec, StringComparison.OrdinalIgnoreCase)
            && string.Equals(current.Preset, next.Preset, StringComparison.OrdinalIgnoreCase);
    }

    public void Stop()
    {
        lock (_lock) StopLocked();
    }

    private void StopLocked()
    {
        if (_cts != null)
        {
            try { _cts.Cancel(); } catch { }
            try { _workerTask?.Wait(1500); } catch { }
            _cts.Dispose();
            _cts = null;
            _workerTask = null;
        }
        CurrentFps = 0;
        LastEncodeMs = 0;
        LastCapToSendMs = 0;
        ActiveEncoder = "none";
        ActiveCodec = "none";
        ActiveBitrateMbps = 0;
    }

    public void Dispose() => Stop();

    private void RunPipelineLoop(StreamSettings cfg, CancellationToken ct)
    {
        // Windows default timer granularity is ~15.6 ms, which capped a 60 FPS
        // target near 45 FPS even when each frame only cost a few milliseconds.
        timeBeginPeriod(1);
        try
        {
            RunPipelineLoopCore(cfg, ct);
        }
        finally
        {
            timeEndPeriod(1);
        }
    }

    private void RunPipelineLoopCore(StreamSettings cfg, CancellationToken ct)
    {
        int fps = Math.Clamp(cfg.Fps, 10, 120);
        int targetMbps = cfg.Preset switch
        {
            "fast" => Math.Clamp(cfg.Mbps, 4, 25),
            "sharp" => Math.Clamp(Math.Max(cfg.Mbps, 30), 10, 80),
            _ => Math.Clamp(cfg.Mbps, 2, 100)
        };
        ActiveBitrateMbps = targetMbps;

        MonitorInfo mon = NativeInput.GetMonitor(cfg.Monitor);
        (int cropX, int cropY, int cropW, int cropH) = ComputeEvenCropPixels(mon, cfg.Crop);

        if (VirtualDisplay.IsSynthetic(mon))
        {
            MonitorInfo live = NativeInput.GetMonitor(cfg.Monitor);
            (cropX, cropY, cropW, cropH) = ComputeEvenCropPixels(live, cfg.Crop);
            HostLog.Info($"[Video] Virtuális iPad vászon rögzítése ({cropW}x{cropH}@{fps}fps)");
            RunSyntheticDisplayLoop(live, cropX, cropY, cropW, cropH, fps, targetMbps, cfg, ct);
            return;
        }

        // NVENC H.264 first: the pre-v2 path used h264_nvenc, and the Intel HEVC MFT
        // cannot hold that frame time. Explicit HEVC stays on Media Foundation.
        bool mfStarted = false;
        try
        {
            mfStarted = DxgiCom.MFStartup(DxgiCom.MF_VERSION, DxgiCom.MFSTARTUP_LITE) == DxgiCom.S_OK;
            using var dup = DxgiDuplicator.TryCreate(mon, cropX, cropY, cropW, cropH);
            using IFrameEncoder? enc = dup != null ? CreateEncoder(cropW, cropH, fps, targetMbps, cfg.Codec) : null;

            if (dup != null && enc != null)
            {
                ActiveEncoder = enc.EncoderName;
                ActiveCodec = enc.IsHevc ? "hevc" : "h264";
                HostLog.Info($"[Video] DXGI elindult: {enc.EncoderName} ({ActiveCodec}) {cropW}x{cropH}@{fps}fps {targetMbps}Mbps");
                if (!enc.IsHardware)
                {
                    _emitDiagnostic("encoder_fallback", $"Hardveres GPU enkóder nem elérhető, szoftveres {enc.EncoderName} fut.");
                }

                RunDxgiMfLoop(dup, enc, mon, cropX, cropY, cropW, cropH, fps, targetMbps, cfg.ShowCursor, ct);
                return;
            }
        }
        catch (OperationCanceledException) { return; }
        catch (Exception ex)
        {
            HostLog.Error($"[Video] DXGI/MF hiba: {ex.Message}");
        }
        finally
        {
            if (mfStarted)
            {
                try { DxgiCom.MFShutdown(); } catch { }
            }
        }

        if (ct.IsCancellationRequested) return;

        // Guaranteed fallback: GDI BitBlt + JPEG (0x02)
        _emitDiagnostic("encoder_fallback", "DXGI/MediaFoundation nem elérhető ezen a kijelzőn — beépített JPEG tartalék mód aktív.");
        HostLog.Info($"[Video] GDI+JPEG tartalék mód indul ({cropW}x{cropH}@{Math.Min(fps, 60)}fps)");
        RunGdiJpegLoop(mon, cropX, cropY, cropW, cropH, Math.Min(fps, 60), cfg.Preset, cfg.ShowCursor, ct);
    }

    private void RunSyntheticDisplayLoop(
        MonitorInfo mon,
        int cropX, int cropY, int cropW, int cropH,
        int fps,
        int targetMbps,
        StreamSettings cfg,
        CancellationToken ct)
    {
        bool mfStarted = false;
        try
        {
            mfStarted = DxgiCom.MFStartup(DxgiCom.MF_VERSION, DxgiCom.MFSTARTUP_LITE) == DxgiCom.S_OK;
            using IFrameEncoder? enc = CreateEncoder(cropW, cropH, fps, targetMbps, cfg.Codec);
            if (enc != null)
            {
                ActiveEncoder = enc.EncoderName;
                ActiveCodec = enc.IsHevc ? "hevc" : "h264";
                RunGdiMfLoop(enc, mon, cropX, cropY, cropW, cropH, fps, cfg.ShowCursor, cfg.Crop, ct);
                return;
            }
        }
        catch (OperationCanceledException) { return; }
        catch (Exception ex)
        {
            HostLog.Error($"[Video] Virtuális kijelző MF hiba: {ex.Message}");
        }
        finally
        {
            if (mfStarted)
            {
                try { DxgiCom.MFShutdown(); } catch { }
            }
        }

        if (ct.IsCancellationRequested) return;
        RunGdiJpegLoop(mon, cropX, cropY, cropW, cropH, Math.Min(fps, 60), cfg.Preset, cfg.ShowCursor, ct);
    }

    private static IFrameEncoder? CreateEncoder(int width, int height, int fps, int mbps, string codecPref)
    {
        bool hevcOnly = codecPref.Equals("hevc", StringComparison.OrdinalIgnoreCase);
        if (!hevcOnly)
        {
            var nvenc = NvencH264Encoder.TryCreate(width, height, fps, mbps);
            if (nvenc != null) return nvenc;
            HostLog.Info("[Video] NVENC nem elerheto, Media Foundation kovetkezik.");
        }
        return MfVideoEncoder.TryCreate(width, height, fps, mbps, codecPref);
    }

    private void RunGdiMfLoop(
        IFrameEncoder enc,
        MonitorInfo mon,
        int cropX, int cropY, int cropW, int cropH,
        int fps,
        bool showCursor,
        CropRect crop,
        CancellationToken ct)
    {
        int frameIntervalMs = Math.Max(4, 1000 / fps);
        byte[] nv12Buf = new byte[cropW * cropH * 3 / 2];
        using var srcBmp = new Bitmap(cropW, cropH, PixelFormat.Format32bppArgb);
        var fpsTimer = Stopwatch.StartNew();
        var monotonicClock = Stopwatch.StartNew();
        int frameCount = 0;
        long sampleIndex = 0;
        long frameDurationHns = 10_000_000L / fps;

        while (!ct.IsCancellationRequested)
        {
            if (!_hasViewers())
            {
                Thread.Sleep(50);
                continue;
            }

            long capStartMs = monotonicClock.ElapsedMilliseconds;
            var totalSw = Stopwatch.StartNew();
            if (Interlocked.Exchange(ref _forceKeyframeFlag, 0) != 0) enc.ForceKeyframe();

            // Refresh synthetic bounds if the user moved/resized the canvas.
            MonitorInfo live = VirtualDisplay.CurrentMonitor ?? mon;
            (int liveX, int liveY, int liveW, int liveH) = ComputeEvenCropPixels(live, crop);
            int originX = live.Left + liveX;
            int originY = live.Top + liveY;

            using (Graphics gSrc = Graphics.FromImage(srcBmp))
            {
                IntPtr hdcDest = IntPtr.Zero;
                IntPtr hdcSrc = IntPtr.Zero;
                try
                {
                    hdcDest = gSrc.GetHdc();
                    hdcSrc = GetDC(IntPtr.Zero);
                    if (hdcDest != IntPtr.Zero && hdcSrc != IntPtr.Zero)
                    {
                        if (liveW == cropW && liveH == cropH)
                            BitBlt(hdcDest, 0, 0, cropW, cropH, hdcSrc, originX, originY, SRCCOPY_CAPTUREBLT);
                        else
                            StretchBlt(hdcDest, 0, 0, cropW, cropH, hdcSrc, originX, originY, liveW, liveH, SRCCOPY_CAPTUREBLT);
                        if (showCursor) NativeInput.DrawSystemCursor(hdcDest, originX, originY);
                    }
                }
                finally
                {
                    if (hdcSrc != IntPtr.Zero) ReleaseDC(IntPtr.Zero, hdcSrc);
                    if (hdcDest != IntPtr.Zero) gSrc.ReleaseHdc(hdcDest);
                }
            }

            ConvertBitmapToNv12(srcBmp, nv12Buf, cropW, cropH);

            var encSw = Stopwatch.StartNew();
            byte[]? packet = enc.EncodeFrame(
                nv12Buf,
                sampleIndex * frameDurationHns,
                frameDurationHns,
                (ulong)capStartMs,
                out bool isKeyframe);
            encSw.Stop();

            if (packet != null)
            {
                sampleIndex++;
                ushort encMs = (ushort)Math.Clamp(encSw.ElapsedMilliseconds, 0, ushort.MaxValue);
                BinaryPrimitives.WriteUInt16LittleEndian(packet.AsSpan(10, 2), encMs);
                LastEncodeMs = encMs;
                LastCapToSendMs = (int)totalSw.ElapsedMilliseconds;
                _broadcastFrame(packet, isKeyframe);
                frameCount++;
                if (fpsTimer.ElapsedMilliseconds >= 1000)
                {
                    CurrentFps = (int)Math.Round(frameCount * 1000.0 / fpsTimer.ElapsedMilliseconds);
                    frameCount = 0;
                    fpsTimer.Restart();
                }
            }

            int remain = frameIntervalMs - (int)totalSw.ElapsedMilliseconds;
            if (remain > 1) Thread.Sleep(remain);
        }
    }

    private static unsafe void ConvertBitmapToNv12(Bitmap bmp, byte[] nv12, int width, int height)
    {
        var data = bmp.LockBits(new Rectangle(0, 0, width, height), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        try
        {
            DxgiBgraToNv12((byte*)data.Scan0, data.Stride, width, height, nv12);
        }
        finally
        {
            bmp.UnlockBits(data);
        }
    }

    private static unsafe void DxgiBgraToNv12(byte* bgra, int rowPitch, int width, int height, byte[] nv12)
    {
        int uvOffset = width * height;
        fixed (byte* dst = nv12)
        {
            byte* yPlane = dst;
            byte* uvPlane = dst + uvOffset;
            for (int y = 0; y < height; y += 2)
            {
                byte* row0 = bgra + y * rowPitch;
                byte* row1 = bgra + (y + 1) * rowPitch;
                byte* yRow0 = yPlane + y * width;
                byte* yRow1 = yPlane + (y + 1) * width;
                byte* uvRow = uvPlane + (y >> 1) * width;
                for (int x = 0; x < width; x += 2)
                {
                    int x4 = x * 4;
                    int b00 = row0[x4], g00 = row0[x4 + 1], r00 = row0[x4 + 2];
                    int b01 = row0[x4 + 4], g01 = row0[x4 + 5], r01 = row0[x4 + 6];
                    int b10 = row1[x4], g10 = row1[x4 + 1], r10 = row1[x4 + 2];
                    int b11 = row1[x4 + 4], g11 = row1[x4 + 5], r11 = row1[x4 + 6];
                    yRow0[x] = (byte)(((66 * r00 + 129 * g00 + 25 * b00 + 128) >> 8) + 16);
                    yRow0[x + 1] = (byte)(((66 * r01 + 129 * g01 + 25 * b01 + 128) >> 8) + 16);
                    yRow1[x] = (byte)(((66 * r10 + 129 * g10 + 25 * b10 + 128) >> 8) + 16);
                    yRow1[x + 1] = (byte)(((66 * r11 + 129 * g11 + 25 * b11 + 128) >> 8) + 16);
                    int rAvg = (r00 + r01 + r10 + r11) >> 2;
                    int gAvg = (g00 + g01 + g10 + g11) >> 2;
                    int bAvg = (b00 + b01 + b10 + b11) >> 2;
                    uvRow[x] = (byte)Math.Clamp(((-38 * rAvg - 74 * gAvg + 112 * bAvg + 128) >> 8) + 128, 16, 240);
                    uvRow[x + 1] = (byte)Math.Clamp(((112 * rAvg - 94 * gAvg - 18 * bAvg + 128) >> 8) + 128, 16, 240);
                }
            }
        }
    }

    private static (int X, int Y, int W, int H) ComputeEvenCropPixels(MonitorInfo mon, CropRect crop)
    {
        int x = Math.Clamp((int)Math.Round(crop.X * mon.Width), 0, Math.Max(0, mon.Width - 64));
        int y = Math.Clamp((int)Math.Round(crop.Y * mon.Height), 0, Math.Max(0, mon.Height - 64));
        int w = Math.Clamp((int)Math.Round(crop.W * mon.Width), 64, mon.Width - x);
        int h = Math.Clamp((int)Math.Round(crop.H * mon.Height), 64, mon.Height - y);
        // Round down to even dimensions for NV12 / H.264 / HEVC
        w = Math.Max(64, w & ~1);
        h = Math.Max(64, h & ~1);
        if (x + w > mon.Width) x = Math.Max(0, mon.Width - w);
        if (y + h > mon.Height) y = Math.Max(0, mon.Height - h);
        return (x, y, w, h);
    }

    private void RunDxgiMfLoop(
        DxgiDuplicator dup,
        IFrameEncoder enc,
        MonitorInfo mon,
        int cropX, int cropY, int cropW, int cropH,
        int fps,
        int targetMbps,
        bool showCursor,
        CancellationToken ct)
    {
        int frameIntervalMs = Math.Max(4, 1000 / fps);
        byte[] nv12Buf = new byte[cropW * cropH * 3 / 2];
        var fpsTimer = Stopwatch.StartNew();
        var monotonicClock = Stopwatch.StartNew();
        int frameCount = 0;
        long sampleIndex = 0;
        long frameDurationHns = 10_000_000L / fps;
        int consecutiveEncodeMisses = 0;
        bool haveDesktopFrame = false;

        double currentMbps = targetMbps;
        int stableSeconds = 0;
        var abrTimer = Stopwatch.StartNew();
        IntPtr paceTimer = CreateWaitableTimerEx(IntPtr.Zero, null, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);

        try
        {
        while (!ct.IsCancellationRequested)
        {
            if (!_hasViewers())
            {
                Thread.Sleep(50);
                continue;
            }

            long capStartMs = monotonicClock.ElapsedMilliseconds;
            var totalSw = Stopwatch.StartNew();

            bool forceKey = Interlocked.Exchange(ref _forceKeyframeFlag, 0) != 0;
            if (forceKey) enc.ForceKeyframe();

            // After the first desktop frame, poll without waiting. A timed wait inside
            // AcquireNextFrame was stretching to ~15-20 ms on this machine and pulled
            // the stream down to the mid-30 FPS range whenever the desktop was idle.
            int acquireWaitMs = haveDesktopFrame ? 0 : Math.Min(16, frameIntervalMs);
            DxgiAcquireStatus status = dup.AcquireNv12Frame(nv12Buf, acquireWaitMs, showCursor, mon.Left + cropX, mon.Top + cropY);
            if (status == DxgiAcquireStatus.AccessLost)
            {
                HostLog.Info("[Video] DXGI ACCESS_LOST — újranyitás...");
                if (!dup.TryReacquire())
                {
                    Thread.Sleep(250);
                    continue;
                }
                enc.ForceKeyframe();
                continue;
            }

            if (status == DxgiAcquireStatus.Timeout && !forceKey)
            {
                // Desktop Duplication reports a timeout when the screen did not change.
                // Skipping those ticks made the stream fall to a few FPS between strokes.
                // Re-encode the last captured frame so the cadence stays at the target rate.
                if (!haveDesktopFrame) continue;
            }
            else if (status == DxgiAcquireStatus.Ok)
            {
                haveDesktopFrame = true;
            }

            var encSw = Stopwatch.StartNew();
            byte[]? packet = enc.EncodeFrame(
                nv12Buf,
                sampleIndex * frameDurationHns,
                frameDurationHns,
                (ulong)capStartMs,
                out bool isKeyframe);
            encSw.Stop();

            if (packet != null)
            {
                consecutiveEncodeMisses = 0;
                sampleIndex++;
                ushort encMs = (ushort)Math.Clamp(encSw.ElapsedMilliseconds, 0, ushort.MaxValue);
                BinaryPrimitives.WriteUInt16LittleEndian(packet.AsSpan(10, 2), encMs);

                LastEncodeMs = encMs;
                LastCapToSendMs = (int)totalSw.ElapsedMilliseconds;
                _broadcastFrame(packet, isKeyframe);

                frameCount++;
                if (fpsTimer.ElapsedMilliseconds >= 1000)
                {
                    CurrentFps = (int)Math.Round(frameCount * 1000.0 / fpsTimer.ElapsedMilliseconds);
                    frameCount = 0;
                    fpsTimer.Restart();
                }
            }
            else
            {
                consecutiveEncodeMisses++;
                if (consecutiveEncodeMisses >= 45)
                {
                    throw new InvalidOperationException("A MediaFoundation enkóder nem adott ki képkockát.");
                }
            }

            // Adaptive bitrate adjustment every 1 second
            if (abrTimer.ElapsedMilliseconds >= 1000)
            {
                int drops = Interlocked.Exchange(ref _droppedFramesWindow, 0);
                if (drops > 0)
                {
                    stableSeconds = 0;
                    double nextMbps = Math.Max(2.0, currentMbps * 0.8);
                    if (Math.Abs(nextMbps - currentMbps) >= 0.5)
                    {
                        currentMbps = nextMbps;
                        ActiveBitrateMbps = Math.Round(currentMbps, 1);
                        enc.SetBitrate((uint)(currentMbps * 1_000_000));
                    }
                }
                else
                {
                    stableSeconds++;
                    if (stableSeconds >= 4 && currentMbps < targetMbps)
                    {
                        currentMbps = Math.Min(targetMbps, currentMbps * 1.1 + 0.5);
                        ActiveBitrateMbps = Math.Round(currentMbps, 1);
                        enc.SetBitrate((uint)(currentMbps * 1_000_000));
                        stableSeconds = 0;
                    }
                }
                abrTimer.Restart();
            }

            PaceFrame(totalSw, frameIntervalMs, paceTimer);
        }
        }
        finally
        {
            if (paceTimer != IntPtr.Zero) CloseHandle(paceTimer);
        }
    }

    private void RunGdiJpegLoop(
        MonitorInfo mon,
        int cropX, int cropY, int cropW, int cropH,
        int fps,
        string preset,
        bool showCursor,
        CancellationToken ct)
    {
        ActiveEncoder = "GDI+JPEG";
        ActiveCodec = "jpeg";

        ImageCodecInfo? jpegCodec = ImageCodecInfo.GetImageEncoders()
            .FirstOrDefault(c => c.FormatID == ImageFormat.Jpeg.Guid);
        if (jpegCodec == null)
        {
            _emitDiagnostic("encoder_fallback", "A JPEG enkóder nem elérhető ezen a Windows rendszeren.");
            return;
        }

        long quality = preset switch
        {
            "fast" => 55,
            "sharp" => 82,
            _ => 68
        };

        int maxW = preset == "sharp" ? 1920 : 1280;
        int dstW = cropW > maxW ? maxW : cropW;
        int dstH = cropW > maxW ? Math.Max(1, (int)Math.Round(cropH * ((double)maxW / cropW))) : cropH;
        int frameDelayMs = Math.Max(12, 1000 / Math.Max(10, fps));

        using var encParams = new EncoderParameters(1);
        using var qualityParam = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, quality);
        encParams.Param[0] = qualityParam;

        using var srcBmp = new Bitmap(cropW, cropH, PixelFormat.Format24bppRgb);
        using var dstBmp = dstW != cropW ? new Bitmap(dstW, dstH, PixelFormat.Format24bppRgb) : null;
        using var ms = new MemoryStream(131072);

        var monotonicClock = Stopwatch.StartNew();
        var fpsTimer = Stopwatch.StartNew();
        int frameCount = 0;

        while (!ct.IsCancellationRequested)
        {
            if (!_hasViewers())
            {
                Thread.Sleep(80);
                continue;
            }

            long capMs = monotonicClock.ElapsedMilliseconds;
            var sw = Stopwatch.StartNew();

            try
            {
                using (Graphics gSrc = Graphics.FromImage(srcBmp))
                {
                    IntPtr hdcDest = IntPtr.Zero;
                    IntPtr hdcSrc = IntPtr.Zero;
                    try
                    {
                        hdcDest = gSrc.GetHdc();
                        hdcSrc = GetDC(IntPtr.Zero);
                        if (hdcDest != IntPtr.Zero && hdcSrc != IntPtr.Zero)
                        {
                            MonitorInfo live = VirtualDisplay.IsSynthetic(mon) ? (VirtualDisplay.CurrentMonitor ?? mon) : mon;
                            BitBlt(hdcDest, 0, 0, cropW, cropH, hdcSrc, live.Left + cropX, live.Top + cropY, SRCCOPY_CAPTUREBLT);
                            if (showCursor) NativeInput.DrawSystemCursor(hdcDest, live.Left + cropX, live.Top + cropY);
                        }
                    }
                    finally
                    {
                        if (hdcSrc != IntPtr.Zero) ReleaseDC(IntPtr.Zero, hdcSrc);
                        if (hdcDest != IntPtr.Zero) gSrc.ReleaseHdc(hdcDest);
                    }
                }

                var encSw = Stopwatch.StartNew();
                ms.SetLength(0);
                // 11-byte v2.0 JPEG header: [0]=0x02, [1..8]=capTimestampMs (uint64 LE), [9..10]=encMs (uint16 LE)
                ms.Write(new byte[11], 0, 11);
                if (dstBmp != null)
                {
                    using (Graphics gDst = Graphics.FromImage(dstBmp))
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
                encSw.Stop();

                byte[] packet = ms.ToArray();
                packet[0] = 0x02;
                BinaryPrimitives.WriteUInt64LittleEndian(packet.AsSpan(1, 8), (ulong)capMs);
                ushort encMs = (ushort)Math.Clamp(encSw.ElapsedMilliseconds, 0, ushort.MaxValue);
                BinaryPrimitives.WriteUInt16LittleEndian(packet.AsSpan(9, 2), encMs);

                LastEncodeMs = encMs;
                LastCapToSendMs = (int)sw.ElapsedMilliseconds;
                _broadcastFrame(packet, true);

                frameCount++;
                if (fpsTimer.ElapsedMilliseconds >= 1000)
                {
                    CurrentFps = (int)Math.Round(frameCount * 1000.0 / fpsTimer.ElapsedMilliseconds);
                    frameCount = 0;
                    fpsTimer.Restart();
                }
            }
            catch { }

            int wait = frameDelayMs - (int)sw.ElapsedMilliseconds;
            if (wait > 0) Thread.Sleep(wait);
        }
    }
}

internal enum DxgiAcquireStatus
{
    Ok,
    Timeout,
    AccessLost
}

internal sealed unsafe class DxgiDuplicator : IDisposable
{
    private readonly MonitorInfo _mon;
    private readonly int _cropX, _cropY, _cropW, _cropH;

    private IntPtr _device;
    private IntPtr _context;
    private IntPtr _duplication;
    private IntPtr _stagingTex;
    private IntPtr _output1;

    private DxgiDuplicator(MonitorInfo mon, int cropX, int cropY, int cropW, int cropH)
    {
        _mon = mon;
        _cropX = cropX;
        _cropY = cropY;
        _cropW = cropW;
        _cropH = cropH;
    }

    public static DxgiDuplicator? TryCreate(MonitorInfo mon, int cropX, int cropY, int cropW, int cropH)
    {
        var dup = new DxgiDuplicator(mon, cropX, cropY, cropW, cropH);
        if (dup.Initialize()) return dup;
        dup.Dispose();
        return null;
    }

    private bool Initialize()
    {
        IntPtr factory = IntPtr.Zero;
        IntPtr adapter = IntPtr.Zero;
        IntPtr output = IntPtr.Zero;
        try
        {
            Guid iidFactory1 = DxgiCom.IID_IDXGIFactory1;
            if (DxgiCom.CreateDXGIFactory1(&iidFactory1, &factory) != DxgiCom.S_OK || factory == IntPtr.Zero)
                return false;

            if (DxgiCom.Factory1_EnumAdapters1(factory, (uint)_mon.AdapterIndex, out adapter) != DxgiCom.S_OK || adapter == IntPtr.Zero)
                return false;

            if (DxgiCom.Adapter_EnumOutputs(adapter, (uint)_mon.OutputIndex, out output) != DxgiCom.S_OK || output == IntPtr.Zero)
                return false;

            if (DxgiCom.QueryInterface(output, DxgiCom.IID_IDXGIOutput1, out _output1) != DxgiCom.S_OK || _output1 == IntPtr.Zero)
                return false;

            uint* fls = stackalloc uint[] { 0xb000, 0xa100, 0xa000 }; // 11_0, 10_1, 10_0
            uint chosenFl = 0;
            IntPtr dev = IntPtr.Zero, ctx = IntPtr.Zero;
            int hrDev = DxgiCom.D3D11CreateDevice(
                adapter,
                DxgiCom.D3D_DRIVER_TYPE_UNKNOWN,
                IntPtr.Zero,
                0,
                fls,
                3,
                DxgiCom.D3D11_SDK_VERSION,
                &dev,
                &chosenFl,
                &ctx);
            if (hrDev != DxgiCom.S_OK || dev == IntPtr.Zero || ctx == IntPtr.Zero)
                return false;

            _device = dev;
            _context = ctx;

            var desc = new DxgiCom.D3D11_TEXTURE2D_DESC
            {
                Width = (uint)_cropW,
                Height = (uint)_cropH,
                MipLevels = 1,
                ArraySize = 1,
                Format = DxgiCom.DXGI_FORMAT_B8G8R8A8_UNORM,
                SampleDesc = new DxgiCom.DXGI_SAMPLE_DESC { Count = 1, Quality = 0 },
                Usage = DxgiCom.D3D11_USAGE_STAGING,
                BindFlags = 0,
                CPUAccessFlags = DxgiCom.D3D11_CPU_ACCESS_READ,
                MiscFlags = 0
            };

            if (DxgiCom.Device_CreateTexture2D(_device, ref desc, out _stagingTex) != DxgiCom.S_OK || _stagingTex == IntPtr.Zero)
                return false;

            return TryReacquire();
        }
        catch
        {
            return false;
        }
        finally
        {
            DxgiCom.SafeRelease(ref output);
            DxgiCom.SafeRelease(ref adapter);
            DxgiCom.SafeRelease(ref factory);
        }
    }

    public bool TryReacquire()
    {
        DxgiCom.SafeRelease(ref _duplication);
        if (_output1 == IntPtr.Zero || _device == IntPtr.Zero) return false;
        return DxgiCom.Output1_DuplicateOutput(_output1, _device, out _duplication) == DxgiCom.S_OK && _duplication != IntPtr.Zero;
    }

    public DxgiAcquireStatus AcquireNv12Frame(byte[] nv12Dest, int timeoutMs, bool showCursor, int originX, int originY)
    {
        if (_duplication == IntPtr.Zero) return DxgiAcquireStatus.AccessLost;

        int hr = DxgiCom.Duplication_AcquireNextFrame(_duplication, (uint)timeoutMs, out _, out IntPtr resource);
        if (hr == DxgiCom.DXGI_ERROR_WAIT_TIMEOUT) return DxgiAcquireStatus.Timeout;
        if (hr == DxgiCom.DXGI_ERROR_ACCESS_LOST) return DxgiAcquireStatus.AccessLost;
        if (hr != DxgiCom.S_OK || resource == IntPtr.Zero) return DxgiAcquireStatus.Timeout;

        try
        {
            if (DxgiCom.QueryInterface(resource, DxgiCom.IID_ID3D11Texture2D, out IntPtr desktopTex) == DxgiCom.S_OK &&
                desktopTex != IntPtr.Zero)
            {
                try
                {
                    var box = new DxgiCom.D3D11_BOX
                    {
                        Left = (uint)_cropX,
                        Top = (uint)_cropY,
                        Front = 0,
                        Right = (uint)(_cropX + _cropW),
                        Bottom = (uint)(_cropY + _cropH),
                        Back = 1
                    };
                    DxgiCom.Context_CopySubresourceRegion(_context, _stagingTex, 0, 0, 0, 0, desktopTex, 0, ref box);
                }
                finally
                {
                    DxgiCom.Release(desktopTex);
                }
            }
        }
        finally
        {
            DxgiCom.Release(resource);
            DxgiCom.Duplication_ReleaseFrame(_duplication);
        }

        if (DxgiCom.Context_Map(_context, _stagingTex, 0, DxgiCom.D3D11_MAP_READ, 0, out DxgiCom.D3D11_MAPPED_SUBRESOURCE mapped) != DxgiCom.S_OK)
            return DxgiAcquireStatus.Timeout;

        try
        {
            ConvertBgraToNv12((byte*)mapped.pData, (int)mapped.RowPitch, _cropW, _cropH, nv12Dest);
            if (showCursor)
            {
                OverlaySimpleCrosshairIfNeeded(nv12Dest, _cropW, _cropH, originX, originY);
            }
            return DxgiAcquireStatus.Ok;
        }
        finally
        {
            DxgiCom.Context_Unmap(_context, _stagingTex, 0);
        }
    }

    private static void ConvertBgraToNv12(byte* bgra, int rowPitch, int width, int height, byte[] nv12)
    {
        int uvOffset = width * height;
        fixed (byte* dst = nv12)
        {
            byte* yPlane = dst;
            byte* uvPlane = dst + uvOffset;

            nint bgraAddr = (nint)bgra;
            nint yAddr = (nint)yPlane;
            nint uvAddr = (nint)uvPlane;
            int pairs = height / 2;
            Parallel.For(0, pairs, pair =>
            {
                int y = pair * 2;
                byte* row0 = (byte*)bgraAddr + y * rowPitch;
                byte* row1 = (byte*)bgraAddr + (y + 1) * rowPitch;
                byte* yRow0 = (byte*)yAddr + y * width;
                byte* yRow1 = (byte*)yAddr + (y + 1) * width;
                byte* uvRow = (byte*)uvAddr + pair * width;

                for (int x = 0; x < width; x += 2)
                {
                    int x4 = x * 4;
                    int b00 = row0[x4], g00 = row0[x4 + 1], r00 = row0[x4 + 2];
                    int b01 = row0[x4 + 4], g01 = row0[x4 + 5], r01 = row0[x4 + 6];
                    int b10 = row1[x4], g10 = row1[x4 + 1], r10 = row1[x4 + 2];
                    int b11 = row1[x4 + 4], g11 = row1[x4 + 5], r11 = row1[x4 + 6];

                    yRow0[x] = (byte)(((66 * r00 + 129 * g00 + 25 * b00 + 128) >> 8) + 16);
                    yRow0[x + 1] = (byte)(((66 * r01 + 129 * g01 + 25 * b01 + 128) >> 8) + 16);
                    yRow1[x] = (byte)(((66 * r10 + 129 * g10 + 25 * b10 + 128) >> 8) + 16);
                    yRow1[x + 1] = (byte)(((66 * r11 + 129 * g11 + 25 * b11 + 128) >> 8) + 16);

                    int rAvg = (r00 + r01 + r10 + r11) >> 2;
                    int gAvg = (g00 + g01 + g10 + g11) >> 2;
                    int bAvg = (b00 + b01 + b10 + b11) >> 2;

                    uvRow[x] = (byte)Math.Clamp(((-38 * rAvg - 74 * gAvg + 112 * bAvg + 128) >> 8) + 128, 16, 240);
                    uvRow[x + 1] = (byte)Math.Clamp(((112 * rAvg - 94 * gAvg - 18 * bAvg + 128) >> 8) + 128, 16, 240);
                }
            });
        }
    }

    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out NativeInput.Win32Point pt);

    private static void OverlaySimpleCrosshairIfNeeded(byte[] nv12, int width, int height, int originX, int originY)
    {
        if (!GetCursorPos(out NativeInput.Win32Point pt)) return;
        int cx = pt.X - originX;
        int cy = pt.Y - originY;
        if (cx < 2 || cy < 2 || cx >= width - 2 || cy >= height - 2) return;

        // Crisp high-contrast pointer dot in Y plane
        for (int dy = -3; dy <= 3; dy++)
        {
            int py = cy + dy;
            if (py < 0 || py >= height) continue;
            for (int dx = -3; dx <= 3; dx++)
            {
                int px = cx + dx;
                if (px < 0 || px >= width) continue;
                int d2 = dx * dx + dy * dy;
                if (d2 <= 4) nv12[py * width + px] = 240;
                else if (d2 <= 9) nv12[py * width + px] = 16;
            }
        }
    }

    public void Dispose()
    {
        DxgiCom.SafeRelease(ref _duplication);
        DxgiCom.SafeRelease(ref _stagingTex);
        DxgiCom.SafeRelease(ref _output1);
        DxgiCom.SafeRelease(ref _context);
        DxgiCom.SafeRelease(ref _device);
    }
}

internal sealed unsafe class MfVideoEncoder : IFrameEncoder
{
    private IntPtr _mft;
    private IntPtr _codecApi;
    private IntPtr _eventGen;
    private bool _isAsync;
    private int _pendingNeedInput;
    private int _pendingHaveOutput;
    private bool _providesSamples;
    private uint _outputBufferSize;
    private byte[]? _cachedVps;
    private byte[]? _cachedSps;
    private byte[]? _cachedPps;

    public string EncoderName { get; private set; } = "MF";
    public bool IsHevc { get; private set; }
    public bool IsHardware { get; private set; }

    public static MfVideoEncoder? TryCreate(int width, int height, int fps, int mbps, string codecPref)
    {
        var candidates = new List<(Guid Subtype, bool Hardware, bool Hevc)>();
        bool wantHevc = codecPref.Equals("hevc", StringComparison.OrdinalIgnoreCase) ||
                        codecPref.Equals("auto", StringComparison.OrdinalIgnoreCase);

        if (wantHevc)
        {
            candidates.Add((DxgiCom.MFVideoFormat_HEVC, true, true));
        }
        candidates.Add((DxgiCom.MFVideoFormat_H264, true, false));
        candidates.Add((DxgiCom.MFVideoFormat_H264, false, false));

        foreach (var (subtype, hw, hevc) in candidates)
        {
            var enc = new MfVideoEncoder { IsHevc = hevc, IsHardware = hw };
            if (enc.TryInitialize(width, height, fps, mbps, subtype, hw))
            {
                return enc;
            }
            enc.Dispose();
        }
        return null;
    }

    private bool TryInitialize(int width, int height, int fps, int mbps, Guid outSubtype, bool hardwareOnly)
    {
        var outInfo = new DxgiCom.MFT_REGISTER_TYPE_INFO
        {
            guidMajorType = DxgiCom.MFMediaType_Video,
            guidSubtype = outSubtype
        };
        uint flags = hardwareOnly
            ? (DxgiCom.MFT_ENUM_FLAG_HARDWARE | DxgiCom.MFT_ENUM_FLAG_ASYNCMFT | DxgiCom.MFT_ENUM_FLAG_SORTANDFILTER)
            : (DxgiCom.MFT_ENUM_FLAG_SYNCMFT | DxgiCom.MFT_ENUM_FLAG_LOCALMFT | DxgiCom.MFT_ENUM_FLAG_SORTANDFILTER);

        IntPtr* ppActivates = null;
        uint count = 0;
        if (DxgiCom.MFTEnumEx(DxgiCom.MFT_CATEGORY_VIDEO_ENCODER, flags, null, &outInfo, &ppActivates, &count) != DxgiCom.S_OK ||
            count == 0 || ppActivates == null)
        {
            return false;
        }

        try
        {
            for (uint i = 0; i < count; i++)
            {
                IntPtr activate = ppActivates[i];
                if (activate == IntPtr.Zero) continue;

                string name = DxgiCom.Attributes_GetAllocatedString(activate, DxgiCom.MFT_FRIENDLY_NAME_Attribute)
                              ?? (IsHevc ? "MF HEVC" : "MF H.264");

                if (DxgiCom.Activate_ActivateObject(activate, DxgiCom.IID_IMFTransform, out IntPtr mft) != DxgiCom.S_OK || mft == IntPtr.Zero)
                    continue;

                if (ConfigureMft(mft, width, height, fps, mbps, outSubtype))
                {
                    _mft = mft;
                    EncoderName = name;
                    return true;
                }

                DxgiCom.Release(mft);
            }
        }
        finally
        {
            for (uint i = 0; i < count; i++)
            {
                if (ppActivates[i] != IntPtr.Zero) DxgiCom.Release(ppActivates[i]);
            }
            Marshal.FreeCoTaskMem((IntPtr)ppActivates);
        }

        return false;
    }

    private bool ConfigureMft(IntPtr mft, int width, int height, int fps, int mbps, Guid outSubtype)
    {
        // Unlock async hardware MFT if needed
        if (DxgiCom.MFT_GetAttributes(mft, out IntPtr attrs) == DxgiCom.S_OK && attrs != IntPtr.Zero)
        {
            try
            {
                if (DxgiCom.Attributes_GetUINT32(attrs, DxgiCom.MF_TRANSFORM_ASYNC, out uint isAsync) == DxgiCom.S_OK && isAsync != 0)
                {
                    DxgiCom.Attributes_SetUINT32(attrs, DxgiCom.MF_TRANSFORM_ASYNC_UNLOCK, 1);
                }
            }
            finally
            {
                DxgiCom.Release(attrs);
            }
        }

        // Configure ICodecAPI low-latency settings before media types
        if (DxgiCom.QueryInterface(mft, DxgiCom.IID_ICodecAPI, out IntPtr codecApi) == DxgiCom.S_OK && codecApi != IntPtr.Zero)
        {
            _codecApi = codecApi;
            DxgiCom.CodecAPI_SetValueBool(_codecApi, DxgiCom.CODECAPI_AVLowLatencyMode, true);
            DxgiCom.CodecAPI_SetValueUInt32(_codecApi, DxgiCom.CODECAPI_AVEncCommonRateControlMode, 0); // CBR
            DxgiCom.CodecAPI_SetValueUInt32(_codecApi, DxgiCom.CODECAPI_AVEncCommonMeanBitRate, (uint)(mbps * 1_000_000));
            DxgiCom.CodecAPI_SetValueUInt32(_codecApi, DxgiCom.CODECAPI_AVEncMPVGOPSize, (uint)fps);
        }

        IntPtr outType = IntPtr.Zero;
        IntPtr inType = IntPtr.Zero;
        try
        {
            if (DxgiCom.MFCreateMediaType(&outType) != DxgiCom.S_OK) return false;
            DxgiCom.Attributes_SetGUID(outType, DxgiCom.MF_MT_MAJOR_TYPE, DxgiCom.MFMediaType_Video);
            DxgiCom.Attributes_SetGUID(outType, DxgiCom.MF_MT_SUBTYPE, outSubtype);
            DxgiCom.Attributes_SetUINT32(outType, DxgiCom.MF_MT_AVG_BITRATE, (uint)(mbps * 1_000_000));
            DxgiCom.Attributes_SetUINT32(outType, DxgiCom.MF_MT_INTERLACE_MODE, 2); // Progressive
            DxgiCom.Attributes_SetUINT64(outType, DxgiCom.MF_MT_FRAME_SIZE, DxgiCom.Pack2UInt32((uint)width, (uint)height));
            DxgiCom.Attributes_SetUINT64(outType, DxgiCom.MF_MT_FRAME_RATE, DxgiCom.Pack2UInt32((uint)fps, 1));
            DxgiCom.Attributes_SetUINT64(outType, DxgiCom.MF_MT_PIXEL_ASPECT_RATIO, DxgiCom.Pack2UInt32(1, 1));
            if (!IsHevc) DxgiCom.Attributes_SetUINT32(outType, DxgiCom.MF_MT_MPEG2_PROFILE, 77); // Main profile

            if (DxgiCom.MFT_SetOutputType(mft, 0, outType, 0) != DxgiCom.S_OK) return false;

            if (DxgiCom.MFCreateMediaType(&inType) != DxgiCom.S_OK) return false;
            DxgiCom.Attributes_SetGUID(inType, DxgiCom.MF_MT_MAJOR_TYPE, DxgiCom.MFMediaType_Video);
            DxgiCom.Attributes_SetGUID(inType, DxgiCom.MF_MT_SUBTYPE, DxgiCom.MFVideoFormat_NV12);
            DxgiCom.Attributes_SetUINT32(inType, DxgiCom.MF_MT_INTERLACE_MODE, 2);
            DxgiCom.Attributes_SetUINT64(inType, DxgiCom.MF_MT_FRAME_SIZE, DxgiCom.Pack2UInt32((uint)width, (uint)height));
            DxgiCom.Attributes_SetUINT64(inType, DxgiCom.MF_MT_FRAME_RATE, DxgiCom.Pack2UInt32((uint)fps, 1));
            DxgiCom.Attributes_SetUINT64(inType, DxgiCom.MF_MT_PIXEL_ASPECT_RATIO, DxgiCom.Pack2UInt32(1, 1));

            if (DxgiCom.MFT_SetInputType(mft, 0, inType, 0) != DxgiCom.S_OK) return false;

            if (DxgiCom.MFT_GetOutputStreamInfo(mft, 0, out DxgiCom.MFT_OUTPUT_STREAM_INFO streamInfo) == DxgiCom.S_OK)
            {
                _providesSamples = (streamInfo.dwFlags & DxgiCom.MFT_OUTPUT_STREAM_PROVIDES_SAMPLES) != 0;
                _outputBufferSize = Math.Max(streamInfo.cbSize, (uint)(width * height));
            }
            else
            {
                _outputBufferSize = (uint)(width * height);
            }

            DxgiCom.MFT_ProcessMessage(mft, DxgiCom.MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, UIntPtr.Zero);
            DxgiCom.MFT_ProcessMessage(mft, DxgiCom.MFT_MESSAGE_NOTIFY_START_OF_STREAM, UIntPtr.Zero);

            if (DxgiCom.QueryInterface(mft, DxgiCom.IID_IMFMediaEventGenerator, out IntPtr eventGen) == DxgiCom.S_OK &&
                eventGen != IntPtr.Zero)
            {
                _eventGen = eventGen;
                _isAsync = true;
                PumpAsyncEvents();
            }
            else if (IsHardware)
            {
                // Hardware MFTs must expose IMFMediaEventGenerator.
                return false;
            }

            return true;
        }
        finally
        {
            DxgiCom.SafeRelease(ref outType);
            DxgiCom.SafeRelease(ref inType);
        }
    }

    public void SetBitrate(uint bps)
    {
        if (_codecApi != IntPtr.Zero)
        {
            DxgiCom.CodecAPI_SetValueUInt32(_codecApi, DxgiCom.CODECAPI_AVEncCommonMeanBitRate, bps);
        }
    }

    public void ForceKeyframe()
    {
        if (_codecApi != IntPtr.Zero)
        {
            DxgiCom.CodecAPI_SetValueUInt32(_codecApi, DxgiCom.CODECAPI_AVEncVideoForceKeyFrame, 1);
        }
    }

    public byte[]? EncodeFrame(byte[] nv12Data, long sampleTimeHns, long durationHns, ulong capTimestampMs, out bool isKeyframe)
    {
        isKeyframe = false;
        if (_mft == IntPtr.Zero) return null;

        IntPtr inSample = IntPtr.Zero;
        IntPtr inBuf = IntPtr.Zero;
        try
        {
            if (!TryCreateInputSample(nv12Data, sampleTimeHns, durationHns, out inSample, out inBuf))
                return null;

            if (_isAsync)
            {
                if (!WaitForAsyncNeedInput(80)) return null;
                int hrIn = DxgiCom.MFT_ProcessInput(_mft, 0, inSample, 0);
                if (hrIn == DxgiCom.MF_E_NOTACCEPTING)
                {
                    if (!WaitForAsyncNeedInput(80)) return null;
                    hrIn = DxgiCom.MFT_ProcessInput(_mft, 0, inSample, 0);
                }
                if (hrIn != DxgiCom.S_OK) return null;
                if (_pendingNeedInput > 0) _pendingNeedInput--;

                if (!WaitForAsyncHaveOutput(80)) return null;
                byte[]? asyncPacket = DrainOutputSample(capTimestampMs, out isKeyframe);
                if (_pendingHaveOutput > 0) _pendingHaveOutput--;
                return asyncPacket;
            }

            int syncHr = DxgiCom.MFT_ProcessInput(_mft, 0, inSample, 0);
            if (syncHr != DxgiCom.S_OK) return null;
        }
        finally
        {
            DxgiCom.SafeRelease(ref inBuf);
            DxgiCom.SafeRelease(ref inSample);
        }

        return DrainOutputSample(capTimestampMs, out isKeyframe);
    }

    private bool TryCreateInputSample(byte[] nv12Data, long sampleTimeHns, long durationHns, out IntPtr inSample, out IntPtr inBuf)
    {
        inSample = IntPtr.Zero;
        inBuf = IntPtr.Zero;
        IntPtr sampleLocal = IntPtr.Zero;
        IntPtr bufLocal = IntPtr.Zero;
        if (DxgiCom.MFCreateSample(&sampleLocal) != DxgiCom.S_OK) return false;
        if (DxgiCom.MFCreateMemoryBuffer((uint)nv12Data.Length, &bufLocal) != DxgiCom.S_OK)
        {
            DxgiCom.SafeRelease(ref sampleLocal);
            return false;
        }
        inSample = sampleLocal;
        inBuf = bufLocal;

        if (DxgiCom.Buffer_Lock(inBuf, out IntPtr pDst, out _, out _) == DxgiCom.S_OK)
        {
            try
            {
                Marshal.Copy(nv12Data, 0, pDst, nv12Data.Length);
            }
            finally
            {
                DxgiCom.Buffer_Unlock(inBuf);
            }
            DxgiCom.Buffer_SetCurrentLength(inBuf, (uint)nv12Data.Length);
        }

        DxgiCom.Sample_AddBuffer(inSample, inBuf);
        DxgiCom.Sample_SetSampleTime(inSample, sampleTimeHns);
        DxgiCom.Sample_SetSampleDuration(inSample, durationHns);
        return true;
    }

    private void PumpAsyncEvents()
    {
        if (_eventGen == IntPtr.Zero) return;
        while (true)
        {
            int hr = DxgiCom.EventGenerator_GetEvent(_eventGen, DxgiCom.MF_EVENT_FLAG_NO_WAIT, out IntPtr ev);
            if (hr == DxgiCom.MF_E_NO_EVENTS_AVAILABLE || hr != DxgiCom.S_OK || ev == IntPtr.Zero)
                break;

            try
            {
                if (DxgiCom.MediaEvent_GetType(ev, out uint type) == DxgiCom.S_OK)
                {
                    if (type == DxgiCom.METransformNeedInput) _pendingNeedInput++;
                    else if (type == DxgiCom.METransformHaveOutput) _pendingHaveOutput++;
                }
            }
            finally
            {
                DxgiCom.Release(ev);
            }
        }
    }

    private bool WaitForAsyncNeedInput(int timeoutMs)
    {
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < timeoutMs)
        {
            PumpAsyncEvents();
            if (_pendingNeedInput > 0) return true;
            Thread.Sleep(1);
        }
        PumpAsyncEvents();
        return _pendingNeedInput > 0;
    }

    private bool WaitForAsyncHaveOutput(int timeoutMs)
    {
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < timeoutMs)
        {
            PumpAsyncEvents();
            if (_pendingHaveOutput > 0) return true;
            Thread.Sleep(1);
        }
        PumpAsyncEvents();
        return _pendingHaveOutput > 0;
    }

    private byte[]? DrainOutputSample(ulong capTimestampMs, out bool isKeyframe)
    {
        isKeyframe = false;
        IntPtr outSample = IntPtr.Zero;
        IntPtr outMemBuf = IntPtr.Zero;
        try
        {
            var outData = new DxgiCom.MFT_OUTPUT_DATA_BUFFER { dwStreamID = 0 };
            if (!_providesSamples)
            {
                if (DxgiCom.MFCreateSample(&outSample) != DxgiCom.S_OK) return null;
                if (DxgiCom.MFCreateMemoryBuffer(_outputBufferSize, &outMemBuf) != DxgiCom.S_OK) return null;
                DxgiCom.Sample_AddBuffer(outSample, outMemBuf);
                outData.pSample = outSample;
            }

            int hrOut = DxgiCom.MFT_ProcessOutput(_mft, 0, 1, ref outData, out _);
            if (outData.pEvents != IntPtr.Zero) DxgiCom.Release(outData.pEvents);

            if (hrOut == DxgiCom.MF_E_TRANSFORM_NEED_MORE_INPUT) return null;
            if (hrOut != DxgiCom.S_OK || outData.pSample == IntPtr.Zero) return null;

            IntPtr resultSample = outData.pSample;
            try
            {
                if (DxgiCom.Sample_ConvertToContiguousBuffer(resultSample, out IntPtr contigBuf) != DxgiCom.S_OK || contigBuf == IntPtr.Zero)
                    return null;

                try
                {
                    if (DxgiCom.Buffer_Lock(contigBuf, out IntPtr pOut, out _, out uint curLen) != DxgiCom.S_OK || curLen == 0)
                        return null;

                    try
                    {
                        var annexB = new ReadOnlySpan<byte>((void*)pOut, (int)curLen);
                        return BuildLengthPrefixedPacket(annexB, capTimestampMs, out isKeyframe);
                    }
                    finally
                    {
                        DxgiCom.Buffer_Unlock(contigBuf);
                    }
                }
                finally
                {
                    DxgiCom.Release(contigBuf);
                }
            }
            finally
            {
                if (_providesSamples) DxgiCom.Release(resultSample);
            }
        }
        finally
        {
            DxgiCom.SafeRelease(ref outMemBuf);
            DxgiCom.SafeRelease(ref outSample);
        }
    }

    private byte[]? BuildLengthPrefixedPacket(ReadOnlySpan<byte> annexB, ulong capTimestampMs, out bool isKeyframe)
    {
        isKeyframe = false;
        var nals = SplitAnnexBNals(annexB);
        if (nals.Count == 0) return null;

        bool hasParamSets = false;
        foreach (byte[] nal in nals)
        {
            if (nal.Length == 0) continue;
            if (IsHevc)
            {
                int nalType = (nal[0] >> 1) & 0x3F;
                if (nalType == 32) { _cachedVps = nal; hasParamSets = true; }
                else if (nalType == 33) { _cachedSps = nal; hasParamSets = true; }
                else if (nalType == 34) { _cachedPps = nal; hasParamSets = true; }
                else if (nalType is >= 16 and <= 21) { isKeyframe = true; }
            }
            else
            {
                int nalType = nal[0] & 0x1F;
                if (nalType == 7) { _cachedSps = nal; hasParamSets = true; }
                else if (nalType == 8) { _cachedPps = nal; hasParamSets = true; }
                else if (nalType == 5) { isKeyframe = true; }
            }
        }

        // On keyframes, ensure parameter sets are prepended
        var finalNals = new List<byte[]>(nals.Count + 3);
        if (isKeyframe && !hasParamSets)
        {
            if (IsHevc)
            {
                if (_cachedVps != null) { finalNals.Add(_cachedVps); hasParamSets = true; }
                if (_cachedSps != null) { finalNals.Add(_cachedSps); hasParamSets = true; }
                if (_cachedPps != null) { finalNals.Add(_cachedPps); hasParamSets = true; }
            }
            else
            {
                if (_cachedSps != null) { finalNals.Add(_cachedSps); hasParamSets = true; }
                if (_cachedPps != null) { finalNals.Add(_cachedPps); hasParamSets = true; }
            }
        }
        finalNals.AddRange(nals);

        int payloadBytes = 0;
        foreach (byte[] n in finalNals) payloadBytes += 4 + n.Length;

        // v2.0 12-byte header: [0]=0x03(H264)/0x04(HEVC), [1]=flags, [2..9]=capTimestampMs(u64 LE), [10..11]=encMs(u16 LE)
        byte[] packet = new byte[12 + payloadBytes];
        packet[0] = IsHevc ? (byte)0x04 : (byte)0x03;
        packet[1] = (byte)((isKeyframe ? 1 : 0) | (hasParamSets ? 2 : 0));
        BinaryPrimitives.WriteUInt64LittleEndian(packet.AsSpan(2, 8), capTimestampMs);
        // encMs filled by caller at [10..11]

        int offset = 12;
        foreach (byte[] n in finalNals)
        {
            BinaryPrimitives.WriteInt32BigEndian(packet.AsSpan(offset, 4), n.Length);
            Buffer.BlockCopy(n, 0, packet, offset + 4, n.Length);
            offset += 4 + n.Length;
        }
        return packet;
    }

    private static List<byte[]> SplitAnnexBNals(ReadOnlySpan<byte> data)
    {
        var list = new List<byte[]>(4);
        int i = 0;
        int len = data.Length;

        while (i < len)
        {
            int start = FindStartCode(data, i, out int scLen);
            if (start < 0) break;
            int nalStart = start + scLen;
            int next = FindStartCode(data, nalStart, out _);
            int nalEnd = next >= 0 ? next : len;
            if (nalEnd > nalStart)
            {
                list.Add(data.Slice(nalStart, nalEnd - nalStart).ToArray());
            }
            if (next < 0) break;
            i = next;
        }
        return list;
    }

    private static int FindStartCode(ReadOnlySpan<byte> data, int offset, out int scLen)
    {
        scLen = 0;
        for (int i = offset; i <= data.Length - 3; i++)
        {
            if (data[i] == 0 && data[i + 1] == 0)
            {
                if (data[i + 2] == 1) { scLen = 3; return i; }
                if (i + 3 < data.Length && data[i + 2] == 0 && data[i + 3] == 1) { scLen = 4; return i; }
            }
        }
        return -1;
    }

    public void Dispose()
    {
        if (_mft != IntPtr.Zero)
        {
            try
            {
                DxgiCom.MFT_ProcessMessage(_mft, DxgiCom.MFT_MESSAGE_NOTIFY_END_OF_STREAM, UIntPtr.Zero);
                DxgiCom.MFT_ProcessMessage(_mft, DxgiCom.MFT_MESSAGE_NOTIFY_END_STREAMING, UIntPtr.Zero);
            }
            catch { }
        }
        DxgiCom.SafeRelease(ref _eventGen);
        DxgiCom.SafeRelease(ref _codecApi);
        DxgiCom.SafeRelease(ref _mft);
        _isAsync = false;
        _pendingNeedInput = 0;
        _pendingHaveOutput = 0;
    }
}
