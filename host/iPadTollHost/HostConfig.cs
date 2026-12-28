using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Win32;

namespace iPadTollHost;

public sealed class TrustedDevice
{
    public string DeviceId { get; set; } = "";
    public string DeviceName { get; set; } = "iPad";
    public string Token { get; set; } = "";
    public DateTime CreatedUtc { get; set; } = DateTime.UtcNow;
}

public sealed class PersistedConfig
{
    public string? TlsCertBase64 { get; set; }
    public string? TlsCertFingerprintSha256 { get; set; }
    public Dictionary<string, TrustedDevice> TrustedDevices { get; set; } = new(StringComparer.OrdinalIgnoreCase);
}

public sealed class HostConfig
{
    private const string RunKeyPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string RunValueName = "iPadTollHost";

    private static readonly JsonSerializerOptions JsonOpts = new()
    {
        WriteIndented = true,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull
    };

    private readonly object _lock = new();
    private readonly string _configPath;
    private PersistedConfig _data;

    public X509Certificate2 TlsCertificate { get; }
    public string TlsFingerprintSha256 { get; }

    public HostConfig()
    {
        string appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        string dir = Path.Combine(appData, "iPadToll");
        Directory.CreateDirectory(dir);
        _configPath = Path.Combine(dir, "config.json");
        _data = Load();

        (TlsCertificate, TlsFingerprintSha256) = GetOrCreateTlsCertificate();
    }

    private PersistedConfig Load()
    {
        try
        {
            if (File.Exists(_configPath))
            {
                string json = File.ReadAllText(_configPath, Encoding.UTF8);
                PersistedConfig? loaded = JsonSerializer.Deserialize<PersistedConfig>(json, JsonOpts);
                if (loaded != null)
                {
                    loaded.TrustedDevices ??= new Dictionary<string, TrustedDevice>(StringComparer.OrdinalIgnoreCase);
                    return loaded;
                }
            }
        }
        catch (Exception ex)
        {
            HostLog.Error($"[Config] Hibás config.json, biztonsági mentés készül: {ex.Message}");
            try
            {
                if (File.Exists(_configPath))
                {
                    File.Copy(_configPath, _configPath + ".bak", overwrite: true);
                }
            }
            catch { }
        }
        return new PersistedConfig();
    }

    private void SaveLocked()
    {
        try
        {
            string json = JsonSerializer.Serialize(_data, JsonOpts);
            string tmp = _configPath + ".tmp";
            File.WriteAllText(tmp, json, Encoding.UTF8);
            File.Move(tmp, _configPath, overwrite: true);
        }
        catch (Exception ex)
        {
            HostLog.Error($"[Config] Mentési hiba: {ex.Message}");
        }
    }

