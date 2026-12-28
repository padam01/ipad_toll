using System.Runtime.InteropServices;

namespace iPadTollHost;

public static unsafe class BonjourAdvertiser
{
    private const uint DNS_QUERY_REQUEST_VERSION1 = 1;
    private const uint DNS_REQUEST_PENDING = 9506;

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate void DNS_SERVICE_REGISTER_COMPLETE(uint status, IntPtr pQueryContext, IntPtr pInstance);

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
        string[]? keys,
        string[]? values);

    [DllImport("dnsapi.dll")]
    private static extern void DnsServiceFreeInstance(IntPtr pInstance);

    [DllImport("dnsapi.dll")]
    private static extern uint DnsServiceRegister(DNS_SERVICE_REGISTER_REQUEST* pRequest, DNS_SERVICE_CANCEL* pCancel);

    [DllImport("dnsapi.dll")]
    private static extern uint DnsServiceDeRegister(DNS_SERVICE_REGISTER_REQUEST* pRequest, DNS_SERVICE_CANCEL* pCancel);

    private static readonly object _sync = new();
    private static bool _registered;
    private static IntPtr _serviceInstance = IntPtr.Zero;
    private static DNS_SERVICE_REGISTER_REQUEST* _reqPtr;
    private static DNS_SERVICE_CANCEL* _cancelPtr;
    private static DNS_SERVICE_REGISTER_COMPLETE? _regCb;
    private static DNS_SERVICE_REGISTER_COMPLETE? _deregCb;
    private static readonly ManualResetEventSlim _deregDone = new(true);

    public static string? ActiveServiceName { get; private set; }

    private static void OnRegisterComplete(uint status, IntPtr ctx, IntPtr instance)
    {
        try
        {
            if (instance != IntPtr.Zero && instance != _serviceInstance)
            {
                DnsServiceFreeInstance(instance);
            }
        }
        catch { }
    }

    private static void OnDeRegisterComplete(uint status, IntPtr ctx, IntPtr instance)
    {
        try
        {
            if (instance != IntPtr.Zero && instance != _serviceInstance)
            {
                DnsServiceFreeInstance(instance);
            }
        }
        catch { }
        finally
        {
            _deregDone.Set();
        }
    }

    public static void Start(int port)
    {
        lock (_sync)
        {
            if (_registered) return;
            try
            {
                string host = HostConfig.SanitizeHostName(Environment.MachineName);
                string serviceName = $"{host}._ipadtoll._tcp.local";
                string hostName = $"{host}.local";

                _serviceInstance = DnsServiceConstructInstance(
                    serviceName, hostName, IntPtr.Zero, IntPtr.Zero,
                    (ushort)port, 0, 0, 0, null, null);
                if (_serviceInstance == IntPtr.Zero) return;

                _regCb = OnRegisterComplete;
                _deregCb = OnDeRegisterComplete;

                _reqPtr = (DNS_SERVICE_REGISTER_REQUEST*)Marshal.AllocHGlobal(sizeof(DNS_SERVICE_REGISTER_REQUEST));
                _cancelPtr = (DNS_SERVICE_CANCEL*)Marshal.AllocHGlobal(sizeof(DNS_SERVICE_CANCEL));
                *_reqPtr = new DNS_SERVICE_REGISTER_REQUEST
                {
                    Version = DNS_QUERY_REQUEST_VERSION1,
                    InterfaceIndex = 0,
                    pServiceInstance = _serviceInstance,
                    pRegisterCompletionCallback = Marshal.GetFunctionPointerForDelegate(_regCb),
                    pQueryContext = IntPtr.Zero,
                    hCredentials = IntPtr.Zero,
                    unicastEnabled = 0
                };
                *_cancelPtr = default;

                uint status = DnsServiceRegister(_reqPtr, _cancelPtr);
                if (status == 0 || status == DNS_REQUEST_PENDING)
                {
                    _registered = true;
                    ActiveServiceName = serviceName;
                    HostLog.Info($"Bonjour/mDNS: {serviceName} (port {port})");
                }
                else
                {
                    FreeNativeBuffersLocked();
                }
            }
            catch
            {
                FreeNativeBuffersLocked();
            }
        }
    }

    public static void Stop()
    {
        lock (_sync)
        {
            if (!_registered) return;
            _registered = false;
            ActiveServiceName = null;
            try
            {
                if (_reqPtr != null && _deregCb != null)
                {
                    _deregDone.Reset();
                    var deregReq = *_reqPtr;
                    deregReq.pRegisterCompletionCallback = Marshal.GetFunctionPointerForDelegate(_deregCb);
                    DNS_SERVICE_CANCEL cancel = default;
                    uint st = DnsServiceDeRegister(&deregReq, &cancel);
                    if (st == DNS_REQUEST_PENDING)
                    {
                        _deregDone.Wait(500);
                    }
                }
            }
            catch { }
            finally
            {
                FreeNativeBuffersLocked();
            }
        }
    }

    private static void FreeNativeBuffersLocked()
    {
        if (_serviceInstance != IntPtr.Zero)
        {
            try { DnsServiceFreeInstance(_serviceInstance); } catch { }
            _serviceInstance = IntPtr.Zero;
        }
        if (_reqPtr != null)
        {
            Marshal.FreeHGlobal((IntPtr)_reqPtr);
            _reqPtr = null;
        }
        if (_cancelPtr != null)
        {
            Marshal.FreeHGlobal((IntPtr)_cancelPtr);
            _cancelPtr = null;
        }
    }
}
