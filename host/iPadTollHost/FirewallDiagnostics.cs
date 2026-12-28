namespace iPadTollHost;

public sealed class FirewallCheckResult
{
    public bool FirewallEnabled { get; init; }
    public bool PortAllowed { get; init; }
    public string ProfileName { get; init; } = "ismeretlen";
    public string Message { get; init; } = "";
}

public static class FirewallDiagnostics
{
    private const int NET_FW_PROFILE2_DOMAIN = 1;
    private const int NET_FW_PROFILE2_PRIVATE = 2;
    private const int NET_FW_PROFILE2_PUBLIC = 4;
    private const int NET_FW_IP_PROTOCOL_TCP = 6;
    private const int NET_FW_RULE_DIR_IN = 1;
    private const int NET_FW_ACTION_ALLOW = 1;

    public static FirewallCheckResult CheckTcpPort(int port)
    {
        try
        {
            Type? policyType = Type.GetTypeFromProgID("HNetCfg.FwPolicy2");
            if (policyType == null)
            {
                return Unknown("A Windows tűzfal állapota nem olvasható.");
            }

            dynamic policy = Activator.CreateInstance(policyType)!;
            int profiles = (int)policy.CurrentProfileTypes;
            string profileName = ProfileName(profiles);
            bool enabled = IsProfileEnabled(policy, profiles);
            bool allowed = !enabled || HasAllowRule(policy, port, profiles);

            string message;
            if (!enabled)
            {
                message = $"A Windows tűzfal ki van kapcsolva ({profileName} profil). A TCP {port} port elérhető.";
            }
            else if (allowed)
            {
                message = $"A Windows tűzfal engedélyezi a bejövő TCP {port} portot ({profileName} profil).";
            }
            else
            {
                message =
                    $"A Windows tűzfal blokkolhatja a TCP {port} portot ({profileName} profil). " +
                    "Wi-Fi kapcsolathoz engedélyezd a bejövő TCP szabályt a Privát hálózaton, vagy futtasd a tálcamenü „Tűzfal szabály hozzáadása” pontját rendszergazdaként.";
            }

            return new FirewallCheckResult
            {
                FirewallEnabled = enabled,
                PortAllowed = allowed,
                ProfileName = profileName,
                Message = message
            };
        }
        catch (Exception ex)
        {
            return Unknown($"A Windows tűzfal ellenőrzése sikertelen: {ex.Message}");
        }
    }

    public static bool TryAddInboundAllowRule(int port, out string message)
    {
        try
        {
            Type? policyType = Type.GetTypeFromProgID("HNetCfg.FwPolicy2");
            Type? ruleType = Type.GetTypeFromProgID("HNetCfg.FWRule");
            if (policyType == null || ruleType == null)
            {
                message = "A Windows tűzfal COM felülete nem elérhető.";
                return false;
            }

            dynamic policy = Activator.CreateInstance(policyType)!;
            dynamic rule = Activator.CreateInstance(ruleType)!;
            rule.Name = $"iPad Toll Host (TCP {port})";
            rule.Description = "iPad Toll v2.0 bejövő TCP engedélyezése";
            rule.Protocol = NET_FW_IP_PROTOCOL_TCP;
            rule.LocalPorts = port.ToString();
            rule.Direction = NET_FW_RULE_DIR_IN;
            rule.Action = NET_FW_ACTION_ALLOW;
            rule.Enabled = true;
            rule.Profiles = NET_FW_PROFILE2_PRIVATE | NET_FW_PROFILE2_DOMAIN;
            rule.InterfaceTypes = "All";
            policy.Rules.Add(rule);
            message = $"Tűzfal szabály hozzáadva: bejövő TCP {port} (Domain + Privát).";
            return true;
        }
        catch (UnauthorizedAccessException)
        {
            message = "A tűzfal szabály hozzáadásához futtasd a hostot rendszergazdaként.";
            return false;
        }
        catch (Exception ex)
        {
            message = $"A tűzfal szabály hozzáadása sikertelen: {ex.Message}. Futtasd a hostot rendszergazdaként.";
            return false;
        }
    }

