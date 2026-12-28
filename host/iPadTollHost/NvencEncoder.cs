using System.Runtime.InteropServices;

namespace iPadTollHost;

internal interface IFrameEncoder : IDisposable
{
    string EncoderName { get; }
    bool IsHevc { get; }
    bool IsHardware { get; }
    bool IsPriming { get; }
    byte[]? EncodeFrame(byte[] nv12Data, long sampleTimeHns, long durationHns, ulong capTimestampMs, out bool isKeyframe);
    void ForceKeyframe();
    bool SetBitrate(uint bps);
}

/// <summary>
/// Direct NVENC H.264 encoder with CUDA LUID adapter matching and live nvEncReconfigureEncoder ABR.
/// </summary>
internal sealed unsafe class NvencH264Encoder : IFrameEncoder
{
    private const uint NVENCAPI_VERSION = 13u | (1u << 24);
    private const uint NVENCAPI_VERSION_12_2 = 12u | (2u << 24);
    private const uint NVENCAPI_VERSION_12_0 = 12u | (0u << 24);
    private const int NV_ENC_SUCCESS = 0;
    private const int NV_ENC_ERR_INVALID_VERSION = 15;
    private const uint FORCE_IDR = 0x2;

    private readonly object _encLock = new();
    private uint _apiVersion = NVENCAPI_VERSION;
    private IntPtr _encoder;
    private IntPtr _input;
    private IntPtr _bitstream;
    private IntPtr _cudaCtx;
    private int _cudaDevice;
    private IntPtr _functionList;
    private int _width;
    private int _height;
    private int _fps;
    private uint _bitrate;
    private bool _forceKeyframe = true;
    private uint _frameIdx;
    private byte[]? _cachedSps;
    private byte[]? _cachedPps;

    private EncConfigSeq _baseConfig;
    private InitParams _baseInit;

    private BufFn? _lockIn;
    private PtrFn? _unlockIn;
    private BufFn? _encode;
    private BufFn? _lockBs;
    private PtrFn? _unlockBs;
    private PtrFn? _destroyIn;
    private PtrFn? _destroyBs;
    private BufFn? _reconfigure;
    private DestroyEnc? _destroy;
    private int _pitch;

    public string EncoderName => "NVIDIA NVENC H.264";
    public bool IsHevc => false;
    public bool IsHardware => true;
    public bool IsPriming => false;

    public static NvencH264Encoder? TryCreate(int width, int height, int fps, int mbps, long targetAdapterLuid = 0)
    {
        var enc = new NvencH264Encoder();
        if (enc.Initialize(width, height, fps, mbps, targetAdapterLuid)) return enc;
        enc.Dispose();
        return null;
    }

    public void ForceKeyframe() => _forceKeyframe = true;

    public bool SetBitrate(uint bps)
    {
        lock (_encLock)
        {
            if (_encoder == IntPtr.Zero || _reconfigure == null) return false;
            bps = Math.Max(1_000_000u, bps);
            try
            {
                EncConfigSeq cfg = _baseConfig;
                cfg.rcParams.averageBitRate = bps;
                cfg.rcParams.maxBitRate = bps;
                cfg.rcParams.vbvBufferSize = Math.Max(bps / (uint)_fps, 1);
                cfg.rcParams.vbvInitialDelay = cfg.rcParams.vbvBufferSize;

                InitParams init = _baseInit;
                init.encodeConfig = (IntPtr)(&cfg);

                ReconfigureParams reconf = default;
                reconf.version = StructVer(1);
                reconf.reInitEncodeParams = init;
                reconf.flags = 0x3; // resetEncoder (bit 0) | forceIDR (bit 1)

                int st = _reconfigure(_encoder, (IntPtr)(&reconf));
                if (st == NV_ENC_SUCCESS)
                {
                    _baseConfig = cfg;
                    _bitrate = bps;
                    return true;
                }
                return false;
            }
            catch
            {
                return false;
            }
        }
    }