    private (X509Certificate2 Cert, string Sha256Hex) GetOrCreateTlsCertificate()
    {
        lock (_lock)
        {
            if (!string.IsNullOrWhiteSpace(_data.TlsCertBase64))
            {
                try
                {
                    byte[] pfx = Convert.FromBase64String(_data.TlsCertBase64);
                    var existing = new X509Certificate2(
                        pfx,
                        string.Empty,
                        X509KeyStorageFlags.Exportable | X509KeyStorageFlags.UserKeySet);

                    if (existing.HasPrivateKey && existing.NotAfter > DateTime.UtcNow.AddDays(30))
                    {
                        string fp = ComputeSha256Hex(existing.RawData);
                        if (!string.Equals(_data.TlsCertFingerprintSha256, fp, StringComparison.OrdinalIgnoreCase))
                        {
                            _data.TlsCertFingerprintSha256 = fp;
                            SaveLocked();
                        }
                        return (existing, fp);
                    }
                    existing.Dispose();
                }
                catch { }
            }

            using ECDsa ecdsa = ECDsa.Create(ECCurve.NamedCurves.nistP256);
            string cn = SanitizeHostName(Environment.MachineName);
            var req = new CertificateRequest(
                $"CN={cn}, O=iPadToll",
                ecdsa,
                HashAlgorithmName.SHA256);

            req.CertificateExtensions.Add(new X509BasicConstraintsExtension(false, false, 0, false));
            req.CertificateExtensions.Add(new X509KeyUsageExtension(
                X509KeyUsageFlags.DigitalSignature | X509KeyUsageFlags.KeyAgreement,
                critical: false));
            req.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(
                new OidCollection { new("1.3.6.1.5.5.7.3.1") }, // Server Authentication
                critical: false));

            var sanBuilder = new SubjectAlternativeNameBuilder();
            sanBuilder.AddDnsName("localhost");
            sanBuilder.AddDnsName(cn);
            sanBuilder.AddDnsName($"{cn}.local");
            sanBuilder.AddIpAddress(IPAddress.Loopback);
            foreach (string ip in GetLanIps())
            {
                if (IPAddress.TryParse(ip, out IPAddress? parsed))
                {
                    sanBuilder.AddIpAddress(parsed);
                }
            }
            req.CertificateExtensions.Add(sanBuilder.Build());

            using X509Certificate2 ephemeral = req.CreateSelfSigned(
                DateTimeOffset.UtcNow.AddDays(-1),
                DateTimeOffset.UtcNow.AddYears(5));

            byte[] exported = ephemeral.Export(X509ContentType.Pfx, string.Empty);
            var persisted = new X509Certificate2(
                exported,
                string.Empty,
                X509KeyStorageFlags.Exportable | X509KeyStorageFlags.UserKeySet);

            string sha256 = ComputeSha256Hex(persisted.RawData);
            _data.TlsCertBase64 = Convert.ToBase64String(exported);
            _data.TlsCertFingerprintSha256 = sha256;
            SaveLocked();
            return (persisted, sha256);
        }
    }

    /// <summary>
    /// Issues and persists a freshly rotated device token when a client pairs with a valid PIN.
    /// Requires a non-empty deviceId so unidentifiable clients never receive unrevokable tokens.
    /// </summary>
    public string IssueFreshDeviceToken(string? deviceId, string? deviceName)
    {
        if (string.IsNullOrWhiteSpace(deviceId))
        {
            return "";
        }

        string id = deviceId.Trim();
        string name = string.IsNullOrWhiteSpace(deviceName) ? "iPad" : deviceName.Trim();
        string token = GenerateToken();

        lock (_lock)
        {
            _data.TrustedDevices[id] = new TrustedDevice
            {
                DeviceId = id,
                DeviceName = name,
                Token = token,
                CreatedUtc = DateTime.UtcNow
            };
            SaveLocked();
            return token;
        }
    }

    public bool ValidateDeviceToken(string? deviceId, string? token)
    {
        if (string.IsNullOrWhiteSpace(deviceId) || string.IsNullOrWhiteSpace(token))
            return false;

        lock (_lock)
        {
            if (_data.TrustedDevices.TryGetValue(deviceId.Trim(), out TrustedDevice? dev))
            {
                return FixedTimeEquals(token.Trim(), dev.Token);
            }
            return false;
        }
    }

    public int RevokeAllTrustedDevices()
    {
        lock (_lock)
        {
            int count = _data.TrustedDevices.Count;
            if (count > 0)
            {
                _data.TrustedDevices.Clear();
                SaveLocked();
            }
            return count;
        }
    }

    public int TrustedDeviceCount
    {
        get { lock (_lock) return _data.TrustedDevices.Count; }
    }

    public static string GeneratePin() =>
        RandomNumberGenerator.GetInt32(0, 1_000_000).ToString("D6");

    public static string GenerateToken()
    {
        byte[] bytes = RandomNumberGenerator.GetBytes(32);
        return Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
    }

    public static bool FixedTimeEquals(string? a, string? b)
    {
        if (a == null || b == null) return false;
        byte[] ba = Encoding.UTF8.GetBytes(a);
        byte[] bb = Encoding.UTF8.GetBytes(b);
        return ba.Length == bb.Length && CryptographicOperations.FixedTimeEquals(ba, bb);
    }

    public static string ComputeSha256Hex(byte[] data)
    {
        byte[] hash = SHA256.HashData(data);
        return Convert.ToHexString(hash).ToLowerInvariant();
    }

    public static string BuildQrPayloadJson(string ip, int port, string pin, string fp, bool tls)
    {
        var payload = new
        {
            v = 2,
            ip,
            port,
            pin,
            fp,
            tls
        };
        return JsonSerializer.Serialize(payload);
    }

    public static string SanitizeHostName(string? name)
    {
        if (string.IsNullOrWhiteSpace(name)) return "WindowsPC";
        var sb = new StringBuilder(name.Length);
        foreach (char c in name)
        {
            if (char.IsAsciiLetterOrDigit(c) || c == '-') sb.Append(c);
            else sb.Append('-');
        }
        return sb.Length > 0 ? sb.ToString() : "WindowsPC";
    }

    public static bool IsAutoStartEnabled()
    {
        try
        {
            using RegistryKey? key = Registry.CurrentUser.OpenSubKey(RunKeyPath, writable: false);
            return key?.GetValue(RunValueName) is string val && !string.IsNullOrWhiteSpace(val);
        }
        catch
        {
            return false;
        }
    }

    public static bool SetAutoStartEnabled(bool enable)
    {
        try
        {
            using RegistryKey? key = Registry.CurrentUser.OpenSubKey(RunKeyPath, writable: true);
            if (key == null) return false;
            if (enable)
            {
                string exePath = Environment.ProcessPath ?? Application.ExecutablePath;
                key.SetValue(RunValueName, $"\"{exePath}\"");
            }
            else
            {
                key.DeleteValue(RunValueName, throwOnMissingValue: false);
            }
            return true;
        }
        catch
        {
            return false;
        }
    }

    public static List<string> GetLanIps()
    {
        var physical = new List<string>();
        var fallback = new List<string>();

        try
        {
            foreach (NetworkInterface ni in NetworkInterface.GetAllNetworkInterfaces())
            {
                try
                {
                    if (ni.OperationalStatus != OperationalStatus.Up) continue;
                    if (ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                    bool isVirtual = IsVirtualAdapter(ni);

                    foreach (UnicastIPAddressInformation ua in ni.GetIPProperties().UnicastAddresses)
                    {
                        if (ua.Address.AddressFamily != AddressFamily.InterNetwork || IPAddress.IsLoopback(ua.Address))
                            continue;

                        string ip = ua.Address.ToString();
                        if (!isVirtual && !IsApipa(ua.Address))
                        {
                            if (!physical.Contains(ip)) physical.Add(ip);
                        }
                        else
                        {
                            if (!fallback.Contains(ip)) fallback.Add(ip);
                        }
                    }
                }
                catch { }
            }
        }
        catch { }

        if (physical.Count > 0) return physical;
        if (fallback.Count > 0) return fallback;
        return new List<string> { "127.0.0.1" };
    }

    private static bool IsVirtualAdapter(NetworkInterface ni)
    {
        if (ni.NetworkInterfaceType == NetworkInterfaceType.Loopback ||
            ni.NetworkInterfaceType == NetworkInterfaceType.Tunnel)
            return true;

        string text = $"{ni.Name} {ni.Description}".ToLowerInvariant();
        string[] markers =
        {
            "virtual", "vmware", "vbox", "virtualbox", "hyper-v", "vethernet",
            "wsl", "docker", "tailscale", "zerotier", "loopback", "pseudo",
            "tap-windows", "wintun", "wireguard", "bluetooth", "teredo", "isatap"
        };
        foreach (string m in markers)
        {
            if (text.Contains(m, StringComparison.Ordinal)) return true;
        }
        return false;
    }

    private static bool IsApipa(IPAddress addr)
    {
        byte[] b = addr.GetAddressBytes();
        return b.Length == 4 && b[0] == 169 && b[1] == 254;
    }
}
