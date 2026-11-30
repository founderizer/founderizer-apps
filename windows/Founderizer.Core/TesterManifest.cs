#if TESTER
using System;
using System.Collections.Generic;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;

namespace Founderizer.Core;

/// <summary>**The tester build's own manifest and key** (windows-app-plan-v2.md, section 4, rule 20, and piece T1): only
/// a tester build (TESTER) has this class, so a signed build holds no tester key, no tester line and no tester check. The
/// first line of a tester manifest's signed text is <see cref="SignedPrefix"/>, so a signature of one kind verifies as no
/// other kind. Its one key is the line of app/windows/release/tester-key.pub, which Founderizer.Core.csproj makes the
/// constant <c>KeyLine</c> when the build is made: the file is the line's one copy.
///
/// A tester manifest has the fields of <see cref="WindowsManifest"/>, read by the same rules, and a signature by the
/// tester signer (release_server/sign_tester.py) over the same ten lines under its own first line. Its channel is one
/// file for each kind of PC in a folder of our site that has no cache (T1, "The channel and the fixed setup").</summary>
public static partial class TesterManifest
{
    public const string SignedPrefix = "founderizer-windows-tester-1";

    /// <summary>The folder of the tester channel on our site: <c>windows-&lt;arch&gt;.json</c> for each kind of PC, and
    /// the fixed setup beside it.</summary>
    public const string Folder = "downloads/tester/";

    /// <summary>The key of this tester build: the line of tester-key.pub.</summary>
    public static IReadOnlyList<byte[]> Keys => ReleaseKeys.Parse(KeyLine);

    /// <summary>The address of the channel's file for one kind of PC.</summary>
    public static Uri ChannelAddress(string channel, string arch) =>
        new(channel.TrimEnd('/') + "/" + Folder + "windows-" + Uri.EscapeDataString(arch) + ".json");

    /// <summary>The exact bytes that a tester manifest's signature covers (sign_tester.py, tester_text).</summary>
    public static byte[] SignedText(WindowsManifest manifest) => manifest.SignedText(SignedPrefix);

    /// <summary>The tester manifest that this PC may act on, or <see cref="ReleaseUntrusted"/>: the fields by the rules
    /// of <see cref="WindowsManifest.Read"/> (this kind of PC, a download of <paramref name="channel"/>), then a
    /// signature by one of <paramref name="keys"/> over the tester text. A manifest of the signed kind does not verify
    /// here, and a tester manifest does not verify as the signed kind.</summary>
    public static WindowsManifest Check(ReadOnlySpan<byte> data, IReadOnlyList<byte[]> keys, string channel, string arch)
    {
        var manifest = WindowsManifest.Read(data, channel, arch);
        if (keys.Count == 0)
            throw new ReleaseUntrusted("This tester build of Founderizer carries no tester key, so it refuses every build. " +
                                       "That is the safe state: an app that cannot check a build takes none.");
        if (!Base64Strict.TryDecode(manifest.Signature, out var signature) || signature.Length != 64)
            throw new ReleaseUntrusted("The channel's signature is not a signature.");
        if (!Ed25519Check.SignedByAny(keys, SignedText(manifest), signature))
            throw new ReleaseUntrusted("This build is not signed by the tester key that this tester build carries, so " +
                                       "it is not taken.");
        return manifest;
    }

    /// <summary>One read of the tester channel for this kind of PC, checked with <paramref name="keys"/>, and what it
    /// means here (<see cref="WindowsUpdate.Reading"/>: a held build, an older one or one for a newer Windows is not
    /// offered).</summary>
    public static async Task<UpdateReading> ReadAsync(HttpMessageInvoker http, string channel, string arch,
                                                      IReadOnlyList<byte[]> keys, InstalledBuild? installed, Version system,
                                                      CancellationToken cancel = default)
    {
        if (!Uri.TryCreate(channel, UriKind.Absolute, out var site) || site.Scheme != "https" || site.Host.Length == 0)
            return new UpdateReading { Says = "This build of Founderizer names a release channel that is not an https address." };
        if (keys.Count == 0)
            return new UpdateReading
            {
                Says = "This tester build of Founderizer carries no tester key, so it refuses every update. That is the " +
                       "safe state: an app that cannot check an update takes none.",
            };
        return await WindowsUpdate.ReadAtAsync(http, ChannelAddress(channel, arch), body => Check(body, keys, channel, arch),
                                               installed, system, fleet: null, cancel);
    }
}
#endif
