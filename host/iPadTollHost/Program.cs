using System.Diagnostics;
using System.Runtime.InteropServices;
using QRCoder;

namespace iPadTollHost;

public static class HostLog
{
    public static bool ConsoleEnabled { get; set; }

    public static void Info(string msg)
    {
        if (ConsoleEnabled) Console.WriteLine(msg);
    }

    public static void Error(string msg)
    {
        if (ConsoleEnabled) Console.Error.WriteLine(msg);
    }
}

internal static class Program
{
    [DllImport("kernel32.dll")]
    private static extern bool AllocConsole();

    [DllImport("winmm.dll")]
    private static extern uint timeBeginPeriod(uint uPeriod);

    [DllImport("winmm.dll")]
    private static extern uint timeEndPeriod(uint uPeriod);

    private static HostServer? _server;
    private static UsbmuxdBridge? _usbBridge;
    private static EventWaitHandle? _quitSignalEvent;
    private static int _shutdownDone;
    private static bool _timerPeriodSet;

    [STAThread]
    private static void Main(string[] args)
    {
        int port = 8080;
        bool noPin = false;
        bool noTls = false;
        bool useConsole = false;
        string? customPin = null;

        for (int i = 0; i < args.Length; i++)
        {
            string a = args[i] ?? "";
            if (a.Equals("--no-pin", StringComparison.OrdinalIgnoreCase)) noPin = true;
            else if (a.Equals("--no-tls", StringComparison.OrdinalIgnoreCase)) noTls = true;
            else if (a.Equals("--console", StringComparison.OrdinalIgnoreCase)) useConsole = true;
            else if (a.StartsWith("--pin=", StringComparison.OrdinalIgnoreCase))
            {
                string p = a[6..].Trim();
                if (!string.IsNullOrEmpty(p)) customPin = p;
            }
            else if (a.StartsWith("--port=", StringComparison.OrdinalIgnoreCase))
            {
                if (int.TryParse(a[7..].Trim(), out int parsed) && parsed is >= 1 and <= 65535)
                    port = parsed;
            }
            else if (i == 0 && !a.StartsWith('-'))
            {
                if (int.TryParse(a.Trim(), out int parsed) && parsed is >= 1 and <= 65535)
                    port = parsed;
            }
        }

        if (useConsole)
        {
            AllocConsole();
            try { Console.OutputEncoding = System.Text.Encoding.UTF8; } catch { }
            HostLog.ConsoleEnabled = true;
        }

        UseExecutableDirectory();
        ReplacePreviousHostInstances();
        RegisterPerProcessQuitSignal();

        AppDomain.CurrentDomain.ProcessExit += (_, _) => ShutdownAll();

        // Keep Sleep() near 1 ms so a 60 FPS stream is not quantized to ~45 FPS.
        if (timeBeginPeriod(1) == 0) _timerPeriodSet = true;

        NativeInput.Init();
        var config = new HostConfig();
        _server = new HostServer(config, port, useTls: !noTls, noPin: noPin, customPin: customPin);

        if (!_server.TryStart(out string? err))
        {
            FirewallCheckResult fwFail = FirewallDiagnostics.CheckTcpPort(port);
            string failText = $"{err}\n\n{fwFail.Message}";
            if (useConsole)
            {
                Console.Error.WriteLine($"[HIBA] {failText}");
                Console.ReadLine();
            }
            else
            {
                MessageBox.Show(
                    failText,
                    "iPad Toll v2.1.4 — Indítási hiba",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error);
            }
            ShutdownAll();
            return;
        }

        BonjourAdvertiser.Start(port);
        _usbBridge = new UsbmuxdBridge((ws, devId, ct) => _server.AttachUsbClientAsync(ws, devId, ct));
        _usbBridge.Start();

        if (useConsole)
        {
            PrintConsoleBanner(_server);
        }

        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        using var tray = new TrayApplicationContext(_server, _usbBridge);
        Application.Run(tray);

        ShutdownAll();
    }

    private static string QuitEventNameForPid(int pid) => $@"Local\iPadTollHost_Quit_{pid}";

    private static void RegisterPerProcessQuitSignal()
    {
        try
        {
            _quitSignalEvent = new EventWaitHandle(false, EventResetMode.ManualReset, QuitEventNameForPid(Environment.ProcessId));
            ThreadPool.RegisterWaitForSingleObject(_quitSignalEvent, (_, _) =>
            {
                try
                {
                    ShutdownAll();
                    Application.Exit();
                }
                catch { }
            }, null, -1, executeOnlyOnce: true);
        }
        catch { }
    }

    private static void UseExecutableDirectory()
    {
        try
        {
            string? dir = Path.GetDirectoryName(Environment.ProcessPath);
            if (!string.IsNullOrEmpty(dir))
                Directory.SetCurrentDirectory(dir);
        }
        catch (Exception ex)
        {
            HostLog.Error($"[Host] A munkakonyvtar nem allithato a program mappajara: {ex.Message}");
        }
    }

