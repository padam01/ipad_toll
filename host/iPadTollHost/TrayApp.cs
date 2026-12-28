using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using QRCoder;

namespace iPadTollHost;

public sealed class TrayApplicationContext : ApplicationContext
{
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool DestroyIcon(IntPtr hIcon);

    private readonly HostServer _server;
    private readonly UsbmuxdBridge _usbBridge;
    private readonly NotifyIcon _trayIcon;
    private readonly Icon _ownedTrayIcon;
    private readonly ToolStripMenuItem _statusItem;
    private readonly ToolStripMenuItem _revokeItem;
    private readonly ToolStripMenuItem _autoStartItem;
    private readonly System.Windows.Forms.Timer _statusTimer;
    private QrPairingForm? _qrForm;

    public TrayApplicationContext(HostServer server, UsbmuxdBridge usbBridge)
    {
        _server = server;
        _usbBridge = usbBridge;

        _statusItem = new ToolStripMenuItem("Állapot: Várakozás kapcsolatra...") { Enabled = false };
        _revokeItem = new ToolStripMenuItem($"Mentett iPadek visszavonása ({_server.TrustedDeviceCount})", null, (_, _) => RevokeTrustedDevicesNow());
        _autoStartItem = new ToolStripMenuItem("Indítás a Windows-szal")
        {
            Checked = HostConfig.IsAutoStartEnabled(),
            CheckOnClick = true
        };
        _autoStartItem.Click += (_, _) =>
        {
            bool ok = HostConfig.SetAutoStartEnabled(_autoStartItem.Checked);
            if (!ok) _autoStartItem.Checked = HostConfig.IsAutoStartEnabled();
        };

        var menu = new ContextMenuStrip();
        menu.Items.Add("QR-kód és PIN megjelenítése", null, (_, _) => ShowQrWindow());
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add(_statusItem);
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("Tűzfal ellenőrzése", null, (_, _) => CheckFirewallNow());
        menu.Items.Add("Tűzfal szabály hozzáadása", null, (_, _) => AddFirewallRuleNow());
        menu.Items.Add("iPad virtuális kijelző bekapcsolása", null, (_, _) => ToggleVirtualDisplay(true));
        menu.Items.Add("iPad virtuális kijelző kikapcsolása", null, (_, _) => ToggleVirtualDisplay(false));
        menu.Items.Add(_revokeItem);
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add(_autoStartItem);
        menu.Items.Add("Újraindítás", null, (_, _) => RestartApp());
        menu.Items.Add("Kilépés", null, (_, _) => ExitApp());

        _ownedTrayIcon = CreateTrayIcon();
        _trayIcon = new NotifyIcon
        {
            Icon = _ownedTrayIcon,
            Text = $"iPad Toll v2.1.3 (Port {_server.Port})",
            ContextMenuStrip = menu,
            Visible = true
        };

        VirtualDisplay.AttachUiThread();
        FirewallCheckResult fw = _server.CheckFirewall();
        if (!fw.PortAllowed)
        {
            _trayIcon.ShowBalloonTip(6000, "iPad Toll — Tűzfal", fw.Message, ToolTipIcon.Warning);
            HostLog.Error("[Tűzfal] " + fw.Message);
        }
        _trayIcon.DoubleClick += (_, _) => ShowQrWindow();
        _trayIcon.MouseClick += (_, e) =>
        {
            if (e.Button == MouseButtons.Left) ShowQrWindow();
        };

        _statusTimer = new System.Windows.Forms.Timer { Interval = 1500 };
        _statusTimer.Tick += (_, _) => UpdateStatus();
        _statusTimer.Start();

        string primaryIp = HostConfig.GetLanIps().FirstOrDefault() ?? "127.0.0.1";
        string pinInfo = _server.NoPin ? "PIN kikapcsolva" : $"PIN: {_server.SessionPin}";
        _trayIcon.ShowBalloonTip(
            4000,
            "iPad Toll v2.1.3 elindult",
            $"IP: {primaryIp}:{_server.Port}  |  {pinInfo}\nKattints az ikonra a QR-kódhoz!",
            ToolTipIcon.Info);
    }

    private void UpdateStatus()
    {
        VideoPipeline v = _server.Video;
        string enc = v.ActiveEncoder == "none"
            ? "Tétlen"
            : $"{v.ActiveEncoder} ({v.ActiveCodec.ToUpperInvariant()}) {v.CurrentFps} FPS, {v.ActiveBitrateMbps:0.#} Mbps";
        string usb = _usbBridge.IsConnected ? "USB-C: Aktív" : _usbBridge.StatusText;
        _statusItem.Text = $"Enkóder: {enc} | Kliensek: {_server.ConnectedClientCount} | {usb}";
        _revokeItem.Text = $"Mentett iPadek visszavonása ({_server.TrustedDeviceCount})";
        _qrForm?.RefreshLiveStatus(enc, usb);
    }

