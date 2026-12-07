#nullable enable
using System;
using System.Collections.Generic;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

namespace Founderizer.Install;

/// <summary>The signer certificate and chain facts extracted from one Windows Authenticode verification
/// (<c>WinVerifyTrust</c> state data), without re-reading the file from disk.</summary>
public sealed class VerifiedSignature : IDisposable
{
    private bool disposed;

    /// <summary>Creates a verified signature record taking ownership of <paramref name="leaf"/> and
    /// <paramref name="root"/>.</summary>
    public VerifiedSignature(X509Certificate2 leaf, X509Certificate2? root, int chainLength, bool hasValidTimestamp, bool revocationChecked)
    {
        ArgumentNullException.ThrowIfNull(leaf);
        Leaf = leaf;
        Root = root;
        ChainLength = chainLength;
        HasValidTimestamp = hasValidTimestamp;
        RevocationChecked = revocationChecked;
    }

    /// <summary>The leaf (end-entity) signer certificate verified on the file.</summary>
    public X509Certificate2 Leaf { get; }

    /// <summary>The root certificate at the top of the verified chain, or null when the chain has no separate root.</summary>
    public X509Certificate2? Root { get; }

    /// <summary>The number of certificates in the verified chain (1 for a self-signed certificate; at least 2 for a CA-issued chain).</summary>
    public int ChainLength { get; }

    /// <summary>True when Windows verified a valid timestamp countersignature on the file's signature.</summary>
    public bool HasValidTimestamp { get; }

    /// <summary>True when Windows checked revocation across the whole certificate chain.</summary>
    public bool RevocationChecked { get; }

    /// <summary>Disposes <see cref="Leaf"/> and <see cref="Root"/> safely without double-disposing when both refer to the same instance.</summary>
    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        if (Root is not null && !ReferenceEquals(Root, Leaf)) Root.Dispose();
        Leaf.Dispose();
    }
}

/// <summary>Pure-BCL publisher validation rules for Authenticode builds, including Azure Artifact Signing's
/// three-day certificate rotation (pinned root, public-trust and durable identity EKUs, full subject RDN match,
/// whole-chain revocation, and timestamp requirement).</summary>
public static class PublisherPolicy
{
    /// <summary>Extended Key Usage OID for Code Signing (RFC 5280 id-kp-codeSigning: arcs 1, 3, 6, 1, 5, 5, 7, 3, 3).</summary>
    public static readonly string CodeSigningEku = string.Join('.', 1, 3, 6, 1, 5, 5, 7, 3, 3);

    /// <summary>Extended Key Usage OID for anyExtendedKeyUsage (RFC 5280: arcs 2, 5, 29, 37, 0).</summary>
    public static readonly string AnyExtendedKeyUsageEku = string.Join('.', 2, 5, 29, 37, 0);

    /// <summary>Azure Artifact Signing EKU OID prefix (arcs 1, 3, 6, 1, 4, 1, 311, 97, with trailing dot).</summary>
    public static readonly string ArtifactSigningPrefix = string.Join('.', 1, 3, 6, 1, 4, 1, 311, 97) + ".";

    /// <summary>Azure Artifact Signing Public Trust EKU OID (arcs 1, 3, 6, 1, 4, 1, 311, 97, 1, 0).</summary>
    public static readonly string ArtifactSigningPublicTrustEku = string.Join('.', 1, 3, 6, 1, 4, 1, 311, 97, 1, 0);

    /// <summary>SHA-256 digest (uppercase hex) of Microsoft Identity Verification Root Certificate Authority 2020.</summary>
    public const string MicrosoftIdentityRootSha256 = "5367F20C7ADE0E2BCA790915056D086B720C33C1FA2A2661ACF787E3292E1270";

    private static readonly byte[] MicrosoftIdentityRootSha256Bytes = Convert.FromHexString(MicrosoftIdentityRootSha256);

    /// <summary>X.509 Extended Key Usage extension OID (RFC 5280 id-ce-extKeyUsage: arcs 2, 5, 29, 37).</summary>
    private static readonly string ExtendedKeyUsageExtensionOid = string.Join('.', 2, 5, 29, 37);

    /// <summary>X.500 attribute type id-at-commonName (RFC 5280, A.1: arcs 2, 5, 4 with 3, written by its arcs as its
    /// dotted form reads like a network address).</summary>
    public static readonly string CommonNameOid = string.Join('.', 2, 5, 4, 3);

    /// <summary>X.500 attribute type id-at-organizationName (RFC 5280, A.1: arcs 2, 5, 4 with 10).</summary>
    public static readonly string OrganizationNameOid = string.Join('.', 2, 5, 4, 10);

    /// <summary>X.500 attribute type id-at-countryName (RFC 5280, A.1: arcs 2, 5, 4 with 6).</summary>
    public static readonly string CountryNameOid = string.Join('.', 2, 5, 4, 6);

