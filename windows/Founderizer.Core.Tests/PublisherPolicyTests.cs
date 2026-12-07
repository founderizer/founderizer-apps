#nullable enable
using System;
using System.Collections.Generic;
using System.Formats.Asn1;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using Founderizer.Install;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>Break-first unit tests for <see cref="PublisherPolicy"/> and <see cref="VerifiedSignature"/> using
/// synthetic X.509 certificate chains, covering Azure Artifact Signing rotation, root pinning, EKU and subject rules,
/// revocation/timestamp enforcement, anti-downgrade guarantees, and test-certificate mode.</summary>
[TestClass]
public sealed class PublisherPolicyTests
{
    private static readonly string DurableIdentityEkuA = string.Join('.', 1, 3, 6, 1, 4, 1, 311, 97, 999, 42);
    private static readonly string DurableIdentityEkuB = string.Join('.', 1, 3, 6, 1, 4, 1, 311, 97, 999, 43);
    private static readonly string DurableIdentityEkuC = string.Join('.', 1, 3, 6, 1, 4, 1, 311, 97, 999, 99);
    private static readonly string PrefixWithoutDotEku = string.Join('.', 1, 3, 6, 1, 4, 1, 311, 97);
    private static readonly string SpoofedPrefixEku = string.Join('.', 1, 3, 6, 1, 4, 1, 311, 970, 1);
    private static readonly string ExtendedKeyUsageExtensionOid = string.Join('.', 2, 5, 29, 37);
    private static readonly string EcdsaWithSha256Oid = string.Join('.', 1, 2, 840, 10045, 4, 3, 2);
    private static readonly string LocalityOid = string.Join('.', 2, 5, 4, 7);
    private static readonly string StateOid = string.Join('.', 2, 5, 4, 8);
    private static readonly string OrganizationalUnitOid = string.Join('.', 2, 5, 4, 11);

    private static readonly string[] DefaultArtifactEkus =
    [
        PublisherPolicy.CodeSigningEku,
        PublisherPolicy.ArtifactSigningPublicTrustEku,
        DurableIdentityEkuA,
    ];

