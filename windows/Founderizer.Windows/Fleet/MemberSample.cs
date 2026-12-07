#if PROOFS
using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Threading.Tasks;
using Founderizer.Core.Members;
using Founderizer.Windows.Pages.Members;

namespace Founderizer.Windows.Fleet;

/// <summary>**The proofs' member companies** (a build with the proofs' switch, <c>FOUNDERIZER_MEMBER_SCREEN</c>): the
/// approved pictures' companies, people and agents (teams-join-people-design, ELEMENTS.md: Costa Studio, Serra Legal and
/// Soler Dental; Carlos Ruiz, Marta Vidal, Ana García and Luis Ortega; Iris, Atlas, Nova, Leo and Vera), each logo a PNG
/// made here, so the screens draw real bytes on the white plate. Each screen of the member's side has one value:
/// <c>welcome</c>, <c>code</c>, <c>offer</c>, <c>wait</c>, <c>check</c>, <c>reach</c>, <c>chat</c>, <c>two-companies</c>,
/// <c>company</c> and <c>add-device-check</c>. It reads what the screens read, and its writes change nothing.</summary>
internal sealed class MemberSample : IMemberSource
{
    private static readonly Guid Costa = new("5d0c6f0e-6a43-4d8f-9a51-0c1d2e3f4a01"), Serra = new("5d0c6f0e-6a43-4d8f-9a51-0c1d2e3f4a02"),
                                 Soler = new("5d0c6f0e-6a43-4d8f-9a51-0c1d2e3f4a03");

    private readonly List<MemberLinkView> links = [];
    private readonly Dictionary<Guid, (byte R, byte G, byte B)> tones = [];
    private MemberBranch? branch;
    private IReadOnlyList<MemberHandle> handles = [];

    private MemberSample(string screen)
    {
        var made = DateTimeOffset.UtcNow.AddDays(-3);
        var today = new DateTimeOffset(DateTime.Today.AddHours(10).AddMinutes(40)).ToUnixTimeSeconds();
        var iris = new SharedAgentName("Iris", "Support");
        var atlas = new SharedAgentName("Atlas", "Office");
        var nova = new SharedAgentName("Nova", "Sales follow-up");
        var leo = new SharedAgentName("Leo", "CRM");
        var vera = new SharedAgentName("Vera", "Reviews and posts");
        tones[Costa] = (0x1F, 0x6F, 0x68);
        tones[Serra] = (0x5B, 0x3F, 0x9E);
        tones[Soler] = (0x6B, 0x4A, 0x2E);
        switch (screen)
        {
            case "code":
                Opens = new MemberPlace.Code(null);
                break;
            case "offer":
                var offer = Company(Costa, "Costa Studio", SharedLinkPhase.Waiting, made);
                offer.Role = "Sales";
                offer.Step = SharedLinkStep.Offered;
                offer.JoinAgents = [new SharedLinkJoinAgent(nova, null), new SharedLinkJoinAgent(leo, null)];
                Add(offer);
                Opens = new MemberPlace.Offer(Costa);
                break;
            case "wait":
            case "check":
                var waits = Company(Costa, "Costa Studio", screen == "wait" ? SharedLinkPhase.Waiting : SharedLinkPhase.Checking, made);
                waits.Step = SharedLinkStep.Accepted;
                waits.AcceptAnswered = true;
                Add(waits, number: screen == "wait" ? "4829137506" : null, checksLeft: screen == "check" ? 3 : 0);
                Opens = new MemberPlace.Waiting(Costa);
                break;
            case "reach":
            case "chat":
                Add(Active(Costa, "Costa Studio", made, today, (iris, "Hello Marta. I am Iris, the Support agent of Costa Studio. Write to me here."), (atlas, null)));
                Opens = screen == "reach" ? new MemberPlace.Reach(Costa) : new MemberPlace.Chat(Costa, "iris");
                break;
            case "two-companies":
                Add(Active(Costa, "Costa Studio", made, today, (nova, "Hello Ana. I am Nova, the Sales agent of Costa Studio. Write to me here."), (leo, null)));
                Add(Active(Serra, "Serra Legal", made.AddHours(1), today, (vera, null)));
                var soler = Company(Soler, "Soler Dental", SharedLinkPhase.Waiting, made.AddHours(2));
                soler.Step = SharedLinkStep.Accepted;
                Add(soler, number: "4829137506");
                Opens = new MemberPlace.Chat(Costa, "nova");
                break;
            case "company":
            case "add-device-check":
                var sales = new SharedAgentName("Nova", "Sales");
                Add(Active(Costa, "Costa Studio", made, today, (sales, "The quote is with the customer."), (leo, "12 contacts are up to date.")),
                    devices: screen == "add-device-check" ? new SharedLinkDevices { Code = "0123456789abcdef", Confirm = "5731" } : null);
                branch = new MemberBranch("Sales", [new MemberPerson("Carlos Ruiz", "Leads Sales"), new MemberPerson("Luis Ortega", null)], [sales, leo]);
                handles = [new MemberHandle("whatsapp", "+34 600 111 222")];
                Opens = screen == "company" ? new MemberPlace.Company(Costa) : new MemberPlace.AddDevice(Costa);
                break;
        }
    }

