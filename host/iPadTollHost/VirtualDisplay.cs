using System.Runtime.InteropServices;

namespace iPadTollHost;

/// <summary>
/// iPad-native virtual display:
/// 1) If Windows already exposes a second/virtual monitor, resize it to the iPad pixel size.
/// 2) Otherwise open a borderless iPad-resolution canvas window and expose it as a synthetic monitor.
/// </summary>
public static class VirtualDisplay
{
    public const string SyntheticDeviceName = "IPAD_VIRTUAL";

    private const int ENUM_CURRENT_SETTINGS = -1;
    private const int DISP_CHANGE_SUCCESSFUL = 0;
    private const int DM_PELSWIDTH = 0x80000;
    private const int DM_PELSHEIGHT = 0x100000;
    private const int DM_DISPLAYFREQUENCY = 0x400000;
    private const int CDS_UPDATEREGISTRY = 0x01;
    private const int CDS_NORESET = 0x10000000;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct DEVMODE
    {
        private const int CCHDEVICENAME = 32;
        private const int CCHFORMNAME = 32;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = CCHDEVICENAME)]
        public string dmDeviceName;
        public short dmSpecVersion;
        public short dmDriverVersion;
        public short dmSize;
        public short dmDriverExtra;
        public int dmFields;
        public int dmPositionX;
        public int dmPositionY;
        public int dmDisplayOrientation;
        public int dmDisplayFixedOutput;
        public short dmColor;
        public short dmDuplex;
        public short dmYResolution;
        public short dmTTOption;
        public short dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = CCHFORMNAME)]
        public string dmFormName;
        public short dmLogPixels;
        public int dmBitsPerPel;
        public int dmPelsWidth;
        public int dmPelsHeight;
        public int dmDisplayFlags;
        public int dmDisplayFrequency;
        public int dmICMMethod;
        public int dmICMIntent;
        public int dmMediaType;
        public int dmDitherType;
        public int dmReserved1;
        public int dmReserved2;
        public int dmPanningWidth;
        public int dmPanningHeight;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern bool EnumDisplaySettings(string? deviceName, int modeNum, ref DEVMODE devMode);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int ChangeDisplaySettingsEx(string lpszDeviceName, ref DEVMODE lpDevMode, IntPtr hwnd, int dwflags, IntPtr lParam);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int ChangeDisplaySettingsEx(string? lpszDeviceName, IntPtr lpDevMode, IntPtr hwnd, int dwflags, IntPtr lParam);

    private static readonly object _lock = new();
    private static VirtualCanvasForm? _form;
    private static Form? _marshalForm;
    private static bool _active;
    private static string _status = "Virtuális iPad kijelző kikapcsolva";
    private static string? _savedDeviceName;
    private static DEVMODE _savedMode;
    private static bool _hasSavedMode;
    private static bool _closingInternally;

    public static event Action? StateChanged;

    public static void AttachUiThread()
    {
        if (_marshalForm != null && !_marshalForm.IsDisposed) return;
        _marshalForm = new Form
        {
            ShowInTaskbar = false,
            FormBorderStyle = FormBorderStyle.None,
            Opacity = 0,
            Size = new Size(1, 1),
            StartPosition = FormStartPosition.Manual,
            Location = new Point(-32000, -32000)
        };
        _marshalForm.Show();
        _marshalForm.Hide();
    }

    public static bool IsActive
    {
        get { lock (_lock) return _active; }
    }

    public static string StatusText
    {
        get { lock (_lock) return _status; }
    }

    public static MonitorInfo? CurrentMonitor
    {
        get
        {
            lock (_lock)
            {
                if (!_active) return null;
                if (_form != null && !_form.IsDisposed)
                {
                    Rectangle b = _form.CaptureBounds;
                    return new MonitorInfo(-1, -1, -1, b.Left, b.Top, b.Right, b.Bottom, SyntheticDeviceName);
                }
                return null;
            }
        }
    }

    public static IntPtr CanvasHandle
    {
        get
        {
            lock (_lock)
            {
                if (_form == null || _form.IsDisposed) return IntPtr.Zero;
                return _form.Handle;
            }
        }
    }

    public static string Enable(int pixelWidth, int pixelHeight)
    {
        pixelWidth = Math.Clamp(pixelWidth, 800, 4096);
        pixelHeight = Math.Clamp(pixelHeight, 600, 4096);
        if ((pixelWidth & 1) != 0) pixelWidth--;
        if ((pixelHeight & 1) != 0) pixelHeight--;

        if (TryActivateRealSecondaryDisplay(pixelWidth, pixelHeight, out string realMsg))
        {
            CloseCanvas();
            lock (_lock)
            {
                _active = true;
                _status = realMsg;
            }
            NativeInput.RefreshMonitors();
            StateChanged?.Invoke();
            return realMsg;
        }

        ShowCanvas(pixelWidth, pixelHeight);
        string canvasMsg =
            $"Beépített iPad virtuális kijelző aktív: {pixelWidth}×{pixelHeight}. " +
            "Húzd a Blender / rajzprogram ablakát a vászon fölé, vagy használd a kétmonitoros módot, ha Windows második kijelzőt lát.";
        lock (_lock)
        {
            _active = true;
            _status = canvasMsg;
        }
        NativeInput.RefreshMonitors();
        StateChanged?.Invoke();
        return canvasMsg;
    }

    public static void Disable()
    {
        CloseCanvas();
        RestoreSecondaryDisplayMode();
        bool wasActive;
        lock (_lock)
        {
            wasActive = _active;
            _active = false;
            _status = "Virtuális iPad kijelző kikapcsolva";
        }
        NativeInput.RefreshMonitors();
        if (wasActive) StateChanged?.Invoke();
    }

    internal static void OnCanvasClosedByUser()
    {
        if (_closingInternally) return;
        lock (_lock)
        {
            _form = null;
            _active = false;
            _status = "Virtuális iPad kijelző kikapcsolva";
        }
        NativeInput.RefreshMonitors();
        StateChanged?.Invoke();
    }

    public static bool IsSynthetic(MonitorInfo mon) =>
        mon.DeviceName.Equals(SyntheticDeviceName, StringComparison.OrdinalIgnoreCase) || mon.Index < 0;

    private static bool TryActivateRealSecondaryDisplay(int width, int height, out string message)
    {
        message = "";
        try
        {
            NativeInput.RefreshMonitors();
            var screens = Screen.AllScreens;
            if (screens.Length < 2) return false;

            Screen target = screens.FirstOrDefault(s => !s.Primary) ?? screens[^1];
            if (!TrySetResolution(target.DeviceName, width, height))
            {
                message = $"Második Windows kijelző kiválasztva ({target.DeviceName}, {target.Bounds.Width}×{target.Bounds.Height}).";
            }
            else
            {
                message = $"Második Windows kijelző iPad felbontásra állítva: {width}×{height} ({target.DeviceName}).";
            }
            return true;
        }
        catch
        {
            return false;
        }
    }

    private static bool TrySetResolution(string deviceName, int width, int height)
    {
        var current = new DEVMODE { dmSize = (short)Marshal.SizeOf<DEVMODE>() };
        if (!EnumDisplaySettings(deviceName, ENUM_CURRENT_SETTINGS, ref current))
            return false;

        if (!_hasSavedMode || !string.Equals(_savedDeviceName, deviceName, StringComparison.OrdinalIgnoreCase))
        {
            _savedDeviceName = deviceName;
            _savedMode = current;
            _hasSavedMode = true;
        }

        DEVMODE next = current;
        next.dmPelsWidth = width;
        next.dmPelsHeight = height;
        next.dmDisplayFrequency = current.dmDisplayFrequency > 0 ? current.dmDisplayFrequency : 60;
        next.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY;

        int result = ChangeDisplaySettingsEx(deviceName, ref next, IntPtr.Zero, CDS_UPDATEREGISTRY | CDS_NORESET, IntPtr.Zero);
        if (result == DISP_CHANGE_SUCCESSFUL)
        {
            result = ChangeDisplaySettingsEx(null, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero);
        }
        else
        {
            result = ChangeDisplaySettingsEx(deviceName, ref next, IntPtr.Zero, 0, IntPtr.Zero);
        }
        return result == DISP_CHANGE_SUCCESSFUL;
    }

    private static void RestoreSecondaryDisplayMode()
    {
        if (!_hasSavedMode || string.IsNullOrEmpty(_savedDeviceName)) return;
        try
        {
            DEVMODE orig = _savedMode;
            orig.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY;
            int res = ChangeDisplaySettingsEx(_savedDeviceName, ref orig, IntPtr.Zero, CDS_UPDATEREGISTRY | CDS_NORESET, IntPtr.Zero);
            if (res == DISP_CHANGE_SUCCESSFUL)
            {
                ChangeDisplaySettingsEx(null, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero);
            }
            else
            {
                ChangeDisplaySettingsEx(_savedDeviceName, ref orig, IntPtr.Zero, 0, IntPtr.Zero);
            }
        }
        catch { }
        finally
        {
            _hasSavedMode = false;
            _savedDeviceName = null;
        }
    }

    private static void ShowCanvas(int width, int height)
    {
        void Show()
        {
            if (_form == null || _form.IsDisposed)
            {
                _form = new VirtualCanvasForm();
            }
            _form.ApplyPixelSize(width, height);
            _form.Show();
            _form.BringToFront();
            _form.RefreshCaptureBounds();
        }

        InvokeOnUi(Show);
    }

    private static void CloseCanvas()
    {
        void Close()
        {
            if (_form != null && !_form.IsDisposed)
            {
                _closingInternally = true;
                try
                {
                    _form.Close();
                    _form.Dispose();
                }
                finally
                {
                    _closingInternally = false;
                }
            }
            _form = null;
        }

        try { InvokeOnUi(Close); }
        catch { _form = null; }
    }

    private static void InvokeOnUi(Action action)
    {
        Control? target = null;
        if (_marshalForm != null && !_marshalForm.IsDisposed) target = _marshalForm;
        else if (_form != null && !_form.IsDisposed) target = _form;
        else if (Application.OpenForms.Count > 0) target = Application.OpenForms[0];

        if (target != null && target.IsHandleCreated && target.InvokeRequired)
        {
            target.Invoke(action);
            return;
        }

        action();
    }
}

