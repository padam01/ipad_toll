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
    private const int NET_FW_ACTION_BLOCK = 0;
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
            int enabledProfiles = GetEnabledProfileMask(policy, profiles);
            string profileName = ProfileName(enabledProfiles != 0 ? enabledProfiles : profiles);
            bool enabled = enabledProfiles != 0;
            bool allowed = !enabled || HasAllowRule(policy, port, enabledProfiles);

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
                    "Wi-Fi kapcsolathoz engedélyezd a bejövő TCP szabályt, vagy futtasd a tálcamenü „Tűzfal szabály hozzáadása” pontját rendszergazdaként.";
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
            string ruleName = $"iPad Toll Host (TCP {port})";

            // Remove any stale/duplicate rule with the same name first.
            try { policy.Rules.Remove(ruleName); } catch { }

            int activeProfiles = (int)policy.CurrentProfileTypes;
            int targetProfiles = NET_FW_PROFILE2_PRIVATE | NET_FW_PROFILE2_DOMAIN | (activeProfiles & NET_FW_PROFILE2_PUBLIC);
            if (targetProfiles == 0) targetProfiles = NET_FW_PROFILE2_PRIVATE | NET_FW_PROFILE2_DOMAIN;

            string? ourExe = GetOurExePath();
            dynamic rule = Activator.CreateInstance(ruleType)!;
            rule.Name = ruleName;
            rule.Description = "iPad Toll v2.1.3 bejövő TCP engedélyezése";
            rule.Protocol = NET_FW_IP_PROTOCOL_TCP;
            rule.LocalPorts = port.ToString();
            rule.Direction = NET_FW_RULE_DIR_IN;
            rule.Action = NET_FW_ACTION_ALLOW;
            if (!string.IsNullOrWhiteSpace(ourExe) && ourExe.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
            {
                rule.ApplicationName = ourExe;
            }
            rule.Enabled = true;
            rule.Profiles = targetProfiles;
            rule.InterfaceTypes = "All";
            policy.Rules.Add(rule);

            string profLabel = (targetProfiles & NET_FW_PROFILE2_PUBLIC) != 0
                ? "Domain + Privát + Nyilvános"
                : "Domain + Privát";
            message = $"Tűzfal szabály frissítve/hozzáadva: bejövő TCP {port} ({profLabel}).";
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

    private static int GetEnabledProfileMask(dynamic policy, int profiles)
    {
        int mask = 0;
        try
        {
            if ((profiles & NET_FW_PROFILE2_PRIVATE) != 0 && (bool)policy.FirewallEnabled[NET_FW_PROFILE2_PRIVATE])
                mask |= NET_FW_PROFILE2_PRIVATE;
            if ((profiles & NET_FW_PROFILE2_DOMAIN) != 0 && (bool)policy.FirewallEnabled[NET_FW_PROFILE2_DOMAIN])
                mask |= NET_FW_PROFILE2_DOMAIN;
            if ((profiles & NET_FW_PROFILE2_PUBLIC) != 0 && (bool)policy.FirewallEnabled[NET_FW_PROFILE2_PUBLIC])
                mask |= NET_FW_PROFILE2_PUBLIC;
        }
        catch
        {
            return profiles != 0 ? profiles : NET_FW_PROFILE2_PRIVATE;
        }
        return mask;
    }

    private static bool HasAllowRule(dynamic policy, int port, int enabledProfiles)
    {
        string ourExe = GetOurExePath();
        int allowedProfiles = 0;
        int blockedProfiles = 0;

        try
        {
            foreach (dynamic rule in policy.Rules)
            {
                try
                {
                    if (!(bool)rule.Enabled) continue;
                    if ((int)rule.Direction != NET_FW_RULE_DIR_IN) continue;

                    int action = (int)rule.Action;
                    if (action != NET_FW_ACTION_ALLOW && action != NET_FW_ACTION_BLOCK) continue;

                    int proto = (int)rule.Protocol;
                    if (proto != NET_FW_IP_PROTOCOL_TCP && proto != 256) continue;

                    int ruleProfiles = (int)rule.Profiles;
                    int covered = ruleProfiles == 0x7FFFFFFF ? enabledProfiles : (ruleProfiles & enabledProfiles);
                    if (covered == 0) continue;

                    string? localPorts = rule.LocalPorts as string;
                    string? app = rule.ApplicationName as string;
                    bool portsAny = string.IsNullOrWhiteSpace(localPorts) || localPorts == "*";
                    bool appAny = string.IsNullOrWhiteSpace(app) || app == "*";
                    bool appOurs = AppMatches(app, ourExe);
                    bool portListed = !portsAny && PortListContains(localPorts!, port);

                    bool matchesHost = (portListed && (appAny || appOurs)) || (portsAny && appOurs);
                    if (!matchesHost) continue;

                    if (action == NET_FW_ACTION_BLOCK)
                    {
                        blockedProfiles |= covered;
                    }
                    else
                    {
                        allowedProfiles |= covered;
                    }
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

        // Every enabled active profile must be allowed and not explicitly blocked.
        return (allowedProfiles & ~blockedProfiles & enabledProfiles) == enabledProfiles;
    }

    private static string GetOurExePath()
    {
        try { return Environment.ProcessPath ?? ""; }
        catch { return ""; }
    }

    private static bool AppMatches(string? app, string ourExe)
    {
        if (string.IsNullOrWhiteSpace(app) || app == "*" || string.IsNullOrWhiteSpace(ourExe))
            return false;
        try
        {
            string expandedApp = Environment.ExpandEnvironmentVariables(app.Trim());
            return string.Equals(Path.GetFullPath(expandedApp), Path.GetFullPath(ourExe), StringComparison.OrdinalIgnoreCase);
        }
        catch
        {
            return false;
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
        var names = new List<string>(3);
        if ((profiles & NET_FW_PROFILE2_PRIVATE) != 0) names.Add("Privát");
        if ((profiles & NET_FW_PROFILE2_DOMAIN) != 0) names.Add("Domain");
        if ((profiles & NET_FW_PROFILE2_PUBLIC) != 0) names.Add("Nyilvános");
        return names.Count > 0 ? string.Join(" + ", names) : "ismeretlen";
    }

    private static FirewallCheckResult Unknown(string message) => new()
    {
        FirewallEnabled = true,
        PortAllowed = false,
        ProfileName = "ismeretlen",
        Message = message
    };
}