    /// <summary>The sample of the proofs' variable, or null for none.</summary>
    public static MemberSample? FromProofs() =>
        Proofs.Variable("FOUNDERIZER_MEMBER_SCREEN") is { Length: > 0 } screen ? new MemberSample(screen) : null;

    /// <summary>The place that the screen opens on; null for the welcome page, which is the owner's side.</summary>
    public MemberPlace? Opens { get; }

    public SharedLinksSnapshot Snapshot => new(links, []);

    public event Action<SharedLinksSnapshot>? Changed
    {
        add { }
        remove { }
    }

    public SharedLinkWords Words => SharedLinkWords.English;
    public string Language => "en";

    public SharedLinkCodeState? StartCode(string code) => new(SharedLinkCodeStage.Finding);
    public SharedLinkCodeState? CodeState(string code) => new(SharedLinkCodeStage.Finding);
    public string? TakeEndedCheck() => null;
    public string? Join(Guid link, string? name) => null;
    public void BackJoin(Guid link) { }
    public SharedLinkCheck? Confirm(Guid link, string typed) => new SharedLinkCheck(SharedLinkCheckKind.Wrong, 2);

    public byte[]? Logo(Guid link, bool large) => tones.TryGetValue(link, out var tone) ? Png(large ? 128 : 64, tone) : null;
    public SharedSendStart Send(Guid link, string agent, string text) => new(null, "unknown");
    public void Drew(Guid link, string agent) { }
    public void Drop(Guid link, string agent, string message) { }
    public void Leave(Guid link) { }
    public string? LeaveCompany(Guid link) => null;
    public void TakeLeftAlone(Guid link) { }
    public void Remove(Guid link) { }

    public string? Connect(Guid link, string app, string agent) => null;
    public string? RemoveHandle(Guid link, string app) => null;
    public string? ListDevices(Guid link) => null;
    public string? DeviceCode(Guid link) => null;
    public string? DeviceState(Guid link) => null;
    public string? DeviceJoin(Guid link, string ask, string typed) => null;
    public string? DeviceCodeEnd(Guid link) => null;
    public string? DeviceRemove(Guid link, string reference) => null;
    public SharedLinkMessage? Answer(Guid link, string request) => null;
    public bool GaveUp(Guid link, string request) => false;

    public MemberBranch? Branch(Guid link) => link == Costa ? branch : null;
    public IReadOnlyList<MemberHandle> Handles(Guid link) => link == Costa ? handles : [];

    public ValueTask DisposeAsync() => ValueTask.CompletedTask;

    private void Add(SharedLink link, string? number = null, int checksLeft = 0, SharedLinkDevices? devices = null) =>
        links.Add(new MemberLinkView(link, false, number, checksLeft, devices ?? new SharedLinkDevices(), null, link.Logo is not null, link.Logo128 is not null));

