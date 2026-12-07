using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography.X509Certificates;

namespace Founderizer.Install;

/// <summary>The publisher check of a build (windows-app-release-design.md, section 4): each <c>.exe</c> and <c>.dll</c>
/// carries an Authenticode signature that Windows finds valid (<c>WinVerifyTrust</c>: the file's hash, the signature,
/// and a chain to a root that this PC trusts), and its signer matches the running build under <see cref="PublisherPolicy"/>.
/// An Azure Artifact Signing build rotates leaf certificates every three days and is matched by its pinned Microsoft
/// Identity Verification Root CA 2020, whole-chain revocation, valid timestamp, durable identity EKU set, and full
/// subject RDNs; a build signed with the build VM's test certificate takes only that same certificate byte for byte;
/// and a build with no valid signature takes no update at all.</summary>
public static partial class Publisher
{
    /// <summary>Windows finds the file's signature valid. No revocation check (<c>WTD_REVOCATION_CHECK_NONE</c>): the
    /// test certificate has no revocation list.</summary>
    public static bool SignatureIsValid(string path)
    {
        using var signature = VerifySignature(path, wholeChainRevocation: false);
        return signature is not null;
    }

    /// <summary>**A program of another company, before it runs, or before an administrator's install runs it**
    /// (windows-app-plan-v2.md, section 8.2; Tailscale's installer and its <c>tailscale.exe</c>): Windows finds the
    /// file's Authenticode signature valid with the revocation check of the whole chain (<c>WTD_REVOKE_WHOLECHAIN</c>),
    /// in a chain to a root that this PC trusts for code signing (<c>WINTRUST_ACTION_GENERIC_VERIFY_V2</c>), and the
    /// signer that Windows checked names exactly one organisation and one country, equal to these. Not a fingerprint: a
    /// code signing certificate lives about a year, and a renewal would stop every install. False for anything else.
    /// What Windows does when it cannot reach a certificate's revocation list or responder is Windows' own policy of
    /// that check, which this app does not set and which is not measured here.</summary>
    public static bool SignedBy(string path, string organisation, string country)
    {
        using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        return SignedBy(file, organisation, country);
    }

    /// <summary>The same check of a file that the caller holds open, so that nobody can write it between the check and
    /// its use: open it with <see cref="FileShare.Read"/>, check it, and keep it open while the program that reads it
    /// runs.</summary>
    public static bool SignedBy(FileStream file, string organisation, string country)
    {
        if (Verify(file.Name, file.SafeFileHandle, wholeChainRevocation: true, out var signature) != 0) return false;
        using (signature) return signature is not null && PublisherPolicy.Names(signature.Leaf, organisation, country);
    }

    /// <summary>The signer names exactly one organisation (O) and one country (C), and they are these, letter for letter.</summary>
    public static bool Names(X509Certificate2 signer, string organisation, string country) =>
        PublisherPolicy.Names(signer, organisation, country);

    /// <summary>Verifies <paramref name="path"/> with <c>WinVerifyTrust</c> and extracts its verified signer chain and
    /// timestamp status directly from <c>StateData</c> (no second read of the file). Returns null when Windows refuses
    /// the signature.</summary>
    public static VerifiedSignature? VerifySignature(string path, bool wholeChainRevocation)
    {
        if (string.IsNullOrEmpty(path)) return null;
        return Verify(path, null, wholeChainRevocation, out var signature) == 0 ? signature : null;
    }