    public byte[]? EncodeFrame(byte[] nv12Data, long sampleTimeHns, long durationHns, ulong capTimestampMs, out bool isKeyframe)
    {
        isKeyframe = false;
        lock (_encLock)
        {
            if (_encoder == IntPtr.Zero || _lockIn == null || _encode == null || _lockBs == null) return null;
            if (nv12Data.Length < _width * _height * 3 / 2) return null;

            LockInParams lin = default;
            lin.version = StructVer(1);
            lin.inputBuffer = _input;
            if (_lockIn(_encoder, (IntPtr)(&lin)) != NV_ENC_SUCCESS || lin.bufferDataPtr == IntPtr.Zero)
                return null;

            try
            {
                int pitch = (int)lin.pitch;
                _pitch = pitch;
                fixed (byte* src = nv12Data)
                {
                    byte* dst = (byte*)lin.bufferDataPtr;
                    for (int y = 0; y < _height; y++)
                        Buffer.MemoryCopy(src + y * _width, dst + y * pitch, pitch, _width);
                    byte* srcUv = src + _width * _height;
                    byte* dstUv = dst + pitch * _height;
                    int uvRows = _height / 2;
                    for (int y = 0; y < uvRows; y++)
                        Buffer.MemoryCopy(srcUv + y * _width, dstUv + y * pitch, pitch, _width);
                }
            }
            finally
            {
                _unlockIn?.Invoke(_encoder, _input);
            }

            PicParams pic = default;
            pic.version = StructVer(7, true);
            pic.inputWidth = (uint)_width;
            pic.inputHeight = (uint)_height;
            pic.inputPitch = (uint)(_pitch > 0 ? _pitch : _width);
            pic.inputBuffer = _input;
            pic.outputBitstream = _bitstream;
            pic.bufferFmt = 1;
            pic.pictureStruct = 1;
            pic.frameIdx = _frameIdx++;
            pic.inputTimeStamp = (ulong)sampleTimeHns;
            pic.inputDuration = (ulong)durationHns;
            if (_forceKeyframe)
            {
                pic.encodePicFlags = FORCE_IDR;
                _forceKeyframe = false;
            }

            if (_encode(_encoder, (IntPtr)(&pic)) != NV_ENC_SUCCESS) return null;

            LockBsParams lbs = default;
            lbs.version = StructVer(2, true);
            lbs.outputBitstream = _bitstream;
            if (_lockBs(_encoder, (IntPtr)(&lbs)) != NV_ENC_SUCCESS || lbs.bitstreamBufferPtr == IntPtr.Zero)
                return null;

            try
            {
                var annexB = new ReadOnlySpan<byte>((void*)lbs.bitstreamBufferPtr, (int)lbs.bitstreamSizeInBytes);
                return BuildPacket(annexB, capTimestampMs, out isKeyframe);
            }
            finally
            {
                _unlockBs?.Invoke(_encoder, _bitstream);
            }
        }
    }

    public void Dispose()
    {
        lock (_encLock)
        {
            if (_encoder != IntPtr.Zero)
            {
                try { if (_input != IntPtr.Zero) _destroyIn?.Invoke(_encoder, _input); } catch { }
                try { if (_bitstream != IntPtr.Zero) _destroyBs?.Invoke(_encoder, _bitstream); } catch { }
                try { _destroy?.Invoke(_encoder); } catch { }
            }
            _encoder = IntPtr.Zero;
            _input = IntPtr.Zero;
            _bitstream = IntPtr.Zero;
            if (_cudaCtx != IntPtr.Zero)
            {
                try { cuDevicePrimaryCtxRelease(_cudaDevice); } catch { }
                _cudaCtx = IntPtr.Zero;
            }
            if (_functionList != IntPtr.Zero)
            {
                Marshal.FreeHGlobal(_functionList);
                _functionList = IntPtr.Zero;
            }
        }
    }

    private bool SelectCudaDevice(long targetAdapterLuid)
    {
        if (cuDeviceGetCount(out int count) != 0 || count <= 0)
            return cuDeviceGet(out _cudaDevice, 0) == 0;

        if (targetAdapterLuid != 0)
        {
            byte[] luidBytes = new byte[8];
            for (int i = 0; i < count; i++)
            {
                if (cuDeviceGet(out int dev, i) != 0) continue;
                try
                {
                    if (cuDeviceGetLuid(luidBytes, out _, dev) == 0)
                    {
                        long devLuid = BitConverter.ToInt64(luidBytes, 0);
                        if (devLuid == targetAdapterLuid)
                        {
                            _cudaDevice = dev;
                            return true;
                        }
                    }
                }
                catch { break; }
            }
        }

        return cuDeviceGet(out _cudaDevice, 0) == 0;
    }

