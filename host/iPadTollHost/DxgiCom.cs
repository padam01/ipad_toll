using System.Runtime.InteropServices;

namespace iPadTollHost;

internal static unsafe class DxgiCom
{
    // HRESULT constants
    public const int S_OK = 0;
    public const int DXGI_ERROR_NOT_FOUND = unchecked((int)0x887A0002);
    public const int DXGI_ERROR_ACCESS_LOST = unchecked((int)0x887A0026);
    public const int DXGI_ERROR_WAIT_TIMEOUT = unchecked((int)0x887A0027);
    public const int MF_E_TRANSFORM_NEED_MORE_INPUT = unchecked((int)0xC00D6D72);
    public const int MF_E_TRANSFORM_STREAM_CHANGE = unchecked((int)0xC00D6D61);
    public const int MF_E_NOTACCEPTING = unchecked((int)0xC00D36B5);
    public const int MF_E_NO_EVENTS_AVAILABLE = unchecked((int)0xC00D3E80);

    // DXGI & D3D11 IIDs
    public static readonly Guid IID_IDXGIFactory1 = new("770aae78-f26f-4dba-a829-253c83d1b387");
    public static readonly Guid IID_IDXGIOutput1 = new("00cddea8-939b-4b83-a340-a685226666cc");
    public static readonly Guid IID_ID3D11Texture2D = new("6f15aaf2-d208-4e89-9ab4-489535d34f9c");

    // Media Foundation IIDs
    public static readonly Guid IID_IMFTransform = new("bf94c121-5b05-4e6f-8000-ba598961414d");
    public static readonly Guid IID_ICodecAPI = new("901db4c7-31ce-41a2-85dc-8fa0bf41b8da");
    public static readonly Guid IID_IMFMediaEventGenerator = new("2cd0bd52-bcd5-4b89-b62c-eadc0c031e7d");

    // Media Foundation Category & Attribute GUIDs
    public static readonly Guid MFT_CATEGORY_VIDEO_ENCODER = new("f79eac7d-e545-4387-bdee-d647d7bde42a");
    public static readonly Guid MF_MT_MAJOR_TYPE = new("48eba18e-f8c9-4687-bf11-0a74c9f96a8f");
    public static readonly Guid MF_MT_SUBTYPE = new("f7e34c9a-42e8-4714-b74b-cb29d72c35e5");
    public static readonly Guid MF_MT_AVG_BITRATE = new("20332624-fb0d-4d9e-bd0d-cbf6786c102e");
    public static readonly Guid MF_MT_INTERLACE_MODE = new("e2724bb8-e676-4806-b4b2-a8d6efb44ccd");
    public static readonly Guid MF_MT_FRAME_SIZE = new("1652c33d-d6b2-4012-b834-72030849a37d");
    public static readonly Guid MF_MT_FRAME_RATE = new("c459a2e8-3d2c-4e44-b132-fee5156c7bb0");
    public static readonly Guid MF_MT_PIXEL_ASPECT_RATIO = new("c6376a1e-8d0a-4027-be45-6d9a0ad39bb6");
    public static readonly Guid MF_MT_MPEG2_PROFILE = new("ad76a80b-2d5c-4e0b-84fd-1d5c5ec8685a");
    public static readonly Guid MF_MT_YUV_MATRIX = new("3e23d450-2c75-4d25-a00e-b91670d12327");
    public static readonly Guid MF_MT_VIDEO_PRIMARIES = new("dbfbe4d7-0740-4ee0-8192-850ab0e21935");
    public static readonly Guid MF_MT_TRANSFER_FUNCTION = new("5fb0fce9-be5c-4935-a811-ec838f8eed93");
    public static readonly Guid MF_MT_VIDEO_NOMINAL_RANGE = new("c21b8ee5-b956-4071-8daf-325edf5cab11");
    public static readonly Guid MFT_FRIENDLY_NAME_Attribute = new("314ffbae-5b41-4c95-9c19-4e7d586face3");

