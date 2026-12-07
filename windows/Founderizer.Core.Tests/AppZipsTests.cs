using System;
using System.Buffers.Binary;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>The PC's own ZIP of one file (<see cref="MessageAttachment.Zipped"/>), which goes up to a hub with
/// `zip_files` (owner API 1.399, "For the apps"): the hub reads a ZIP only in the canonical layout of 1.399 (hub.py
/// zip_layout), so each ZIP of the PC's must have that layout, and one file must give one ZIP on every PC. The vector is
/// the apps' group app/vectors/app-zips.json: one input, and the exact ZIP of each app for it (the PC's is
/// app-zips/pc.zip); test_app_zips.py holds that the hub's zip_layout reads each of them, with the input in it.</summary>
[TestClass]
public sealed class AppZipsTests
{
    /// <summary>The variable that makes the tests write the ZIPs that Zipped gives into its folder, before they compare:
    /// app-zips/pc.zip (the vector) and app-zips/large.zip (the ZIP of about 24.9 MiB, for one check with the hub's own
    /// zip_layout). The Swift writer tests take the same variable.</summary>
    private const string OutVariable = "FOUNDERIZER_VECTORS_OUT";

    /// <summary>Why a test of pc.zip's bytes runs only on Windows: .NET writes the OS that it runs on into each entry's
    /// "version made by" (0, MS-DOS and Windows, on the PC; 3, Unix, on a Mac) and on Unix can set the entry's Unix
    /// attributes, so Zipped gives pc.zip to the byte only where the PC runs. The Windows lanes run these tests; ship's
    /// Mac step builds them, and there they end as inconclusive.</summary>
    private const string OnlyOnWindows = "pc.zip is the ZIP of the PC, which runs on Windows: on another OS .NET writes that "
        + "OS into each entry's \"version made by\" (and can set Unix attributes), so the bytes differ there by design";

