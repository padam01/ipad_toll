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
    private MonitorInfo? _currentMonitorSnap;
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
                    long adapterLuid = 0;
                    if (DxgiCom.Adapter1_GetDesc1(adapter, out DxgiCom.DXGI_ADAPTER_DESC1 aDesc) == DxgiCom.S_OK)
                    {
                        adapterLuid = aDesc.AdapterLuid;
                    }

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
                                    devName,
                                    adapterLuid));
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
        MonitorInfo monSnap = NativeInput.GetMonitor(settings.Monitor);
        lock (_lock)
        {
            if (_cts != null &&
                _workerTask is { IsCompleted: false } &&
                SameSettings(_currentSettings, settings) &&
                SameMonitorGeometry(_currentMonitorSnap, monSnap))
            {
                RequestKeyframe();
                return;
            }

            StopLocked();
            _currentSettings = settings;
            _currentMonitorSnap = monSnap;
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

    private static bool SameMonitorGeometry(MonitorInfo? a, MonitorInfo? b)
    {
        if (a == null || b == null) return false;
        return a.Left == b.Left
            && a.Top == b.Top
            && a.Right == b.Right
            && a.Bottom == b.Bottom
            && a.AdapterIndex == b.AdapterIndex
            && a.OutputIndex == b.OutputIndex
            && string.Equals(a.DeviceName, b.DeviceName, StringComparison.OrdinalIgnoreCase);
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
        _currentMonitorSnap = null;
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

        bool mfStarted = false;
        try
        {
            mfStarted = DxgiCom.MFStartup(DxgiCom.MF_VERSION, DxgiCom.MFSTARTUP_LITE) == DxgiCom.S_OK;
            using var dup = DxgiDuplicator.TryCreate(mon, cropX, cropY, cropW, cropH);
            using IFrameEncoder? enc = dup != null ? CreateEncoder(cropW, cropH, fps, targetMbps, cfg.Codec, mon.AdapterLuid) : null;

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
        RunGdiJpegLoop(mon, cfg.Crop, Math.Min(fps, 60), cfg.Preset, cfg.ShowCursor, ct);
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
            using IFrameEncoder? enc = CreateEncoder(cropW, cropH, fps, targetMbps, cfg.Codec, 0);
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
        RunGdiJpegLoop(mon, cfg.Crop, Math.Min(fps, 60), cfg.Preset, cfg.ShowCursor, ct);
    }

    private static IFrameEncoder? CreateEncoder(int width, int height, int fps, int mbps, string codecPref, long adapterLuid)
    {
        bool hevcOnly = codecPref.Equals("hevc", StringComparison.OrdinalIgnoreCase);
        if (!hevcOnly)
        {
            var nvenc = NvencH264Encoder.TryCreate(width, height, fps, mbps, adapterLuid);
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
            DxgiDuplicator.ConvertBgraToNv12((byte*)data.Scan0, data.Stride, width, height, nv12);
        }
        finally
        {
            bmp.UnlockBits(data);
        }
    }

    public static (int X, int Y, int W, int H) ComputeEvenCropPixels(MonitorInfo mon, CropRect crop)
    {
        int x = Math.Clamp((int)Math.Round(crop.X * mon.Width), 0, Math.Max(0, mon.Width - 64));
        int y = Math.Clamp((int)Math.Round(crop.Y * mon.Height), 0, Math.Max(0, mon.Height - 64));
        int w = Math.Clamp((int)Math.Round(crop.W * mon.Width), 64, mon.Width - x);
        int h = Math.Clamp((int)Math.Round(crop.H * mon.Height), 64, mon.Height - y);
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

                int acquireWaitMs = haveDesktopFrame ? 0 : Math.Min(16, frameIntervalMs);
                DxgiAcquireStatus status = dup.AcquireNv12Frame(nv12Buf, acquireWaitMs, showCursor, mon.Left + cropX, mon.Top + cropY);
                if (status == DxgiAcquireStatus.UnsupportedFormat)
                {
                    throw new NotSupportedException("Nem támogatott DXGI pixelformátum.");
                }
                if (status == DxgiAcquireStatus.AccessLost)
                {
                    HostLog.Info("[Video] DXGI ACCESS_LOST — újranyitás...");
                    if (!dup.TryReacquire())
                    {
                        if (forceKey) RequestKeyframe();
                        Thread.Sleep(250);
                        continue;
                    }
                    enc.ForceKeyframe();
                    continue;
                }

                if (!haveDesktopFrame)
                {
                    if (status != DxgiAcquireStatus.Ok)
                    {
                        if (forceKey) RequestKeyframe();
                        continue;
                    }
                    haveDesktopFrame = true;
                }

                if (forceKey) enc.ForceKeyframe();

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
                else if (!enc.IsPriming)
                {
                    consecutiveEncodeMisses++;
                    if (consecutiveEncodeMisses >= 60)
                    {
                        throw new InvalidOperationException("A MediaFoundation enkóder nem adott ki képkockát.");
                    }
                }

                if (abrTimer.ElapsedMilliseconds >= 1000)
                {
                    int drops = Interlocked.Exchange(ref _droppedFramesWindow, 0);
                    if (drops > 0)
                    {
                        stableSeconds = 0;
                        double nextMbps = Math.Max(2.0, currentMbps * 0.8);
                        if (Math.Abs(nextMbps - currentMbps) >= 0.5 && enc.SetBitrate((uint)(nextMbps * 1_000_000)))
                        {
                            currentMbps = nextMbps;
                            ActiveBitrateMbps = Math.Round(currentMbps, 1);
                        }
                    }
                    else
                    {
                        stableSeconds++;
                        if (stableSeconds >= 4 && currentMbps < targetMbps)
                        {
                            double nextMbps = Math.Min(targetMbps, currentMbps * 1.1 + 0.5);
                            if (enc.SetBitrate((uint)(nextMbps * 1_000_000)))
                            {
                                currentMbps = nextMbps;
                                ActiveBitrateMbps = Math.Round(currentMbps, 1);
                            }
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
        CropRect crop,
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
        int frameDelayMs = Math.Max(12, 1000 / Math.Max(10, fps));

        using var encParams = new EncoderParameters(1);
        using var qualityParam = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, quality);
        encParams.Param[0] = qualityParam;

        Bitmap? srcBmp = null;
        Bitmap? dstBmp = null;
        int cachedCropW = 0, cachedCropH = 0;
        using var ms = new MemoryStream(131072);

        var monotonicClock = Stopwatch.StartNew();
        var fpsTimer = Stopwatch.StartNew();
        int frameCount = 0;

        try
        {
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
                    MonitorInfo live = VirtualDisplay.IsSynthetic(mon) ? (VirtualDisplay.CurrentMonitor ?? mon) : mon;
                    (int cropX, int cropY, int cropW, int cropH) = ComputeEvenCropPixels(live, crop);
                    int dstW = cropW > maxW ? maxW : cropW;
                    int dstH = cropW > maxW ? Math.Max(1, (int)Math.Round(cropH * ((double)maxW / cropW))) : cropH;

                    if (srcBmp == null || cachedCropW != cropW || cachedCropH != cropH)
                    {
                        srcBmp?.Dispose();
                        dstBmp?.Dispose();
                        srcBmp = new Bitmap(cropW, cropH, PixelFormat.Format24bppRgb);
                        dstBmp = dstW != cropW ? new Bitmap(dstW, dstH, PixelFormat.Format24bppRgb) : null;
                        cachedCropW = cropW;
                        cachedCropH = cropH;
                    }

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
        finally
        {
            srcBmp?.Dispose();
            dstBmp?.Dispose();
        }
    }
}

internal enum DxgiAcquireStatus
{
    Ok,
    Timeout,
    AccessLost,
    UnsupportedFormat
}

internal sealed unsafe class DxgiDuplicator : IDisposable
{
    private static readonly Lazy<byte[]> HalfToSrgbLut = new(BuildHalfToSrgbLut);

    private readonly MonitorInfo _mon;
    private readonly int _cropX, _cropY, _cropW, _cropH;

    private IntPtr _device;
    private IntPtr _context;
    private IntPtr _duplication;
    private IntPtr _stagingTex;
    private uint _stagingFormat;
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

            uint* fls = stackalloc uint[] { 0xb000, 0xa100, 0xa000 };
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

            if (!EnsureStagingTexture(DxgiCom.DXGI_FORMAT_B8G8R8A8_UNORM))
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

    private bool EnsureStagingTexture(uint dxgiFormat)
    {
        if (_stagingTex != IntPtr.Zero && _stagingFormat == dxgiFormat) return true;
        if (!IsSupportedDxgiFormat(dxgiFormat)) return false;

        DxgiCom.SafeRelease(ref _stagingTex);
        var desc = new DxgiCom.D3D11_TEXTURE2D_DESC
        {
            Width = (uint)_cropW,
            Height = (uint)_cropH,
            MipLevels = 1,
            ArraySize = 1,
            Format = dxgiFormat,
            SampleDesc = new DxgiCom.DXGI_SAMPLE_DESC { Count = 1, Quality = 0 },
            Usage = DxgiCom.D3D11_USAGE_STAGING,
            BindFlags = 0,
            CPUAccessFlags = DxgiCom.D3D11_CPU_ACCESS_READ,
            MiscFlags = 0
        };
        if (DxgiCom.Device_CreateTexture2D(_device, ref desc, out _stagingTex) != DxgiCom.S_OK || _stagingTex == IntPtr.Zero)
            return false;

        _stagingFormat = dxgiFormat;
        return true;
    }

    private static bool IsSupportedDxgiFormat(uint fmt) =>
        fmt is DxgiCom.DXGI_FORMAT_B8G8R8A8_UNORM
            or DxgiCom.DXGI_FORMAT_R8G8B8A8_UNORM
            or DxgiCom.DXGI_FORMAT_R10G10B10A2_UNORM
            or DxgiCom.DXGI_FORMAT_R16G16B16A16_FLOAT;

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

        bool unsupported = false;
        try
        {
            if (DxgiCom.QueryInterface(resource, DxgiCom.IID_ID3D11Texture2D, out IntPtr desktopTex) == DxgiCom.S_OK &&
                desktopTex != IntPtr.Zero)
            {
                try
                {
                    DxgiCom.Texture2D_GetDesc(desktopTex, out DxgiCom.D3D11_TEXTURE2D_DESC texDesc);
                    if (!EnsureStagingTexture(texDesc.Format))
                    {
                        unsupported = true;
                    }
                    else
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

        if (unsupported) return DxgiAcquireStatus.UnsupportedFormat;

        if (DxgiCom.Context_Map(_context, _stagingTex, 0, DxgiCom.D3D11_MAP_READ, 0, out DxgiCom.D3D11_MAPPED_SUBRESOURCE mapped) != DxgiCom.S_OK)
            return DxgiAcquireStatus.Timeout;

        try
        {
            switch (_stagingFormat)
            {
                case DxgiCom.DXGI_FORMAT_B8G8R8A8_UNORM:
                    ConvertBgraToNv12((byte*)mapped.pData, (int)mapped.RowPitch, _cropW, _cropH, nv12Dest);
                    break;
                case DxgiCom.DXGI_FORMAT_R8G8B8A8_UNORM:
                    ConvertRgbaToNv12((byte*)mapped.pData, (int)mapped.RowPitch, _cropW, _cropH, nv12Dest);
                    break;
                case DxgiCom.DXGI_FORMAT_R10G10B10A2_UNORM:
                    ConvertRgb10A2ToNv12((byte*)mapped.pData, (int)mapped.RowPitch, _cropW, _cropH, nv12Dest);
                    break;
                case DxgiCom.DXGI_FORMAT_R16G16B16A16_FLOAT:
                    ConvertRgba16FloatToNv12((byte*)mapped.pData, (int)mapped.RowPitch, _cropW, _cropH, nv12Dest, HalfToSrgbLut.Value);
                    break;
            }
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

    public static void ConvertBgraToNv12(byte* bgra, int rowPitch, int width, int height, byte[] nv12)
    {
        int uvOffset = width * height;
        fixed (byte* dst = nv12)
        {
            nint bgraAddr = (nint)bgra;
            nint yAddr = (nint)dst;
            nint uvAddr = (nint)(dst + uvOffset);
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

                    WriteNv12Block(yRow0, yRow1, uvRow, x, r00, g00, b00, r01, g01, b01, r10, g10, b10, r11, g11, b11);
                }
            });
        }
    }

    private static void ConvertRgbaToNv12(byte* rgba, int rowPitch, int width, int height, byte[] nv12)
    {
        int uvOffset = width * height;
        fixed (byte* dst = nv12)
        {
            nint srcAddr = (nint)rgba;
            nint yAddr = (nint)dst;
            nint uvAddr = (nint)(dst + uvOffset);
            int pairs = height / 2;
            Parallel.For(0, pairs, pair =>
            {
                int y = pair * 2;
                byte* row0 = (byte*)srcAddr + y * rowPitch;
                byte* row1 = (byte*)srcAddr + (y + 1) * rowPitch;
                byte* yRow0 = (byte*)yAddr + y * width;
                byte* yRow1 = (byte*)yAddr + (y + 1) * width;
                byte* uvRow = (byte*)uvAddr + pair * width;

                for (int x = 0; x < width; x += 2)
                {
                    int x4 = x * 4;
                    int r00 = row0[x4], g00 = row0[x4 + 1], b00 = row0[x4 + 2];
                    int r01 = row0[x4 + 4], g01 = row0[x4 + 5], b01 = row0[x4 + 6];
                    int r10 = row1[x4], g10 = row1[x4 + 1], b10 = row1[x4 + 2];
                    int r11 = row1[x4 + 4], g11 = row1[x4 + 5], b11 = row1[x4 + 6];

                    WriteNv12Block(yRow0, yRow1, uvRow, x, r00, g00, b00, r01, g01, b01, r10, g10, b10, r11, g11, b11);
                }
            });
        }
    }

    private static void ConvertRgb10A2ToNv12(byte* src, int rowPitch, int width, int height, byte[] nv12)
    {
        int uvOffset = width * height;
        fixed (byte* dst = nv12)
        {
            nint srcAddr = (nint)src;
            nint yAddr = (nint)dst;
            nint uvAddr = (nint)(dst + uvOffset);
            int pairs = height / 2;
            Parallel.For(0, pairs, pair =>
            {
                int y = pair * 2;
                uint* row0 = (uint*)((byte*)srcAddr + y * rowPitch);
                uint* row1 = (uint*)((byte*)srcAddr + (y + 1) * rowPitch);
                byte* yRow0 = (byte*)yAddr + y * width;
                byte* yRow1 = (byte*)yAddr + (y + 1) * width;
                byte* uvRow = (byte*)uvAddr + pair * width;

                for (int x = 0; x < width; x += 2)
                {
                    uint p00 = row0[x], p01 = row0[x + 1];
                    uint p10 = row1[x], p11 = row1[x + 1];
                    int r00 = (int)((p00 >> 2) & 0xFF), g00 = (int)((p00 >> 12) & 0xFF), b00 = (int)((p00 >> 22) & 0xFF);
                    int r01 = (int)((p01 >> 2) & 0xFF), g01 = (int)((p01 >> 12) & 0xFF), b01 = (int)((p01 >> 22) & 0xFF);
                    int r10 = (int)((p10 >> 2) & 0xFF), g10 = (int)((p10 >> 12) & 0xFF), b10 = (int)((p10 >> 22) & 0xFF);
                    int r11 = (int)((p11 >> 2) & 0xFF), g11 = (int)((p11 >> 12) & 0xFF), b11 = (int)((p11 >> 22) & 0xFF);

                    WriteNv12Block(yRow0, yRow1, uvRow, x, r00, g00, b00, r01, g01, b01, r10, g10, b10, r11, g11, b11);
                }
            });
        }
    }

    private static void ConvertRgba16FloatToNv12(byte* src, int rowPitch, int width, int height, byte[] nv12, byte[] lut)
    {
        int uvOffset = width * height;
        fixed (byte* dst = nv12)
        fixed (byte* pLut = lut)
        {
            nint srcAddr = (nint)src;
            nint yAddr = (nint)dst;
            nint uvAddr = (nint)(dst + uvOffset);
            nint lutAddr = (nint)pLut;
            int pairs = height / 2;
            Parallel.For(0, pairs, pair =>
            {
                int y = pair * 2;
                ushort* row0 = (ushort*)((byte*)srcAddr + y * rowPitch);
                ushort* row1 = (ushort*)((byte*)srcAddr + (y + 1) * rowPitch);
                byte* yRow0 = (byte*)yAddr + y * width;
                byte* yRow1 = (byte*)yAddr + (y + 1) * width;
                byte* uvRow = (byte*)uvAddr + pair * width;
                byte* t = (byte*)lutAddr;

                for (int x = 0; x < width; x += 2)
                {
                    int x4 = x * 4;
                    int r00 = t[row0[x4]], g00 = t[row0[x4 + 1]], b00 = t[row0[x4 + 2]];
                    int r01 = t[row0[x4 + 4]], g01 = t[row0[x4 + 5]], b01 = t[row0[x4 + 6]];
                    int r10 = t[row1[x4]], g10 = t[row1[x4 + 1]], b10 = t[row1[x4 + 2]];
                    int r11 = t[row1[x4 + 4]], g11 = t[row1[x4 + 5]], b11 = t[row1[x4 + 6]];

                    WriteNv12Block(yRow0, yRow1, uvRow, x, r00, g00, b00, r01, g01, b01, r10, g10, b10, r11, g11, b11);
                }
            });
        }
    }

    private static void WriteNv12Block(
        byte* yRow0, byte* yRow1, byte* uvRow, int x,
        int r00, int g00, int b00,
        int r01, int g01, int b01,
        int r10, int g10, int b10,
        int r11, int g11, int b11)
    {
        // ITU-R BT.709 Limited Range (Y: 16..235, UV: 16..240) to match HD H.264/HEVC decoders.
        yRow0[x] = (byte)(((47 * r00 + 157 * g00 + 16 * b00 + 128) >> 8) + 16);
        yRow0[x + 1] = (byte)(((47 * r01 + 157 * g01 + 16 * b01 + 128) >> 8) + 16);
        yRow1[x] = (byte)(((47 * r10 + 157 * g10 + 16 * b10 + 128) >> 8) + 16);
        yRow1[x + 1] = (byte)(((47 * r11 + 157 * g11 + 16 * b11 + 128) >> 8) + 16);

        int rAvg = (r00 + r01 + r10 + r11) >> 2;
        int gAvg = (g00 + g01 + g10 + g11) >> 2;
        int bAvg = (b00 + b01 + b10 + b11) >> 2;

        uvRow[x] = (byte)Math.Clamp(((-26 * rAvg - 86 * gAvg + 112 * bAvg + 128) >> 8) + 128, 16, 240);
        uvRow[x + 1] = (byte)Math.Clamp(((112 * rAvg - 102 * gAvg - 10 * bAvg + 128) >> 8) + 128, 16, 240);
    }

    private static byte[] BuildHalfToSrgbLut()
    {
        byte[] lut = new byte[65536];
        for (int i = 0; i < 65536; i++)
        {
            float lin = (float)BitConverter.UInt16BitsToHalf((ushort)i);
            if (!float.IsFinite(lin) || lin <= 0f)
            {
                lut[i] = 0;
                continue;
            }
            // Gentle highlight roll-off above 1.0 (80 nits SDR white in scRGB) so HDR highlights preserve detail
            float mapped = lin <= 1.0f ? lin : (1.0f + (lin - 1.0f) / (1.0f + (lin - 1.0f))) * 0.5f + 0.5f;
            mapped = Math.Clamp(mapped, 0f, 1f);
            float srgb = mapped <= 0.0031308f
                ? 12.92f * mapped
                : 1.055f * MathF.Pow(mapped, 1.0f / 2.4f) - 0.055f;
            lut[i] = (byte)Math.Clamp((int)MathF.Round(srgb * 255f), 0, 255);
        }
        return lut;
    }

    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out NativeInput.Win32Point pt);

    private static void OverlaySimpleCrosshairIfNeeded(byte[] nv12, int width, int height, int originX, int originY)
    {
        if (!GetCursorPos(out NativeInput.Win32Point pt)) return;
        int cx = pt.X - originX;
        int cy = pt.Y - originY;
        if (cx < 2 || cy < 2 || cx >= width - 2 || cy >= height - 2) return;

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
    private Guid _outSubtype;
    private int _framesFed;
    private bool _hasProducedOutput;
    private byte[]? _cachedVps;
    private byte[]? _cachedSps;
    private byte[]? _cachedPps;

    public string EncoderName { get; private set; } = "MF";
    public bool IsHevc { get; private set; }
    public bool IsHardware { get; private set; }
    public bool IsPriming => !_hasProducedOutput && _framesFed < 16;

    public static MfVideoEncoder? TryCreate(int width, int height, int fps, int mbps, string codecPref)
    {
        var candidates = new List<(Guid Subtype, bool Hardware, bool Hevc)>();
        if (codecPref.Equals("hevc", StringComparison.OrdinalIgnoreCase))
        {
            candidates.Add((DxgiCom.MFVideoFormat_HEVC, true, true));
            candidates.Add((DxgiCom.MFVideoFormat_H264, true, false));
        }
        else if (codecPref.Equals("h264", StringComparison.OrdinalIgnoreCase))
        {
            candidates.Add((DxgiCom.MFVideoFormat_H264, true, false));
        }
        else
        {
            // "auto": prefer hardware H.264 before hardware HEVC for lowest latency and widest compatibility
            candidates.Add((DxgiCom.MFVideoFormat_H264, true, false));
            candidates.Add((DxgiCom.MFVideoFormat_HEVC, true, true));
        }
        candidates.Add((DxgiCom.MFVideoFormat_H264, false, false));

        foreach (var (subtype, hw, hevc) in candidates)
        {
            var enc = new MfVideoEncoder { IsHevc = hevc, IsHardware = hw, _outSubtype = subtype };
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

        if (DxgiCom.QueryInterface(mft, DxgiCom.IID_ICodecAPI, out IntPtr codecApi) == DxgiCom.S_OK && codecApi != IntPtr.Zero)
        {
            _codecApi = codecApi;
            DxgiCom.CodecAPI_SetValueBool(_codecApi, DxgiCom.CODECAPI_AVLowLatencyMode, true);
            DxgiCom.CodecAPI_SetValueUInt32(_codecApi, DxgiCom.CODECAPI_AVEncCommonRateControlMode, 0);
            DxgiCom.CodecAPI_SetValueUInt32(_codecApi, DxgiCom.CODECAPI_AVEncCommonMeanBitRate, (uint)(mbps * 1_000_000));
            DxgiCom.CodecAPI_SetValueUInt32(_codecApi, DxgiCom.CODECAPI_AVEncMPVGOPSize, (uint)fps);
        }

        IntPtr outType = IntPtr.Zero;
        IntPtr inType = IntPtr.Zero;
        try
        {
            if (!TryCreateMediaType(out outType, outSubtype, width, height, fps, (uint)(mbps * 1_000_000), includeColorimetry: true))
                return false;

            if (DxgiCom.MFT_SetOutputType(mft, 0, outType, 0) != DxgiCom.S_OK)
            {
                DxgiCom.SafeRelease(ref outType);
                if (!TryCreateMediaType(out outType, outSubtype, width, height, fps, (uint)(mbps * 1_000_000), includeColorimetry: false))
                    return false;
                if (DxgiCom.MFT_SetOutputType(mft, 0, outType, 0) != DxgiCom.S_OK) return false;
            }

            if (!TryCreateMediaType(out inType, DxgiCom.MFVideoFormat_NV12, width, height, fps, avgBitrate: 0, includeColorimetry: true))
                return false;

            if (DxgiCom.MFT_SetInputType(mft, 0, inType, 0) != DxgiCom.S_OK)
            {
                DxgiCom.SafeRelease(ref inType);
                if (!TryCreateMediaType(out inType, DxgiCom.MFVideoFormat_NV12, width, height, fps, avgBitrate: 0, includeColorimetry: false))
                    return false;
                if (DxgiCom.MFT_SetInputType(mft, 0, inType, 0) != DxgiCom.S_OK) return false;
            }

            UpdateOutputStreamInfo(mft, width, height);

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

    private bool TryCreateMediaType(
        out IntPtr mediaType,
        Guid subtype,
        int width,
        int height,
        int fps,
        uint avgBitrate,
        bool includeColorimetry)
    {
        mediaType = IntPtr.Zero;
        IntPtr mt = IntPtr.Zero;
        if (DxgiCom.MFCreateMediaType(&mt) != DxgiCom.S_OK || mt == IntPtr.Zero) return false;
        mediaType = mt;
        DxgiCom.Attributes_SetGUID(mediaType, DxgiCom.MF_MT_MAJOR_TYPE, DxgiCom.MFMediaType_Video);
        DxgiCom.Attributes_SetGUID(mediaType, DxgiCom.MF_MT_SUBTYPE, subtype);
        if (avgBitrate > 0)
        {
            DxgiCom.Attributes_SetUINT32(mediaType, DxgiCom.MF_MT_AVG_BITRATE, avgBitrate);
            if (!IsHevc) DxgiCom.Attributes_SetUINT32(mediaType, DxgiCom.MF_MT_MPEG2_PROFILE, 77);
        }
        DxgiCom.Attributes_SetUINT32(mediaType, DxgiCom.MF_MT_INTERLACE_MODE, 2);
        DxgiCom.Attributes_SetUINT64(mediaType, DxgiCom.MF_MT_FRAME_SIZE, DxgiCom.Pack2UInt32((uint)width, (uint)height));
        DxgiCom.Attributes_SetUINT64(mediaType, DxgiCom.MF_MT_FRAME_RATE, DxgiCom.Pack2UInt32((uint)fps, 1));
        DxgiCom.Attributes_SetUINT64(mediaType, DxgiCom.MF_MT_PIXEL_ASPECT_RATIO, DxgiCom.Pack2UInt32(1, 1));
        if (includeColorimetry)
        {
            DxgiCom.Attributes_SetUINT32(mediaType, DxgiCom.MF_MT_YUV_MATRIX, DxgiCom.MFVideoTransferMatrix_BT709);
            DxgiCom.Attributes_SetUINT32(mediaType, DxgiCom.MF_MT_VIDEO_PRIMARIES, DxgiCom.MFVideoPrimaries_BT709);
            DxgiCom.Attributes_SetUINT32(mediaType, DxgiCom.MF_MT_TRANSFER_FUNCTION, DxgiCom.MFVideoTransFunc_709);
            DxgiCom.Attributes_SetUINT32(mediaType, DxgiCom.MF_MT_VIDEO_NOMINAL_RANGE, DxgiCom.MFNominalRange_16_235);
        }
        return true;
    }

    private void UpdateOutputStreamInfo(IntPtr mft, int fallbackW, int fallbackH)
    {
        if (DxgiCom.MFT_GetOutputStreamInfo(mft, 0, out DxgiCom.MFT_OUTPUT_STREAM_INFO streamInfo) == DxgiCom.S_OK)
        {
            _providesSamples = (streamInfo.dwFlags & DxgiCom.MFT_OUTPUT_STREAM_PROVIDES_SAMPLES) != 0;
            _outputBufferSize = Math.Max(streamInfo.cbSize, (uint)Math.Max(65536, fallbackW * fallbackH));
        }
        else if (_outputBufferSize == 0)
        {
            _outputBufferSize = (uint)Math.Max(65536, fallbackW * fallbackH);
        }
    }

    public bool SetBitrate(uint bps)
    {
        if (_codecApi == IntPtr.Zero) return false;
        return DxgiCom.CodecAPI_SetValueUInt32(_codecApi, DxgiCom.CODECAPI_AVEncCommonMeanBitRate, bps) == DxgiCom.S_OK;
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

        if (_isAsync)
        {
            PumpAsyncEvents();

            // Drain any already queued outputs first before feeding the next frame.
            byte[]? latestReady = DrainAllPendingAsyncOutputs(capTimestampMs, ref isKeyframe);

            if (!WaitForAsyncNeedInput(20))
            {
                return latestReady;
            }

            IntPtr inSample = IntPtr.Zero;
            IntPtr inBuf = IntPtr.Zero;
            try
            {
                if (!TryCreateInputSample(nv12Data, sampleTimeHns, durationHns, out inSample, out inBuf))
                    return latestReady;

                int hrIn = DxgiCom.MFT_ProcessInput(_mft, 0, inSample, 0);
                if (hrIn == DxgiCom.MF_E_NOTACCEPTING)
                {
                    latestReady = DrainAllPendingAsyncOutputs(capTimestampMs, ref isKeyframe) ?? latestReady;
                    if (WaitForAsyncNeedInput(20))
                    {
                        hrIn = DxgiCom.MFT_ProcessInput(_mft, 0, inSample, 0);
                    }
                }
                if (hrIn != DxgiCom.S_OK) return latestReady;

                _framesFed++;
                if (_pendingNeedInput > 0) _pendingNeedInput--;
            }
            finally
            {
                DxgiCom.SafeRelease(ref inBuf);
                DxgiCom.SafeRelease(ref inSample);
            }

            PumpAsyncEvents();
            if (_pendingHaveOutput > 0)
            {
                return DrainAllPendingAsyncOutputs(capTimestampMs, ref isKeyframe) ?? latestReady;
            }

            // If the MFT already asked for another input frame (internal lookahead buffering >= 2 frames),
            // return immediately so the loop feeds the next frame without wasting 80ms waiting.
            if (_pendingNeedInput > 0)
            {
                return latestReady;
            }

            if (WaitForAsyncHaveOutput(20))
            {
                return DrainAllPendingAsyncOutputs(capTimestampMs, ref isKeyframe) ?? latestReady;
            }
            return latestReady;
        }

        // Synchronous MFT path
        IntPtr syncSample = IntPtr.Zero;
        IntPtr syncBuf = IntPtr.Zero;
        try
        {
            if (!TryCreateInputSample(nv12Data, sampleTimeHns, durationHns, out syncSample, out syncBuf))
                return null;

            int syncHr = DxgiCom.MFT_ProcessInput(_mft, 0, syncSample, 0);
            if (syncHr != DxgiCom.S_OK) return null;
            _framesFed++;
        }
        finally
        {
            DxgiCom.SafeRelease(ref syncBuf);
            DxgiCom.SafeRelease(ref syncSample);
        }

        byte[]? pkt = DrainOutputSample(capTimestampMs, out isKeyframe);
        if (pkt != null) _hasProducedOutput = true;
        return pkt;
    }

    private byte[]? DrainAllPendingAsyncOutputs(ulong capTimestampMs, ref bool anyKeyframe)
    {
        byte[]? latest = null;
        while (_pendingHaveOutput > 0)
        {
            _pendingHaveOutput--;
            byte[]? pkt = DrainOutputSample(capTimestampMs, out bool kf);
            if (pkt != null)
            {
                _hasProducedOutput = true;
                latest = pkt;
                if (kf) anyKeyframe = true;
            }
            PumpAsyncEvents();
        }
        return latest;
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
        PumpAsyncEvents();
        if (_pendingNeedInput > 0) return true;
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < timeoutMs)
        {
            Thread.Sleep(1);
            PumpAsyncEvents();
            if (_pendingNeedInput > 0) return true;
        }
        return _pendingNeedInput > 0;
    }

    private bool WaitForAsyncHaveOutput(int timeoutMs)
    {
        PumpAsyncEvents();
        if (_pendingHaveOutput > 0) return true;
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < timeoutMs)
        {
            Thread.Sleep(1);
            PumpAsyncEvents();
            if (_pendingHaveOutput > 0) return true;
        }
        return _pendingHaveOutput > 0;
    }

    private bool HandleStreamChange()
    {
        IntPtr chosenType = IntPtr.Zero;
        for (uint idx = 0; ; idx++)
        {
            int hr = DxgiCom.MFT_GetOutputAvailableType(_mft, 0, idx, out IntPtr avail);
            if (hr != DxgiCom.S_OK || avail == IntPtr.Zero) break;

            if (DxgiCom.Attributes_GetGUID(avail, DxgiCom.MF_MT_SUBTYPE, out Guid sub) == DxgiCom.S_OK &&
                sub == _outSubtype)
            {
                chosenType = avail;
                break;
            }
            if (chosenType == IntPtr.Zero) chosenType = avail;
            else DxgiCom.Release(avail);
        }

        if (chosenType == IntPtr.Zero) return false;
        try
        {
            if (DxgiCom.MFT_SetOutputType(_mft, 0, chosenType, 0) != DxgiCom.S_OK)
                return false;
            UpdateOutputStreamInfo(_mft, 1920, 1080);
            return true;
        }
        finally
        {
            DxgiCom.Release(chosenType);
        }
    }

    private byte[]? DrainOutputSample(ulong capTimestampMs, out bool isKeyframe)
    {
        isKeyframe = false;
        for (int attempt = 0; attempt < 2; attempt++)
        {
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

                if (hrOut == DxgiCom.MF_E_TRANSFORM_STREAM_CHANGE && attempt == 0)
                {
                    if (outData.pSample != IntPtr.Zero && _providesSamples) DxgiCom.Release(outData.pSample);
                    if (HandleStreamChange()) continue;
                    return null;
                }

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
        return null;
    }

    private byte[]? BuildLengthPrefixedPacket(ReadOnlySpan<byte> annexB, ulong capTimestampMs, out bool isKeyframe)
    {
        isKeyframe = false;
        var nals = SplitAnnexBNals(annexB);
        if (nals.Count == 0) return null;

        bool sawVps = false;
        bool sawSps = false;
        bool sawPps = false;
        foreach (byte[] nal in nals)
        {
            if (nal.Length == 0) continue;
            if (IsHevc)
            {
                int nalType = (nal[0] >> 1) & 0x3F;
                if (nalType == 32) { _cachedVps = nal; sawVps = true; }
                else if (nalType == 33) { _cachedSps = nal; sawSps = true; }
                else if (nalType == 34) { _cachedPps = nal; sawPps = true; }
                else if (nalType is >= 16 and <= 21) { isKeyframe = true; }
            }
            else
            {
                int nalType = nal[0] & 0x1F;
                if (nalType == 7) { _cachedSps = nal; sawSps = true; }
                else if (nalType == 8) { _cachedPps = nal; sawPps = true; }
                else if (nalType == 5) { isKeyframe = true; }
            }
        }

        var finalNals = new List<byte[]>(nals.Count + 3);
        if (isKeyframe)
        {
            if (IsHevc)
            {
                if (!sawVps && _cachedVps != null) { finalNals.Add(_cachedVps); sawVps = true; }
                if (!sawSps && _cachedSps != null) { finalNals.Add(_cachedSps); sawSps = true; }
                if (!sawPps && _cachedPps != null) { finalNals.Add(_cachedPps); sawPps = true; }
            }
            else
            {
                if (!sawSps && _cachedSps != null) { finalNals.Add(_cachedSps); sawSps = true; }
                if (!sawPps && _cachedPps != null) { finalNals.Add(_cachedPps); sawPps = true; }
            }
        }
        finalNals.AddRange(nals);
        bool hasParamSets = sawVps || sawSps || sawPps;

        int payloadBytes = 0;
        foreach (byte[] n in finalNals) payloadBytes += 4 + n.Length;

        byte[] packet = new byte[12 + payloadBytes];
        packet[0] = IsHevc ? (byte)0x04 : (byte)0x03;
        packet[1] = (byte)((isKeyframe ? 1 : 0) | (hasParamSets ? 2 : 0));
        BinaryPrimitives.WriteUInt64LittleEndian(packet.AsSpan(2, 8), capTimestampMs);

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