    public const uint MFVideoTransferMatrix_BT709 = 1;
    public const uint MFVideoPrimaries_BT709 = 2;
    public const uint MFVideoTransFunc_709 = 5;
    public const uint MFNominalRange_16_235 = 2;
    public static readonly Guid MF_TRANSFORM_ASYNC = new("f81a699a-649a-497d-8c73-29f8fed6ad7a");
    public static readonly Guid MF_TRANSFORM_ASYNC_UNLOCK = new("e5666d6b-3422-4eb6-a421-da7db1f8e207");

    // Media Types
    public static readonly Guid MFMediaType_Video = new("73646976-0000-0010-8000-00aa00389b71");
    public static readonly Guid MFVideoFormat_NV12 = new("3231564e-0000-0010-8000-00aa00389b71");
    public static readonly Guid MFVideoFormat_H264 = new("34363248-0000-0010-8000-00aa00389b71");
    public static readonly Guid MFVideoFormat_HEVC = new("43564548-0000-0010-8000-00aa00389b71");

    // ICodecAPI property GUIDs
    public static readonly Guid CODECAPI_AVEncCommonRateControlMode = new("1c0608e9-370c-4710-8a58-cb6181c42423");
    public static readonly Guid CODECAPI_AVEncCommonMeanBitRate = new("f7222374-2144-4815-b550-a37f8e12ee52");
    public static readonly Guid CODECAPI_AVLowLatencyMode = new("9c27891a-ed7a-40e1-88e8-b22727a024ee");
    public static readonly Guid CODECAPI_AVEncMPVGOPSize = new("95f31b26-95a4-41aa-9303-246a7fc6eef1");
    public static readonly Guid CODECAPI_AVEncVideoForceKeyFrame = new("398c1b98-8353-475a-9ef2-8f265d260345");

    // MFT flags & messages
    public const uint MFT_ENUM_FLAG_SYNCMFT = 0x00000001;
    public const uint MFT_ENUM_FLAG_ASYNCMFT = 0x00000002;
    public const uint MFT_ENUM_FLAG_HARDWARE = 0x00000004;
    public const uint MFT_ENUM_FLAG_LOCALMFT = 0x00000010;
    public const uint MFT_ENUM_FLAG_SORTANDFILTER = 0x00000040;

    public const uint MFT_MESSAGE_COMMAND_FLUSH = 0x00000000;
    public const uint MFT_MESSAGE_NOTIFY_BEGIN_STREAMING = 0x10000000;
    public const uint MFT_MESSAGE_NOTIFY_END_STREAMING = 0x10000001;
    public const uint MFT_MESSAGE_NOTIFY_START_OF_STREAM = 0x10000003;
    public const uint MFT_MESSAGE_NOTIFY_END_OF_STREAM = 0x10000002;
    public const uint MFT_OUTPUT_STREAM_PROVIDES_SAMPLES = 0x00000100;

    public const uint MF_VERSION = (0x0002 << 16) | 0x0070;
    public const uint MFSTARTUP_LITE = 1;
    public const uint MF_EVENT_FLAG_NO_WAIT = 0x00000001;
    public const uint METransformNeedInput = 601;
    public const uint METransformHaveOutput = 602;
    public const uint METransformDrainComplete = 603;