    /// <summary>The signer names exactly one organisation (O) and one country (C), with no multi-valued RDNs, and they
    /// match <paramref name="organisation"/> and <paramref name="country"/> letter for letter.</summary>
    public static bool Names(X509Certificate2 signer, string organisation, string country)
    {
        ArgumentNullException.ThrowIfNull(signer);
        string? o = null, c = null;
        int os = 0, cs = 0;
        try
        {
            foreach (var part in signer.SubjectName.EnumerateRelativeDistinguishedNames())
            {
                if (part.HasMultipleElements) return false;
                var type = part.GetSingleElementType().Value;
                if (string.Equals(type, OrganizationNameOid, StringComparison.Ordinal)) { os++; o = part.GetSingleElementValue(); }
                else if (string.Equals(type, CountryNameOid, StringComparison.Ordinal)) { cs++; c = part.GetSingleElementValue(); }
            }
        }
        catch (CryptographicException)
        {
            return false;
        }
        return os == 1 && cs == 1 &&
               string.Equals(o, organisation, StringComparison.Ordinal) &&
               string.Equals(c, country, StringComparison.Ordinal);
    }

    /// <summary>True when <paramref name="root"/> matches the pinned SHA-256 digest of Microsoft Identity Verification
    /// Root Certificate Authority 2020.</summary>
    public static bool RootMatchesPin(X509Certificate2? root) =>
        RootMatchesPin(root, MicrosoftIdentityRootSha256Bytes);

    internal static bool RootMatchesPin(X509Certificate2? root, ReadOnlySpan<byte> trustedRootSha256)
    {
        if (root is null || trustedRootSha256.Length != SHA256.HashSizeInBytes) return false;
        var raw = root.RawDataMemory.Span;
        if (raw.IsEmpty) return false;
        Span<byte> digest = stackalloc byte[SHA256.HashSizeInBytes];
        if (!SHA256.TryHashData(raw, digest, out int written) || written != SHA256.HashSizeInBytes) return false;
        return CryptographicOperations.FixedTimeEquals(digest, trustedRootSha256);
    }

    /// <summary>True when <paramref name="leaf"/> carries an Extended Key Usage extension (arcs 2, 5, 29, 37) whose DER
    /// contents cannot be decoded, so policy checks fail closed without downgrading to test-certificate mode.</summary>
    public static bool HasUnreadableEku(X509Certificate2 leaf)
    {
        ArgumentNullException.ThrowIfNull(leaf);
        return HasUnreadableEku(leaf.Extensions);
    }

    internal static bool HasUnreadableEku(X509ExtensionCollection extensions)
    {
        foreach (var extension in extensions)
        {
            if (!IsEkuExtension(extension)) continue;
            if (extension is not X509EnhancedKeyUsageExtension eku) return true;
            try
            {
                _ = eku.EnhancedKeyUsages;
            }
            catch (CryptographicException)
            {
                return true;
            }
        }
        return false;
    }

    /// <summary>True when <paramref name="leaf"/> carries the Azure Artifact Signing Public Trust EKU or any EKU under
    /// <see cref="ArtifactSigningPrefix"/>. Used to ensure Artifact Signing builds never fall back to no-revocation
    /// verification or test-certificate mode.</summary>
    public static bool HasArtifactSigningEku(X509Certificate2 leaf)
    {
        ArgumentNullException.ThrowIfNull(leaf);
        return HasArtifactSigningEku(leaf.Extensions);
    }

    internal static bool HasArtifactSigningEku(X509ExtensionCollection extensions)
    {
        foreach (var extension in extensions)
        {
            if (extension is not X509EnhancedKeyUsageExtension eku) continue;
            OidCollection usages;
            try
            {
                usages = eku.EnhancedKeyUsages;
            }
            catch (CryptographicException)
            {
                continue;
            }
            foreach (var oid in usages)
            {
                if (oid.Value is { } value &&
                    (string.Equals(value, ArtifactSigningPublicTrustEku, StringComparison.Ordinal) ||
                     value.StartsWith(ArtifactSigningPrefix, StringComparison.Ordinal)))
                    return true;
            }
        }
        return false;
    }

    /// <summary>True when <paramref name="signature"/> satisfies Azure Artifact Signing structural identity rules under
    /// Microsoft Identity Verification Root Certificate Authority 2020: chain depth at least 2 with a distinct pinned
    /// root, a single valid EKU extension containing Code Signing, Public Trust, and at least one durable identity EKU
    /// (with no duplicates and no <see cref="AnyExtendedKeyUsageEku"/>), and a subject with no multi-valued RDNs and
    /// exactly one non-empty CN, O, and C.</summary>
    public static bool IsArtifactSigning(VerifiedSignature signature) =>
        IsArtifactSigning(signature, MicrosoftIdentityRootSha256Bytes);