    /// <summary>Verifies the running build or move target at <paramref name="path"/> for use as a publisher reference.
    /// Whole-chain revocation is attempted first; no-revocation fallback is allowed only for non-Artifact-Signing
    /// certificates (such as a test-VM self-signed certificate with no CRL) and is strictly refused whenever the leaf
    /// carries an Azure Artifact Signing EKU, chains to the pinned Microsoft Identity Verification Root CA 2020, or
    /// carries an unreadable EKU extension.</summary>
    public static VerifiedSignature? ValidSignature(string path)
    {
        if (string.IsNullOrEmpty(path)) return null;
        var withRevocation = VerifySignature(path, wholeChainRevocation: true);
        if (withRevocation is not null)
        {
            if (PublisherPolicy.CanRunAsReference(withRevocation)) return withRevocation;
            withRevocation.Dispose();
            return null;
        }
        var withoutRevocation = VerifySignature(path, wholeChainRevocation: false);
        if (withoutRevocation is null) return null;
        // Never fall back to no-revocation verification for an Azure Artifact Signing certificate, a chain rooted at
        // Microsoft Identity Verification Root CA 2020, or a certificate with an unreadable EKU extension.
        if (PublisherPolicy.HasUnreadableEku(withoutRevocation.Leaf) ||
            PublisherPolicy.HasArtifactSigningEku(withoutRevocation.Leaf) ||
            PublisherPolicy.RootMatchesPin(withoutRevocation.Root) ||
            !PublisherPolicy.CanRunAsReference(withoutRevocation))
        {
            withoutRevocation.Dispose();
            return null;
        }
        return withoutRevocation;
    }

    /// <summary>True when <paramref name="path"/> carries a locally valid signature (without revocation) that belongs
    /// to Azure Artifact Signing (an Artifact Signing EKU or the pinned Microsoft Identity Verification Root CA 2020),
    /// indicating that a startup failure of <see cref="ValidSignature"/> may be a transient offline CRL/OCSP failure
    /// worth retrying before taking updates.</summary>
    public static bool NeedsOnlineVerification(string path)
    {
        if (string.IsNullOrEmpty(path)) return false;
        using var withoutRevocation = VerifySignature(path, wholeChainRevocation: false);
        if (withoutRevocation is null) return false;
        return PublisherPolicy.HasArtifactSigningEku(withoutRevocation.Leaf) ||
               PublisherPolicy.RootMatchesPin(withoutRevocation.Root);
    }

    /// <summary>Why the build in <paramref name="folder"/> may not run, or null when every <c>.exe</c> and <c>.dll</c>
    /// in it, at any depth, passes <see cref="PublisherPolicy"/> against <paramref name="running"/>. Counts the files it
    /// checked.</summary>
    public static string? Refusal(string folder, VerifiedSignature running, out int checkedFiles)
    {
        checkedFiles = 0;
        ArgumentNullException.ThrowIfNull(running);
        if (!PublisherPolicy.CanRunAsReference(running))
            return "this build carries no valid publisher reference (an Azure Artifact Signing build requires whole-chain revocation and a valid timestamp)";
        var needRevocation = PublisherPolicy.IsArtifactSigning(running);
        foreach (var file in Directory.EnumerateFiles(folder, "*", SearchOption.AllDirectories))
        {
            var extension = Path.GetExtension(file);
            if (!extension.Equals(".exe", StringComparison.OrdinalIgnoreCase) && !extension.Equals(".dll", StringComparison.OrdinalIgnoreCase))
                continue;
            checkedFiles++;
            var name = Path.GetRelativePath(folder, file);
            using var candidate = VerifySignature(file, wholeChainRevocation: needRevocation);
            if (candidate is null)
                return needRevocation
                    ? $"{name} carries no signature that Windows finds valid with whole-chain revocation"
                    : $"{name} carries no signature that Windows finds valid";
            if (PublisherPolicy.RefusalReason(candidate, running) is { } reason)
                return $"{name} {reason}";
        }
        return null;
    }