    private bool Initialize(int width, int height, int fps, int mbps, long targetAdapterLuid)
    {
        try
        {
            _width = width;
            _height = height;
            _fps = Math.Max(1, fps);
            _bitrate = (uint)Math.Max(1, mbps) * 1_000_000u;

            if (cuInit(0) != 0) return false;
            if (!SelectCudaDevice(targetAdapterLuid)) return false;
            if (cuDevicePrimaryCtxRetain(out _cudaCtx, _cudaDevice) != 0 || _cudaCtx == IntPtr.Zero) return false;
            if (cuCtxSetCurrent(_cudaCtx) != 0) return false;

            int listSize = 8 + 43 * 8 + 275 * 8;
            _functionList = Marshal.AllocHGlobal(listSize);
            for (int i = 0; i < listSize; i++) Marshal.WriteByte(_functionList, i, 0);

            foreach (uint candidateVer in new[] { NVENCAPI_VERSION, NVENCAPI_VERSION_12_2, NVENCAPI_VERSION_12_0 })
            {
                _apiVersion = candidateVer;
                for (int i = 0; i < listSize; i++) Marshal.WriteByte(_functionList, i, 0);
                Marshal.WriteInt32(_functionList, 0, unchecked((int)StructVer(2)));
                int instHr = NvEncodeAPICreateInstance(_functionList);
                if (instHr != NV_ENC_SUCCESS) continue;

                var openEx = Del<OpenEx>(29);
                OpenParams open = default;
                open.version = StructVer(1);
                open.deviceType = 1;
                open.device = _cudaCtx;
                open.apiVersion = _apiVersion;
                int openHr = openEx((IntPtr)(&open), out _encoder);
                if (openHr == NV_ENC_SUCCESS && _encoder != IntPtr.Zero) break;
                _encoder = IntPtr.Zero;
                if (openHr != NV_ENC_ERR_INVALID_VERSION) break;
            }

            if (_encoder == IntPtr.Zero) return false;

            var initEnc = Del<InitEnc>(11);
            var presetEx = Del<PresetEx>(39);
            var createIn = Del<BufFn>(12);
            var createBs = Del<BufFn>(14);
            _destroyIn = Del<PtrFn>(13);
            _destroyBs = Del<PtrFn>(15);
            _encode = Del<BufFn>(16);
            _lockBs = Del<BufFn>(17);
            _unlockBs = Del<PtrFn>(18);
            _lockIn = Del<BufFn>(19);
            _unlockIn = Del<PtrFn>(20);
            _destroy = Del<DestroyEnc>(27);
            _reconfigure = Del<BufFn>(32);

            if (sizeof(RcParams) != 128 || sizeof(EncConfigSeq) != 3592 || sizeof(PresetConfig) != 5136)
            {
                HostLog.Error($"[Video] NVENC struct meret elter: rc={sizeof(RcParams)} cfg={sizeof(EncConfigSeq)} preset={sizeof(PresetConfig)}");
                return false;
            }

            PresetConfig preset = default;
            preset.version = StructVer(5, true);
            preset.presetCfg.version = StructVer(9, true);
            int pst = presetEx(_encoder, CodecH264, PresetP1, 3, (IntPtr)(&preset));
            if (pst != NV_ENC_SUCCESS) return false;

            preset.presetCfg.gopLength = (uint)_fps;
            preset.presetCfg.frameIntervalP = 1;
            preset.presetCfg.rcParams.version = StructVer(1);
            preset.presetCfg.rcParams.rateControlMode = 2; // CBR
            preset.presetCfg.rcParams.averageBitRate = _bitrate;
            preset.presetCfg.rcParams.maxBitRate = _bitrate;
            preset.presetCfg.rcParams.vbvBufferSize = Math.Max(_bitrate / (uint)_fps, 1);
            preset.presetCfg.rcParams.vbvInitialDelay = preset.presetCfg.rcParams.vbvBufferSize;
            preset.presetCfg.rcParams.bitfields |= 1u << 9; // zeroReorderDelay
            preset.presetCfg.h264Flags |= 1u << 12; // repeatSPSPPS
            preset.presetCfg.h264IdrPeriod = (uint)_fps;

            _baseConfig = preset.presetCfg;

            EncConfigSeq localCfg = _baseConfig;
            InitParams init = default;
            init.version = StructVer(7, true);
            init.encodeGUID = CodecH264;
            init.presetGUID = PresetP1;
            init.encodeWidth = (uint)_width;
            init.encodeHeight = (uint)_height;
            init.darWidth = (uint)_width;
            init.darHeight = (uint)_height;
            init.frameRateNum = (uint)_fps;
            init.frameRateDen = 1;
            init.enablePTD = 1;
            init.tuningInfo = 3;
            init.encodeConfig = (IntPtr)(&localCfg);
            if (initEnc(_encoder, (IntPtr)(&init)) != NV_ENC_SUCCESS) return false;

            _baseInit = init;
            _baseInit.encodeConfig = IntPtr.Zero;

            CreateInParams cin = default;
            cin.version = StructVer(2);
            cin.width = (uint)_width;
            cin.height = (uint)_height;
            cin.bufferFmt = 1;
            if (createIn(_encoder, (IntPtr)(&cin)) != NV_ENC_SUCCESS || cin.inputBuffer == IntPtr.Zero)
                return false;
            _input = cin.inputBuffer;

            CreateBsParams cbs = default;
            cbs.version = StructVer(1);
            if (createBs(_encoder, (IntPtr)(&cbs)) != NV_ENC_SUCCESS || cbs.bitstreamBuffer == IntPtr.Zero)
                return false;
            _bitstream = cbs.bitstreamBuffer;

            // One black frame proves the session actually emits H.264 before we commit to this path.
            byte[] probe = new byte[_width * _height * 3 / 2];
            Array.Fill(probe, (byte)16, 0, _width * _height);
            Array.Fill(probe, (byte)128, _width * _height, _width * _height / 2);
            byte[]? packet = EncodeFrame(probe, 0, 10_000_000L / _fps, 0, out _);
            _forceKeyframe = true;
            return packet != null && packet.Length > 16;
        }
        catch (DllNotFoundException)
        {
            return false;
        }
        catch (Exception ex)
        {
            HostLog.Error($"[Video] NVENC init hiba: {ex.Message}");
            return false;
        }
    }

