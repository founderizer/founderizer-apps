using System;
using System.Collections.Generic;
using System.Linq;

namespace Founderizer.Core;

/// <summary>**The one rule for a link in a message, a card or a request's text** (the Mac's twin is Needs you's
/// <c>CardNames.linksThatOpen</c>, in build on 2 December 2026; Door's finding and ruling of 1 December 2026). That
/// text is an agent's, or a stranger's through a chat app, so it chooses its own addresses: a press on
/// `[the screen](vnc://203.0.113.5)`, a `search-ms:` or `ms-msdt:` address, a `file:` path or a UNC path
/// (`\\host\share`, which reads as `file:`) would open a remote screen, start a program, or send the owner's Windows
/// credentials to a host that the text chose. So a link opens only when its scheme is one of <see cref="Schemes"/>,
/// with no user info, and its host is a public DNS name (<see cref="PublicName"/>, the Mac's
/// <c>CardNames.publicName</c>); any other address (a relative link too) opens nothing, and its words show as plain
/// text, with no link and no press. A limit: a public DNS name can resolve to an address of the owner's LAN or tailnet,
/// which this rule cannot see without a lookup, so it is no full protection of the owner's network. The window opens
/// no address of such text other than the one that this gives
/// (<c>WindowRulesTests.EveryAddressThatTheWindowOpensComesFromTheLinkRuleOrAFixedSource</c>).</summary>
public static class LinkRule
{
    /// <summary>**The schemes whose links open**: https alone (Door's ruling of 1 December 2026). An http page can be
    /// changed on its way, and mailto fills a message with the text's own words; an agent's link needs neither. Its host
    /// must be a public DNS name too (<see cref="PublicName"/>, Door's ruling of 2 December 2026).</summary>
    public static readonly IReadOnlyList<string> Schemes = [Uri.UriSchemeHttps];

    /// <summary>**The longest address that opens**, in its ASCII form. It is this app's own limit: neither .NET 10 nor
    /// Windows' own Uri has one this low (Windows' Uri took 65,000 letters, a host with a first "_" and a label of 64
    /// letters, measured on an Azure build machine on 2 December 2026). No real page's address is longer.</summary>
    public const int MaxLength = 8192;

    /// <summary>The address that a press on the link <paramref name="address"/> opens, or null for one that opens
    /// nothing: only an absolute address of <see cref="Schemes"/>, with a host and with no user info, however the text
    /// spells it. The address that it gives is the parsed one in ASCII: its host in the form of IDNA
    /// (<see cref="Uri.IdnHost"/>, <c>xn--</c> for letters that are not ASCII) and the rest escaped
    /// (<see cref="Uri.AbsoluteUri"/>), also as its <see cref="Uri.OriginalString"/>. Windows makes its own Uri of that
    /// string, so the press opens the address that these checks read; a string that Windows refuses opens nothing (the
    /// press's own try in Blocks). An address with no such form (a host that IDNA refuses or does
    /// not convert, or a form longer than <see cref="MaxLength"/>) opens nothing: this runs at each draw of a message, so
    /// it never throws.</summary>
    public static Uri? Opens(string? address)
    {
        if (address is null || !Uri.TryCreate(address, UriKind.Absolute, out var uri) || !Schemes.Contains(uri.Scheme) ||
            uri.Host.Length == 0 || uri.UserInfo.Length != 0)
            return null;
        try
        {
            // IdnHost converts only a DNS host: a host that .NET reads in its UNC form (a label that starts with "_", or
            // one longer than IDNA allows) keeps its letters, so the address must be ASCII as a whole.
            var host = uri.IdnHost;
            if (!PublicName(host)) return null;
            var ascii = new UriBuilder(uri) { Host = host }.Uri.AbsoluteUri;
            return ascii.Length <= MaxLength && ascii.All(char.IsAscii) ? new Uri(ascii) : null;
        }
        catch (Exception e) when (e is UriFormatException or ArgumentException)
        {
            return null;
        }
    }

    /// <summary>**A host that is a public DNS name** (the Mac's <c>CardNames.publicName</c>; Door's ruling of 2 December
    /// 2026): a GET from the owner's computer can act on a service of the owner's LAN or tailnet over https too. So the
    /// host, in its ASCII form (<see cref="Uri.IdnHost"/>), has two labels or more of ASCII letters, digits and hyphens,
    /// and its last label begins with a letter, as each top-level domain does: no IP literal (IPv4 in any of its forms,
    /// such as <c>100.64.1.1</c>, has a last label that begins with a digit; IPv6 has colons), no single label such as
    /// <c>localhost</c> or <c>intranet</c>, and no name of a network's own (<see cref="OwnNetwork"/>). A final dot (the
    /// root's) is no label. Its limit is in the summary of <see cref="LinkRule"/>.</summary>
    public static bool PublicName(string host)
    {
        var name = host.ToLowerInvariant();
        if (name.EndsWith('.')) name = name[..^1];
        var labels = name.Split('.');
        return labels.Length >= 2 &&
               labels.All(l => l.Length > 0 && l.All(c => char.IsAsciiLetterOrDigit(c) || c == '-')) &&
               char.IsAsciiLetter(labels[^1][0]) &&
               !OwnNetwork.Any(own => name == own || name.EndsWith("." + own, StringComparison.Ordinal));
    }

    /// <summary>The names that only a network of its own resolves (the Mac's <c>CardNames.ownNetwork</c>): a Mac's
    /// Bonjour names (<c>.local</c>), a computer's own (<c>.localhost</c>, <c>.localdomain</c>), the private names of a
    /// company's or a home's network, and Tailscale's names of a tailnet. All but the last two are the fleet's one list
    /// of private name endings (lifecycle's <c>LOCAL_NAME_ENDINGS</c>, the hub's <c>MCP_PRIVATE_HOSTS</c>; Door, 2
    /// December 2026).</summary>
    public static readonly IReadOnlyList<string> OwnNetwork =
        ["local", "localhost", "localdomain", "internal", "lan", "home.arpa", "intranet", "corp",
         "ts.net", "beta.tailscale.net"];
}