    internal static bool IsArtifactSigning(VerifiedSignature signature, ReadOnlySpan<byte> trustedRootSha256)
    {
        ArgumentNullException.ThrowIfNull(signature);
        if (signature.Root is null || signature.ChainLength < 2) return false;
        if (SameCertificate(signature.Leaf, signature.Root)) return false;
        if (!RootMatchesPin(signature.Root, trustedRootSha256)) return false;
        if (!TryReadArtifactSigningEkus(signature.Leaf.Extensions, out _)) return false;
        return TryReadArtifactSigningSubject(signature.Leaf, out _);
    }

    /// <summary>True when <paramref name="running"/> may act as the trusted publisher reference for updates or setup.
    /// An Artifact Signing build requires whole-chain revocation and a valid timestamp; any certificate carrying an
    /// Artifact Signing EKU, chaining to the pinned root, or carrying an unreadable EKU extension that does not meet
    /// those requirements is refused rather than downgraded to test-certificate mode.</summary>
    public static bool CanRunAsReference(VerifiedSignature running) =>
        CanRunAsReference(running, MicrosoftIdentityRootSha256Bytes);

    internal static bool CanRunAsReference(VerifiedSignature running, ReadOnlySpan<byte> trustedRootSha256)
    {
        ArgumentNullException.ThrowIfNull(running);
        if (HasUnreadableEku(running.Leaf))
            return false;
        if (IsArtifactSigning(running, trustedRootSha256))
            return running.RevocationChecked && running.HasValidTimestamp;
        if (HasArtifactSigningEku(running.Leaf) || RootMatchesPin(running.Root, trustedRootSha256))
            return false;
        return true;
    }

    /// <summary>True when <paramref name="candidate"/> matches <paramref name="running"/> under the active publisher
    /// mode: Azure Artifact Signing matches pinned root, revocation, timestamp, durable identity EKU set, and full
    /// ordered Subject RDNs across three-day leaf rotations; test-certificate mode requires byte-for-byte identical leaf
    /// certificates and refuses Artifact Signing certificates, pinned-root chains, and unreadable EKU extensions.</summary>
    public static bool MatchesReference(VerifiedSignature candidate, VerifiedSignature running) =>
        MatchesReference(candidate, running, MicrosoftIdentityRootSha256Bytes);

    internal static bool MatchesReference(VerifiedSignature candidate, VerifiedSignature running, ReadOnlySpan<byte> trustedRootSha256) =>
        RefusalReason(candidate, running, trustedRootSha256) is null;

    /// <summary>Why <paramref name="candidate"/> is refused against <paramref name="running"/>, or null when it passes
    /// <see cref="MatchesReference(VerifiedSignature, VerifiedSignature)"/>.</summary>
    public static string? RefusalReason(VerifiedSignature candidate, VerifiedSignature running) =>
        RefusalReason(candidate, running, MicrosoftIdentityRootSha256Bytes);

    internal static string? RefusalReason(VerifiedSignature candidate, VerifiedSignature running, ReadOnlySpan<byte> trustedRootSha256)
    {
        ArgumentNullException.ThrowIfNull(candidate);
        ArgumentNullException.ThrowIfNull(running);
        if (!CanRunAsReference(running, trustedRootSha256))
            return "cannot be verified because this build carries no valid publisher reference";

        if (IsArtifactSigning(running, trustedRootSha256))
        {
            if (!candidate.RevocationChecked)
                return $"was not checked for whole-chain revocation (\"{candidate.Leaf.Subject}\")";
            if (!candidate.HasValidTimestamp)
                return $"carries no valid timestamp (\"{candidate.Leaf.Subject}\")";
            if (!IsArtifactSigning(candidate, trustedRootSha256))
                return $"is not signed by a trusted Azure Artifact Signing certificate (\"{candidate.Leaf.Subject}\", {candidate.Leaf.Thumbprint})";
            if (!TryReadArtifactSigningEkus(running.Leaf.Extensions, out var runningEkus) ||
                !TryReadArtifactSigningEkus(candidate.Leaf.Extensions, out var candidateEkus) ||
                !candidateEkus.SetEquals(runningEkus))
                return $"does not carry the Azure Artifact Signing identity EKU of this build (\"{candidate.Leaf.Subject}\", {candidate.Leaf.Thumbprint})";
            if (!TryReadArtifactSigningSubject(running.Leaf, out var runningRdns) ||
                !TryReadArtifactSigningSubject(candidate.Leaf, out var candidateRdns) ||
                !SubjectRdnsEqual(candidateRdns, runningRdns))
                return $"is signed by \"{candidate.Leaf.Subject}\" ({candidate.Leaf.Thumbprint}), not by the publisher subject of this build " +
                       $"(\"{running.Leaf.Subject}\")";
            return null;
        }

        if (HasUnreadableEku(candidate.Leaf))
            return $"carries an unreadable Extended Key Usage extension (\"{candidate.Leaf.Subject}\", {candidate.Leaf.Thumbprint})";
        if (HasArtifactSigningEku(candidate.Leaf) || RootMatchesPin(candidate.Root, trustedRootSha256))
            return $"carries an Azure Artifact Signing certificate (\"{candidate.Leaf.Subject}\", {candidate.Leaf.Thumbprint}), which does not match " +
                   "this non-Artifact-Signing build";
        if (!SameCertificate(candidate.Leaf, running.Leaf))
            return $"is signed by \"{candidate.Leaf.Subject}\" ({candidate.Leaf.Thumbprint}), not by the signer of this build " +
                   $"(\"{running.Leaf.Subject}\", {running.Leaf.Thumbprint})";
        return null;
    }

