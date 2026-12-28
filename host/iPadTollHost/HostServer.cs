using System.Collections.Concurrent;
using System.Globalization;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading.Channels;

namespace iPadTollHost;

public sealed class HostServer : IDisposable
{
    private const int MaxConnections = 8;
    private const int MaxIncomingBytes = 65536;
    private const int HandshakeTimeoutMs = 5000;
    private const int MaxIpFailures = 5;
    private const int MaxGlobalFailures = 15;
    private static readonly TimeSpan FailureWindow = TimeSpan.FromMinutes(2);
    private static readonly TimeSpan LockoutDuration = TimeSpan.FromSeconds(60);

    private static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

    private sealed class AuthFailureBucket
    {
        public int Count;
        public DateTime WindowStartUtc;
        public DateTime BlockedUntilUtc;
    }

    private readonly HostConfig _config;
    private readonly int _port;
    private readonly bool _useTls;
    private readonly bool _noPin;
    private readonly string _sessionPin;

    private readonly ConcurrentDictionary<ClientSession, byte> _clients = new();
    private readonly ConcurrentDictionary<string, AuthFailureBucket> _ipAuthFailures = new();
    private readonly object _globalAuthLock = new();
    private int _globalFailCount;
    private DateTime _globalWindowStartUtc = DateTime.UtcNow;
    private DateTime _globalBlockedUntilUtc = DateTime.MinValue;

    private readonly VideoPipeline _video;
    private int _activeConnections;

    private TcpListener? _listener;
    private CancellationTokenSource? _cts;
    private Task? _acceptTask;

    public int Port => _port;
    public bool UseTls => _useTls;
    public bool NoPin => _noPin;
    public string SessionPin => _sessionPin;
    public string TlsFingerprint => _config.TlsFingerprintSha256;
    public VideoPipeline Video => _video;
    public int ConnectedClientCount => _clients.Count;
    public int TrustedDeviceCount => _config.TrustedDeviceCount;

    public HostServer(HostConfig config, int port, bool useTls, bool noPin, string? customPin)
    {
        _config = config;
        _port = port;
        _useTls = useTls;
        _noPin = noPin;
        _sessionPin = noPin ? "" : (!string.IsNullOrWhiteSpace(customPin) ? customPin.Trim() : HostConfig.GeneratePin());

        _video = new VideoPipeline(
            BroadcastVideoFrame,
            HasVideoViewer,
            BroadcastDiagnostic);

        NativeInput.UipiBlocked += msg => BroadcastDiagnostic("uipi_blocked", msg);
        VirtualDisplay.StateChanged += OnVirtualDisplayStateChanged;
    }

    private void OnVirtualDisplayStateChanged()
    {
        string[] mons = NativeInput.GetMonitorWireDescriptors();
        BroadcastMonitors(mons);
    }

    public int RevokeTrustedDevices() => _config.RevokeAllTrustedDevices();

    public bool TryStart(out string? errorMessage)
    {
        errorMessage = null;
        try
        {
            _listener = new TcpListener(IPAddress.Any, _port);
            _listener.Start();
        }
        catch (SocketException ex)
        {
            errorMessage = $"A(z) {_port} port már foglalt ({ex.Message}). Zárj be minden korábbi iPadTollPortable.exe példányt!";
            return false;
        }

        _cts = new CancellationTokenSource();
        _acceptTask = Task.Run(() => AcceptLoopAsync(_cts.Token));
        return true;
    }

    public void Dispose()
    {
        VirtualDisplay.StateChanged -= OnVirtualDisplayStateChanged;
        try { _cts?.Cancel(); } catch { }
        try { _video.Stop(); } catch { }
        try { _listener?.Stop(); } catch { }

        foreach (ClientSession c in _clients.Keys)
        {
            try { c.ReleaseHeldInputs(); } catch { }
            try { c.Dispose(); } catch { }
        }
        _clients.Clear();

        try { _acceptTask?.Wait(1000); } catch { }
        _cts?.Dispose();
        _video.Dispose();
    }