    // D3D11 constants
    public const uint D3D_DRIVER_TYPE_UNKNOWN = 0;
    public const uint DXGI_FORMAT_R16G16B16A16_FLOAT = 10;
    public const uint DXGI_FORMAT_R10G10B10A2_UNORM = 24;
    public const uint DXGI_FORMAT_R8G8B8A8_UNORM = 28;
    public const uint DXGI_FORMAT_B8G8R8A8_UNORM = 87;
    public const uint D3D11_USAGE_STAGING = 3;
    public const uint D3D11_CPU_ACCESS_READ = 0x20000;
    public const uint D3D11_MAP_READ = 1;
    public const uint D3D11_SDK_VERSION = 7;

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT
    {
        public int Left, Top, Right, Bottom;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct DXGI_ADAPTER_DESC1
    {
        public fixed char Description[128];
        public uint VendorId;
        public uint DeviceId;
        public uint SubSysId;
        public uint Revision;
        public nuint DedicatedVideoMemory;
        public nuint DedicatedSystemMemory;
        public nuint SharedSystemMemory;
        public long AdapterLuid;
        public uint Flags;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct DXGI_OUTPUT_DESC
    {
        public fixed char DeviceName[32];
        public RECT DesktopCoordinates;
        public int AttachedToDesktop;
        public int Rotation;
        public IntPtr Monitor;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct DXGI_OUTDUPL_POINTER_POSITION
    {
        public int X, Y;
        public int Visible;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct DXGI_OUTDUPL_FRAME_INFO
    {
        public long LastPresentTime;
        public long LastMouseUpdateTime;
        public uint AccumulatedFrames;
        public int RectsCoalesced;
        public int ProtectedContentMaskedOut;
        public DXGI_OUTDUPL_POINTER_POSITION PointerPosition;
        public uint TotalMetadataBufferSize;
        public uint PointerShapeBufferSize;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct DXGI_SAMPLE_DESC
    {
        public uint Count;
        public uint Quality;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct D3D11_TEXTURE2D_DESC
    {
        public uint Width;
        public uint Height;
        public uint MipLevels;
        public uint ArraySize;
        public uint Format;
        public DXGI_SAMPLE_DESC SampleDesc;
        public uint Usage;
        public uint BindFlags;
        public uint CPUAccessFlags;
        public uint MiscFlags;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct D3D11_BOX
    {
        public uint Left;
        public uint Top;
        public uint Front;
        public uint Right;
        public uint Bottom;
        public uint Back;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct D3D11_MAPPED_SUBRESOURCE
    {
        public IntPtr pData;
        public uint RowPitch;
        public uint DepthPitch;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MFT_REGISTER_TYPE_INFO
    {
        public Guid guidMajorType;
        public Guid guidSubtype;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MFT_OUTPUT_STREAM_INFO
    {
        public uint dwFlags;
        public uint cbSize;
        public uint cbAlignment;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MFT_OUTPUT_DATA_BUFFER
    {
        public uint dwStreamID;
        public IntPtr pSample;
        public uint dwStatus;
        public IntPtr pEvents;
    }

    [StructLayout(LayoutKind.Explicit, Size = 24)]
    public struct VARIANT
    {
        [FieldOffset(0)] public ushort vt;
        [FieldOffset(8)] public uint ulVal;
        [FieldOffset(8)] public int lVal;
        [FieldOffset(8)] public short boolVal;
    }

    [DllImport("dxgi.dll")]
    public static extern int CreateDXGIFactory1(Guid* riid, IntPtr* ppFactory);

    [DllImport("d3d11.dll")]
    public static extern int D3D11CreateDevice(
        IntPtr pAdapter,
        uint driverType,
        IntPtr software,
        uint flags,
        uint* pFeatureLevels,
        uint featureLevels,
        uint sdkVersion,
        IntPtr* ppDevice,
        uint* pFeatureLevel,
        IntPtr* ppImmediateContext);

    [DllImport("mfplat.dll")]
    public static extern int MFStartup(uint version, uint dwFlags);

    [DllImport("mfplat.dll")]
    public static extern int MFShutdown();

    [DllImport("mfplat.dll")]
    public static extern int MFTEnumEx(
        Guid guidCategory,
        uint flags,
        MFT_REGISTER_TYPE_INFO* pInputType,
        MFT_REGISTER_TYPE_INFO* pOutputType,
        IntPtr** pppMFTActivate,
        uint* pnumMFTActivate);

    [DllImport("mfplat.dll")]
    public static extern int MFCreateMediaType(IntPtr* ppMFType);

    [DllImport("mfplat.dll")]
    public static extern int MFCreateSample(IntPtr* ppIMFSample);

    [DllImport("mfplat.dll")]
    public static extern int MFCreateMemoryBuffer(uint cbMaxLength, IntPtr* ppBuffer);

    // ---- IUnknown helpers ----
    public static void SafeRelease(ref IntPtr ptr)
    {
        if (ptr != IntPtr.Zero)
        {
            IntPtr p = ptr;
            ptr = IntPtr.Zero;
            Release(p);
        }
    }

    public static uint Release(IntPtr pObj)
    {
        if (pObj == IntPtr.Zero) return 0;
        void** vtbl = *(void***)pObj;
        return ((delegate* unmanaged[Stdcall]<IntPtr, uint>)vtbl[2])(pObj);
    }

    public static int QueryInterface(IntPtr pObj, Guid iid, out IntPtr ppv)
    {
        IntPtr local = IntPtr.Zero;
        void** vtbl = *(void***)pObj;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, Guid*, IntPtr*, int>)vtbl[0])(pObj, &iid, &local);
        ppv = local;
        return hr;
    }

    // ---- DXGI vtable calls ----
    public static int Factory1_EnumAdapters1(IntPtr factory, uint index, out IntPtr adapter)
    {
        IntPtr local = IntPtr.Zero;
        void** vtbl = *(void***)factory;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, uint, IntPtr*, int>)vtbl[12])(factory, index, &local);
        adapter = local;
        return hr;
    }

    public static int Adapter_EnumOutputs(IntPtr adapter, uint index, out IntPtr output)
    {
        IntPtr local = IntPtr.Zero;
        void** vtbl = *(void***)adapter;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, uint, IntPtr*, int>)vtbl[7])(adapter, index, &local);
        output = local;
        return hr;
    }

    public static int Adapter1_GetDesc1(IntPtr adapter1, out DXGI_ADAPTER_DESC1 desc)
    {
        DXGI_ADAPTER_DESC1 local;
        void** vtbl = *(void***)adapter1;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, DXGI_ADAPTER_DESC1*, int>)vtbl[10])(adapter1, &local);
        desc = local;
        return hr;
    }

    public static int Output_GetDesc(IntPtr output, out DXGI_OUTPUT_DESC desc)
    {
        DXGI_OUTPUT_DESC local;
        void** vtbl = *(void***)output;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, DXGI_OUTPUT_DESC*, int>)vtbl[7])(output, &local);
        desc = local;
        return hr;
    }

    public static int Output1_DuplicateOutput(IntPtr output1, IntPtr d3dDevice, out IntPtr duplication)
    {
        IntPtr local = IntPtr.Zero;
        void** vtbl = *(void***)output1;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, IntPtr*, int>)vtbl[22])(output1, d3dDevice, &local);
        duplication = local;
        return hr;
    }

    public static int Duplication_AcquireNextFrame(IntPtr dup, uint timeoutMs, out DXGI_OUTDUPL_FRAME_INFO info, out IntPtr resource)
    {
        DXGI_OUTDUPL_FRAME_INFO localInfo;
        IntPtr localRes = IntPtr.Zero;
        void** vtbl = *(void***)dup;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, uint, DXGI_OUTDUPL_FRAME_INFO*, IntPtr*, int>)vtbl[8])(dup, timeoutMs, &localInfo, &localRes);
        info = localInfo;
        resource = localRes;
        return hr;
    }

    public static int Duplication_ReleaseFrame(IntPtr dup)
    {
        void** vtbl = *(void***)dup;
        return ((delegate* unmanaged[Stdcall]<IntPtr, int>)vtbl[14])(dup);
    }

    // ---- D3D11 vtable calls ----
    public static int Device_CreateTexture2D(IntPtr device, ref D3D11_TEXTURE2D_DESC desc, out IntPtr tex)
    {
        IntPtr local = IntPtr.Zero;
        void** vtbl = *(void***)device;
        fixed (D3D11_TEXTURE2D_DESC* pDesc = &desc)
        {
            int hr = ((delegate* unmanaged[Stdcall]<IntPtr, D3D11_TEXTURE2D_DESC*, IntPtr, IntPtr*, int>)vtbl[5])(device, pDesc, IntPtr.Zero, &local);
            tex = local;
            return hr;
        }
    }

    public static void Texture2D_GetDesc(IntPtr tex, out D3D11_TEXTURE2D_DESC desc)
    {
        D3D11_TEXTURE2D_DESC local;
        void** vtbl = *(void***)tex;
        ((delegate* unmanaged[Stdcall]<IntPtr, D3D11_TEXTURE2D_DESC*, void>)vtbl[10])(tex, &local);
        desc = local;
    }

    public static int Context_Map(IntPtr ctx, IntPtr resource, uint subresource, uint mapType, uint mapFlags, out D3D11_MAPPED_SUBRESOURCE mapped)
    {
        D3D11_MAPPED_SUBRESOURCE local;
        void** vtbl = *(void***)ctx;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, uint, uint, uint, D3D11_MAPPED_SUBRESOURCE*, int>)vtbl[14])(ctx, resource, subresource, mapType, mapFlags, &local);
        mapped = local;
        return hr;
    }

    public static void Context_Unmap(IntPtr ctx, IntPtr resource, uint subresource)
    {
        void** vtbl = *(void***)ctx;
        ((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, uint, void>)vtbl[15])(ctx, resource, subresource);
    }

    public static void Context_CopySubresourceRegion(IntPtr ctx, IntPtr dst, uint dstSub, uint dstX, uint dstY, uint dstZ, IntPtr src, uint srcSub, ref D3D11_BOX srcBox)
    {
        void** vtbl = *(void***)ctx;
        fixed (D3D11_BOX* pBox = &srcBox)
        {
            ((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, uint, uint, uint, uint, IntPtr, uint, D3D11_BOX*, void>)vtbl[46])(
                ctx, dst, dstSub, dstX, dstY, dstZ, src, srcSub, pBox);
        }
    }

    // ---- Media Foundation IMFAttributes vtable calls ----
    public static int Attributes_GetUINT32(IntPtr attrs, Guid key, out uint val)
    {
        uint local = 0;
        void** vtbl = *(void***)attrs;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, Guid*, uint*, int>)vtbl[7])(attrs, &key, &local);
        val = local;
        return hr;
    }

    public static int Attributes_GetGUID(IntPtr attrs, Guid key, out Guid val)
    {
        Guid local = Guid.Empty;
        void** vtbl = *(void***)attrs;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, Guid*, Guid*, int>)vtbl[10])(attrs, &key, &local);
        val = local;
        return hr;
    }

    public static string? Attributes_GetAllocatedString(IntPtr attrs, Guid key)
    {
        IntPtr pStr = IntPtr.Zero;
        uint len = 0;
        void** vtbl = *(void***)attrs;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, Guid*, IntPtr*, uint*, int>)vtbl[13])(attrs, &key, &pStr, &len);
        if (hr != S_OK || pStr == IntPtr.Zero) return null;
        try
        {
            return Marshal.PtrToStringUni(pStr, (int)len);
        }
        finally
        {
            Marshal.FreeCoTaskMem(pStr);
        }
    }

    public static int Attributes_SetUINT32(IntPtr attrs, Guid key, uint val)
    {
        void** vtbl = *(void***)attrs;
        return ((delegate* unmanaged[Stdcall]<IntPtr, Guid*, uint, int>)vtbl[21])(attrs, &key, val);
    }

    public static int Attributes_SetUINT64(IntPtr attrs, Guid key, ulong val)
    {
        void** vtbl = *(void***)attrs;
        return ((delegate* unmanaged[Stdcall]<IntPtr, Guid*, ulong, int>)vtbl[22])(attrs, &key, val);
    }

    public static int Attributes_SetGUID(IntPtr attrs, Guid key, Guid val)
    {
        void** vtbl = *(void***)attrs;
        return ((delegate* unmanaged[Stdcall]<IntPtr, Guid*, Guid*, int>)vtbl[24])(attrs, &key, &val);
    }

    public static ulong Pack2UInt32(uint high, uint low) => ((ulong)high << 32) | low;

    // ---- IMFActivate vtable calls ----
    public static int Activate_ActivateObject(IntPtr activate, Guid iid, out IntPtr obj)
    {
        IntPtr local = IntPtr.Zero;
        void** vtbl = *(void***)activate;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, Guid*, IntPtr*, int>)vtbl[33])(activate, &iid, &local);
        obj = local;
        return hr;
    }

    // ---- IMFTransform vtable calls ----
    public static int MFT_GetOutputStreamInfo(IntPtr mft, uint streamId, out MFT_OUTPUT_STREAM_INFO info)
    {
        MFT_OUTPUT_STREAM_INFO local;
        void** vtbl = *(void***)mft;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, uint, MFT_OUTPUT_STREAM_INFO*, int>)vtbl[7])(mft, streamId, &local);
        info = local;
        return hr;
    }

    public static int MFT_GetAttributes(IntPtr mft, out IntPtr attrs)
    {
        IntPtr local = IntPtr.Zero;
        void** vtbl = *(void***)mft;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)vtbl[8])(mft, &local);
        attrs = local;
        return hr;
    }

    public static int MFT_GetOutputAvailableType(IntPtr mft, uint streamId, uint typeIndex, out IntPtr mediaType)
    {
        IntPtr local = IntPtr.Zero;
        void** vtbl = *(void***)mft;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, uint, uint, IntPtr*, int>)vtbl[14])(mft, streamId, typeIndex, &local);
        mediaType = local;
        return hr;
    }

    public static int MFT_SetInputType(IntPtr mft, uint streamId, IntPtr mediaType, uint flags)
    {
        void** vtbl = *(void***)mft;
        return ((delegate* unmanaged[Stdcall]<IntPtr, uint, IntPtr, uint, int>)vtbl[15])(mft, streamId, mediaType, flags);
    }

    public static int MFT_SetOutputType(IntPtr mft, uint streamId, IntPtr mediaType, uint flags)
    {
        void** vtbl = *(void***)mft;
        return ((delegate* unmanaged[Stdcall]<IntPtr, uint, IntPtr, uint, int>)vtbl[16])(mft, streamId, mediaType, flags);
    }

    public static int MFT_ProcessMessage(IntPtr mft, uint msg, UIntPtr param)
    {
        void** vtbl = *(void***)mft;
        return ((delegate* unmanaged[Stdcall]<IntPtr, uint, UIntPtr, int>)vtbl[23])(mft, msg, param);
    }

    public static int MFT_ProcessInput(IntPtr mft, uint streamId, IntPtr sample, uint flags)
    {
        void** vtbl = *(void***)mft;
        return ((delegate* unmanaged[Stdcall]<IntPtr, uint, IntPtr, uint, int>)vtbl[24])(mft, streamId, sample, flags);
    }

    public static int MFT_ProcessOutput(IntPtr mft, uint flags, uint cOutputBufferCount, ref MFT_OUTPUT_DATA_BUFFER outputBuffer, out uint status)
    {
        uint localStatus = 0;
        void** vtbl = *(void***)mft;
        fixed (MFT_OUTPUT_DATA_BUFFER* pBuf = &outputBuffer)
        {
            int hr = ((delegate* unmanaged[Stdcall]<IntPtr, uint, uint, MFT_OUTPUT_DATA_BUFFER*, uint*, int>)vtbl[25])(
                mft, flags, cOutputBufferCount, pBuf, &localStatus);
            status = localStatus;
            return hr;
        }
    }

    // ---- IMFSample vtable calls ----
    public static int Sample_SetSampleTime(IntPtr sample, long hnsTime)
    {
        void** vtbl = *(void***)sample;
        return ((delegate* unmanaged[Stdcall]<IntPtr, long, int>)vtbl[36])(sample, hnsTime);
    }

    public static int Sample_SetSampleDuration(IntPtr sample, long hnsDuration)
    {
        void** vtbl = *(void***)sample;
        return ((delegate* unmanaged[Stdcall]<IntPtr, long, int>)vtbl[38])(sample, hnsDuration);
    }

    public static int Sample_ConvertToContiguousBuffer(IntPtr sample, out IntPtr buffer)
    {
        IntPtr local = IntPtr.Zero;
        void** vtbl = *(void***)sample;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)vtbl[41])(sample, &local);
        buffer = local;
        return hr;
    }

    public static int Sample_AddBuffer(IntPtr sample, IntPtr buffer)
    {
        void** vtbl = *(void***)sample;
        return ((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, int>)vtbl[42])(sample, buffer);
    }

    // ---- IMFMediaBuffer vtable calls ----
    public static int Buffer_Lock(IntPtr buffer, out IntPtr pData, out uint maxLen, out uint curLen)
    {
        IntPtr localData = IntPtr.Zero;
        uint localMax = 0, localCur = 0;
        void** vtbl = *(void***)buffer;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, uint*, uint*, int>)vtbl[3])(buffer, &localData, &localMax, &localCur);
        pData = localData;
        maxLen = localMax;
        curLen = localCur;
        return hr;
    }

    public static int Buffer_Unlock(IntPtr buffer)
    {
        void** vtbl = *(void***)buffer;
        return ((delegate* unmanaged[Stdcall]<IntPtr, int>)vtbl[4])(buffer);
    }

    public static int Buffer_SetCurrentLength(IntPtr buffer, uint len)
    {
        void** vtbl = *(void***)buffer;
        return ((delegate* unmanaged[Stdcall]<IntPtr, uint, int>)vtbl[6])(buffer, len);
    }

    // ---- ICodecAPI vtable calls ----
    public static int CodecAPI_SetValueUInt32(IntPtr codecApi, Guid api, uint value)
    {
        VARIANT v = default;
        v.vt = 19; // VT_UI4
        v.ulVal = value;
        void** vtbl = *(void***)codecApi;
        return ((delegate* unmanaged[Stdcall]<IntPtr, Guid*, VARIANT*, int>)vtbl[9])(codecApi, &api, &v);
    }

    public static int CodecAPI_SetValueBool(IntPtr codecApi, Guid api, bool value)
    {
        VARIANT v = default;
        v.vt = 11; // VT_BOOL
        v.boolVal = value ? (short)-1 : (short)0;
        void** vtbl = *(void***)codecApi;
        return ((delegate* unmanaged[Stdcall]<IntPtr, Guid*, VARIANT*, int>)vtbl[9])(codecApi, &api, &v);
    }

    // ---- IMFMediaEventGenerator / IMFMediaEvent vtable calls ----
    public static int EventGenerator_GetEvent(IntPtr generator, uint flags, out IntPtr mediaEvent)
    {
        IntPtr local = IntPtr.Zero;
        void** vtbl = *(void***)generator;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, uint, IntPtr*, int>)vtbl[3])(generator, flags, &local);
        mediaEvent = local;
        return hr;
    }

    public static int MediaEvent_GetType(IntPtr mediaEvent, out uint eventType)
    {
        uint local = 0;
        void** vtbl = *(void***)mediaEvent;
        int hr = ((delegate* unmanaged[Stdcall]<IntPtr, uint*, int>)vtbl[33])(mediaEvent, &local);
        eventType = local;
        return hr;
    }
}