    /// <summary>**The one Windows call of the publisher checks** (<c>WinVerifyTrust</c>): 0 when Windows finds the
    /// signature valid. With <paramref name="handle"/>, Windows reads the file through that handle. Always verifies with
    /// <c>WTD_STATEACTION_VERIFY</c> and closes with <c>WTD_STATEACTION_CLOSE</c> so the leaf, root, chain depth, and
    /// timestamp status come directly from the verified state with no TOCTOU re-read.</summary>
    private static int Verify(string path, SafeHandle? handle, bool wholeChainRevocation, out VerifiedSignature? signature)
    {
        signature = null;
        bool added = false;
        IntPtr pathPtr = IntPtr.Zero;
        GCHandle pinned = default;
        var action = new Guid("00AAC56B-CD44-11d0-8CC2-00C04FC295EE"); // WINTRUST_ACTION_GENERIC_VERIFY_V2
        var data = default(TrustData);
        try
        {
            handle?.DangerousAddRef(ref added);
            pathPtr = Marshal.StringToHGlobalUni(path);
            var file = new TrustFile
            {
                Size = Marshal.SizeOf<TrustFile>(),
                Path = pathPtr,
                Handle = added ? handle!.DangerousGetHandle() : IntPtr.Zero,
            };
            pinned = GCHandle.Alloc(file, GCHandleType.Pinned);
            // Never set WTD_LIFETIME_SIGNING_FLAG (0x800): Azure Artifact Signing certificates expire after three days
            // and rely on their verified timestamp countersignature for validity beyond expiry.
            data = new TrustData
            {
                Size = Marshal.SizeOf<TrustData>(),
                UiChoice = 2,                                           // WTD_UI_NONE
                RevocationChecks = wholeChainRevocation ? 1 : 0,        // WTD_REVOKE_WHOLECHAIN, or WTD_REVOKE_NONE
                UnionChoice = 1,                                        // WTD_CHOICE_FILE
                File = pinned.AddrOfPinnedObject(),
                StateAction = 1,                                        // WTD_STATEACTION_VERIFY
                ProvFlags = wholeChainRevocation ? 0x40 : 0x10,         // WTD_REVOCATION_CHECK_CHAIN, or WTD_REVOCATION_CHECK_NONE
            };
            var result = WinVerifyTrust(new IntPtr(-1), ref action, ref data);
            if (result == 0) signature = ExtractSignature(data.StateData, wholeChainRevocation);
            return result == 0 && signature is null ? -1 : result;
        }
        finally
        {
            if (data.StateData != IntPtr.Zero)
            {
                data.StateAction = 2; // WTD_STATEACTION_CLOSE
                WinVerifyTrust(new IntPtr(-1), ref action, ref data);
            }
            if (pinned.IsAllocated) pinned.Free();
            if (pathPtr != IntPtr.Zero) Marshal.FreeHGlobal(pathPtr);
            if (added) handle!.DangerousRelease();
        }
    }

    /// <summary>Extracts the verified leaf, root, chain length, and timestamp status of signer 0 from
    /// <c>WinVerifyTrust</c> state data before <c>WTD_STATEACTION_CLOSE</c> releases the native state.</summary>
    private static unsafe VerifiedSignature? ExtractSignature(IntPtr state, bool revocationChecked)
    {
        var provider = WTHelperProvDataFromStateData(state);
        if (provider == IntPtr.Zero) return null;
        var signer = WTHelperGetProvSignerFromChain(provider, 0, 0, 0);
        if (signer == IntPtr.Zero) return null;

        IntPtr leafContext = IntPtr.Zero;
        IntPtr lastContext = IntPtr.Zero;
        int chainLength = 0;
        for (uint idx = 0; ; idx++)
        {
            var certificate = WTHelperGetProvCertFromChain(signer, idx);
            if (certificate == IntPtr.Zero) break;
            if (Marshal.ReadInt32(certificate) < sizeof(CryptProviderCert)) return null;
            var cert = *(CryptProviderCert*)certificate;
            if (cert.Cert == IntPtr.Zero) return null;
            if (idx == 0) leafContext = cert.Cert;
            lastContext = cert.Cert;
            chainLength++;
        }
        if (chainLength == 0 || leafContext == IntPtr.Zero) return null;

        var hasValidTimestamp = HasValidTimestamp(provider);
        X509Certificate2? leaf = null;
        X509Certificate2? root = null;
        try
        {
            leaf = new X509Certificate2(leafContext);
            if (chainLength >= 2 && lastContext != IntPtr.Zero)
                root = new X509Certificate2(lastContext);
            return new VerifiedSignature(leaf, root, chainLength, hasValidTimestamp, revocationChecked);
        }
        catch
        {
            if (root is not null && !ReferenceEquals(root, leaf)) root.Dispose();
            leaf?.Dispose();
            throw;
        }
    }

