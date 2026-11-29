using System;
using System.Buffers.Binary;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection.PortableExecutable;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Windows.Tests;

/// <summary>**The brand in a built program** (Founderizer.Windows/Brand.props): the product's icon in each size that
/// Windows draws, and "Founderizer" as the product, the description and the company. Windows shows the icon in the
/// taskbar, Alt+Tab, File Explorer, the Start menu's entry and the list of installed apps, and the names in Task Manager
/// and the file's Properties. The app, the launcher and so the setup take the props (WindowRulesTests holds that they
/// do, with nothing of their own over them). This project takes them too, and its own built assembly is read here, from
/// its bytes, on Windows: the compiler puts the icon and the names in an assembly's Windows resources, and the SDK
/// copies those resources into the .exe of each program (this project, a library for the test host, has no .exe; the
/// lane run of win-branding read the app's and the launcher's .exe themselves). The bug that this catches: programs
/// with Windows' default icon and the names "Founderizer.App", as the owner's test PC showed them on 28 November
/// 2026.</summary>
[TestClass]
public sealed class BrandTests
{
    private const ushort Icon = 3, IconGroup = 14;

    /// <summary>This project's own built assembly, which the props built as they build the app's and the launcher's.</summary>
    private static string Program() => typeof(BrandTests).Assembly.Location;

    [TestMethod]
    public void ABuiltProgramCarriesTheProductsIconInEachSizeThatWindowsDraws()
    {
        var resources = Resources(Program());
        var groups = resources.GetValueOrDefault(IconGroup);
        Assert.IsNotNull(groups, "the program has no icon");
        var group = groups.Values.First();
        var sizes = new Dictionary<int, ushort>();
        for (int i = 0; i < BinaryPrimitives.ReadUInt16LittleEndian(group.AsSpan(4)); i++)
        {
            var entry = group.AsSpan(6 + 14 * i, 14);
            sizes[entry[0] == 0 ? 256 : entry[0]] = BinaryPrimitives.ReadUInt16LittleEndian(entry[12..]);
        }
        // The title bar and the taskbar at each display scale from 100 % to 250 %, Alt+Tab, and File Explorer's largest.
        foreach (var size in new[] { 16, 20, 24, 32, 40, 48, 64, 256 })
            Assert.IsTrue(sizes.ContainsKey(size), $"the program's icon has no picture of {size}");
        // The product's own picture, not any icon: the largest is the bytes of Founderizer.ico's (make_app_icon.py).
        var file = File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory, "brand", "Founderizer.ico"));
        var largest = Enumerable.Range(0, BinaryPrimitives.ReadUInt16LittleEndian(file.AsSpan(4)))
            .Select(i => file.AsSpan(6 + 16 * i, 16).ToArray())
            .Single(entry => entry[0] == 0);
        var expected = file.AsSpan((int)BinaryPrimitives.ReadUInt32LittleEndian(largest.AsSpan(12)),
                                   (int)BinaryPrimitives.ReadUInt32LittleEndian(largest.AsSpan(8))).ToArray();
        CollectionAssert.AreEqual(expected, resources[Icon][sizes[256]], "the program's icon of 256 is not the product's");
    }

    [TestMethod]
    public void ABuiltProgramIsNamedFounderizer()
    {
        var info = FileVersionInfo.GetVersionInfo(Program());
        Assert.AreEqual("Founderizer", info.ProductName);
        Assert.AreEqual("Founderizer", info.FileDescription);
        Assert.AreEqual("Founderizer", info.CompanyName);
    }

    /// <summary>The program's resources of each numbered type, by their number: its resource directory's three levels
    /// (the type, the name, the language), read from its bytes as Windows reads them, each resource in its first
    /// language.</summary>
    private static Dictionary<ushort, Dictionary<ushort, byte[]>> Resources(string program)
    {
        using var stream = File.OpenRead(program);
        using var pe = new PEReader(stream);
        var table = pe.PEHeaders.PEHeader!.ResourceTableDirectory;
        Assert.IsGreaterThan(0, table.Size, "the program has no resources");
        var tree = pe.GetSectionData(table.RelativeVirtualAddress).GetContent().ToArray();

        // A directory: its entries after 16 bytes, named ones first; each entry a name (or number) and an offset, whose
        // high bit says that it is a directory.
        List<(uint Name, uint Offset)> Entries(uint at)
        {
            var span = tree.AsSpan((int)at);
            int all = BinaryPrimitives.ReadUInt16LittleEndian(span[12..]) + BinaryPrimitives.ReadUInt16LittleEndian(span[14..]);
            var entries = new List<(uint Name, uint Offset)>();
            for (int i = 0; i < all; i++)
                entries.Add((BinaryPrimitives.ReadUInt32LittleEndian(span[(16 + 8 * i)..]),
                             BinaryPrimitives.ReadUInt32LittleEndian(span[(20 + 8 * i)..])));
            return entries;
        }
        const uint Subdirectory = 0x80000000, NamedByWords = 0x80000000;
        var found = new Dictionary<ushort, Dictionary<ushort, byte[]>>();
        foreach (var (type, types) in Entries(0))
        {
            if ((type & NamedByWords) != 0 || (types & Subdirectory) == 0) continue;
            var byName = found[(ushort)type] = new();
            foreach (var (name, names) in Entries(types & ~Subdirectory))
            {
                if ((name & NamedByWords) != 0 || (names & Subdirectory) == 0) continue;
                var (_, language) = Entries(names & ~Subdirectory).First();
                var entry = tree.AsSpan((int)language);
                var rva = (int)BinaryPrimitives.ReadUInt32LittleEndian(entry);
                var size = (int)BinaryPrimitives.ReadUInt32LittleEndian(entry[4..]);
                byName[(ushort)name] = pe.GetSectionData(rva).GetContent(0, size).ToArray();
            }
        }
        return found;
    }
}
