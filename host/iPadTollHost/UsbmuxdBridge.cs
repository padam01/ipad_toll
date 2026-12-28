using System.Buffers.Binary;
using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace iPadTollHost;

/// <summary>
/// Connects to Apple Mobile Device Service usbmuxd (127.0.0.1:27015) using the plist protocol,
/// detects USB-C connected iPads, connects to port 8081 on the iPad, performs a WebSocket client
/// handshake, and attaches the WebSocket into HostServer with transport="usb".
/// </summary>
public sealed class UsbmuxdBridge : IDisposable
{
    private const string UsbmuxHost = "127.0.0.1";
    private const int UsbmuxPort = 27015;
    private const ushort IpadUsbWsPort = 8081;

    private readonly Func<WebSocket, int, CancellationToken, Task> _onUsbWebSocket;
    private readonly ConcurrentDictionary<int, CancellationTokenSource> _activeDevices = new();
    private CancellationTokenSource? _cts;
    private Task? _listenTask;
    private int _tagSeq;
    private int _connectedWsCount;

    public volatile string StatusText = "USB-C várakozás...";
    public bool IsConnected => Volatile.Read(ref _connectedWsCount) > 0;

    public UsbmuxdBridge(Func<WebSocket, int, CancellationToken, Task> onUsbWebSocket)
    {
        _onUsbWebSocket = onUsbWebSocket;
    }

    public void Start()
    {
        if (_cts != null) return;
        _cts = new CancellationTokenSource();
        _listenTask = Task.Run(() => ListenLoopAsync(_cts.Token));
    }

    public void Dispose()
    {
        try { _cts?.Cancel(); } catch { }
        ClearDeviceConnectors();
        try { _listenTask?.Wait(1000); } catch { }
        _cts?.Dispose();
        _cts = null;
    }

    private void ClearDeviceConnectors()
    {
        foreach (var kv in _activeDevices)
        {
            if (_activeDevices.TryRemove(kv.Key, out CancellationTokenSource? cts))
            {
                try { cts.Cancel(); cts.Dispose(); } catch { }
            }
        }
    }

    private async Task ListenLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                ClearDeviceConnectors();

                using var tcp = new TcpClient { NoDelay = true };
                await tcp.ConnectAsync(UsbmuxHost, UsbmuxPort, ct);
                using NetworkStream stream = tcp.GetStream();

                string listenPlist =
                    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>" +
                    "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">" +
                    "<plist version=\"1.0\"><dict>" +
                    "<key>MessageType</key><string>Listen</string>" +
                    "<key>ClientVersionString</key><string>iPadTollHost-2.1.3</string>" +
                    "<key>ProgName</key><string>iPadTollHost</string>" +
                    "</dict></plist>";

                await SendPlistPacketAsync(stream, listenPlist, ct);
                StatusText = "USB-C készenlét (usbmuxd aktív)";