internal sealed class VirtualCanvasForm : Form
{
    private Rectangle _captureBounds;

    public Rectangle CaptureBounds
    {
        get
        {
            if (_captureBounds.Width > 1 && _captureBounds.Height > 1) return _captureBounds;
            try { return RectangleToScreen(ClientRectangle); }
            catch { return _captureBounds; }
        }
    }

    public VirtualCanvasForm()
    {
        Text = "iPad Toll virtuális kijelző";
        FormBorderStyle = FormBorderStyle.Sizable;
        StartPosition = FormStartPosition.Manual;
        BackColor = Color.FromArgb(18, 20, 26);
        ForeColor = Color.White;
        DoubleBuffered = true;
        TopMost = false;
        ShowInTaskbar = true;
        Font = new Font("Segoe UI", 11f);

        var hint = new Label
        {
            Dock = DockStyle.Fill,
            TextAlign = ContentAlignment.MiddleCenter,
            Text = "iPad virtuális kijelző\n\nHúzd ide a Blender vagy a rajzprogram ablakát,\nvagy tedd teljes képernyőre ezen a vásznon.\nA host ezt a felületet küldi az iPadre natív felbontásban."
        };
        Controls.Add(hint);

        FormClosed += (_, _) => VirtualDisplay.OnCanvasClosedByUser();
    }