    /// <summary>Bug: the pinned Microsoft Identity Verification Root CA 2020 SHA-256 constant was mistyped, or the
    /// public overloads forgot to enforce the default root pin and accepted a synthetic CA root.</summary>
    [TestMethod]
    public void DefaultRootPinMatchesMicrosoftIdentityRoot2020AndRejectsSyntheticRoot()
    {
        var rootPinBytes = Convert.FromHexString(PublisherPolicy.MicrosoftIdentityRootSha256);
        Assert.HasCount(32, rootPinBytes);
        Assert.AreEqual("5367F20C7ADE0E2BCA790915056D086B720C33C1FA2A2661ACF787E3292E1270", Convert.ToHexString(rootPinBytes));
        Assert.AreEqual(string.Join('.', 1, 3, 6, 1, 5, 5, 7, 3, 3), PublisherPolicy.CodeSigningEku);
        Assert.AreEqual(string.Join('.', 2, 5, 29, 37, 0), PublisherPolicy.AnyExtendedKeyUsageEku);
        Assert.AreEqual(string.Join('.', 1, 3, 6, 1, 4, 1, 311, 97) + ".", PublisherPolicy.ArtifactSigningPrefix);
        Assert.AreEqual(string.Join('.', 1, 3, 6, 1, 4, 1, 311, 97, 1, 0), PublisherPolicy.ArtifactSigningPublicTrustEku);
        Assert.AreEqual(string.Join('.', 2, 5, 4, 3), PublisherPolicy.CommonNameOid);
        Assert.AreEqual(string.Join('.', 2, 5, 4, 10), PublisherPolicy.OrganizationNameOid);
        Assert.AreEqual(string.Join('.', 2, 5, 4, 6), PublisherPolicy.CountryNameOid);

        using var rootKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var root = CreateCa("CN=Synthetic Root CA, O=Example Trust, C=US", rootKey);
        using var leaf = CreateLeaf(Subject("Example Corp", "Example Corp", "US"), root, DefaultArtifactEkus);
        using var candidateLeaf = CreateLeaf(Subject("Example Corp", "Example Corp", "US"), root, DefaultArtifactEkus);
        using var running = new VerifiedSignature(Clone(leaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);
        using var candidate = new VerifiedSignature(Clone(candidateLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);

        Assert.IsTrue(PublisherPolicy.HasArtifactSigningEku(running.Leaf));
        Assert.IsFalse(PublisherPolicy.IsArtifactSigning(running), "default root pin must reject synthetic roots");
        Assert.IsFalse(PublisherPolicy.CanRunAsReference(running), "unpinned Artifact Signing cert must not downgrade to test-cert mode");
        Assert.IsFalse(PublisherPolicy.MatchesReference(candidate, running), "default MatchesReference must reject unpinned roots");
    }

    /// <summary>Bug: update validation compares leaf certificate bytes or thumbprints instead of Azure Artifact Signing
    /// root pin, durable identity EKU set, and full subject RDNs, breaking every update after three-day leaf rotation
    /// or intermediate CA rollover.</summary>
    [TestMethod]
    public void ArtifactSigningRotationAcceptsDifferentLeafCertsUnderSameRootIdentityEkuAndSubject()
    {
        using var rootKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var root = CreateCa("CN=Example Identity Root 2020, O=Example Trust, C=US", rootKey);
        var pin = SHA256.HashData(root.RawDataMemory.Span);

        using var inter1Key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var inter1 = CreateCa("CN=Example Signing PCA 1, O=Example Trust, C=US", inter1Key, root);
        using var inter2Key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var inter2 = CreateCa("CN=Example Signing PCA 2, O=Example Trust, C=US", inter2Key, root);

        var subject = Subject("Example Corp", "Example Corp", "US", locality: "Seattle", state: "Washington");
        using var runningLeaf = CreateLeaf(subject, inter1, DefaultArtifactEkus);
        using var rotatedLeaf = CreateLeaf(subject, inter2, DefaultArtifactEkus);
        using var directLeaf = CreateLeaf(subject, root, DefaultArtifactEkus);

        Assert.AreNotEqual(runningLeaf.Thumbprint, rotatedLeaf.Thumbprint, "rotated leaf must have a distinct thumbprint");
        Assert.IsFalse(runningLeaf.RawDataMemory.Span.SequenceEqual(rotatedLeaf.RawDataMemory.Span), "rotated leaf must have distinct bytes");

        using var running = new VerifiedSignature(Clone(runningLeaf), Clone(root), chainLength: 3, hasValidTimestamp: true, revocationChecked: true);
        using var rotated = new VerifiedSignature(Clone(rotatedLeaf), Clone(root), chainLength: 3, hasValidTimestamp: true, revocationChecked: true);
        using var direct = new VerifiedSignature(Clone(directLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);

        Assert.IsTrue(PublisherPolicy.IsArtifactSigning(running, pin));
        Assert.IsTrue(PublisherPolicy.CanRunAsReference(running, pin));
        Assert.IsTrue(PublisherPolicy.MatchesReference(rotated, running, pin));
        Assert.IsNull(PublisherPolicy.RefusalReason(rotated, running, pin));
        Assert.IsTrue(PublisherPolicy.MatchesReference(direct, running, pin));
        Assert.IsNull(PublisherPolicy.RefusalReason(direct, running, pin));
    }

    /// <summary>Bug: an Artifact Signing update or running build without a valid timestamp is accepted, allowing
    /// untimestamped three-day certificates that expire in 72 hours or lack verifiable signing time.</summary>
    [TestMethod]
    public void ArtifactSigningRejectsMissingTimestamp()
    {
        using var rootKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var root = CreateCa("CN=Example Identity Root 2020, O=Example Trust, C=US", rootKey);
        var pin = SHA256.HashData(root.RawDataMemory.Span);
        var subject = Subject("Example Corp", "Example Corp", "US");

        using var runningLeaf = CreateLeaf(subject, root, DefaultArtifactEkus);
        using var candidateLeaf = CreateLeaf(subject, root, DefaultArtifactEkus);
        using var running = new VerifiedSignature(Clone(runningLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);
        using var untimestampedCandidate = new VerifiedSignature(Clone(candidateLeaf), Clone(root), chainLength: 2, hasValidTimestamp: false, revocationChecked: true);
        using var untimestampedRunning = new VerifiedSignature(Clone(runningLeaf), Clone(root), chainLength: 2, hasValidTimestamp: false, revocationChecked: true);

        Assert.IsFalse(PublisherPolicy.MatchesReference(untimestampedCandidate, running, pin));
        StringAssert.Contains(PublisherPolicy.RefusalReason(untimestampedCandidate, running, pin), "timestamp");
        Assert.IsFalse(PublisherPolicy.CanRunAsReference(untimestampedRunning, pin));
        Assert.IsFalse(PublisherPolicy.MatchesReference(untimestampedRunning, untimestampedRunning, pin));
    }

    /// <summary>Bug: an Artifact Signing update or running build skips whole-chain revocation checking, allowing a
    /// revoked signing certificate to pass or fall back to test-certificate mode.</summary>
    [TestMethod]
    public void ArtifactSigningRejectsMissingRevocationCheck()
    {
        using var rootKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var root = CreateCa("CN=Example Identity Root 2020, O=Example Trust, C=US", rootKey);
        var pin = SHA256.HashData(root.RawDataMemory.Span);
        var subject = Subject("Example Corp", "Example Corp", "US");

        using var runningLeaf = CreateLeaf(subject, root, DefaultArtifactEkus);
        using var candidateLeaf = CreateLeaf(subject, root, DefaultArtifactEkus);
        using var running = new VerifiedSignature(Clone(runningLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);
        using var unrevokedCandidate = new VerifiedSignature(Clone(candidateLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: false);
        using var unrevokedRunning = new VerifiedSignature(Clone(runningLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: false);

        Assert.IsFalse(PublisherPolicy.MatchesReference(unrevokedCandidate, running, pin));
        StringAssert.Contains(PublisherPolicy.RefusalReason(unrevokedCandidate, running, pin), "revocation");
        Assert.IsFalse(PublisherPolicy.CanRunAsReference(unrevokedRunning, pin));
        Assert.IsFalse(PublisherPolicy.MatchesReference(unrevokedRunning, unrevokedRunning, pin));
    }

    /// <summary>Bug: a locally installed rogue CA issues a certificate with identical Subject and Azure Artifact
    /// Signing EKUs and passes validation because the root CA digest is not pinned.</summary>
    [TestMethod]
    public void ArtifactSigningRejectsDifferentRootCaEvenWithIdenticalSubjectAndEkus()
    {
        using var trustedRootKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var trustedRoot = CreateCa("CN=Example Identity Root 2020, O=Example Trust, C=US", trustedRootKey);
        var pin = SHA256.HashData(trustedRoot.RawDataMemory.Span);

        using var rogueRootKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var rogueRoot = CreateCa("CN=Example Identity Root 2020, O=Example Trust, C=US", rogueRootKey);

        var subject = Subject("Example Corp", "Example Corp", "US");
        using var runningLeaf = CreateLeaf(subject, trustedRoot, DefaultArtifactEkus);
        using var spoofedLeaf = CreateLeaf(subject, rogueRoot, DefaultArtifactEkus);

        using var running = new VerifiedSignature(Clone(runningLeaf), Clone(trustedRoot), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);
        using var spoofed = new VerifiedSignature(Clone(spoofedLeaf), Clone(rogueRoot), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);

        Assert.IsFalse(PublisherPolicy.IsArtifactSigning(spoofed, pin));
        Assert.IsFalse(PublisherPolicy.CanRunAsReference(spoofed, pin), "spoofed Artifact Signing cert must not fall back to test-cert mode");
        Assert.IsFalse(PublisherPolicy.MatchesReference(spoofed, running, pin));
        Assert.IsNotNull(PublisherPolicy.RefusalReason(spoofed, running, pin));
    }

    /// <summary>Bug: a self-signed certificate (chain length 1, or a degenerate length-2 chain where leaf equals root)
    /// passes Artifact Signing validation when pinned to its own hash.</summary>
    [TestMethod]
    public void ArtifactSigningRejectsSelfSignedChainEvenWhenLeafMatchesPinnedRootHash()
    {
        using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var selfSigned = CreateSelfSignedLeaf(Subject("Example Corp", "Example Corp", "US"), key, DefaultArtifactEkus);
        var selfPin = SHA256.HashData(selfSigned.RawDataMemory.Span);

        using var depthOneNullRoot = new VerifiedSignature(Clone(selfSigned), root: null, chainLength: 1, hasValidTimestamp: true, revocationChecked: true);
        using var shared = Clone(selfSigned);
        using var depthOneSameRoot = new VerifiedSignature(shared, shared, chainLength: 1, hasValidTimestamp: true, revocationChecked: true);
        using var depthTwoSameCert = new VerifiedSignature(Clone(selfSigned), Clone(selfSigned), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);

        Assert.IsFalse(PublisherPolicy.IsArtifactSigning(depthOneNullRoot, selfPin));
        Assert.IsFalse(PublisherPolicy.CanRunAsReference(depthOneNullRoot, selfPin));
        Assert.IsFalse(PublisherPolicy.IsArtifactSigning(depthOneSameRoot, selfPin));
        Assert.IsFalse(PublisherPolicy.CanRunAsReference(depthOneSameRoot, selfPin));
        Assert.IsFalse(PublisherPolicy.IsArtifactSigning(depthTwoSameCert, selfPin));
        Assert.IsFalse(PublisherPolicy.CanRunAsReference(depthTwoSameCert, selfPin));
    }

    /// <summary>Bug: EKU validation accepts another publisher's durable identity EKU, an extra or missing durable EKU,
    /// or a certificate missing the Code Signing EKU, Public Trust EKU, or durable identity EKU.</summary>
    [TestMethod]
    public void ArtifactSigningRejectsMismatchedExtraOrMissingEkus()
    {
        using var rootKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var root = CreateCa("CN=Example Identity Root 2020, O=Example Trust, C=US", rootKey);
        var pin = SHA256.HashData(root.RawDataMemory.Span);
        var subject = Subject("Example Corp", "Example Corp", "US");

        using var runningLeaf = CreateLeaf(subject, root, DefaultArtifactEkus);
        using var running = new VerifiedSignature(Clone(runningLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);

        // Different durable identity EKU, extra durable EKU, missing durable EKU, missing Public Trust EKU, missing Code Signing EKU, no EKU extension.
        string[]?[] badEkuSets =
        [
            [PublisherPolicy.CodeSigningEku, PublisherPolicy.ArtifactSigningPublicTrustEku, DurableIdentityEkuB],
            [PublisherPolicy.CodeSigningEku, PublisherPolicy.ArtifactSigningPublicTrustEku, DurableIdentityEkuA, DurableIdentityEkuB],
            [PublisherPolicy.CodeSigningEku, PublisherPolicy.ArtifactSigningPublicTrustEku],
            [PublisherPolicy.CodeSigningEku, DurableIdentityEkuA],
            [PublisherPolicy.ArtifactSigningPublicTrustEku, DurableIdentityEkuA],
            [PublisherPolicy.CodeSigningEku],
            null,
        ];

        foreach (var ekus in badEkuSets)
        {
            using var badLeaf = CreateLeaf(subject, root, ekus);
            using var candidate = new VerifiedSignature(Clone(badLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);
            Assert.IsFalse(PublisherPolicy.MatchesReference(candidate, running, pin), $"EKUs [{string.Join(", ", ekus ?? Array.Empty<string>())}] must be refused");
            Assert.IsNotNull(PublisherPolicy.RefusalReason(candidate, running, pin));
        }

        // Any certificate with an Artifact Signing EKU that is missing Code Signing, Public Trust, or durable EKU must also fail CanRunAsReference.
        foreach (var brokenArtifactEkus in new[]
        {
            new[] { PublisherPolicy.CodeSigningEku, PublisherPolicy.ArtifactSigningPublicTrustEku },
            new[] { PublisherPolicy.CodeSigningEku, DurableIdentityEkuA },
            new[] { PublisherPolicy.ArtifactSigningPublicTrustEku, DurableIdentityEkuA },
        })
        {
            using var brokenLeaf = CreateLeaf(subject, root, brokenArtifactEkus);
            using var brokenSig = new VerifiedSignature(Clone(brokenLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);
            Assert.IsTrue(PublisherPolicy.HasArtifactSigningEku(brokenSig.Leaf));
            Assert.IsFalse(PublisherPolicy.IsArtifactSigning(brokenSig, pin));
            Assert.IsFalse(PublisherPolicy.CanRunAsReference(brokenSig, pin), "malformed Artifact Signing cert must never downgrade to test-cert mode");
        }

        // Exact set equality when multiple durable identity EKUs are present in a different order.
        using var multiRunLeaf = CreateLeaf(subject, root, [PublisherPolicy.CodeSigningEku, PublisherPolicy.ArtifactSigningPublicTrustEku, DurableIdentityEkuA, DurableIdentityEkuC]);
        using var multiCandLeaf = CreateLeaf(subject, root, [PublisherPolicy.CodeSigningEku, PublisherPolicy.ArtifactSigningPublicTrustEku, DurableIdentityEkuC, DurableIdentityEkuA]);
        using var subsetCandLeaf = CreateLeaf(subject, root, [PublisherPolicy.CodeSigningEku, PublisherPolicy.ArtifactSigningPublicTrustEku, DurableIdentityEkuA]);
        using var multiRun = new VerifiedSignature(Clone(multiRunLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);
        using var multiCand = new VerifiedSignature(Clone(multiCandLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);
        using var subsetCand = new VerifiedSignature(Clone(subsetCandLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);

        Assert.IsTrue(PublisherPolicy.MatchesReference(multiCand, multiRun, pin), "identical durable EKU set in another order must match");
        Assert.IsFalse(PublisherPolicy.MatchesReference(subsetCand, multiRun, pin), "missing one durable EKU from the running set must be refused");
    }

    /// <summary>Bug: EKU validation accepts <c>anyExtendedKeyUsage</c>, duplicate OIDs in one EKU extension, multiple
    /// EKU extensions on one certificate, spoofed OID prefixes (<c>97</c> without sub-arc or <c>970</c>), or throws /
    /// downgrades to test-cert mode on an unreadable EKU extension.</summary>
    [TestMethod]
    public void ArtifactSigningRejectsAnyEkuDuplicateOidsMultipleEkuExtensionsPrefixBoundariesAndUnreadableEkus()
    {
        using var rootKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var root = CreateCa("CN=Example Identity Root 2020, O=Example Trust, C=US", rootKey);
        var pin = SHA256.HashData(root.RawDataMemory.Span);
        var subject = Subject("Example Corp", "Example Corp", "US");

        using var runningLeaf = CreateLeaf(subject, root, DefaultArtifactEkus);
        using var running = new VerifiedSignature(Clone(runningLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);

        // 1. anyExtendedKeyUsage both replacing CodeSigningEku and alongside the full Artifact Signing EKU set.
        foreach (var (label, ekus) in new (string, string[])[]
        {
            ("anyExtendedKeyUsage replacing CodeSigning", [PublisherPolicy.AnyExtendedKeyUsageEku, PublisherPolicy.ArtifactSigningPublicTrustEku, DurableIdentityEkuA]),
            ("anyExtendedKeyUsage alongside valid EKUs", [PublisherPolicy.CodeSigningEku, PublisherPolicy.AnyExtendedKeyUsageEku, PublisherPolicy.ArtifactSigningPublicTrustEku, DurableIdentityEkuA]),
        })
        {
            using var badLeaf = CreateLeaf(subject, root, ekus);
            using var sig = new VerifiedSignature(Clone(badLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);
            Assert.IsFalse(PublisherPolicy.IsArtifactSigning(sig, pin), label);
            Assert.IsFalse(PublisherPolicy.CanRunAsReference(sig, pin), label + " must never downgrade to test-cert mode");
            Assert.IsFalse(PublisherPolicy.MatchesReference(sig, running, pin), label);
        }

        // 2. Duplicate OIDs inside a single EKU extension (built directly in DER so duplicates are preserved verbatim).
        foreach (var (label, ekus) in new (string, string[])[]
        {
            ("duplicate CodeSigningEku", [PublisherPolicy.CodeSigningEku, PublisherPolicy.CodeSigningEku, PublisherPolicy.ArtifactSigningPublicTrustEku, DurableIdentityEkuA]),
            ("duplicate ArtifactSigningPublicTrustEku", [PublisherPolicy.CodeSigningEku, PublisherPolicy.ArtifactSigningPublicTrustEku, PublisherPolicy.ArtifactSigningPublicTrustEku, DurableIdentityEkuA]),
            ("duplicate durable identity EKU", [PublisherPolicy.CodeSigningEku, PublisherPolicy.ArtifactSigningPublicTrustEku, DurableIdentityEkuA, DurableIdentityEkuA]),
        })
        {
            using var dupLeaf = CreateRawSignedCert(subject, root, rootKey, (ExtendedKeyUsageExtensionOid, EncodeEkuDer(ekus)));
            using var sig = new VerifiedSignature(Clone(dupLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);
            Assert.IsFalse(PublisherPolicy.IsArtifactSigning(sig, pin), label);
            Assert.IsFalse(PublisherPolicy.CanRunAsReference(sig, pin), label + " must never downgrade to test-cert mode");
            Assert.IsFalse(PublisherPolicy.MatchesReference(sig, running, pin), label);
        }

        // 3. OID prefix-spoofing boundaries: exact prefix without sub-arc (..311.97) and sibling arc (..311.970.1).
        foreach (var (label, spoofedOid) in new[]
        {
            ("prefix without trailing dot/sub-arc", PrefixWithoutDotEku),
            ("sibling arc 970.1", SpoofedPrefixEku),
        })
        {
            using var onlySpoofed = CreateLeaf(subject, root, [PublisherPolicy.CodeSigningEku, spoofedOid]);
            Assert.IsFalse(PublisherPolicy.HasArtifactSigningEku(onlySpoofed), $"{label} must not trigger HasArtifactSigningEku");

            using var withPublicTrust = CreateLeaf(subject, root, [PublisherPolicy.CodeSigningEku, PublisherPolicy.ArtifactSigningPublicTrustEku, spoofedOid]);
            using var sig = new VerifiedSignature(Clone(withPublicTrust), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);
            Assert.IsFalse(PublisherPolicy.IsArtifactSigning(sig, pin), $"{label} must not satisfy durable identity EKU requirement");
            Assert.IsFalse(PublisherPolicy.CanRunAsReference(sig, pin), $"{label} with Public Trust EKU must not downgrade");
            Assert.IsFalse(PublisherPolicy.MatchesReference(sig, running, pin), label);
        }

        // 4. Multiple EKU extensions on one certificate: must fail TryReadArtifactSigningEkus and never downgrade when either carries an Artifact Signing EKU.
        var splitExtensions = new X509ExtensionCollection
        {
            new X509EnhancedKeyUsageExtension(new OidCollection { new Oid(PublisherPolicy.CodeSigningEku, null) }, critical: false),
            new X509EnhancedKeyUsageExtension(new OidCollection { new Oid(PublisherPolicy.ArtifactSigningPublicTrustEku, null), new Oid(DurableIdentityEkuA, null) }, critical: false),
        };
        Assert.IsFalse(PublisherPolicy.TryReadArtifactSigningEkus(splitExtensions, out _), "split EKU across two extensions must be rejected");
        Assert.IsTrue(PublisherPolicy.HasArtifactSigningEku(splitExtensions), "Artifact Signing EKU in second extension must still block downgrade");

        var doubledExtensions = new X509ExtensionCollection
        {
            new X509EnhancedKeyUsageExtension(new OidCollection { new Oid(PublisherPolicy.CodeSigningEku, null), new Oid(PublisherPolicy.ArtifactSigningPublicTrustEku, null), new Oid(DurableIdentityEkuA, null) }, critical: false),
            new X509EnhancedKeyUsageExtension(new OidCollection { new Oid(PublisherPolicy.CodeSigningEku, null), new Oid(PublisherPolicy.ArtifactSigningPublicTrustEku, null), new Oid(DurableIdentityEkuA, null) }, critical: false),
        };
        Assert.IsFalse(PublisherPolicy.TryReadArtifactSigningEkus(doubledExtensions, out _), "duplicate EKU extensions must be rejected");
        Assert.IsTrue(PublisherPolicy.HasArtifactSigningEku(doubledExtensions));

        // Also verify full certificate handling when the platform X.509 loader accepts duplicate EKU extensions in DER.
        if (TryCreateRawSignedCert(subject, root, rootKey,
                (ExtendedKeyUsageExtensionOid, EncodeEkuDer(PublisherPolicy.CodeSigningEku)),
                (ExtendedKeyUsageExtensionOid, EncodeEkuDer(PublisherPolicy.ArtifactSigningPublicTrustEku, DurableIdentityEkuA))) is { } multiExtLeaf)
        {
            using (multiExtLeaf)
            using (var multiExtSig = new VerifiedSignature(Clone(multiExtLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true))
            {
                Assert.IsFalse(PublisherPolicy.IsArtifactSigning(multiExtSig, pin));
                Assert.IsFalse(PublisherPolicy.CanRunAsReference(multiExtSig, pin));
                Assert.IsFalse(PublisherPolicy.MatchesReference(multiExtSig, running, pin));
            }
        }

        // 5. Corrupt / unreadable EKU extension: must fail closed without throwing and never downgrade to test-cert mode.
        var corruptDer = new byte[] { 0xFF, 0x01, 0x02 };
        var corruptTypedExtensions = new X509ExtensionCollection
        {
            new X509EnhancedKeyUsageExtension(new AsnEncodedData(new Oid(ExtendedKeyUsageExtensionOid, null), corruptDer), critical: false),
        };
        Assert.IsTrue(PublisherPolicy.HasUnreadableEku(corruptTypedExtensions));
        Assert.IsFalse(PublisherPolicy.TryReadArtifactSigningEkus(corruptTypedExtensions, out _));
        Assert.IsFalse(PublisherPolicy.HasArtifactSigningEku(corruptTypedExtensions));

        var corruptRawExtensions = new X509ExtensionCollection
        {
            new X509Extension(new Oid(ExtendedKeyUsageExtensionOid, null), corruptDer, critical: false),
        };
        Assert.IsTrue(PublisherPolicy.HasUnreadableEku(corruptRawExtensions));
        Assert.IsFalse(PublisherPolicy.TryReadArtifactSigningEkus(corruptRawExtensions, out _));

        if (TryCreateRawSignedCert(subject, root, rootKey, (ExtendedKeyUsageExtensionOid, corruptDer)) is { } corruptLeaf)
        {
            using (corruptLeaf)
            using (var corruptSig = new VerifiedSignature(Clone(corruptLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true))
            using (var testKey = ECDsa.Create(ECCurve.NamedCurves.nistP256))
            using (var testLeaf = CreateSelfSignedLeaf(subject, testKey, [PublisherPolicy.CodeSigningEku]))
            using (var testRunning = new VerifiedSignature(Clone(testLeaf), root: null, chainLength: 1, hasValidTimestamp: false, revocationChecked: false))
            {
                Assert.IsTrue(PublisherPolicy.HasUnreadableEku(corruptSig.Leaf));
                Assert.IsFalse(PublisherPolicy.IsArtifactSigning(corruptSig, pin));
                Assert.IsFalse(PublisherPolicy.CanRunAsReference(corruptSig, pin));
                Assert.IsFalse(PublisherPolicy.MatchesReference(corruptSig, running, pin));
                Assert.IsFalse(PublisherPolicy.MatchesReference(corruptSig, testRunning, pin));
            }
        }
    }

    /// <summary>Bug: a certificate chaining to the pinned Microsoft Identity Verification Root CA 2020 without
    /// Artifact Signing EKUs silently downgrades to test-certificate mode or passes as a test-cert candidate.</summary>
    [TestMethod]
    public void PinnedRootWithoutArtifactSigningEkusRefusesDowngradeToTestCertMode()
    {
        using var rootKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var root = CreateCa("CN=Example Identity Root 2020, O=Example Trust, C=US", rootKey);
        var pin = SHA256.HashData(root.RawDataMemory.Span);
        var subject = Subject("Example Corp", "Example Corp", "US");

        using var testKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var testLeaf = CreateSelfSignedLeaf(subject, testKey, [PublisherPolicy.CodeSigningEku]);
        using var testRunning = new VerifiedSignature(Clone(testLeaf), root: null, chainLength: 1, hasValidTimestamp: false, revocationChecked: false);

        foreach (var ekus in new string[]?[] { [PublisherPolicy.CodeSigningEku], null })
        {
            using var pinnedLeaf = CreateLeaf(subject, root, ekus);
            using var pinnedSig = new VerifiedSignature(Clone(pinnedLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);
            using var pinnedUnrevoked = new VerifiedSignature(Clone(pinnedLeaf), Clone(root), chainLength: 2, hasValidTimestamp: false, revocationChecked: false);

            Assert.IsFalse(PublisherPolicy.HasArtifactSigningEku(pinnedSig.Leaf));
            Assert.IsTrue(PublisherPolicy.RootMatchesPin(pinnedSig.Root, pin));
            Assert.IsFalse(PublisherPolicy.IsArtifactSigning(pinnedSig, pin));
            Assert.IsFalse(PublisherPolicy.CanRunAsReference(pinnedSig, pin), "pinned root without Artifact Signing EKUs must not downgrade to test-cert mode");
            Assert.IsFalse(PublisherPolicy.CanRunAsReference(pinnedUnrevoked, pin));
            Assert.IsFalse(PublisherPolicy.MatchesReference(pinnedSig, pinnedSig, pin));
            Assert.IsFalse(PublisherPolicy.MatchesReference(pinnedSig, testRunning, pin), "test-cert running build must refuse pinned-root candidate");
        }
    }

    /// <summary>Bug: subject validation compares only O/C, ignores case, allows extra or reordered RDNs, accepts
    /// empty/missing/duplicate CN/O/C, or accepts multi-valued RDNs.</summary>
    [TestMethod]
    public void ArtifactSigningRejectsSubjectDifferencesExtraRdnsReorderingAndMultiValuedRdns()
    {
        using var rootKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var root = CreateCa("CN=Example Identity Root 2020, O=Example Trust, C=US", rootKey);
        var pin = SHA256.HashData(root.RawDataMemory.Span);

        var baseSubject = Subject("Example Corp", "Example Corp", "US");
        using var runningLeaf = CreateLeaf(baseSubject, root, DefaultArtifactEkus);
        using var running = new VerifiedSignature(Clone(runningLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);

        (string Label, X500DistinguishedName Subject)[] mismatchedSubjects =
        [
            ("different O", Subject("Example Corp", "Other Corp", "US")),
            ("different C", Subject("Example Corp", "Example Corp", "CA")),
            ("different CN", Subject("Other Corp", "Example Corp", "US")),
            ("case difference in CN", Subject("example corp", "Example Corp", "US")),
            ("case difference in O", Subject("Example Corp", "example corp", "US")),
            ("case difference in C", Subject("Example Corp", "Example Corp", "us")),
            ("trailing space in CN", Subject("Example Corp ", "Example Corp", "US")),
            ("leading space in CN", Subject(" Example Corp", "Example Corp", "US")),
            ("trailing space in O", Subject("Example Corp", "Example Corp ", "US")),
            ("extra RDN", Subject("Example Corp", "Example Corp", "US", organizationalUnit: "Extra")),
            ("reordered RDNs", BuildRdns((PublisherPolicy.CountryNameOid, "US"), (PublisherPolicy.OrganizationNameOid, "Example Corp"), (PublisherPolicy.CommonNameOid, "Example Corp"))),
            ("multi-valued CN+O RDN", BuildMultiValuedCnOrgSubject("Example Corp", "Example Corp", "US")),
            ("multi-valued extra RDN", BuildSubjectWithMultiValuedExtraRdn("Example Corp", "Example Corp", "US")),
            ("non-string OCTET STRING RDN", BuildSubjectWithNonStringRdn("Example Corp", "Example Corp", "US")),
        ];

        foreach (var (label, badSubject) in mismatchedSubjects)
        {
            using var badLeaf = CreateLeaf(badSubject, root, DefaultArtifactEkus);
            using var candidate = new VerifiedSignature(Clone(badLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);
            Assert.IsFalse(PublisherPolicy.MatchesReference(candidate, running, pin), $"Subject case '{label}' must be refused");
            Assert.IsNotNull(PublisherPolicy.RefusalReason(candidate, running, pin), label);
        }

        // Structural subject failures (missing/duplicate/empty CN/O/C, non-string RDN, or multi-valued RDN) must fail IsArtifactSigning and CanRunAsReference.
        (string Label, X500DistinguishedName Subject)[] invalidStructuralSubjects =
        [
            ("missing CN", BuildRdns((PublisherPolicy.OrganizationNameOid, "Example Corp"), (PublisherPolicy.CountryNameOid, "US"))),
            ("missing O", BuildRdns((PublisherPolicy.CommonNameOid, "Example Corp"), (PublisherPolicy.CountryNameOid, "US"))),
            ("missing C", BuildRdns((PublisherPolicy.CommonNameOid, "Example Corp"), (PublisherPolicy.OrganizationNameOid, "Example Corp"))),
            ("duplicate O", BuildRdns((PublisherPolicy.CommonNameOid, "Example Corp"), (PublisherPolicy.OrganizationNameOid, "Example Corp"), (PublisherPolicy.OrganizationNameOid, "Second Corp"), (PublisherPolicy.CountryNameOid, "US"))),
            ("duplicate CN", BuildRdns((PublisherPolicy.CommonNameOid, "Example Corp"), (PublisherPolicy.CommonNameOid, "Second CN"), (PublisherPolicy.OrganizationNameOid, "Example Corp"), (PublisherPolicy.CountryNameOid, "US"))),
            ("duplicate C", BuildRdns((PublisherPolicy.CommonNameOid, "Example Corp"), (PublisherPolicy.OrganizationNameOid, "Example Corp"), (PublisherPolicy.CountryNameOid, "US"), (PublisherPolicy.CountryNameOid, "CA"))),
            ("empty CN", BuildRdns((PublisherPolicy.CommonNameOid, ""), (PublisherPolicy.OrganizationNameOid, "Example Corp"), (PublisherPolicy.CountryNameOid, "US"))),
            ("whitespace O", BuildRdns((PublisherPolicy.CommonNameOid, "Example Corp"), (PublisherPolicy.OrganizationNameOid, "   "), (PublisherPolicy.CountryNameOid, "US"))),
            ("empty C", BuildRdns((PublisherPolicy.CommonNameOid, "Example Corp"), (PublisherPolicy.OrganizationNameOid, "Example Corp"), (PublisherPolicy.CountryNameOid, ""))),
            ("whitespace C", BuildRdns((PublisherPolicy.CommonNameOid, "Example Corp"), (PublisherPolicy.OrganizationNameOid, "Example Corp"), (PublisherPolicy.CountryNameOid, "  "))),
            ("non-string OCTET STRING RDN", BuildSubjectWithNonStringRdn("Example Corp", "Example Corp", "US")),
            ("multi-valued CN+O", BuildMultiValuedCnOrgSubject("Example Corp", "Example Corp", "US")),
            ("multi-valued extra RDN", BuildSubjectWithMultiValuedExtraRdn("Example Corp", "Example Corp", "US")),
        ];

        foreach (var (label, invalidSubject) in invalidStructuralSubjects)
        {
            using var invalidLeaf = CreateLeaf(invalidSubject, root, DefaultArtifactEkus);
            using var sig = new VerifiedSignature(Clone(invalidLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);
            Assert.IsFalse(PublisherPolicy.IsArtifactSigning(sig, pin), $"Structurally invalid subject '{label}' must fail IsArtifactSigning");
            Assert.IsFalse(PublisherPolicy.CanRunAsReference(sig, pin), $"Structurally invalid Artifact Signing cert '{label}' must fail CanRunAsReference");
        }

        // PublisherPolicy.Names must also refuse multi-valued RDNs.
        using var multiLeaf = CreateLeaf(BuildMultiValuedCnOrgSubject("Example Corp", "Example Corp", "US"), root, DefaultArtifactEkus);
        Assert.IsFalse(PublisherPolicy.Names(multiLeaf, "Example Corp", "US"), "Names must refuse multi-valued RDNs");
        Assert.IsTrue(PublisherPolicy.Names(runningLeaf, "Example Corp", "US"));
    }

    /// <summary>Bug: an Artifact Signing running build accepts a test-cert update (downgrade), or a test-cert running
    /// build accepts an Artifact Signing certificate (cross-mode confusion).</summary>
    [TestMethod]
    public void CrossModeDowngradeFromArtifactSigningAndUpgradeFromTestCertAreBothRefused()
    {
        using var rootKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var root = CreateCa("CN=Example Identity Root 2020, O=Example Trust, C=US", rootKey);
        var pin = SHA256.HashData(root.RawDataMemory.Span);
        var subject = Subject("Example Corp", "Example Corp", "US");

        using var artifactLeaf = CreateLeaf(subject, root, DefaultArtifactEkus);
        using var testKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var testLeaf = CreateSelfSignedLeaf(subject, testKey, [PublisherPolicy.CodeSigningEku]);

        using var artifactSig = new VerifiedSignature(Clone(artifactLeaf), Clone(root), chainLength: 2, hasValidTimestamp: true, revocationChecked: true);
        using var testSig = new VerifiedSignature(Clone(testLeaf), root: null, chainLength: 1, hasValidTimestamp: false, revocationChecked: false);
        using var testSigTimestamped = new VerifiedSignature(Clone(testLeaf), root: null, chainLength: 1, hasValidTimestamp: true, revocationChecked: true);

        Assert.IsFalse(PublisherPolicy.MatchesReference(testSig, artifactSig, pin), "Artifact Signing must refuse test-cert downgrade");
        Assert.IsFalse(PublisherPolicy.MatchesReference(testSigTimestamped, artifactSig, pin), "Artifact Signing must refuse timestamped test-cert downgrade");
        Assert.IsFalse(PublisherPolicy.MatchesReference(artifactSig, testSig, pin), "test-cert mode must refuse Artifact Signing candidate");
        StringAssert.Contains(PublisherPolicy.RefusalReason(artifactSig, testSig, pin), "Azure Artifact Signing");
    }

    /// <summary>Bug: test-certificate mode requires revocation/timestamp (breaking build-VM self-signed builds without
    /// a CRL) or matches by Subject instead of exact certificate bytes (accepting a different certificate with the same
    /// Subject).</summary>
    [TestMethod]
    public void TestCertModeRequiresExactLeafBytesWithoutRequiringTimestampOrRevocation()
    {
        var subject = Subject("Example Corp", "Example Corp", "US");
        using var key1 = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var cert1 = CreateSelfSignedLeaf(subject, key1, [PublisherPolicy.CodeSigningEku]);
        using var key2 = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var cert2 = CreateSelfSignedLeaf(subject, key2, [PublisherPolicy.CodeSigningEku]);

        using var running = new VerifiedSignature(Clone(cert1), root: null, chainLength: 1, hasValidTimestamp: false, revocationChecked: false);
        using var sameCandidate = new VerifiedSignature(Clone(cert1), root: null, chainLength: 1, hasValidTimestamp: false, revocationChecked: false);
        using var differentCandidate = new VerifiedSignature(Clone(cert2), root: null, chainLength: 1, hasValidTimestamp: true, revocationChecked: true);

        Assert.IsFalse(PublisherPolicy.HasArtifactSigningEku(running.Leaf));
        Assert.IsFalse(PublisherPolicy.IsArtifactSigning(running));
        Assert.IsTrue(PublisherPolicy.CanRunAsReference(running));
        Assert.IsTrue(PublisherPolicy.MatchesReference(sameCandidate, running));
        Assert.IsNull(PublisherPolicy.RefusalReason(sameCandidate, running));
        Assert.IsFalse(PublisherPolicy.MatchesReference(differentCandidate, running));
        StringAssert.Contains(PublisherPolicy.RefusalReason(differentCandidate, running), "not by the signer of this build");
    }

    /// <summary>Bug: disposing a <see cref="VerifiedSignature"/> whose <see cref="VerifiedSignature.Leaf"/> and
    /// <see cref="VerifiedSignature.Root"/> reference the same certificate object double-disposes or throws, or
    /// calling <see cref="VerifiedSignature.Dispose"/> twice throws.</summary>
    [TestMethod]
    public void VerifiedSignatureDisposeHandlesSharedLeafAndRootAndMultipleCallsSafely()
    {
        using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var cert = CreateSelfSignedLeaf(Subject("Example Corp", "Example Corp", "US"), key, [PublisherPolicy.CodeSigningEku]);
        var shared = Clone(cert);
        var signature = new VerifiedSignature(shared, shared, chainLength: 1, hasValidTimestamp: false, revocationChecked: false);
        signature.Dispose();
        signature.Dispose();
    }

    private static X509Certificate2 Clone(X509Certificate2 cert) =>
        X509CertificateLoader.LoadCertificate(cert.RawDataMemory.Span);

    private static X509Certificate2 CreateCa(string subject, ECDsa key, X509Certificate2? issuer = null)
    {
        var request = new CertificateRequest(subject, key, HashAlgorithmName.SHA256);
        request.CertificateExtensions.Add(new X509BasicConstraintsExtension(certificateAuthority: true, hasPathLengthConstraint: false, pathLengthConstraint: 0, critical: true));
        request.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.KeyCertSign | X509KeyUsageFlags.CrlSign, critical: true));
        var now = DateTimeOffset.UtcNow;
        if (issuer is null)
            return request.CreateSelfSigned(now.AddDays(-2), now.AddDays(30));
        using var issued = request.Create(issuer, now.AddDays(-1), now.AddDays(15), PositiveSerial());
        return issued.CopyWithPrivateKey(key);
    }

    private static X509Certificate2 CreateLeaf(X500DistinguishedName subject, X509Certificate2 issuer, string[]? ekus)
    {
        using var leafKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var request = new CertificateRequest(subject, leafKey, HashAlgorithmName.SHA256);
        request.CertificateExtensions.Add(new X509BasicConstraintsExtension(certificateAuthority: false, hasPathLengthConstraint: false, pathLengthConstraint: 0, critical: true));
        request.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.DigitalSignature, critical: true));
        AddEkus(request, ekus);
        var now = DateTimeOffset.UtcNow;
        return request.Create(issuer, now.AddHours(-12), now.AddDays(3), PositiveSerial());
    }

    private static X509Certificate2 CreateSelfSignedLeaf(X500DistinguishedName subject, ECDsa key, string[]? ekus)
    {
        var request = new CertificateRequest(subject, key, HashAlgorithmName.SHA256);
        request.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.DigitalSignature, critical: true));
        AddEkus(request, ekus);
        var now = DateTimeOffset.UtcNow;
        return request.CreateSelfSigned(now.AddDays(-1), now.AddDays(3));
    }

    private static void AddEkus(CertificateRequest request, string[]? ekus)
    {
        if (ekus is null) return;
        var oids = new OidCollection();
        foreach (var oid in ekus) oids.Add(new Oid(oid, null));
        request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(oids, critical: false));
    }

    private static byte[] PositiveSerial()
    {
        var serial = RandomNumberGenerator.GetBytes(16);
        serial[0] &= 0x7F;
        if (serial[0] == 0) serial[0] = 1;
        return serial;
    }

    private static X500DistinguishedName Subject(
        string commonName,
        string organization,
        string country,
        string? locality = null,
        string? state = null,
        string? organizationalUnit = null)
    {
        var parts = new List<(string Oid, string Value)>
        {
            (PublisherPolicy.CommonNameOid, commonName),
            (PublisherPolicy.OrganizationNameOid, organization),
        };
        if (organizationalUnit is not null) parts.Add((OrganizationalUnitOid, organizationalUnit));
        if (locality is not null) parts.Add((LocalityOid, locality));
        if (state is not null) parts.Add((StateOid, state));
        parts.Add((PublisherPolicy.CountryNameOid, country));
        return BuildRdns(parts.ToArray());
    }

    private static X500DistinguishedName BuildRdns(params (string Oid, string Value)[] rdns)
    {
        var writer = new AsnWriter(AsnEncodingRules.DER);
        using (writer.PushSequence())
        {
            foreach (var (oid, value) in rdns)
            {
                using (writer.PushSetOf())
                {
                    WriteAttribute(writer, oid, value);
                }
            }
        }
        return new X500DistinguishedName(writer.Encode());
    }

    private static X500DistinguishedName BuildMultiValuedCnOrgSubject(string commonName, string organization, string country)
    {
        var writer = new AsnWriter(AsnEncodingRules.DER);
        using (writer.PushSequence())
        {
            using (writer.PushSetOf())
            {
                WriteAttribute(writer, PublisherPolicy.CommonNameOid, commonName);
                WriteAttribute(writer, PublisherPolicy.OrganizationNameOid, organization);
            }
            using (writer.PushSetOf())
            {
                WriteAttribute(writer, PublisherPolicy.CountryNameOid, country);
            }
        }
        return new X500DistinguishedName(writer.Encode());
    }

    private static X500DistinguishedName BuildSubjectWithMultiValuedExtraRdn(string commonName, string organization, string country)
    {
        var writer = new AsnWriter(AsnEncodingRules.DER);
        using (writer.PushSequence())
        {
            using (writer.PushSetOf()) WriteAttribute(writer, PublisherPolicy.CommonNameOid, commonName);
            using (writer.PushSetOf()) WriteAttribute(writer, PublisherPolicy.OrganizationNameOid, organization);
            using (writer.PushSetOf()) WriteAttribute(writer, PublisherPolicy.CountryNameOid, country);
            using (writer.PushSetOf())
            {
                WriteAttribute(writer, LocalityOid, "Seattle");
                WriteAttribute(writer, OrganizationalUnitOid, "Unit");
            }
        }
        return new X500DistinguishedName(writer.Encode());
    }

    private static X509Certificate2 CreateRawSignedCert(
        X500DistinguishedName subject,
        X509Certificate2 issuer,
        ECDsa issuerKey,
        params (string Oid, byte[] RawValue)[] extensions) =>
        X509CertificateLoader.LoadCertificate(BuildRawSignedCertDer(subject, issuer, issuerKey, extensions));

    private static X509Certificate2? TryCreateRawSignedCert(
        X500DistinguishedName subject,
        X509Certificate2 issuer,
        ECDsa issuerKey,
        params (string Oid, byte[] RawValue)[] extensions)
    {
        try
        {
            return CreateRawSignedCert(subject, issuer, issuerKey, extensions);
        }
        catch (CryptographicException)
        {
            return null;
        }
    }

    private static byte[] BuildRawSignedCertDer(
        X500DistinguishedName subject,
        X509Certificate2 issuer,
        ECDsa issuerKey,
        params (string Oid, byte[] RawValue)[] extensions)
    {
        using var leafKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var now = DateTimeOffset.UtcNow;
        var tbs = new AsnWriter(AsnEncodingRules.DER);
        using (tbs.PushSequence())
        {
            using (tbs.PushSequence(new Asn1Tag(TagClass.ContextSpecific, 0, isConstructed: true)))
                tbs.WriteInteger(2); // v3
            tbs.WriteInteger(RandomNumberGenerator.GetInt32(1, int.MaxValue));
            using (tbs.PushSequence())
                tbs.WriteObjectIdentifier(EcdsaWithSha256Oid);
            tbs.WriteEncodedValue(issuer.SubjectName.RawData);
            using (tbs.PushSequence())
            {
                tbs.WriteUtcTime(now.AddHours(-12));
                tbs.WriteUtcTime(now.AddDays(3));
            }
            tbs.WriteEncodedValue(subject.RawData);
            tbs.WriteEncodedValue(leafKey.ExportSubjectPublicKeyInfo());
            if (extensions.Length > 0)
            {
                using (tbs.PushSequence(new Asn1Tag(TagClass.ContextSpecific, 3, isConstructed: true)))
                using (tbs.PushSequence())
                {
                    foreach (var (oid, rawValue) in extensions)
                    {
                        using (tbs.PushSequence())
                        {
                            tbs.WriteObjectIdentifier(oid);
                            tbs.WriteOctetString(rawValue);
                        }
                    }
                }
            }
        }
        var tbsBytes = tbs.Encode();
        var signatureBytes = issuerKey.SignData(tbsBytes, HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence);
        var cert = new AsnWriter(AsnEncodingRules.DER);
        using (cert.PushSequence())
        {
            cert.WriteEncodedValue(tbsBytes);
            using (cert.PushSequence())
                cert.WriteObjectIdentifier(EcdsaWithSha256Oid);
            cert.WriteBitString(signatureBytes);
        }
        return cert.Encode();
    }

    private static byte[] EncodeEkuDer(params string[] oids)
    {
        var writer = new AsnWriter(AsnEncodingRules.DER);
        using (writer.PushSequence())
        {
            foreach (var oid in oids) writer.WriteObjectIdentifier(oid);
        }
        return writer.Encode();
    }

    private static X500DistinguishedName BuildSubjectWithNonStringRdn(string commonName, string organization, string country)
    {
        var writer = new AsnWriter(AsnEncodingRules.DER);
        using (writer.PushSequence())
        {
            using (writer.PushSetOf()) WriteAttribute(writer, PublisherPolicy.CommonNameOid, commonName);
            using (writer.PushSetOf()) WriteAttribute(writer, PublisherPolicy.OrganizationNameOid, organization);
            using (writer.PushSetOf()) WriteAttribute(writer, PublisherPolicy.CountryNameOid, country);
            using (writer.PushSetOf())
            {
                using (writer.PushSequence())
                {
                    writer.WriteObjectIdentifier(OrganizationalUnitOid);
                    writer.WriteOctetString(new byte[] { 0x01, 0x02, 0x03 });
                }
            }
        }
        return new X500DistinguishedName(writer.Encode());
    }

    private static void WriteAttribute(AsnWriter writer, string oid, string value)
    {
        using (writer.PushSequence())
        {
            writer.WriteObjectIdentifier(oid);
            writer.WriteCharacterString(
                string.Equals(oid, PublisherPolicy.CountryNameOid, StringComparison.Ordinal)
                    ? UniversalTagNumber.PrintableString
                    : UniversalTagNumber.UTF8String,
                value);
        }
    }
}