                while (!ct.IsCancellationRequested)
                {
                    string? reply = await ReadPlistPacketAsync(stream, ct);
                    if (reply == null) break;

                    if (reply.Contains("<string>Attached</string>", StringComparison.Ordinal))
                    {
                        Match mId = Regex.Match(reply, @"<key>DeviceID</key>\s*<integer>(\d+)</integer>");
                        bool isUsb = reply.Contains("<string>USB</string>", StringComparison.OrdinalIgnoreCase) ||
                                     !reply.Contains("<key>ConnectionType</key>", StringComparison.Ordinal);
                        if (isUsb && mId.Success && int.TryParse(mId.Groups[1].Value, out int deviceId))
                        {
                            StartDeviceConnector(deviceId, ct);
                        }
                    }
                    else if (reply.Contains("<string>Detached</string>", StringComparison.Ordinal))
                    {
                        Match mId = Regex.Match(reply, @"<key>DeviceID</key>\s*<integer>(\d+)</integer>");
                        if (mId.Success && int.TryParse(mId.Groups[1].Value, out int deviceId))
                        {
                            if (_activeDevices.TryRemove(deviceId, out CancellationTokenSource? devCts))
                            {
                                try { devCts.Cancel(); devCts.Dispose(); } catch { }
                            }
                            if (!IsConnected) StatusText = "USB-C készenlét (usbmuxd aktív)";
                        }
                    }
                }
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch (SocketException)
            {
                ClearDeviceConnectors();
                StatusText = "Apple Mobile Device Service nem elérhető";
                try { await Task.Delay(5000, ct); } catch (OperationCanceledException) { break; }
            }
            catch
            {
                ClearDeviceConnectors();
                StatusText = "USB-C újracsatlakozás...";
                try { await Task.Delay(3000, ct); } catch (OperationCanceledException) { break; }
            }
        }
    }

    private void StartDeviceConnector(int deviceId, CancellationToken parentCt)
    {
        if (_activeDevices.ContainsKey(deviceId)) return;
        var devCts = CancellationTokenSource.CreateLinkedTokenSource(parentCt);
        if (!_activeDevices.TryAdd(deviceId, devCts))
        {
            devCts.Dispose();
            return;
        }

        _ = Task.Run(async () =>
        {
            try
            {
                while (!devCts.Token.IsCancellationRequested)
                {
                    bool connected = await TryConnectDevicePortAsync(deviceId, devCts.Token);
                    await Task.Delay(connected ? 1000 : 2000, devCts.Token);
                }
            }
            catch (OperationCanceledException) { }
            finally
            {
                _activeDevices.TryRemove(deviceId, out _);
                devCts.Dispose();
            }
        }, devCts.Token);
    }

    private async Task<bool> TryConnectDevicePortAsync(int deviceId, CancellationToken ct)
    {
        TcpClient? tcp = null;
        bool counted = false;
        try
        {
            tcp = new TcpClient { NoDelay = true };
            await tcp.ConnectAsync(UsbmuxHost, UsbmuxPort, ct);
            NetworkStream stream = tcp.GetStream();

            ushort portNetOrder = unchecked((ushort)IPAddress.HostToNetworkOrder((short)IpadUsbWsPort));
            string connectPlist =
                "<?xml version=\"1.0\" encoding=\"UTF-8\"?>" +
                "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">" +
                "<plist version=\"1.0\"><dict>" +
                "<key>MessageType</key><string>Connect</string>" +
                "<key>ClientVersionString</key><string>iPadTollHost-2.1.3</string>" +
                "<key>ProgName</key><string>iPadTollHost</string>" +
                $"<key>DeviceID</key><integer>{deviceId}</integer>" +
                $"<key>PortNumber</key><integer>{portNetOrder}</integer>" +
                "</dict></plist>";

            await SendPlistPacketAsync(stream, connectPlist, ct);
            string? reply = await ReadPlistPacketAsync(stream, ct);
            if (reply == null || !Regex.IsMatch(reply, @"<key>Number</key>\s*<integer>0</integer>"))
            {
                tcp.Dispose();
                return false;
            }

            // Perform WebSocket client upgrade over the usbmuxd tunnel to iPad:8081
            string wsKey = Convert.ToBase64String(RandomNumberGenerator.GetBytes(16));
            string expectedAccept = Convert.ToBase64String(
                SHA1.HashData(Encoding.ASCII.GetBytes(wsKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")));

            string req =
                $"GET / HTTP/1.1\r\n" +
                $"Host: localhost:{IpadUsbWsPort}\r\n" +
                $"Upgrade: websocket\r\n" +
                $"Connection: Upgrade\r\n" +
                $"Sec-WebSocket-Key: {wsKey}\r\n" +
                $"Sec-WebSocket-Version: 13\r\n\r\n";

            byte[] reqBytes = Encoding.ASCII.GetBytes(req);
            await stream.WriteAsync(reqBytes, ct);
            await stream.FlushAsync(ct);

            string? respHeader = await ReadHttpHeaderAsync(stream, ct);
            if (respHeader == null || !IsValidUpgradeResponse(respHeader, expectedAccept))
            {
                tcp.Dispose();
                return false;
            }

            Interlocked.Increment(ref _connectedWsCount);
            counted = true;
            StatusText = $"USB-C csatlakozva (iPad #{deviceId})";
            HostLog.Info($"[USB-C] Csatlakozva usbmuxd-n keresztül (DeviceID={deviceId}, port={IpadUsbWsPort})");

            using WebSocket ws = WebSocket.CreateFromStream(
                stream,
                isServer: false,
                subProtocol: null,
                keepAliveInterval: TimeSpan.FromSeconds(15));

            await _onUsbWebSocket(ws, deviceId, ct);
            return true;
        }
        catch (OperationCanceledException)
        {
            return false;
        }
        catch
        {
            return false;
        }
        finally
        {
            if (counted) Interlocked.Decrement(ref _connectedWsCount);
            tcp?.Dispose();
            if (!IsConnected) StatusText = "USB-C készenlét (usbmuxd aktív)";
        }
    }

    private static bool IsValidUpgradeResponse(string respHeader, string expectedAccept)
    {
        string[] lines = respHeader.Split("\r\n", StringSplitOptions.None);
        if (lines.Length == 0 || !lines[0].StartsWith("HTTP/1.1 101", StringComparison.OrdinalIgnoreCase))
            return false;

        string? accept = null;
        for (int i = 1; i < lines.Length; i++)
        {
            int colon = lines[i].IndexOf(':');
            if (colon <= 0) continue;
            string name = lines[i][..colon].Trim();
            if (name.Equals("Sec-WebSocket-Accept", StringComparison.OrdinalIgnoreCase))
            {
                accept = lines[i][(colon + 1)..].Trim();
                break;
            }
        }
        return string.Equals(accept, expectedAccept, StringComparison.Ordinal);
    }

    private async Task SendPlistPacketAsync(Stream stream, string plistXml, CancellationToken ct)
    {
        byte[] body = Encoding.UTF8.GetBytes(plistXml);
        byte[] packet = new byte[16 + body.Length];
        BinaryPrimitives.WriteUInt32LittleEndian(packet.AsSpan(0, 4), (uint)packet.Length);
        BinaryPrimitives.WriteUInt32LittleEndian(packet.AsSpan(4, 4), 1); // Version 1 (plist)
        BinaryPrimitives.WriteUInt32LittleEndian(packet.AsSpan(8, 4), 8); // MessageType 8 (Plist)
        BinaryPrimitives.WriteUInt32LittleEndian(packet.AsSpan(12, 4), (uint)Interlocked.Increment(ref _tagSeq));
        Buffer.BlockCopy(body, 0, packet, 16, body.Length);
        await stream.WriteAsync(packet, ct);
        await stream.FlushAsync(ct);
    }

    private static async Task<string?> ReadPlistPacketAsync(Stream stream, CancellationToken ct)
    {
        byte[] hdr = new byte[16];
        if (!await ReadExactAsync(stream, hdr, ct)) return null;
        uint totalLen = BinaryPrimitives.ReadUInt32LittleEndian(hdr.AsSpan(0, 4));
        if (totalLen < 16 || totalLen > 1024 * 1024) return null;
        int bodyLen = (int)(totalLen - 16);
        byte[] body = new byte[bodyLen];
        if (bodyLen > 0 && !await ReadExactAsync(stream, body, ct)) return null;
        return Encoding.UTF8.GetString(body);
    }

    private static async Task<bool> ReadExactAsync(Stream stream, byte[] buffer, CancellationToken ct)
    {
        int read = 0;
        while (read < buffer.Length)
        {
            int n = await stream.ReadAsync(buffer.AsMemory(read, buffer.Length - read), ct);
            if (n <= 0) return false;
            read += n;
        }
        return true;
    }

    private static async Task<string?> ReadHttpHeaderAsync(Stream stream, CancellationToken ct)
    {
        var buf = new List<byte>(512);
        byte[] one = new byte[1];
        while (buf.Count < 8192)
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
}