    public void ApplyPixelSize(int width, int height)
    {
        Rectangle work = Screen.PrimaryScreen?.WorkingArea ?? new Rectangle(0, 0, 1280, 800);
        int winW = Math.Min(width, Math.Max(640, work.Width - 40));
        int winH = Math.Min(height, Math.Max(480, work.Height - 40));
        double aspect = width / (double)height;
        if (winW / (double)winH > aspect)
            winW = Math.Max(640, (int)Math.Round(winH * aspect));
        else
            winH = Math.Max(480, (int)Math.Round(winW / aspect));

        ClientSize = new Size(winW, winH);
        Location = new Point(
            work.Left + Math.Max(0, (work.Width - Width) / 2),
            work.Top + Math.Max(0, (work.Height - Height) / 2));
        RefreshCaptureBounds();
    }

    public void RefreshCaptureBounds()
    {
        try { _captureBounds = RectangleToScreen(ClientRectangle); }
        catch { }
    }

    protected override void OnMove(EventArgs e)
    {
        base.OnMove(e);
        RefreshCaptureBounds();
    }

    protected override void OnResize(EventArgs e)
    {
        base.OnResize(e);
        RefreshCaptureBounds();
    }

    protected override void OnShown(EventArgs e)
    {
        base.OnShown(e);
        RefreshCaptureBounds();
    }
}
