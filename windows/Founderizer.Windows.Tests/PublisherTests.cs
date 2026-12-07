using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text.Json;
using Founderizer.Install;
using Founderizer.Windows.Fleet;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Windows.Tests;

/// <summary>**The check of a program of another company before it runs** (windows-app-plan-v2.md, 8.2; piece U1):
/// <see cref="Publisher.SignedBy(string, string, string)"/> passes only a file whose signature Windows finds valid, with
/// the revocation of the whole chain, signed by exactly the organisation and the country that the caller names.
/// Tailscale's installer runs with an administrator's rights after this check, so each way of passing a file that is not
/// Tailscale's is a test here. They run on Windows, with the network for the revocation check.</summary>
[TestClass]
public sealed class PublisherTests
{
    private string scratch = "";

    [TestInitialize]
    public void MakeScratch()
    {
        scratch = Path.Combine(Path.GetTempPath(), "founderizer-publisher-test-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(scratch);
    }

    [TestCleanup]
    public void RemoveScratch() => Directory.Delete(scratch, recursive: true);

    /// <summary>A file that Microsoft signed (.NET's own library, which runs these tests): a valid signature of another
    /// publisher than Tailscale.</summary>
    private static string Microsofts => typeof(object).Assembly.Location;

    /// <summary>The bug: a check of the signature alone, which passes any signed program as Tailscale's installer.</summary>
    [TestMethod]
    public void AFileWithAValidSignatureOfAnotherPublisherIsRefused()
    {
        Assert.IsTrue(Publisher.SignatureIsValid(Microsofts), "the reference file carries a valid signature");
        Assert.IsFalse(Publisher.SignedBy(Microsofts, Signer.Organisation, Signer.Country));
        // The same check passes the publisher that did sign it: the refusal is the publisher's, not a check that fails.
        Assert.IsTrue(Publisher.SignedBy(Microsofts, "Microsoft Corporation", "US"));
    }

    /// <summary>The bug: a file with no signature at all read as one that names nobody wrong.</summary>
    [TestMethod]
    public void AnUnsignedFileIsRefused()
    {
        var file = Path.Combine(scratch, "tailscale-setup-1.104.7-arm64.msi");
        File.WriteAllBytes(file, RandomNumberGenerator.GetBytes(4096));
        Assert.IsFalse(Publisher.SignedBy(file, Signer.Organisation, Signer.Country));
    }

    /// <summary>The bug: the signer read from the file's signature with no check of the file's hash (a changed installer
    /// keeps its old signature block).</summary>
    [TestMethod]
    public void ASignedFileChangedByOneByteIsRefused()
    {
        var same = Path.Combine(scratch, "same.dll");
        var changed = Path.Combine(scratch, "changed.dll");
        var bytes = File.ReadAllBytes(Microsofts);
        File.WriteAllBytes(same, bytes);
        bytes[bytes.Length / 3] ^= 0x01;
        File.WriteAllBytes(changed, bytes);
        Assert.IsTrue(Publisher.SignedBy(same, "Microsoft Corporation", "US"), "a copy as it is passes");
        Assert.IsFalse(Publisher.SignedBy(changed, "Microsoft Corporation", "US"));
    }

    /// <summary>The bug: an organisation or a country matched as a part of the signer's name (step 1 read
    /// <c>Subject.Contains("O=Tailscale Inc.")</c>, which "Tailscale Inc. Evil" passes), or a signer with a second
    /// organisation, or with none of the two.</summary>
    [TestMethod]
    public void TheSignerNamesExactlyThatOrganisationAndCountry()
    {
        foreach (var (subject, takes) in new[]
        {
            ("CN=Tailscale Inc., O=Tailscale Inc., L=Toronto, S=Ontario, C=CA", true),
            ("CN=Tailscale Inc., O=Tailscale Inc. Evil, C=CA", false),
            ("CN=Tailscale Inc., O=tailscale inc., C=CA", false),
            ("CN=Tailscale Inc., O=Tailscale Inc., C=US", false),
            ("CN=Tailscale Inc., C=CA", false),
            ("CN=Tailscale Inc., O=Tailscale Inc.", false),
            ("CN=Tailscale Inc., O=Tailscale Inc., O=Another Inc., C=CA", false),
        })
        {
            using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
            var request = new CertificateRequest(subject, key, HashAlgorithmName.SHA256);
            using var certificate = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(1));
            Assert.AreEqual(takes, Publisher.Names(certificate, Signer.Organisation, Signer.Country), subject);
        }
    }