    /// <summary>
    /// A second launch replaces the already running host gracefully first (via per-PID quit event / CloseMainWindow),
    /// falling back to Kill() only if the previous instance does not exit within 2.5 seconds.
    /// </summary>
    private static void ReplacePreviousHostInstances()
    {
        int self = Environment.ProcessId;
        Process[] allProcs;
        try { allProcs = Process.GetProcesses(); }
        catch { return; }

        foreach (Process process in allProcs)
        {
            using (process)
            {
                if (process.Id == self) continue;
                string procName;
                try { procName = process.ProcessName; }
                catch { continue; }

                bool isHost = procName.StartsWith("iPadTollPortable", StringComparison.OrdinalIgnoreCase)
                           || procName.StartsWith("iPadTollHost", StringComparison.OrdinalIgnoreCase);
                if (!isHost) continue;

                try
                {
                    HostLog.Info($"[Host] Korabbi peldany leallitasa: {procName} ({process.Id})");
                    bool signaled = false;
                    try
                    {
                        using EventWaitHandle ev = EventWaitHandle.OpenExisting(QuitEventNameForPid(process.Id));
                        ev.Set();
                        signaled = true;
                    }
                    catch { }

                    if (!signaled)
                    {
                        try { process.CloseMainWindow(); } catch { }
                    }

                    if (!process.WaitForExit(2500))
                    {
                        HostLog.Error($"[Host] A korabbi peldany nem allt le idoben ({process.Id}), kenyszeritett leallitas.");
                        process.Kill();
                        process.WaitForExit(1500);
                    }
                }
                catch (Exception ex)
                {
                    HostLog.Error($"[Host] A korabbi peldany nem allithato le ({process.Id}): {ex.Message}");
                }
            }
        }
    }

    private static void PrintConsoleBanner(HostServer server)
    {
        string primaryIp = HostConfig.GetLanIps().FirstOrDefault() ?? "127.0.0.1";
        Console.WriteLine("==================================================");
        Console.WriteLine(" iPad Toll v2.1.4 Portable Host (.NET 8 DXGI + MF)");
        Console.WriteLine("==================================================");
        Console.WriteLine($" Port: {server.Port} ({(server.UseTls ? "TLS 1.3 wss://" : "plain ws://")})");
        Console.WriteLine(server.NoPin ? " PIN: KIKAPCSOLVA (--no-pin)" : $" Parositasi PIN: {server.SessionPin}");
        if (server.UseTls) Console.WriteLine($" TLS SHA-256: {server.TlsFingerprint}");
        foreach (string ip in HostConfig.GetLanIps())
        {
            Console.WriteLine($" LAN IP: {ip}");
        }
        Console.WriteLine("==================================================");
        Console.WriteLine(" Tűzfal: " + server.CheckFirewall().Message);

        try
        {
            string payload = HostConfig.BuildQrPayloadJson(
                primaryIp,
                server.Port,
                server.SessionPin,
                server.UseTls ? server.TlsFingerprint : "",
                server.UseTls);
            using var gen = new QRCodeGenerator();
            using QRCodeData data = gen.CreateQrCode(payload, QRCodeGenerator.ECCLevel.L);
            Console.WriteLine(RenderCompactConsoleQr(data));
        }
        catch { }
    }

    private static string RenderCompactConsoleQr(QRCodeData data)
    {
        var matrix = data.ModuleMatrix;
        int size = matrix.Count;
        var sb = new System.Text.StringBuilder((size + 2) * ((size + 1) / 2));
        for (int y = 0; y < size; y += 2)
        {
            for (int x = 0; x < size; x++)
            {
                bool top = matrix[y][x];
                bool bottom = y + 1 < size && matrix[y + 1][x];
                sb.Append((top, bottom) switch
                {
                    (true, true) => '█',
                    (true, false) => '▀',
                    (false, true) => '▄',
                    _ => ' '
                });
            }
            sb.AppendLine();
        }
        return sb.ToString();
    }

    public static void ShutdownAll()
    {
        if (Interlocked.Exchange(ref _shutdownDone, 1) != 0) return;
        try { BonjourAdvertiser.Stop(); } catch { }
        try { _usbBridge?.Dispose(); } catch { }
        try { _server?.Dispose(); } catch { }
        try { VirtualDisplay.Disable(); } catch { }
        try { NativeInput.Shutdown(); } catch { }
        if (_timerPeriodSet)
        {
            _timerPeriodSet = false;
            try { timeEndPeriod(1); } catch { }
        }
        try { _quitSignalEvent?.Dispose(); } catch { }
        _quitSignalEvent = null;
    }
}