    /// <summary>True when <c>WinVerifyTrust</c> verified at least one timestamp countersigner on signer 0 with zero
    /// error, a populated verification time, and a clean certificate chain ending at a trusted root.</summary>
    private static unsafe bool HasValidTimestamp(IntPtr provider)
    {
        const uint TimestampSignerType = 0x10u; // SGNR_TYPE_TIMESTAMP
        for (uint idx = 0; ; idx++)
        {
            var counterSigner = WTHelperGetProvSignerFromChain(provider, 0, 1, idx);
            if (counterSigner == IntPtr.Zero) return false;
            if (Marshal.ReadInt32(counterSigner) < sizeof(CryptProviderSgnr)) continue;
            var sgnr = *(CryptProviderSgnr*)counterSigner;
            if ((sgnr.SignerType & TimestampSignerType) == 0 ||
                sgnr.Error != 0 ||
                (sgnr.VerifyAsOf.Low | sgnr.VerifyAsOf.High) == 0 ||
                sgnr.CertChainCount == 0 ||
                sgnr.CertChain == IntPtr.Zero)
                continue;

            bool chainTrusted = true;
            CryptProviderCert lastCert = default;
            for (uint certIdx = 0; certIdx < sgnr.CertChainCount; certIdx++)
            {
                var certPtr = WTHelperGetProvCertFromChain(counterSigner, certIdx);
                if (certPtr == IntPtr.Zero || Marshal.ReadInt32(certPtr) < sizeof(CryptProviderCert))
                {
                    chainTrusted = false;
                    break;
                }
                var cert = *(CryptProviderCert*)certPtr;
                if (cert.Cert == IntPtr.Zero || cert.Error != 0 || cert.RevokedReason != 0 || cert.TestCert != 0)
                {
                    chainTrusted = false;
                    break;
                }
                lastCert = cert;
            }
            if (chainTrusted && lastCert.TrustedRoot != 0)
                return true;
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct FileTime
    {
        public uint Low;
        public uint High;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct CryptProviderCert
    {
        public uint Size;
        public IntPtr Cert;
        public int Commercial;
        public int TrustedRoot;
        public int SelfSigned;
        public int TestCert;
        public uint RevokedReason;
        public uint Confidence;
        public uint Error;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct CryptProviderSgnr
    {
        public uint Size;
        // FILETIME is two DWORDs (4-byte aligned, directly following cbStruct with no padding). Using long here would
        // insert 4 bytes of 8-byte alignment padding on x64/ARM64 and shift every subsequent field.
        public FileTime VerifyAsOf;
        public uint CertChainCount;
        public IntPtr CertChain;
        public uint SignerType;
        public IntPtr Signer;
        public uint Error;
        public uint CounterSignerCount;
        public IntPtr CounterSigners;
        public IntPtr ChainContext;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct TrustFile
    {
        public int Size;
        public IntPtr Path;
        public IntPtr Handle;
        public IntPtr KnownSubject;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct TrustData
    {
        public int Size;
        public IntPtr PolicyCallbackData;
        public IntPtr SipClientData;
        public int UiChoice;
        public int RevocationChecks;
        public int UnionChoice;
        public IntPtr File;
        public int StateAction;
        public IntPtr StateData;
        public IntPtr UrlReference;
        public int ProvFlags;
        public int UiContext;
        public IntPtr SignatureSettings;
    }

    [LibraryImport("wintrust.dll")]
    private static partial int WinVerifyTrust(IntPtr window, ref Guid action, ref TrustData data);

    [LibraryImport("wintrust.dll")]
    private static partial IntPtr WTHelperProvDataFromStateData(IntPtr state);

    [LibraryImport("wintrust.dll")]
    private static partial IntPtr WTHelperGetProvSignerFromChain(IntPtr provider, uint signer, int counterSigner, uint counterSignerIndex);

    [LibraryImport("wintrust.dll")]
    private static partial IntPtr WTHelperGetProvCertFromChain(IntPtr signer, uint certificate);
}