    private byte[]? BuildPacket(ReadOnlySpan<byte> annexB, ulong capTimestampMs, out bool isKeyframe)
    {
        isKeyframe = false;
        var nals = SplitAnnexB(annexB);
        if (nals.Count == 0) return null;

        bool sawSps = false;
        bool sawPps = false;
        foreach (byte[] nal in nals)
        {
            if (nal.Length == 0) continue;
            int nalType = nal[0] & 0x1F;
            if (nalType == 7) { _cachedSps = nal; sawSps = true; }
            else if (nalType == 8) { _cachedPps = nal; sawPps = true; }
            else if (nalType == 5) isKeyframe = true;
        }

        var finalNals = new List<byte[]>(nals.Count + 2);
        if (isKeyframe)
        {
            if (!sawSps && _cachedSps != null) { finalNals.Add(_cachedSps); sawSps = true; }
            if (!sawPps && _cachedPps != null) { finalNals.Add(_cachedPps); sawPps = true; }
        }
        finalNals.AddRange(nals);
        bool hasParamSets = sawSps || sawPps;

        int payloadBytes = 0;
        foreach (byte[] n in finalNals) payloadBytes += 4 + n.Length;

        byte[] packet = new byte[12 + payloadBytes];
        packet[0] = 0x03;
        packet[1] = (byte)((isKeyframe ? 1 : 0) | (hasParamSets ? 2 : 0));
        System.Buffers.Binary.BinaryPrimitives.WriteUInt64LittleEndian(packet.AsSpan(2, 8), capTimestampMs);

        int offset = 12;
        foreach (byte[] n in finalNals)
        {
            System.Buffers.Binary.BinaryPrimitives.WriteInt32BigEndian(packet.AsSpan(offset, 4), n.Length);
            Buffer.BlockCopy(n, 0, packet, offset + 4, n.Length);
            offset += 4 + n.Length;
        }
        return packet;
    }