    private static (byte[] Input, string Entry, byte[] Zip) Vector()
    {
        var vector = Vectors.Read("app-zips.json");
        Assert.AreEqual(1, vector.GetProperty("version").GetInt32());
        var input = Convert.FromHexString(vector.GetProperty("input_hex").GetString()!);
        Assert.AreEqual(vector.GetProperty("sha256").GetProperty("input").GetString(), Convert.ToHexStringLower(SHA256.HashData(input)));
        Assert.AreEqual("2026-01-01T00:00:00", vector.GetProperty("time").GetString(), "the date of ZipDate");
        var path = vector.GetProperty("zips").GetProperty("pc").GetString()!;
        var zip = File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory, "vectors", path));
        Assert.AreEqual(vector.GetProperty("sha256").GetProperty("pc").GetString(), Convert.ToHexStringLower(SHA256.HashData(zip)));
        return (input, vector.GetProperty("entry").GetString()!, zip);
    }

    /// <summary>Writes a ZIP that Zipped gave into the folder of <see cref="OutVariable"/>, when it is set.</summary>
    private static void Keep(string name, byte[] zip)
    {
        if (Environment.GetEnvironmentVariable(OutVariable) is not { Length: > 0 } folder) return;
        Directory.CreateDirectory(Path.Combine(folder, "app-zips"));
        File.WriteAllBytes(Path.Combine(folder, "app-zips", name), zip);
    }

    /// <summary>The PC's ZIP of the apps' shared input is the vector's pc.zip, to the byte, so it is the ZIP that
    /// test_app_zips.py reads with the hub's own zip_layout. An SDK change can change deflate's bytes (.NET's zlib): then
    /// this test fails, the vector is made again (a lane run of this test with FOUNDERIZER_VECTORS_OUT set writes
    /// app-zips/pc.zip there), and the new pc.zip, with its SHA-256 in app-zips.json, must pass test_app_zips.py before
    /// it lands. The bugs that this catches: a change of the PC's ZIP (its date, its entry's name, its level, its
    /// layout) that no reading by the hub's code has seen. It runs only on Windows (<see cref="OnlyOnWindows"/>).</summary>
    [TestMethod]
    public void ThePcsZipOfTheSharedInputIsTheVectorsZip()
    {
        if (!OperatingSystem.IsWindows()) Assert.Inconclusive(OnlyOnWindows);
        var vector = Vectors.Read("app-zips.json");
        var input = Convert.FromHexString(vector.GetProperty("input_hex").GetString()!);
        var made = MessageAttachment.Zipped(vector.GetProperty("entry").GetString()!, input);
        Keep("pc.zip", made);
        var (_, _, zip) = Vector();
        CollectionAssert.AreEqual(zip, made, "Zipped's ZIP of the vector's input is not app-zips/pc.zip");
    }

    /// <summary>The PC's ZIP of one file has the same bytes in every time zone: Zipped under a zone of UTC+14 and one of
    /// UTC-12 gives the vector's pc.zip. The zone is set in this process, in TimeZoneInfo's own cache, and a test reads it
    /// back before the ZIP is made, with the local time of the ZIP's date in it, so the test cannot pass with no zone in
    /// force. The bug that this catches: the entry's date in local time (a value converted with ToLocalTime()), whose
    /// DOS fields are the PC's zone's, so two PCs make two ZIPs of one file. It runs only on Windows
    /// (<see cref="OnlyOnWindows"/>).</summary>
    [TestMethod]
    public void TheZipsBytesAreTheSameInEveryTimeZone()
    {
        if (!OperatingSystem.IsWindows()) Assert.Inconclusive(OnlyOnWindows);
        var (input, entry, zip) = Vector();
        var date = new DateTimeOffset(2026, 1, 1, 0, 0, 0, TimeSpan.Zero);
        foreach (var hours in new[] { 14, -12 })
        {
            var zone = TimeZoneInfo.CreateCustomTimeZone($"Example {hours}", TimeSpan.FromHours(hours), "Example", "Example");
            try
            {
                SetLocalZone(zone);
                Assert.AreEqual(TimeSpan.FromHours(hours), TimeZoneInfo.Local.BaseUtcOffset, "the zone of the test is in force");
                Assert.AreEqual((hours + 24) % 24, date.ToLocalTime().Hour, "the local time of the ZIP's date is the zone's");
                CollectionAssert.AreEqual(zip, MessageAttachment.Zipped(entry, input), $"Zipped in a zone of UTC{hours:+0;-0}");
            }
            finally
            {
                TimeZoneInfo.ClearCachedData();
            }
        }
    }

    /// <summary>The local zone of this process, in TimeZoneInfo's cache (its field s_cachedData, and that one's
    /// _localTimeZone), until <see cref="TimeZoneInfo.ClearCachedData"/>. The tests of the assembly do not run side by
    /// side (DoNotParallelize).</summary>
    private static void SetLocalZone(TimeZoneInfo zone)
    {
        var cached = typeof(TimeZoneInfo).GetField("s_cachedData", BindingFlags.NonPublic | BindingFlags.Static)?.GetValue(null);
        var local = cached?.GetType().GetField("_localTimeZone", BindingFlags.NonPublic | BindingFlags.Instance);
        Assert.IsNotNull(local, "this .NET keeps the local zone in another field: the test must set it there");
        local.SetValue(cached, zone);
    }

    /// <summary>Zipped's ZIP of a small file (the vector's input) and of a file of about 24.9 MiB of bytes that do not
    /// compress has the canonical layout of owner API 1.399 (hub.py zip_layout and zip_local_start), read here field by
    /// field: one local header, at offset 0; no data descriptor (bit 3 of the flags); its flags, method, CRC-32, sizes and
    /// name the same as the central directory's; no extra field, so no Zip64 field, and no size of 0xFFFFFFFF; the
    /// deflate data ending where the directory begins; one directory record, filling the directory; one end record, the
    /// file's last 22 bytes, with no comment, and no other end record, Zip64 record or Zip64 locator from the directory
    /// on. The data unpacks to the file, whose CRC-32 is the one written. The bugs that this catches: a ZIP that the hub
    /// cannot read (a writer to a stream that cannot seek, which puts the sizes after the data; a Zip64 field; a
    /// comment), so the owner's file is refused or reaches an agent unsearched; and the large file's ZIP over the 25 MB
    /// of an upload.</summary>
    [TestMethod]
    public void ZippedGivesACanonicalZipForASmallAndALargeFile()
    {
        var (input, entry, _) = Vector();
        var large = new byte[(int)(24.9 * 1024 * 1024)];
        new Random(11).NextBytes(large);
        foreach (var (what, file) in new[] { ("the small file", input), ("the large file", large) })
        {
            var zip = MessageAttachment.Zipped(entry, file);
            if (file == large) Keep("large.zip", zip);
            Assert.IsTrue(zip.LongLength <= MessageAttachment.SizeLimit, $"{what}: {zip.LongLength} bytes");
            AssertCanonical(zip, entry, file, what);
        }
    }

    private static void AssertCanonical(byte[] zip, string entry, byte[] file, string what)
    {
        ReadOnlySpan<byte> z = zip;
        uint U32(int at) => BinaryPrimitives.ReadUInt32LittleEndian(zip.AsSpan(at));
        int U16(int at) => BinaryPrimitives.ReadUInt16LittleEndian(zip.AsSpan(at));
        // The end record: the file's last 22 bytes, of one disk and one file, with no comment.
        var end = zip.Length - 22;
        Assert.AreEqual(0x06054B50u, U32(end), $"{what}: the end record is the file's last bytes");
        Assert.AreEqual((0, 0, 1, 1, 0), (U16(end + 4), U16(end + 6), U16(end + 8), U16(end + 10), U16(end + 20)),
                        $"{what}: one disk, one file, no comment");
        var directory = (int)U32(end + 16);
        Assert.AreEqual(end, directory + (int)U32(end + 12), $"{what}: the directory ends where the end record begins");
        foreach (var signature in new byte[][] { [0x50, 0x4B, 0x05, 0x06], [0x50, 0x4B, 0x06, 0x06], [0x50, 0x4B, 0x06, 0x07] })
            Assert.AreEqual(-1, z[directory..end].IndexOf(signature), $"{what}: no other end record and no Zip64 record");
        // The one directory record, which fills the directory.
        Assert.AreEqual(0x02014B50u, U32(directory), $"{what}: a directory record where the end record says");
        var (flags, method, time, date) = (U16(directory + 8), U16(directory + 10), U16(directory + 12), U16(directory + 14));
        var (crc, packed, size) = (U32(directory + 16), U32(directory + 20), U32(directory + 24));
        var (nameLength, extra, comment) = (U16(directory + 28), U16(directory + 30), U16(directory + 32));
        Assert.AreEqual(end, directory + 46 + nameLength + extra + comment, $"{what}: one record fills the directory");
        Assert.AreEqual((0, 0, 0u), (extra, comment, U32(directory + 42)), $"{what}: no extra field, no comment, the file at 0");
        var name = z.Slice(directory + 46, nameLength).ToArray();
        CollectionAssert.AreEqual(Encoding.UTF8.GetBytes(entry), name, $"{what}: the entry's name");
        Assert.AreEqual(0, flags & 0x08, $"{what}: no data descriptor");
        Assert.AreEqual(8, method, $"{what}: deflate");
        Assert.AreEqual(((2026 - 1980) << 9 | 1 << 5 | 1, 0), (date, time), $"{what}: 1 January 2026, 00:00:00");
        Assert.IsTrue(packed != uint.MaxValue && size != uint.MaxValue, $"{what}: no size of Zip64");
        Assert.AreEqual((uint)file.Length, size, $"{what}: the file's size");
        Assert.AreEqual(Crc32(file), crc, $"{what}: the file's CRC-32");
        // The local header at 0: the directory's flags, method, CRC-32, sizes and name, and no extra field.
        Assert.AreEqual(0x04034B50u, U32(0), $"{what}: the local header at 0");
        Assert.AreEqual((flags, method, time, date, crc, packed, size, nameLength, 0),
                        (U16(6), U16(8), U16(10), U16(12), U32(14), U32(18), U32(22), U16(26), U16(28)),
                        $"{what}: the local header says what the directory says");
        CollectionAssert.AreEqual(name, z.Slice(30, nameLength).ToArray(), $"{what}: the local header's name");
        // The data: from the end of the local header to the directory, which unpacks to the file.
        var start = 30 + nameLength;
        Assert.AreEqual(directory, start + (int)packed, $"{what}: the data ends where the directory begins");
        using var unpacked = new MemoryStream();
        using (var inflate = new DeflateStream(new MemoryStream(zip, start, (int)packed, writable: false), CompressionMode.Decompress))
            inflate.CopyTo(unpacked);
        Assert.IsTrue(unpacked.ToArray().AsSpan().SequenceEqual(file), $"{what}: the data unpacks to the file");
    }

    /// <summary>The CRC-32 of ZIP (the polynomial 0xEDB88320, reflected), bit by bit.</summary>
    private static uint Crc32(byte[] bytes)
    {
        var table = Enumerable.Range(0, 256).Select(n =>
        {
            var c = (uint)n;
            for (var k = 0; k < 8; k++) c = (c & 1) != 0 ? 0xEDB88320u ^ (c >> 1) : c >> 1;
            return c;
        }).ToArray();
        var crc = 0xFFFFFFFFu;
        foreach (var b in bytes) crc = table[(crc ^ b) & 0xFF] ^ (crc >> 8);
        return crc ^ 0xFFFFFFFFu;
    }
}
