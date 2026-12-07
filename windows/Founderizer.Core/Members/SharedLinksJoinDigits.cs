using System;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;

namespace Founderizer.Core.Members;

/// <summary>**The join's digits** (a-join-wire.md sections 3 and 5b; the Mac's <c>SharedLinkJoinDigits</c>): the number
/// that the owner types and the 4 digits of the check that the person types, which both ends make after <c>accept</c>
/// from <c>ts</c>, <c>K</c> and the device's <c>r_d</c>. The shared vectors' group <c>join2</c> pins them (<c>number</c>,
/// <c>check</c>, <c>zero_at_left</c>), as the hub's <c>teams_links.py</c> makes them.</summary>
public static class SharedLinkJoinDigits
{
    /// <summary><c>T2</c>, the start of each label of the join: the ASCII text <c>fz-link/2 </c>, with its one space.</summary>
    public static ReadOnlySpan<byte> Label => "fz-link/2 "u8;

    /// <summary>The number of an ask: the first 8 bytes of <c>HKDF(salt=ts, ikm=K, info=T2 ‖ "number" ‖ r_d)</c>, as an
    /// unsigned big-endian number mod 10,000,000,000, with zeros at the left.</summary>
    public static string Number(byte[] ts, byte[] k, byte[] rD) => Digits(ts, k, rD, "number", 8, SharedLinkTyped.NumberDigits);

    /// <summary>The check of a join: the first 4 bytes of <c>HKDF(salt=ts, ikm=K, info=T2 ‖ "confirm" ‖ r_d)</c>, mod
    /// 10,000, with zeros at the left.</summary>
    public static string Check(byte[] ts, byte[] k, byte[] rD) => Digits(ts, k, rD, "confirm", 4, SharedLinkTyped.CheckDigits);

    /// <summary>True when <paramref name="digits"/> (already in the check's form) are the check of this join, compared in
    /// constant time with no call.</summary>
    public static bool CheckMatches(string digits, byte[] ts, byte[] k, byte[] rD) =>
        CryptographicOperations.FixedTimeEquals(Encoding.ASCII.GetBytes(digits), Encoding.ASCII.GetBytes(Check(ts, k, rD)));

    private static string Digits(byte[] ts, byte[] k, byte[] rD, string word, int length, int count)
    {
        byte[] info = [.. Label, .. Encoding.ASCII.GetBytes(word), .. rD];
        var bytes = SharedLinkWire.Hkdf(ts, k, info, length);
        ulong value = 0;
        foreach (var b in bytes) value = value << 8 | b;
        ulong modulus = 1;
        for (var i = 0; i < count; i++) modulus *= 10;
        return (value % modulus).ToString(CultureInfo.InvariantCulture).PadLeft(count, '0');
    }
}