    private static bool SameCertificate(X509Certificate2 first, X509Certificate2 second) =>
        first.RawDataMemory.Span.SequenceEqual(second.RawDataMemory.Span);

    private static bool IsEkuExtension(X509Extension extension) =>
        extension is X509EnhancedKeyUsageExtension ||
        string.Equals(extension.Oid?.Value, ExtendedKeyUsageExtensionOid, StringComparison.Ordinal);

    internal static bool TryReadArtifactSigningEkus(X509ExtensionCollection extensions, out HashSet<string> durableEkus)
    {
        durableEkus = new HashSet<string>(StringComparer.Ordinal);
        int ekuExtensions = 0;
        bool hasCodeSigning = false;
        bool hasPublicTrust = false;
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var extension in extensions)
        {
            if (!IsEkuExtension(extension)) continue;
            ekuExtensions++;
            if (ekuExtensions > 1) return false;
            if (extension is not X509EnhancedKeyUsageExtension eku) return false;
            OidCollection usages;
            try
            {
                usages = eku.EnhancedKeyUsages;
            }
            catch (CryptographicException)
            {
                return false;
            }
            foreach (var oid in usages)
            {
                if (oid.Value is not { Length: > 0 } value) return false;
                if (!seen.Add(value)) return false;
                if (string.Equals(value, AnyExtendedKeyUsageEku, StringComparison.Ordinal)) return false;
                if (string.Equals(value, CodeSigningEku, StringComparison.Ordinal))
                    hasCodeSigning = true;
                else if (string.Equals(value, ArtifactSigningPublicTrustEku, StringComparison.Ordinal))
                    hasPublicTrust = true;
                else if (value.StartsWith(ArtifactSigningPrefix, StringComparison.Ordinal) &&
                         value.Length > ArtifactSigningPrefix.Length)
                    durableEkus.Add(value);
            }
        }
        return ekuExtensions == 1 && hasCodeSigning && hasPublicTrust && durableEkus.Count > 0;
    }

    private static bool TryReadArtifactSigningSubject(X509Certificate2 leaf, out List<(string Oid, string Value)> rdns)
    {
        rdns = new List<(string Oid, string Value)>();
        int cnCount = 0, oCount = 0, cCount = 0;
        try
        {
            foreach (var part in leaf.SubjectName.EnumerateRelativeDistinguishedNames())
            {
                if (part.HasMultipleElements) return false;
                var oid = part.GetSingleElementType().Value;
                var value = part.GetSingleElementValue();
                if (string.IsNullOrEmpty(oid) || value is null) return false;
                rdns.Add((oid, value));
                if (string.Equals(oid, CommonNameOid, StringComparison.Ordinal))
                {
                    if (string.IsNullOrWhiteSpace(value)) return false;
                    cnCount++;
                }
                else if (string.Equals(oid, OrganizationNameOid, StringComparison.Ordinal))
                {
                    if (string.IsNullOrWhiteSpace(value)) return false;
                    oCount++;
                }
                else if (string.Equals(oid, CountryNameOid, StringComparison.Ordinal))
                {
                    if (string.IsNullOrWhiteSpace(value)) return false;
                    cCount++;
                }
            }
        }
        catch (CryptographicException)
        {
            return false;
        }
        return cnCount == 1 && oCount == 1 && cCount == 1;
    }

    private static bool SubjectRdnsEqual(List<(string Oid, string Value)> first, List<(string Oid, string Value)> second)
    {
        if (first.Count != second.Count) return false;
        for (int i = 0; i < first.Count; i++)
        {
            if (!string.Equals(first[i].Oid, second[i].Oid, StringComparison.Ordinal) ||
                !string.Equals(first[i].Value, second[i].Value, StringComparison.Ordinal))
                return false;
        }
        return true;
    }
}