    /// <summary>Tailscale's own program passes the same check (the status read and the sign-in run it), and Windows' own
    /// program does not.</summary>
    [TestMethod]
    public void TailscalesOwnProgramPassesAndWindowsOwnDoesNot()
    {
        if (!File.Exists(WindowsTailscale.Program)) Assert.Inconclusive("Tailscale is not on this PC");
        Assert.IsTrue(Publisher.SignedBy(WindowsTailscale.Program, Signer.Organisation, Signer.Country));
        Assert.IsTrue(new WindowsTailscale().IsTailscales());
        var notepad = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "notepad.exe");
        if (File.Exists(notepad)) Assert.IsFalse(Publisher.SignedBy(notepad, Signer.Organisation, Signer.Country));
    }

    /// <summary>The bug: <see cref="Publisher.ValidSignature"/> misreads <c>CRYPT_PROVIDER_SGNR</c> field alignment
    /// (missing the verified timestamp countersigner), fails to walk <c>WTHelperGetProvCertFromChain</c> to the root,
    /// or accepts an unsigned or one-byte-tampered file.</summary>
    [TestMethod]
    public void ValidSignatureExtractsChainRootAndTimestampFromStateDataAndRefusesUnsignedOrTamperedFiles()
    {
        using var signature = Publisher.ValidSignature(Microsofts);
        Assert.IsNotNull(signature, "Microsoft's .NET runtime library carries a valid signature");
        Assert.IsNotNull(signature.Root, "a CA-issued chain includes its root certificate");
        Assert.IsGreaterThanOrEqualTo(2, signature.ChainLength);
        Assert.IsTrue(signature.HasValidTimestamp, "Microsoft's .NET runtime library carries a verified timestamp countersignature");
        Assert.IsTrue(signature.RevocationChecked, "whole-chain revocation succeeded on the reference file");
        Assert.IsTrue(Publisher.Names(signature.Leaf, "Microsoft Corporation", "US"));
        Assert.IsFalse(PublisherPolicy.IsArtifactSigning(signature));
        Assert.IsTrue(PublisherPolicy.CanRunAsReference(signature));
        Assert.IsFalse(Publisher.NeedsOnlineVerification(Microsofts), "non-Artifact-Signing DLL does not require online Artifact Signing retry");

        using var withoutRevocation = Publisher.VerifySignature(Microsofts, wholeChainRevocation: false);
        Assert.IsNotNull(withoutRevocation);
        Assert.IsFalse(withoutRevocation.RevocationChecked, "VerifySignature(..., false) must report RevocationChecked == false");
        Assert.IsNotNull(withoutRevocation.Root);
        Assert.IsGreaterThanOrEqualTo(2, withoutRevocation.ChainLength);
        Assert.IsTrue(withoutRevocation.HasValidTimestamp);
        Assert.IsTrue(withoutRevocation.Leaf.RawDataMemory.Span.SequenceEqual(signature.Leaf.RawDataMemory.Span));

        var unsigned = Path.Combine(scratch, "unsigned.dll");
        File.WriteAllBytes(unsigned, RandomNumberGenerator.GetBytes(4096));
        using var unsignedSig = Publisher.ValidSignature(unsigned);
        Assert.IsNull(unsignedSig);
        Assert.IsFalse(Publisher.NeedsOnlineVerification(unsigned));

        var tampered = Path.Combine(scratch, "tampered.dll");
        var bytes = File.ReadAllBytes(Microsofts);
        bytes[bytes.Length / 3] ^= 0x01;
        File.WriteAllBytes(tampered, bytes);
        using var tamperedSig = Publisher.ValidSignature(tampered);
        Assert.IsNull(tamperedSig);

        using var missingSig = Publisher.ValidSignature(Path.Combine(scratch, "does-not-exist.dll"));
        Assert.IsNull(missingSig);
    }

    /// <summary>The bug: <see cref="Publisher.Refusal"/> refuses a build whose <c>.exe</c> and nested <c>.dll</c> files
    /// match the running signature, or accepts an unsigned binary, a one-byte-tampered binary, a different signer's
    /// binary, or an invalid Artifact Signing reference.</summary>
    [TestMethod]
    public void RefusalPassesMatchingSignedBuildAndRefusesUnsignedTamperedDifferentSignerOrInvalidReference()
    {
        using var running = Publisher.ValidSignature(Microsofts);
        Assert.IsNotNull(running);

        var build = Path.Combine(scratch, "build");
        var nested = Path.Combine(build, "nested");
        Directory.CreateDirectory(nested);
        File.Copy(Microsofts, Path.Combine(build, InstallFolder.AppName));
        File.Copy(Microsofts, Path.Combine(nested, "Founderizer.Core.dll"));
        File.WriteAllText(Path.Combine(build, "notes.txt"), "not a binary");

        Assert.IsNull(Publisher.Refusal(build, running, out var checkedCount));
        Assert.AreEqual(2, checkedCount, "every .exe and .dll at any depth is checked, and non-binaries are ignored");

        var tampered = Path.Combine(nested, "tampered.dll");
        var bytes = File.ReadAllBytes(Microsofts);
        bytes[bytes.Length / 3] ^= 0x01;
        File.WriteAllBytes(tampered, bytes);
        var tamperedRefusal = Publisher.Refusal(build, running, out _);
        Assert.IsNotNull(tamperedRefusal);
        StringAssert.Contains(tamperedRefusal, "tampered.dll");
        StringAssert.Contains(tamperedRefusal, "carries no signature");
        File.Delete(tampered);

        var unsigned = Path.Combine(build, "extra.exe");
        File.WriteAllBytes(unsigned, RandomNumberGenerator.GetBytes(4096));
        var unsignedRefusal = Publisher.Refusal(build, running, out _);
        Assert.IsNotNull(unsignedRefusal);
        StringAssert.Contains(unsignedRefusal, "extra.exe");
        StringAssert.Contains(unsignedRefusal, "carries no signature");
        File.Delete(unsigned);

        // An Artifact-Signing-EKU reference that fails CanRunAsReference must be refused immediately without checking files.
        using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var request = new CertificateRequest("CN=Example Corp, O=Example Corp, C=US", key, HashAlgorithmName.SHA256);
        var oids = new OidCollection
        {
            new Oid(PublisherPolicy.CodeSigningEku, null),
            new Oid(PublisherPolicy.ArtifactSigningPublicTrustEku, null),
            new Oid(string.Join('.', 1, 3, 6, 1, 4, 1, 311, 97, 999, 42), null),
        };
        request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(oids, critical: false));
        using var invalidArtifactLeaf = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(1));
        using var invalidReference = new VerifiedSignature(X509CertificateLoader.LoadCertificate(invalidArtifactLeaf.RawDataMemory.Span),
                                                           root: null, chainLength: 1, hasValidTimestamp: false, revocationChecked: false);
        var badRefusal = Publisher.Refusal(build, invalidReference, out var none);
        Assert.IsNotNull(badRefusal);
        Assert.AreEqual(0, none);

        // Find a second validly-signed assembly with a distinct leaf certificate so different-signer refusal is always exercised.
        var otherPath = FindDistinctSignedBinary(running);
        if (otherPath is null)
        {
            Assert.Inconclusive("No second validly-signed assembly with a distinct leaf certificate was found beside the test host.");
        }
        else
        {
            var otherCopy = Path.Combine(build, "other.dll");
            File.Copy(otherPath, otherCopy);
            var differentRefusal = Publisher.Refusal(build, running, out _);
            Assert.IsNotNull(differentRefusal);
            StringAssert.Contains(differentRefusal, "other.dll");
            StringAssert.Contains(differentRefusal, "not by the signer of this build");
            File.Delete(otherCopy);
        }
    }

    private static string? FindDistinctSignedBinary(VerifiedSignature reference)
    {
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var candidates = new List<string>
        {
            typeof(Assert).Assembly.Location,
            typeof(JsonSerializer).Assembly.Location,
        };
        if (Environment.ProcessPath is { Length: > 0 } host) candidates.Add(host);
        if (Directory.Exists(AppContext.BaseDirectory))
        {
            foreach (var dll in Directory.EnumerateFiles(AppContext.BaseDirectory, "*.dll"))
            {
                if (Path.GetFileName(dll).StartsWith("Founderizer.", StringComparison.OrdinalIgnoreCase)) continue;
                candidates.Add(dll);
            }
        }
        foreach (var path in candidates)
        {
            if (string.IsNullOrEmpty(path) || !File.Exists(path) || !seen.Add(path)) continue;
            using var candidate = Publisher.ValidSignature(path);
            if (candidate is not null && !candidate.Leaf.RawDataMemory.Span.SequenceEqual(reference.Leaf.RawDataMemory.Span))
                return path;
        }
        return null;
    }
}
