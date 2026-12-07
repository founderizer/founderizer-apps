#if TESTER
using System;
using System.IO;
using System.Security.Cryptography;
using System.Text.Json;

namespace Founderizer.Install;

/// <summary>**The mark of a tester build** (windows-app-plan-v2.md, piece T1, check 1): <c>"tester": true</c> in its
/// build.json, which build-release.ps1 -Tester writes. It has a reader of its own, so that <see cref="BuildInfo"/>, its
/// Parse and the unpack stay the same for a signed build. Only a tester build has this class, and only a tester build's
/// setup and updater read it: the setup installs only where each build of the folder is a tester build, and the updater
/// takes a build that is not one only when it is the move to the signed build.</summary>
public static class TesterMark
{
    /// <summary>True when the build.json of <paramref name="folder"/> says <c>"tester": true</c>; false when it says
    /// another value or nothing; null when it is missing or cannot be read.</summary>
    public static bool? Read(string folder)
    {
        byte[] data;
        try
        {
            data = File.ReadAllBytes(Path.Combine(folder, BuildInfo.FileName));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return null;
        }
        if (data.Length is 0 or > 4096) return null;
        try
        {
            using var document = JsonDocument.Parse(data);
            if (document.RootElement.ValueKind != JsonValueKind.Object) return null;
            return document.RootElement.TryGetProperty("tester", out var tester) && tester.ValueKind == JsonValueKind.True;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>Why a tester setup may not install into <paramref name="folder"/>, or null when it may: each folder in
    /// builds\ is a tester build, or there is none. A folder whose build.json does not say <c>"tester": true</c>, or cannot
    /// be read, stops it, so that an old link cannot take a PC back from the signed build. The setup asks again just
    /// before it writes a pointer. It reads no pointer: a damaged pointer reads as none.</summary>
    public static string? SetupRefusal(InstallFolder folder)
    {
        if (!Directory.Exists(folder.Builds)) return null;
        foreach (var build in Directory.EnumerateDirectories(folder.Builds))
        {
            var said = Read(build);
            if (said is true) continue;
            return $"builds\\{Path.GetFileName(build)} is no tester build (its {BuildInfo.FileName} " +
                   (said is null ? "cannot be read" : "does not say \"tester\": true") +
                   "), and a tester setup installs nothing beside another kind of build; Windows' own removal takes the " +
                   "install away and keeps the store and the PC's key";
        }
        return null;
    }

    /// <summary>Why the zip of a tester setup is not the build that its signed manifest names, or null when it is: its
    /// size and its SHA-256 are the manifest's. The stream is read from its start and put back there.</summary>
    public static string? ZipRefusal(Stream zip, long size, string sha256)
    {
        zip.Position = 0;
        if (zip.Length != size) return $"its build is {zip.Length} bytes, and its signed manifest says {size}";
        var hash = Convert.ToHexStringLower(SHA256.HashData(zip));
        zip.Position = 0;
        return hash == sha256 ? null : "its build does not have the SHA-256 of its signed manifest";
    }

    /// <summary>Why an update that a tester build downloaded and unpacked into <paramref name="unpacked"/> may not run,
    /// or null when it may (T1, "What a tester build checks", point 3): a build that says <c>"tester": true</c> is
    /// taken; a build that does not say it is taken only when each of its .exe and .dll files passes
    /// <see cref="Publisher.Refusal"/> against its own Founderizer.App.exe (the move to the signed build, matching
    /// Azure Artifact Signing policy or the same test certificate). An unsigned build with no mark is refused: a signed
    /// kind with no signature takes no update ever again. Counts the files that the publisher check read.</summary>
    public static string? UpdateRefusal(string unpacked, out int checkedFiles)
    {
        checkedFiles = 0;
        switch (Read(unpacked))
        {
            case true:
                return null;
            case null:
                return $"its {BuildInfo.FileName} cannot be read";
        }
        using var reference = Publisher.ValidSignature(Path.Combine(unpacked, InstallFolder.AppName));
        if (reference is null)
            return $"it is no tester build, and its {InstallFolder.AppName} carries no signature that Windows finds valid";
        return Publisher.Refusal(unpacked, reference, out checkedFiles);
    }
}
#endif
