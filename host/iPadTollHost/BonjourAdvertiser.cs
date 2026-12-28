using System.Runtime.InteropServices;

namespace iPadTollHost;

public static class BonjourAdvertiser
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
    private static extern uint DnsServiceRegister(ref DNS_SERVICE_REGISTER_REQUEST pRequest, ref DNS_SERVICE_CANCEL pCancel);

    [DllImport("dnsapi.dll")]
    private static extern uint DnsServiceDeRegister(ref DNS_SERVICE_REGISTER_REQUEST pRequest, ref DNS_SERVICE_CANCEL pCancel);

    private static readonly object _sync = new();
    private static bool _registered;
    private static IntPtr _serviceInstance = IntPtr.Zero;
    private static DNS_SERVICE_REGISTER_REQUEST _req;
    private static DNS_SERVICE_CANCEL _cancel;
    private static DNS_SERVICE_REGISTER_COMPLETE? _regCb;
    private static DNS_SERVICE_REGISTER_COMPLETE? _deregCb;

    public static string? ActiveServiceName { get; private set; }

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
                string host = HostConfig.SanitizeHostName(Environment.MachineName);
                string serviceName = $"{host}._ipadtoll._tcp.local";
                string hostName = $"{host}.local";

                _serviceInstance = DnsServiceConstructInstance(
                    serviceName, hostName, IntPtr.Zero, IntPtr.Zero,
                    (ushort)port, 0, 0, 0, null, null);
                if (_serviceInstance == IntPtr.Zero) return;

                _regCb = OnRegisterComplete;
                _deregCb = OnDeRegisterComplete;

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
                    ActiveServiceName = serviceName;
                    HostLog.Info($"Bonjour/mDNS: {serviceName} (port {port})");
                }
                else
                {
                    DnsServiceFreeInstance(_serviceInstance);
                    _serviceInstance = IntPtr.Zero;
                }
            }
            catch
            {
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
            ActiveServiceName = null;
            try
            {
                var deregReq = _req;
                if (_deregCb != null)
                {
                    deregReq.pRegisterCompletionCallback = Marshal.GetFunctionPointerForDelegate(_deregCb);
                }
                var cancel = new DNS_SERVICE_CANCEL();
                DnsServiceDeRegister(ref deregReq, ref cancel);
            }
            catch { }
        }
    }
}