    private static List<byte[]> SplitAnnexB(ReadOnlySpan<byte> data)
    {
        var list = new List<byte[]>(4);
        int i = 0;
        while (i < data.Length)
        {
            int start = FindStart(data, i, out int sc);
            if (start < 0) break;
            int nalStart = start + sc;
            int next = FindStart(data, nalStart, out _);
            int nalEnd = next >= 0 ? next : data.Length;
            if (nalEnd > nalStart) list.Add(data.Slice(nalStart, nalEnd - nalStart).ToArray());
            if (next < 0) break;
            i = next;
        }
        return list;
    }

    private static int FindStart(ReadOnlySpan<byte> data, int offset, out int scLen)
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

    private uint StructVer(uint ver, bool high = false)
    {
        uint v = _apiVersion | (ver << 16) | (0x7u << 28);
        if (high) v |= 1u << 31;
        return v;
    }

    private T Del<T>(int index) where T : Delegate =>
        Marshal.GetDelegateForFunctionPointer<T>(Marshal.ReadIntPtr(_functionList, 8 + index * 8));

    private static readonly Guid CodecH264 = new("6bc82762-4e63-4ca4-aa85-1e50f321f6bf");
    private static readonly Guid PresetP1 = new("fc0a8d3e-45f8-4cf8-80c7-298871590ebf");

    [DllImport("nvEncodeAPI64.dll")]
    private static extern int NvEncodeAPICreateInstance(IntPtr functionList);

    [DllImport("nvcuda.dll")] private static extern int cuInit(uint flags);
    [DllImport("nvcuda.dll")] private static extern int cuDeviceGetCount(out int count);
    [DllImport("nvcuda.dll")] private static extern int cuDeviceGet(out int device, int ordinal);
    [DllImport("nvcuda.dll")] private static extern int cuDeviceGetLuid([Out] byte[] luid, out uint deviceNodeMask, int device);
    [DllImport("nvcuda.dll")] private static extern int cuDevicePrimaryCtxRetain(out IntPtr ctx, int device);
    [DllImport("nvcuda.dll")] private static extern int cuCtxSetCurrent(IntPtr ctx);
    [DllImport("nvcuda.dll")] private static extern int cuDevicePrimaryCtxRelease(int device);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int OpenEx(IntPtr p, out IntPtr encoder);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int InitEnc(IntPtr encoder, IntPtr p);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int PresetEx(IntPtr encoder, Guid encodeGuid, Guid presetGuid, int tuning, IntPtr preset);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int BufFn(IntPtr encoder, IntPtr p);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int PtrFn(IntPtr encoder, IntPtr buf);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int DestroyEnc(IntPtr encoder);