    private void RevokeTrustedDevicesNow()
    {
        int removed = _server.RevokeTrustedDevices();
        _revokeItem.Text = $"Mentett iPadek visszavonása ({_server.TrustedDeviceCount})";
        MessageBox.Show(
            removed > 0
                ? $"{removed} mentett iPad hozzáférési token visszavonva. Új csatlakozáshoz PIN vagy QR szükséges."
                : "Jelenleg nincs mentett iPad eszköz.",
            "iPad Toll — Eszközök visszavonása",
            MessageBoxButtons.OK,
            MessageBoxIcon.Information);
    }

    private void CheckFirewallNow()
    {
        FirewallCheckResult fw = _server.CheckFirewall();
        MessageBox.Show(fw.Message, "iPad Toll — Tűzfal ellenőrzése", MessageBoxButtons.OK,
            fw.PortAllowed ? MessageBoxIcon.Information : MessageBoxIcon.Warning);
    }

    private void AddFirewallRuleNow()
    {
        if (FirewallDiagnostics.TryAddInboundAllowRule(_server.Port, out string msg))
        {
            MessageBox.Show(msg, "iPad Toll — Tűzfal", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
        else
        {
            MessageBox.Show(
                msg + "\n\nRendszergazdai PowerShell:\n" +
                $"New-NetFirewallRule -DisplayName \"iPad Toll Host (TCP {_server.Port})\" -Direction Inbound -Protocol TCP -LocalPort {_server.Port} -Profile Private -Action Allow",
                "iPad Toll — Tűzfal",
                MessageBoxButtons.OK,
                MessageBoxIcon.Warning);
        }
    }

    private void ToggleVirtualDisplay(bool enable)
    {
        if (enable)
        {
            string msg = VirtualDisplay.Enable(2360, 1640);
            _server.BroadcastDiagnostic("virtual_display", msg);
            MessageBox.Show(msg, "iPad Toll — Virtuális kijelző", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
        else
        {
            VirtualDisplay.Disable();
            _server.BroadcastDiagnostic("virtual_display", "Virtuális iPad kijelző kikapcsolva.");
        }
    }

    public void ShowQrWindow()
    {
        if (_qrForm == null || _qrForm.IsDisposed)
        {
            _qrForm = new QrPairingForm(_server, _usbBridge);
        }
        _qrForm.Show();
        _qrForm.WindowState = FormWindowState.Normal;
        _qrForm.BringToFront();
        _qrForm.Activate();
    }

    private void RestartApp()
    {
        ShutdownResources();
        Application.Restart();
        ExitThread();
    }

    private void ExitApp()
    {
        ShutdownResources();
        ExitThread();
    }

    private void ShutdownResources()
    {
        _statusTimer.Stop();
        _statusTimer.Dispose();
        if (_qrForm != null && !_qrForm.IsDisposed)
        {
            _qrForm.ForceClose();
            _qrForm.Dispose();
        }
        _trayIcon.Visible = false;
        _trayIcon.Dispose();
        _ownedTrayIcon.Dispose();
        Program.ShutdownAll();
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) ShutdownResources();
        base.Dispose(disposing);
    }

    private static Icon CreateTrayIcon()
    {
        using var bmp = new Bitmap(32, 32);
        using (Graphics g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.Clear(Color.Transparent);
            using var bgBrush = new SolidBrush(Color.FromArgb(28, 126, 214));
            g.FillEllipse(bgBrush, 1, 1, 30, 30);
            using var pen = new Pen(Color.White, 2.5f) { StartCap = LineCap.Round, EndCap = LineCap.Round };
            g.DrawLine(pen, 9, 23, 22, 10);
            g.DrawLine(pen, 18, 9, 23, 14);
            using var tipBrush = new SolidBrush(Color.FromArgb(255, 212, 59));
            g.FillEllipse(tipBrush, 7, 21, 5, 5);
        }
        IntPtr hIcon = bmp.GetHicon();
        try
        {
            using Icon temp = Icon.FromHandle(hIcon);
            return (Icon)temp.Clone();
        }
        finally
        {
            DestroyIcon(hIcon);
        }
    }
}

public sealed class QrPairingForm : Form
{
    private readonly HostServer _server;
    private readonly UsbmuxdBridge _usbBridge;
    private readonly ComboBox _ipCombo;
    private readonly PictureBox _qrBox;
    private readonly Label _pinLabel;
    private readonly Label _fpLabel;
    private readonly Label _statusLabel;
    private bool _allowClose;

    public QrPairingForm(HostServer server, UsbmuxdBridge usbBridge)
    {
        _server = server;
        _usbBridge = usbBridge;

        Text = "iPad Toll v2.1.3 — Párosítás (QR & PIN)";
        ClientSize = new Size(420, 560);
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        BackColor = Color.FromArgb(24, 26, 32);
        ForeColor = Color.White;
        Font = new Font("Segoe UI", 9.5f);

        var title = new Label
        {
            Text = "Olvasd be az iPad Toll alkalmazással",
            Font = new Font("Segoe UI", 12f, FontStyle.Bold),
            ForeColor = Color.White,
            AutoSize = false,
            TextAlign = ContentAlignment.MiddleCenter,
            Bounds = new Rectangle(16, 12, 388, 28)
        };

        _ipCombo = new ComboBox
        {
            DropDownStyle = ComboBoxStyle.DropDownList,
            Bounds = new Rectangle(16, 48, 260, 28),
            BackColor = Color.FromArgb(38, 42, 52),
            ForeColor = Color.White
        };
        foreach (string ip in HostConfig.GetLanIps()) _ipCombo.Items.Add(ip);
        if (_ipCombo.Items.Count > 0) _ipCombo.SelectedIndex = 0;
        _ipCombo.SelectedIndexChanged += (_, _) => RenderQr();

        var copyIpBtn = new Button
        {
            Text = "IP másolása",
            Bounds = new Rectangle(286, 47, 118, 29),
            FlatStyle = FlatStyle.Flat,
            BackColor = Color.FromArgb(46, 52, 66),
            ForeColor = Color.White
        };
        copyIpBtn.Click += (_, _) =>
        {
            string ip = SelectedIp;
            if (!string.IsNullOrEmpty(ip)) Clipboard.SetText($"{ip}:{_server.Port}");
        };

        _qrBox = new PictureBox
        {
            Bounds = new Rectangle(60, 88, 300, 300),
            SizeMode = PictureBoxSizeMode.Zoom,
            BackColor = Color.White
        };

        _pinLabel = new Label
        {
            Text = _server.NoPin ? "PIN: Kikapcsolva (--no-pin)" : $"PIN: {_server.SessionPin}",
            Font = new Font("Consolas", 18f, FontStyle.Bold),
            ForeColor = Color.FromArgb(116, 192, 252),
            AutoSize = false,
            TextAlign = ContentAlignment.MiddleCenter,
            Bounds = new Rectangle(16, 398, 260, 36)
        };

        var copyPinBtn = new Button
        {
            Text = "PIN másolása",
            Bounds = new Rectangle(286, 402, 118, 30),
            FlatStyle = FlatStyle.Flat,
            BackColor = Color.FromArgb(28, 126, 214),
            ForeColor = Color.White,
            Enabled = !_server.NoPin
        };
        copyPinBtn.Click += (_, _) =>
        {
            if (!_server.NoPin) Clipboard.SetText(_server.SessionPin);
        };

        string fpShort = _server.UseTls
            ? $"TLS 1.3 SHA-256: {_server.TlsFingerprint[..16]}...{_server.TlsFingerprint[^8..]}"
            : "TLS kikapcsolva (--no-tls, debug mód)";

        _fpLabel = new Label
        {
            Text = $"Port: {_server.Port}  |  {fpShort}",
            ForeColor = Color.FromArgb(173, 181, 189),
            AutoSize = false,
            TextAlign = ContentAlignment.MiddleCenter,
            Bounds = new Rectangle(16, 444, 388, 24)
        };

        _statusLabel = new Label
        {
            Text = $"USB-C: {_usbBridge.StatusText}\nEnkóder: Tétlen",
            ForeColor = Color.FromArgb(140, 233, 154),
            AutoSize = false,
            TextAlign = ContentAlignment.MiddleCenter,
            Bounds = new Rectangle(16, 474, 388, 44)
        };

        var closeBtn = new Button
        {
            Text = "Elrejtés a tálcára",
            Bounds = new Rectangle(130, 522, 160, 28),
            FlatStyle = FlatStyle.Flat,
            BackColor = Color.FromArgb(52, 58, 70),
            ForeColor = Color.White
        };
        closeBtn.Click += (_, _) => Hide();

        Controls.AddRange(new Control[] { title, _ipCombo, copyIpBtn, _qrBox, _pinLabel, copyPinBtn, _fpLabel, _statusLabel, closeBtn });

        FormClosing += (_, e) =>
        {
            if (!_allowClose && e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true;
                Hide();
            }
        };

        RenderQr();
    }

    public void ForceClose()
    {
        _allowClose = true;
        Close();
    }

    private string SelectedIp => _ipCombo.SelectedItem as string ?? "127.0.0.1";

    private void RenderQr()
    {
        try
        {
            string payload = HostConfig.BuildQrPayloadJson(
                SelectedIp,
                _server.Port,
                _server.SessionPin,
                _server.UseTls ? _server.TlsFingerprint : "",
                _server.UseTls);

            using var gen = new QRCodeGenerator();
            using QRCodeData qrData = gen.CreateQrCode(payload, QRCodeGenerator.ECCLevel.M);
            using var pngQr = new PngByteQRCode(qrData);
            byte[] pngBytes = pngQr.GetGraphic(10);

            using var ms = new MemoryStream(pngBytes);
            Image? prev = _qrBox.Image;
            _qrBox.Image = Image.FromStream(ms);
            prev?.Dispose();
        }
        catch { }
    }

    public void RefreshLiveStatus(string encoderInfo, string usbInfo)
    {
        if (IsDisposed) return;
        if (InvokeRequired)
        {
            BeginInvoke(() => RefreshLiveStatus(encoderInfo, usbInfo));
            return;
        }
        _statusLabel.Text = $"{usbInfo}\nEnkóder: {encoderInfo}";
    }
}