    private async Task AcceptLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested && _listener != null)
        {
            try
            {
                TcpClient tcp = await _listener.AcceptTcpClientAsync(ct);
                tcp.NoDelay = true;
                _ = Task.Run(() => HandleTcpClientAsync(tcp, ct), ct);
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch (ObjectDisposedException)
            {
                break;
            }
            catch (Exception ex)
            {
                HostLog.Error($"[Net] Accept hiba: {ex.Message}");
                try { await Task.Delay(50, ct); } catch { break; }
            }
        }
    }

    private async Task HandleTcpClientAsync(TcpClient tcp, CancellationToken ct)
    {
        if (Interlocked.Increment(ref _activeConnections) > MaxConnections)
        {
            Interlocked.Decrement(ref _activeConnections);
            try
            {
                using NetworkStream s = tcp.GetStream();
                await WriteHttpResponseAsync(s, "503 Service Unavailable", "Too many concurrent connections.", ct);
            }
            catch { }
            tcp.Dispose();
            return;
        }

        string remoteIp = "unknown";
        try
        {
            if (tcp.Client.RemoteEndPoint is IPEndPoint ep)
            {
                remoteIp = ep.Address.IsIPv4MappedToIPv6 ? ep.Address.MapToIPv4().ToString() : ep.Address.ToString();
            }
        }
        catch { }

        Stream? transportStream = null;
        try
        {
            NetworkStream netStream = tcp.GetStream();
            transportStream = netStream;

            using var hsCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            hsCts.CancelAfter(HandshakeTimeoutMs);

            if (_useTls)
            {
                var ssl = new SslStream(netStream, leaveInnerStreamOpen: false);
                var sslOpts = new SslServerAuthenticationOptions
                {
                    ServerCertificate = _config.TlsCertificate,
                    ClientCertificateRequired = false,
                    EnabledSslProtocols = SslProtocols.Tls12 | SslProtocols.Tls13,
                    CertificateRevocationCheckMode = System.Security.Cryptography.X509Certificates.X509RevocationMode.NoCheck
                };
                await ssl.AuthenticateAsServerAsync(sslOpts, hsCts.Token);
                transportStream = ssl;
            }

            string? headerText = await ReadHttpHeaderAsync(transportStream, hsCts.Token);
            if (string.IsNullOrEmpty(headerText)) return;

            string[] lines = headerText.Split("\r\n", StringSplitOptions.None);
            if (lines.Length == 0 || !lines[0].StartsWith("GET ", StringComparison.Ordinal))
            {
                await WriteHttpResponseAsync(transportStream, "405 Method Not Allowed", "Method Not Allowed", hsCts.Token);
                return;
            }

            string? wsKey = null;
            string? upgradeHdr = null;
            string? connHdr = null;
            string? wsVersion = null;
            bool hasOrigin = false;

            for (int i = 1; i < lines.Length; i++)
            {
                int colon = lines[i].IndexOf(':');
                if (colon <= 0) continue;
                string name = lines[i][..colon].Trim();
                string val = lines[i][(colon + 1)..].Trim();

                if (name.Equals("Origin", StringComparison.OrdinalIgnoreCase)) hasOrigin = true;
                else if (name.Equals("Sec-WebSocket-Key", StringComparison.OrdinalIgnoreCase)) wsKey = val;
                else if (name.Equals("Upgrade", StringComparison.OrdinalIgnoreCase)) upgradeHdr = val;
                else if (name.Equals("Connection", StringComparison.OrdinalIgnoreCase)) connHdr = val;
                else if (name.Equals("Sec-WebSocket-Version", StringComparison.OrdinalIgnoreCase)) wsVersion = val;
            }

            bool wantsUpgrade = wsKey != null ||
                                (upgradeHdr != null && upgradeHdr.Contains("websocket", StringComparison.OrdinalIgnoreCase));

            if (!wantsUpgrade)
            {
                await WriteHttpResponseAsync(transportStream, "200 OK", "iPad Toll v2.1.4 Portable Host fut. Csatlakozz a natív iPad appból!", hsCts.Token);
                return;
            }

            if (hasOrigin)
            {
                HostLog.Error("[Security] Elutasított Origin fejléces WebSocket kérés (CSWSH védelem).");
                await WriteHttpResponseAsync(transportStream, "403 Forbidden", "Forbidden: Origin header not permitted.", hsCts.Token);
                return;
            }

            bool upgradeOk = upgradeHdr != null && upgradeHdr.Equals("websocket", StringComparison.OrdinalIgnoreCase);
            bool connOk = connHdr != null && connHdr.Contains("upgrade", StringComparison.OrdinalIgnoreCase);
            bool versionOk = wsVersion == null || wsVersion == "13";

            if (!upgradeOk || !connOk || !IsValidWebSocketKey(wsKey) || !versionOk)
            {
                await WriteHttpResponseAsync(transportStream, "400 Bad Request", "Invalid WebSocket upgrade headers.", hsCts.Token);
                return;
            }

            byte[] hash = SHA1.HashData(Encoding.ASCII.GetBytes(wsKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"));
            string accept = Convert.ToBase64String(hash);
            byte[] upgradeResp = Encoding.ASCII.GetBytes(
                "HTTP/1.1 101 Switching Protocols\r\n" +
                "Upgrade: websocket\r\n" +
                "Connection: Upgrade\r\n" +
                $"Sec-WebSocket-Accept: {accept}\r\n\r\n");
            await transportStream.WriteAsync(upgradeResp, hsCts.Token);
            await transportStream.FlushAsync(hsCts.Token);

            using WebSocket ws = WebSocket.CreateFromStream(
                transportStream,
                isServer: true,
                subProtocol: null,
                keepAliveInterval: TimeSpan.FromSeconds(15));

            await RunWebSocketSessionAsync(ws, transport: "wifi", remoteIp: remoteIp, preAuthenticated: _noPin, ct);
        }
        catch (OperationCanceledException) { }
        catch { }
        finally
        {
            if (transportStream != null)
            {
                try { transportStream.Dispose(); } catch { }
            }
            tcp.Dispose();
            Interlocked.Decrement(ref _activeConnections);
        }
    }

    public async Task AttachUsbClientAsync(WebSocket ws, int deviceId, CancellationToken ct)
    {
        HostLog.Info($"[USB-C] Session indítása (DeviceID={deviceId})");
        await RunWebSocketSessionAsync(ws, transport: "usb", remoteIp: "usb", preAuthenticated: true, ct);
    }

    private async Task RunWebSocketSessionAsync(WebSocket ws, string transport, string remoteIp, bool preAuthenticated, CancellationToken ct)
    {
        using var session = new ClientSession(ws, transport, remoteIp, preAuthenticated, () =>
        {
            _video.ReportFrameDrop();
            _video.RequestKeyframe();
        });
        _clients.TryAdd(session, 0);

        if (transport == "usb")
        {
            session.EnqueueText(JsonSerializer.Serialize(new
            {
                type = "auth-ok",
                deviceToken = "usb",
                token = "usb",
                transport = "usb"
            }));
        }

        byte[] readBuf = new byte[8192];
        using var msgStream = new MemoryStream(4096);

        try
        {
            while (!ct.IsCancellationRequested && ws.State == WebSocketState.Open && !session.IsClosed)
            {
                msgStream.SetLength(0);
                WebSocketMessageType msgType = WebSocketMessageType.Text;
                bool endOfMsg = false;

                while (!endOfMsg)
                {
                    WebSocketReceiveResult res = await ws.ReceiveAsync(new ArraySegment<byte>(readBuf), ct);
                    if (res.MessageType == WebSocketMessageType.Close)
                    {
                        try
                        {
                            if (ws.State == WebSocketState.CloseReceived)
                                await ws.CloseOutputAsync(WebSocketCloseStatus.NormalClosure, "", CancellationToken.None);
                        }
                        catch { }
                        return;
                    }

                    msgType = res.MessageType;
                    if (msgStream.Length + res.Count > MaxIncomingBytes)
                    {
                        await session.SendTextImmediateAndCloseAsync(
                            "{\"type\":\"diagnostic\",\"code\":\"info\",\"msg\":\"Üzenet méretkorlát túllépve\"}",
                            WebSocketCloseStatus.MessageTooBig);
                        return;
                    }

                    if (res.Count > 0) msgStream.Write(readBuf, 0, res.Count);
                    endOfMsg = res.EndOfMessage;
                }

                if (msgType == WebSocketMessageType.Binary)
                {
                    if (session.Authenticated && msgStream.TryGetBuffer(out ArraySegment<byte> seg))
                    {
                        NativeInput.ProcessBinaryPenPacket(seg.AsSpan(0, (int)msgStream.Length), active =>
                        {
                            lock (session.InputLock) session.PenActive = active;
                        });
                    }
                }
                else if (msgType == WebSocketMessageType.Text)
                {
                    string text = Encoding.UTF8.GetString(msgStream.GetBuffer(), 0, (int)msgStream.Length);
                    await HandleTextMessageAsync(session, text);
                }
            }
        }
        catch (OperationCanceledException) { }
        catch { }
        finally
        {
            _clients.TryRemove(session, out _);
            session.ReleaseHeldInputs();

            if (session.WantsVideo && !HasVideoViewer())
            {
                HostLog.Info("[Video] Utolsó ipad-video kliens lecsatlakozott -> stream leállítása.");
                _video.Stop();
            }
        }
    }

    private async Task HandleTextMessageAsync(ClientSession client, string raw)
    {
        if (string.IsNullOrEmpty(raw)) return;
        try
        {
            // Fast-path CSV input (k, m, fallback p,)
            if (raw.StartsWith("p,", StringComparison.Ordinal))
            {
                if (!client.Authenticated) return;
                HandleCsvPen(client, raw);
                return;
            }
            if (raw.StartsWith("k,", StringComparison.Ordinal))
            {
                if (!client.Authenticated) return;
                HandleCsvKey(client, raw);
                return;
            }
            if (raw.StartsWith("m,", StringComparison.Ordinal))
            {
                if (!client.Authenticated) return;
                HandleCsvMouse(client, raw);
                return;
            }

            using JsonDocument doc = JsonDocument.Parse(raw);
            JsonElement root = doc.RootElement;
            if (!root.TryGetProperty("type", out JsonElement typeEl) || typeEl.ValueKind != JsonValueKind.String)
                return;

            string type = typeEl.GetString() ?? "";

            if (type == "auth")
            {
                await HandleAuthAsync(client, root);
                return;
            }

            if (!client.Authenticated)
            {
                client.EnqueueText("{\"type\":\"auth-fail\",\"msg\":\"Hitelesítés szükséges\"}");
                return;
            }

            switch (type)
            {
                case "register":
                {
                    string role = root.TryGetProperty("role", out JsonElement rEl) ? (rEl.GetString() ?? "") : "";
                    // USB-C uses one socket for picture and pen. The later ipad-pen
                    // registration must not replace ipad-video, or frames stop being sent.
                    if (role == "ipad-video")
                    {
                        client.WantsVideo = true;
                        client.Role = role;
                    }
                    else if (!(client.Transport == "usb" && client.WantsVideo))
                    {
                        client.Role = role;
                    }
                    NativeInput.RefreshMonitors();
                    string[] mons = NativeInput.GetMonitorWireDescriptors();
                    client.EnqueueText(JsonSerializer.Serialize(new { type = "monitors", monitors = mons }));
                    HostLog.Info($"[WS] Registered: {role} ({client.Transport})");
                    if (role == "ipad-video")
                    {
                        _video.RequestKeyframe();
                        EmitFirewallDiagnostic(client);
                    }
                    break;
                }

                case "ipad-display":
                case "enable-virtual-display":
                {
                    int w = Math.Clamp(GetInt(root, "width", 2360), 800, 4096);
                    int h = Math.Clamp(GetInt(root, "height", 1640), 600, 4096);
                    bool enable = GetBool(root, "enable", true);
                    string status = enable ? VirtualDisplay.Enable(w, h) : "Virtuális iPad kijelző kikapcsolva";
                    if (!enable) VirtualDisplay.Disable();
                    var monList = NativeInput.RefreshMonitors();
                    string[] mons = NativeInput.GetMonitorWireDescriptors();
                    int selected = 0;
                    if (enable)
                    {
                        selected = monList.FindIndex(m =>
                            m.DeviceName.Equals(VirtualDisplay.SyntheticDeviceName, StringComparison.OrdinalIgnoreCase));
                        if (selected < 0)
                        {
                            selected = monList.FindIndex(m => m.Left != 0 || m.Top != 0);
                        }
                        if (selected < 0) selected = monList.Count > 1 ? 1 : 0;
                    }
                    var payload = JsonSerializer.Serialize(new
                    {
                        type = "virtual-display",
                        enabled = VirtualDisplay.IsActive,
                        monitor = selected,
                        monitors = mons,
                        msg = status
                    });
                    foreach (ClientSession c in _clients.Keys)
                    {
                        if (!c.IsClosed && c.Authenticated) c.EnqueueText(payload);
                    }
                    BroadcastMonitors(mons);
                    BroadcastDiagnostic("virtual_display", status);
                    break;
                }

                case "start-stream":
                case "start-nvenc":
                {
                    int mon = GetInt(root, "monitor", 0);
                    int fps = Math.Clamp(GetInt(root, "fps", 60), 10, 120);
                    int mbps = Math.Clamp(GetInt(root, "mbps", 30), 2, 100);
                    bool cursor = GetBool(root, "cursor", false);
                    string codec = GetString(root, "codec", "auto");
                    string preset = GetString(root, "preset", "balanced");
                    CropRect crop = NativeInput.GetCrop();

                    if (root.TryGetProperty("crop", out JsonElement cropEl) && cropEl.ValueKind == JsonValueKind.Object)
                    {
                        crop = CropRect.Sanitize(
                            GetDouble(cropEl, "x", 0.0),
                            GetDouble(cropEl, "y", 0.0),
                            GetDouble(cropEl, "w", 1.0),
                            GetDouble(cropEl, "h", 1.0));
                    }

                    NativeInput.RefreshMonitors();
                    _video.Start(new StreamSettings
                    {
                        Monitor = mon,
                        Fps = fps,
                        Mbps = mbps,
                        ShowCursor = cursor,
                        Codec = codec,
                        Preset = preset,
                        Crop = crop
                    });
                    break;
                }

                case "set-crop":
                {
                    CropRect crop = CropRect.Sanitize(
                        GetDouble(root, "x", 0.0),
                        GetDouble(root, "y", 0.0),
                        GetDouble(root, "w", 1.0),
                        GetDouble(root, "h", 1.0));
                    NativeInput.SetCrop(crop);
                    _video.UpdateCrop(crop);
                    break;
                }

                case "stop-stream":
                case "stop-nvenc":
                    _video.Stop();
                    break;

                case "text-input":
                {
                    string txt = GetString(root, "text", "");
                    if (!string.IsNullOrEmpty(txt)) NativeInput.SendUnicodeText(txt);
                    break;
                }

                case "ping":
                {
                    double t = GetDouble(root, "t", 0);
                    if (!double.IsFinite(t)) t = 0;
                    client.EnqueueText(JsonSerializer.Serialize(new
                    {
                        type = "pong",
                        t,
                        encMs = _video.LastEncodeMs,
                        capToSendMs = _video.LastCapToSendMs,
                        fps = _video.CurrentFps,
                        bitrateMbps = Math.Round(_video.ActiveBitrateMbps, 1),
                        encoder = _video.ActiveEncoder,
                        codec = _video.ActiveCodec,
                        transport = client.Transport
                    }));
                    break;
                }
            }
        }
        catch (Exception ex)
        {
            HostLog.Error($"[WS] Üzenet feldolgozási hiba: {ex.Message}");
        }
    }

    private bool IsAuthRateLimited(string remoteIp, out string reason)
    {
        DateTime now = DateTime.UtcNow;
        lock (_globalAuthLock)
        {
            if (now < _globalBlockedUntilUtc)
            {
                reason = "Túl sok sikertelen hitelesítés — várj 60 másodpercet.";
                return true;
            }
        }

        if (_ipAuthFailures.TryGetValue(remoteIp, out AuthFailureBucket? bucket))
        {
            lock (bucket)
            {
                if (now < bucket.BlockedUntilUtc)
                {
                    reason = "Túl sok sikertelen PIN próbálkozás erről az IP-ről — várj 60 másodpercet.";
                    return true;
                }
            }
        }

        reason = "";
        return false;
    }

    private void ClearIpAuthFailures(string remoteIp)
    {
        _ipAuthFailures.TryRemove(remoteIp, out _);
    }

    private bool RecordAuthFailure(string remoteIp)
    {
        DateTime now = DateTime.UtcNow;
        bool ipLocked = false;
        AuthFailureBucket bucket = _ipAuthFailures.GetOrAdd(remoteIp, _ => new AuthFailureBucket { WindowStartUtc = now });
        lock (bucket)
        {
            if (now - bucket.WindowStartUtc > FailureWindow)
            {
                bucket.Count = 0;
                bucket.WindowStartUtc = now;
            }
            bucket.Count++;
            if (bucket.Count >= MaxIpFailures)
            {
                bucket.BlockedUntilUtc = now + LockoutDuration;
                bucket.Count = 0;
                ipLocked = true;
            }
        }

        bool globalLocked = false;
        lock (_globalAuthLock)
        {
            if (now - _globalWindowStartUtc > FailureWindow)
            {
                _globalFailCount = 0;
                _globalWindowStartUtc = now;
            }
            _globalFailCount++;
            if (_globalFailCount >= MaxGlobalFailures)
            {
                _globalBlockedUntilUtc = now + LockoutDuration;
                _globalFailCount = 0;
                globalLocked = true;
            }
        }

        return ipLocked || globalLocked;
    }

    private async Task HandleAuthAsync(ClientSession client, JsonElement root)
    {
        string deviceId = GetString(root, "deviceId", "");
        string deviceName = GetString(root, "deviceName", "iPad");

        if (_noPin || client.Authenticated)
        {
            client.Authenticated = true;
            string token = _config.IssueFreshDeviceToken(deviceId, deviceName);
            client.EnqueueText(JsonSerializer.Serialize(new { type = "auth-ok", token, deviceToken = token, transport = client.Transport }));
            return;
        }

        if (IsAuthRateLimited(client.RemoteIp, out string lockReason))
        {
            await client.SendTextImmediateAndCloseAsync(
                JsonSerializer.Serialize(new { type = "auth-fail", msg = lockReason }),
                WebSocketCloseStatus.PolicyViolation);
            return;
        }

        string providedToken = GetString(root, "token", "");
        if (!string.IsNullOrEmpty(providedToken) && _config.ValidateDeviceToken(deviceId, providedToken))
        {
            client.Authenticated = true;
            client.FailedAuthAttempts = 0;
            ClearIpAuthFailures(client.RemoteIp);
            client.EnqueueText(JsonSerializer.Serialize(new { type = "auth-ok", token = providedToken, deviceToken = providedToken, transport = client.Transport }));
            HostLog.Info($"[Auth] Mentett eszköz hitelesítve ({deviceName}).");
            return;
        }

        string providedPin = GetString(root, "pin", "").Trim();
        if (HostConfig.FixedTimeEquals(providedPin, _sessionPin))
        {
            client.Authenticated = true;
            client.FailedAuthAttempts = 0;
            ClearIpAuthFailures(client.RemoteIp);
            string issued = _config.IssueFreshDeviceToken(deviceId, deviceName);
            client.EnqueueText(JsonSerializer.Serialize(new { type = "auth-ok", token = issued, deviceToken = issued, transport = client.Transport }));
            HostLog.Info($"[Auth] PIN elfogadva, eszköz mentve ({deviceName}).");
            return;
        }

        client.FailedAuthAttempts++;
        bool rateLocked = RecordAuthFailure(client.RemoteIp);
        HostLog.Error($"[Auth] Hibás PIN/token próbálkozás ({client.RemoteIp}, {client.FailedAuthAttempts}/5).");
        if (client.FailedAuthAttempts >= 5 || rateLocked)
        {
            await client.SendTextImmediateAndCloseAsync(
                "{\"type\":\"auth-fail\",\"msg\":\"Hibás PIN (túl sok próbálkozás)\"}",
                WebSocketCloseStatus.PolicyViolation);
        }
        else
        {
            client.EnqueueText("{\"type\":\"auth-fail\",\"msg\":\"Hibás PIN\"}");
        }
    }

    private static void HandleCsvPen(ClientSession client, string raw)
    {
        string[] p = raw.Split(',');
        if (p.Length < 10) return;
        string st = p[1];
        if (!double.TryParse(p[2], NumberStyles.Float, Inv, out double nx) || !double.IsFinite(nx)) return;
        if (!double.TryParse(p[3], NumberStyles.Float, Inv, out double ny) || !double.IsFinite(ny)) return;
        if (!double.TryParse(p[4], NumberStyles.Float, Inv, out double pr) || !double.IsFinite(pr)) return;
        if (!int.TryParse(p[5], NumberStyles.Integer, Inv, out int tx)) return;
        if (!int.TryParse(p[6], NumberStyles.Integer, Inv, out int ty)) return;
        if (!int.TryParse(p[7], NumberStyles.Integer, Inv, out int tw)) return;
        bool br = p[8] == "1";
        if (!int.TryParse(p[9], NumberStyles.Integer, Inv, out int mi)) return;
        bool er = p.Length >= 11 && p[10] == "1";

        if (st is "down" or "move" or "hover") lock (client.InputLock) client.PenActive = true;
        else if (st == "leave") lock (client.InputLock) client.PenActive = false;

        NativeInput.SendPen(st, nx, ny, pr, tx, ty, tw, br, er, mi);
    }

    private static void HandleCsvKey(ClientSession client, string raw)
    {
        string[] p = raw.Split(',');
        if (p.Length < 3) return;
        if (p[1] == "down" && ushort.TryParse(p[2], NumberStyles.Integer, Inv, out ushort vkDown))
        {
            lock (client.InputLock) client.HeldKeys.Add(vkDown);
            NativeInput.SendKey(vkDown, false);
        }
        else if (p[1] == "up" && ushort.TryParse(p[2], NumberStyles.Integer, Inv, out ushort vkUp))
        {
            lock (client.InputLock) client.HeldKeys.Remove(vkUp);
            NativeInput.SendKey(vkUp, true);
        }
        else if (p[1] is "tap" or "tap_at")
        {
            string[] parts = p[2].Split('+');
            if (parts.Length == 0 || parts.Length > 8) return;
            var vks = new ushort[parts.Length];
            for (int i = 0; i < parts.Length; i++)
            {
                if (!ushort.TryParse(parts[i], NumberStyles.Integer, Inv, out ushort vk)) return;
                vks[i] = vk;
            }
            NativeInput.SendKeyCombo(vks, p[1] == "tap_at");
        }
    }

    private static void HandleCsvMouse(ClientSession client, string raw)
    {
        string[] p = raw.Split(',');
        if (p.Length >= 3 && p[1] == "wheel" && int.TryParse(p[2], NumberStyles.Integer, Inv, out int delta))
        {
            if (p.Length >= 6 &&
                double.TryParse(p[3], NumberStyles.Float, Inv, out double nx) && double.IsFinite(nx) &&
                double.TryParse(p[4], NumberStyles.Float, Inv, out double ny) && double.IsFinite(ny) &&
                int.TryParse(p[5], NumberStyles.Integer, Inv, out int mon))
            {
                NativeInput.SendMouseWheel(delta, true, nx, ny, mon);
            }
            else
            {
                NativeInput.SendMouseWheel(delta, false, 0, 0, 0);
            }
        }
        else if (p.Length >= 5 && p[1] == "move" &&
                 double.TryParse(p[2], NumberStyles.Float, Inv, out double mnx) && double.IsFinite(mnx) &&
                 double.TryParse(p[3], NumberStyles.Float, Inv, out double mny) && double.IsFinite(mny) &&
                 int.TryParse(p[4], NumberStyles.Integer, Inv, out int mmon))
        {
            NativeInput.SendMouse("move", "", mnx, mny, mmon, 0);
        }
        else if (p.Length >= 6 && (p[1] == "down" || p[1] == "up"))
        {
            string btn = p[2];
            if (btn is not ("left" or "right" or "middle")) return;
            if (!double.TryParse(p[3], NumberStyles.Float, Inv, out double bnx) || !double.IsFinite(bnx)) return;
            if (!double.TryParse(p[4], NumberStyles.Float, Inv, out double bny) || !double.IsFinite(bny)) return;
            if (!int.TryParse(p[5], NumberStyles.Integer, Inv, out int bmon)) return;

            lock (client.InputLock)
            {
                if (p[1] == "down") client.HeldMouseButtons.Add(btn);
                else client.HeldMouseButtons.Remove(btn);
            }
            NativeInput.SendMouse(p[1], btn, bnx, bny, bmon, 0);
        }
    }

    private bool HasVideoViewer()
    {
        foreach (ClientSession c in _clients.Keys)
        {
            if (!c.IsClosed && c.Authenticated && c.WantsVideo) return true;
        }
        return false;
    }

    private void BroadcastVideoFrame(byte[] packet, bool isKeyframe)
    {
        foreach (ClientSession c in _clients.Keys)
        {
            if (!c.IsClosed && c.Authenticated && c.WantsVideo)
            {
                c.EnqueueVideo(packet, isKeyframe);
            }
        }
    }

    public FirewallCheckResult CheckFirewall() => FirewallDiagnostics.CheckTcpPort(_port);

    private void EmitFirewallDiagnostic(ClientSession client)
    {
        if (client.Transport == "usb") return;
        FirewallCheckResult fw = FirewallDiagnostics.CheckTcpPort(_port);
        if (!fw.PortAllowed)
        {
            client.EnqueueText(JsonSerializer.Serialize(new { type = "diagnostic", code = "firewall_hint", msg = fw.Message }));
        }
    }

    public void BroadcastDiagnostic(string code, string msg)
    {
        string json = JsonSerializer.Serialize(new { type = "diagnostic", code, msg });
        foreach (ClientSession c in _clients.Keys)
        {
            if (!c.IsClosed && c.Authenticated) c.EnqueueText(json);
        }
    }

    private void BroadcastMonitors(string[] monitors)
    {
        string json = JsonSerializer.Serialize(new { type = "monitors", monitors });
        foreach (ClientSession c in _clients.Keys)
        {
            if (!c.IsClosed && c.Authenticated) c.EnqueueText(json);
        }
    }

    private static bool IsValidWebSocketKey(string? key)
    {
        if (string.IsNullOrEmpty(key)) return false;
        try { return Convert.FromBase64String(key).Length == 16; }
        catch { return false; }
    }

    private static async Task<string?> ReadHttpHeaderAsync(Stream stream, CancellationToken ct)
    {
        var buf = new List<byte>(1024);
        byte[] one = new byte[1];
        while (buf.Count < 16384)
        {
            int n = await stream.ReadAsync(one, ct);
            if (n <= 0) return null;
            buf.Add(one[0]);
            int c = buf.Count;
            if (c >= 4 && buf[c - 4] == '\r' && buf[c - 3] == '\n' && buf[c - 2] == '\r' && buf[c - 1] == '\n')
            {
                return Encoding.UTF8.GetString(buf.ToArray());
            }
        }
        return null;
    }

    private static async Task WriteHttpResponseAsync(Stream stream, string statusLine, string body, CancellationToken ct)
    {
        byte[] bodyBytes = Encoding.UTF8.GetBytes(body);
        byte[] headBytes = Encoding.UTF8.GetBytes(
            $"HTTP/1.1 {statusLine}\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: {bodyBytes.Length}\r\nConnection: close\r\n\r\n");
        byte[] combined = new byte[headBytes.Length + bodyBytes.Length];
        Buffer.BlockCopy(headBytes, 0, combined, 0, headBytes.Length);
        Buffer.BlockCopy(bodyBytes, 0, combined, headBytes.Length, bodyBytes.Length);
        await stream.WriteAsync(combined, ct);
        await stream.FlushAsync(ct);
    }

    private static int GetInt(JsonElement el, string name, int fallback)
    {
        if (!el.TryGetProperty(name, out JsonElement p)) return fallback;
        if (p.ValueKind == JsonValueKind.Number && p.TryGetInt32(out int v)) return v;
        if (p.ValueKind == JsonValueKind.String && int.TryParse(p.GetString(), out int s)) return s;
        return fallback;
    }

    private static double GetDouble(JsonElement el, string name, double fallback)
    {
        if (!el.TryGetProperty(name, out JsonElement p)) return fallback;
        if (p.ValueKind == JsonValueKind.Number && p.TryGetDouble(out double v)) return v;
        return fallback;
    }

    private static bool GetBool(JsonElement el, string name, bool fallback)
    {
        if (!el.TryGetProperty(name, out JsonElement p)) return fallback;
        if (p.ValueKind == JsonValueKind.True) return true;
        if (p.ValueKind == JsonValueKind.False) return false;
        if (p.ValueKind == JsonValueKind.Number && p.TryGetInt32(out int n)) return n != 0;
        return fallback;
    }

    private static string GetString(JsonElement el, string name, string fallback)
    {
        if (!el.TryGetProperty(name, out JsonElement p)) return fallback;
        return p.ValueKind == JsonValueKind.String ? (p.GetString() ?? fallback) : fallback;
    }
}

internal sealed class ClientSession : IDisposable
{
    private const int MaxVideoQueue = 6;

    private readonly struct VideoItem
    {
        public byte[] Data { get; init; }
        public bool IsKeyframe { get; init; }
    }

    private readonly WebSocket _ws;
    private readonly Action _onVideoDrop;
    private readonly Channel<byte[]> _controlChannel;
    private readonly object _videoQueueLock = new();
    private readonly LinkedList<VideoItem> _videoQueue = new();
    private readonly SemaphoreSlim _signal = new(0);
    private readonly CancellationTokenSource _cts = new();
    private readonly Task _writerTask;
    private int _closed;
    private int _closingWithReason;
    private string? _pendingCloseText;
    private WebSocketCloseStatus _pendingCloseStatus;

    public string Transport { get; }
    public string RemoteIp { get; }
    public volatile string Role = "";
    public volatile bool WantsVideo;
    public volatile bool Authenticated;
    public int FailedAuthAttempts;

    public readonly object InputLock = new();
    public readonly HashSet<ushort> HeldKeys = new();
    public readonly HashSet<string> HeldMouseButtons = new();
    public bool PenActive;

    public bool IsClosed => Volatile.Read(ref _closed) != 0;

    public ClientSession(WebSocket ws, string transport, string remoteIp, bool preAuthenticated, Action onVideoDrop)
    {
        _ws = ws;
        Transport = transport;
        RemoteIp = remoteIp;
        Authenticated = preAuthenticated;
        _onVideoDrop = onVideoDrop;
        _controlChannel = Channel.CreateBounded<byte[]>(new BoundedChannelOptions(64)
        {
            FullMode = BoundedChannelFullMode.DropOldest,
            SingleReader = true
        });
        _writerTask = Task.Run(WriterLoopAsync);
    }

    public void EnqueueText(string text)
    {
        if (IsClosed || Volatile.Read(ref _closingWithReason) != 0) return;
        if (_controlChannel.Writer.TryWrite(Encoding.UTF8.GetBytes(text)))
        {
            try { _signal.Release(); } catch { }
        }
    }

    public void EnqueueVideo(byte[] packet, bool isKeyframe)
    {
        if (IsClosed || Volatile.Read(ref _closingWithReason) != 0) return;
        bool dropped = false;
        lock (_videoQueueLock)
        {
            if (_videoQueue.Count >= MaxVideoQueue)
            {
                dropped = true;
                if (isKeyframe)
                {
                    // Fresh IDR replaces stale buffered frames immediately.
                    _videoQueue.Clear();
                    _videoQueue.AddLast(new VideoItem { Data = packet, IsKeyframe = true });
                }
                else
                {
                    // Never drop an earlier P-frame while keeping later dependent P-frames:
                    // purge all trailing non-keyframes after the last queued IDR, and drop
                    // this P-frame too while requesting a fresh IDR.
                    LinkedListNode<VideoItem>? lastIdr = _videoQueue.Last;
                    while (lastIdr != null && !lastIdr.Value.IsKeyframe)
                    {
                        LinkedListNode<VideoItem>? prev = lastIdr.Previous;
                        _videoQueue.Remove(lastIdr);
                        lastIdr = prev;
                    }
                }
            }
            else
            {
                _videoQueue.AddLast(new VideoItem { Data = packet, IsKeyframe = isKeyframe });
            }
        }

        if (dropped) _onVideoDrop();
        try { _signal.Release(); } catch { }
    }

    /// <summary>
    /// Routes final text + WebSocket close frame strictly through the single WriterLoopAsync
    /// so WebSocket.SendAsync / CloseAsync are never called concurrently.
    /// </summary>
    public async Task SendTextImmediateAndCloseAsync(string text, WebSocketCloseStatus status)
    {
        if (Interlocked.Exchange(ref _closingWithReason, 1) != 0) return;
        _pendingCloseText = text;
        _pendingCloseStatus = status;
        try { _signal.Release(); } catch { }
        try { await _writerTask.WaitAsync(TimeSpan.FromMilliseconds(1500)); } catch { }
        Interlocked.Exchange(ref _closed, 1);
    }

    private async Task WriterLoopAsync()
    {
        CancellationToken ct = _cts.Token;
        try
        {
            while (!ct.IsCancellationRequested && _ws.State == WebSocketState.Open)
            {
                await _signal.WaitAsync(ct);

                while (_controlChannel.Reader.TryRead(out byte[]? ctrl))
                {
                    using var sendCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                    sendCts.CancelAfter(3000);
                    await _ws.SendAsync(ctrl, WebSocketMessageType.Text, true, sendCts.Token);
                }

                if (Volatile.Read(ref _closingWithReason) != 0)
                {
                    using var closeCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                    closeCts.CancelAfter(1500);
                    if (!string.IsNullOrEmpty(_pendingCloseText) && _ws.State == WebSocketState.Open)
                    {
                        await _ws.SendAsync(Encoding.UTF8.GetBytes(_pendingCloseText), WebSocketMessageType.Text, true, closeCts.Token);
                    }
                    if (_ws.State == WebSocketState.Open)
                    {
                        await _ws.CloseAsync(_pendingCloseStatus, "Closed", closeCts.Token);
                    }
                    Interlocked.Exchange(ref _closed, 1);
                    break;
                }

                byte[]? videoBytes = null;
                lock (_videoQueueLock)
                {
                    if (_videoQueue.First != null)
                    {
                        videoBytes = _videoQueue.First.Value.Data;
                        _videoQueue.RemoveFirst();
                    }
                }

                if (videoBytes != null)
                {
                    using var sendCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                    sendCts.CancelAfter(3000);
                    await _ws.SendAsync(videoBytes, WebSocketMessageType.Binary, true, sendCts.Token);
                }
            }
        }
        catch
        {
            Interlocked.Exchange(ref _closed, 1);
            try { _ws.Abort(); } catch { }
        }
    }

    public void ReleaseHeldInputs()
    {
        ushort[] keys;
        string[] btns;
        bool pen;
        lock (InputLock)
        {
            keys = HeldKeys.ToArray();
            HeldKeys.Clear();
            btns = HeldMouseButtons.ToArray();
            HeldMouseButtons.Clear();
            pen = PenActive;
            PenActive = false;
        }
        foreach (ushort vk in keys) try { NativeInput.SendKey(vk, true); } catch { }
        foreach (string b in btns) try { NativeInput.ReleaseMouseButton(b); } catch { }
        if (pen) try { NativeInput.ReleasePen(); } catch { }
    }

    public void Dispose()
    {
        Interlocked.Exchange(ref _closed, 1);
        try { _cts.Cancel(); } catch { }
        try { _signal.Release(); } catch { }
        try { _writerTask.Wait(500); } catch { }
        _cts.Dispose();
        _signal.Dispose();
    }
}