    /// <summary>A company of Carlos Ruiz with its logo's two values (16 hex characters each).</summary>
    private static SharedLink Company(Guid id, string name, SharedLinkPhase phase, DateTimeOffset made)
    {
        var value = id.ToString("N")[^16..];
        var large = new string(value.Reverse().ToArray());
        return new SharedLink(id, phase, made) { From = "Carlos Ruiz", Company = new SharedLinkCompany(name, value, large), Logo = value, Logo128 = large };
    }

    /// <summary>A company that let this PC in, with its agents and, for some, the first message of their chat.</summary>
    private static SharedLink Active(Guid id, string name, DateTimeOffset made, long at, params (SharedAgentName Name, string? First)[] agents)
    {
        var link = Company(id, name, SharedLinkPhase.Active, made);
        foreach (var (agent, first) in agents)
        {
            var key = agent.Name.ToLowerInvariant();
            link.Agents.Add(new SharedLinkAgent(key, agent, first is null ? 0 : 1, null));
            if (first is not null)
                link.Conversations[key] = new SharedConversation(Guid.NewGuid()) { Messages = [new SharedMessage(1, SharedWho.Agent, first, at)], Seen = 1 };
        }
        return link;
    }

    /// <summary>**A company's sample logo as a PNG**: its tone full bleed, and a white ring in the middle, drawn with 4 × 4
    /// samples to a pixel so its edge is smooth.</summary>
    private static byte[] Png(int side, (byte R, byte G, byte B) tone)
    {
        var rows = new byte[side * (1 + side * 4)];
        double centre = side / 2.0, outer = side * 0.3, inner = side * 0.17;
        for (int y = 0; y < side; y++)
        {
            int row = y * (1 + side * 4);
            rows[row] = 0; // no filter
            for (int x = 0; x < side; x++)
            {
                int white = 0;
                for (int sy = 0; sy < 4; sy++)
                for (int sx = 0; sx < 4; sx++)
                {
                    double dx = x + (sx + 0.5) / 4 - centre, dy = y + (sy + 0.5) / 4 - centre, distance = Math.Sqrt(dx * dx + dy * dy);
                    if (distance <= outer && distance >= inner) white++;
                }
                double share = white / 16.0;
                int at = row + 1 + x * 4;
                rows[at] = (byte)Math.Round(tone.R + (255 - tone.R) * share);
                rows[at + 1] = (byte)Math.Round(tone.G + (255 - tone.G) * share);
                rows[at + 2] = (byte)Math.Round(tone.B + (255 - tone.B) * share);
                rows[at + 3] = 255;
            }
        }
        using var packed = new MemoryStream();
        using (var zlib = new ZLibStream(packed, CompressionLevel.Optimal, leaveOpen: true)) zlib.Write(rows);
        using var png = new MemoryStream();
        png.Write([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
        var header = new byte[13];
        System.Buffers.Binary.BinaryPrimitives.WriteInt32BigEndian(header, side);
        System.Buffers.Binary.BinaryPrimitives.WriteInt32BigEndian(header.AsSpan(4), side);
        header[8] = 8; // bits per sample
        header[9] = 6; // RGBA
        Chunk(png, "IHDR", header);
        Chunk(png, "IDAT", packed.ToArray());
        Chunk(png, "IEND", []);
        return png.ToArray();
    }

    private static void Chunk(Stream png, string kind, byte[] data)
    {
        var length = new byte[4];
        System.Buffers.Binary.BinaryPrimitives.WriteInt32BigEndian(length, data.Length);
        png.Write(length);
        var named = System.Text.Encoding.ASCII.GetBytes(kind).Concat(data).ToArray();
        png.Write(named);
        var crc = new byte[4];
        System.Buffers.Binary.BinaryPrimitives.WriteUInt32BigEndian(crc, Crc(named));
        png.Write(crc);
    }

    /// <summary>PNG's CRC-32 (ISO 3309) of a chunk's type and data.</summary>
    private static uint Crc(byte[] bytes)
    {
        uint crc = 0xFFFFFFFF;
        foreach (var b in bytes)
        {
            crc ^= b;
            for (int k = 0; k < 8; k++) crc = (crc & 1) != 0 ? 0xEDB88320 ^ (crc >> 1) : crc >> 1;
        }
        return ~crc;
    }
}
#endif