    private static bool IsProfileEnabled(dynamic policy, int profiles)
    {
        try
        {
            if ((profiles & NET_FW_PROFILE2_PRIVATE) != 0 && (bool)policy.FirewallEnabled[NET_FW_PROFILE2_PRIVATE])
                return true;
            if ((profiles & NET_FW_PROFILE2_DOMAIN) != 0 && (bool)policy.FirewallEnabled[NET_FW_PROFILE2_DOMAIN])
                return true;
            if ((profiles & NET_FW_PROFILE2_PUBLIC) != 0 && (bool)policy.FirewallEnabled[NET_FW_PROFILE2_PUBLIC])
                return true;
        }
        catch
        {
            return true;
        }
        return false;
    }

    private static bool HasAllowRule(dynamic policy, int port, int profiles)
    {
        string ourExe = "";
        try { ourExe = Environment.ProcessPath ?? ""; } catch { }
        if (string.IsNullOrWhiteSpace(ourExe))
        {
            ourExe = AppContext.BaseDirectory;
        }

        try
        {
            foreach (dynamic rule in policy.Rules)
            {
                try
                {
                    if (!(bool)rule.Enabled) continue;
                    if ((int)rule.Direction != NET_FW_RULE_DIR_IN) continue;
                    if ((int)rule.Action != NET_FW_ACTION_ALLOW) continue;
                    if ((int)rule.Protocol != NET_FW_IP_PROTOCOL_TCP && (int)rule.Protocol != 256) continue;
                    int ruleProfiles = (int)rule.Profiles;
                    if (ruleProfiles != 0x7FFFFFFF && (ruleProfiles & profiles) == 0) continue;

                    string? localPorts = rule.LocalPorts as string;
                    string? app = rule.ApplicationName as string;
                    bool portsAny = string.IsNullOrWhiteSpace(localPorts) || localPorts == "*";
                    bool appAny = string.IsNullOrWhiteSpace(app) || app == "*";
                    bool appOurs = AppMatches(app, ourExe);
                    bool portListed = !portsAny && PortListContains(localPorts!, port);

                    // UWP / Store rules often expose empty ports + empty app through COM.
                    // Only count a rule when it names this host executable or this TCP port.
                    if (portListed && (appAny || appOurs)) return true;
                    if (portsAny && appOurs) return true;
                }
                catch
                {
                    // Skip malformed COM rule entries.
                }
            }
        }
        catch
        {
            return false;
        }
        return false;
    }

    private static bool AppMatches(string? app, string ourExe)
    {
        if (string.IsNullOrWhiteSpace(app) || app == "*" || string.IsNullOrWhiteSpace(ourExe))
            return false;
        try
        {
            return string.Equals(Path.GetFullPath(app), Path.GetFullPath(ourExe), StringComparison.OrdinalIgnoreCase)
                || string.Equals(Path.GetFileName(app), Path.GetFileName(ourExe), StringComparison.OrdinalIgnoreCase);
        }
        catch
        {
            return app.EndsWith("iPadTollPortable.exe", StringComparison.OrdinalIgnoreCase);
        }
    }

    private static bool PortListContains(string localPorts, int port)
    {
        foreach (string part in localPorts.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            if (part == port.ToString()) return true;
            int dash = part.IndexOf('-');
            if (dash > 0 &&
                int.TryParse(part[..dash], out int from) &&
                int.TryParse(part[(dash + 1)..], out int to) &&
                port >= from && port <= to)
            {
                return true;
            }
        }
        return false;
    }

    private static string ProfileName(int profiles)
    {
        if ((profiles & NET_FW_PROFILE2_PRIVATE) != 0) return "Privát";
        if ((profiles & NET_FW_PROFILE2_DOMAIN) != 0) return "Domain";
        if ((profiles & NET_FW_PROFILE2_PUBLIC) != 0) return "Nyilvános";
        return "ismeretlen";
    }

    private static FirewallCheckResult Unknown(string message) => new()
    {
        FirewallEnabled = true,
        PortAllowed = false,
        ProfileName = "ismeretlen",
        Message = message
    };
}