    [StructLayout(LayoutKind.Sequential)]
    private struct OpenParams
    {
        public uint version;
        public uint deviceType;
        public IntPtr device;
        public IntPtr reserved;
        public uint apiVersion;
        public fixed uint reserved1[253];
        public fixed ulong reserved2[64];
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct HintCounts
    {
        public uint bits;
        public uint r0, r1, r2;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct RcParams
    {
        public uint version;
        public uint rateControlMode;
        public uint constQpI, constQpP, constQpB;
        public uint averageBitRate, maxBitRate, vbvBufferSize, vbvInitialDelay;
        public uint bitfields;
        public uint minQpI, minQpP, minQpB;
        public uint maxQpI, maxQpP, maxQpB;
        public uint initQpI, initQpP, initQpB;
        public uint temporalLayerIdxMask;
        public fixed byte temporalLayerQP[8];
        public byte targetQuality, targetQualityLSB;
        public ushort lookaheadDepth;
        public byte lowDelayKeyFrameScale;
        public sbyte yDcQPIndexOffset, uDcQPIndexOffset, vDcQPIndexOffset;
        public uint qpMapMode;
        public uint multiPass;
        public uint alphaLayerBitrateRatio;
        public sbyte cbQPIndexOffset, crQPIndexOffset;
        public ushort reserved2;
        public uint lookaheadLevel;
        public fixed byte viewBitrateRatios[7];
        public byte reserved3;
        public uint reserved1;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct EncConfigSeq
    {
        public uint version;
        public Guid profileGUID;
        public uint gopLength;
        public int frameIntervalP;
        public uint monoChromeEncoding;
        public uint frameFieldMode;
        public uint mvPrecision;
        public RcParams rcParams;
        public uint h264Flags;
        public uint h264Level;
        public uint h264IdrPeriod;
        public fixed byte codecRest[1800 - 12];
        public fixed uint reserved[278];
        public fixed ulong reserved2[64];
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct PresetConfig
    {
        public uint version;
        public uint reserved;
        public EncConfigSeq presetCfg;
        public fixed uint reserved1[256];
        public fixed ulong reserved2[64];
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct InitParams
    {
        public uint version;
        public Guid encodeGUID;
        public Guid presetGUID;
        public uint encodeWidth, encodeHeight, darWidth, darHeight, frameRateNum, frameRateDen;
        public uint enableEncodeAsync, enablePTD;
        public uint bitfields;
        public uint privDataSize, reserved;
        public IntPtr privData;
        public IntPtr encodeConfig;
        public uint maxEncodeWidth, maxEncodeHeight;
        public HintCounts hint0, hint1;
        public int tuningInfo;
        public int bufferFormat;
        public uint numStateBuffers;
        public int outputStatsLevel;
        public fixed uint reserved1[284];
        public fixed ulong reserved2[64];
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ReconfigureParams
    {
        public uint version;
        public InitParams reInitEncodeParams;
        public uint flags;
        public uint reserved2;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct CreateInParams
    {
        public uint version, width, height;
        public int memoryHeap, bufferFmt;
        public uint reserved;
        public IntPtr inputBuffer;
        public IntPtr sysMem;
        public fixed uint reserved1[58];
        public fixed ulong reserved2[63];
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct CreateBsParams
    {
        public uint version, size;
        public int memoryHeap;
        public uint reserved;
        public IntPtr bitstreamBuffer;
        public IntPtr bitstreamBufferPtr;
        public fixed uint reserved1[58];
        public fixed ulong reserved2[64];
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct LockInParams
    {
        public uint version;
        public uint bitfields;
        public IntPtr inputBuffer;
        public IntPtr bufferDataPtr;
        public uint pitch;
        public fixed uint reserved1[251];
        public fixed ulong reserved2[64];
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct LockBsParams
    {
        public uint version;
        public uint bitfields;
        public IntPtr outputBitstream;
        public IntPtr sliceOffsets;
        public uint frameIdx, hwEncodeStatus, numSlices, bitstreamSizeInBytes;
        public ulong outputTimeStamp, outputDuration;
        public IntPtr bitstreamBufferPtr;
        public int pictureType, pictureStruct;
        public uint frameAvgQP, frameSatd, ltrFrameIdx, ltrFrameBitmap, temporalId;
        public uint intraMBCount, interMBCount;
        public int averageMVX, averageMVY;
        public uint alphaLayerSizeInBytes, outputStatsPtrSize, reserved;
        public IntPtr outputStatsPtr;
        public uint frameIdxDisplay;
        public fixed uint reserved1[219];
        public fixed ulong reserved2[63];
        public fixed uint reservedInternal[8];
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct PicParams
    {
        public uint version, inputWidth, inputHeight, inputPitch, encodePicFlags, frameIdx;
        public ulong inputTimeStamp, inputDuration;
        public IntPtr inputBuffer, outputBitstream, completionEvent;
        public int bufferFmt, pictureStruct, pictureType;
        public fixed byte codecPicParams[1544];
        public HintCounts hint0, hint1;
        public IntPtr meExternalHints;
        public fixed uint reserved2[7];
        public IntPtr reserved5a, reserved5b;
        public IntPtr qpDeltaMap;
        public uint qpDeltaMapSize, reservedBitFields;
        public ushort meHint0, meHint1;
        public int diffPicNumHint;
        public IntPtr alphaBuffer;
        public IntPtr meExternalSbHints;
        public uint meSbHintsCount, stateBufferIdx;
        public IntPtr outputReconBuffer;
        public fixed uint reserved3[284];
        public fixed ulong reserved6[57];
    }
}
