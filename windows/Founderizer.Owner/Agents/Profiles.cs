using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Founderizer.Core;

namespace Founderizer.Owner.Agents;

/// <summary>One section of an agent's profile (<c>profiles/&lt;agent&gt;.md</c>), as the hub parses and writes it.</summary>
public sealed record ProfileSection(string Key, string Title, string Text);

/// <summary>The sections sent to <c>POST /ui/profiles/&lt;agent&gt;</c> (owner feature <c>profiles</c>): every section of
/// the profile, checked against the hub's rules before it leaves the app.</summary>
public sealed record ProfileInput(IReadOnlyList<ProfileSection> Sections)
{
    /// <summary>The size that the profile can take, with a margin for the file's heading under the hub's 32 KiB.</summary>
    public const int WireLimit = 32_000;

    /// <summary>The bytes of the titles and texts, with 12 for the marks and line ends of each section.</summary>
    [JsonIgnore]
    public int WireSize => Sections.Sum(s => s is null ? 0 : Encoding.UTF8.GetByteCount(s.Title) + Encoding.UTF8.GetByteCount(s.Text) + 12);

    /// <summary>True when every hub rule for section count, keys, titles, texts and total size holds.</summary>
    [JsonIgnore]
    public bool IsValid =>
        Sections is not null &&
        Sections.Count is >= 1 and <= 16 &&
        Sections.All(s => s is not null) &&
        ProfileGuide.Required.All(key => Sections.Count(s => s.Key == key) == 1) &&
        ProfileGuide.Optional.All(key => Sections.Count(s => s.Key == key) <= 1) &&
        Sections.All(s =>
            (ProfileGuide.Required.Contains(s.Key) || ProfileGuide.Optional.Contains(s.Key) || s.Key == "other") &&
            s.Title.Length > 0 && ProfileText.RuneCount(s.Title) <= 80 &&
            !s.Title.Contains('*') && !s.Title.Contains('\n') && !s.Title.Contains('\r') &&
            !string.IsNullOrWhiteSpace(s.Text) && ProfileText.RuneCount(s.Text) <= 8000) &&
        WireSize <= WireLimit;

    /// <summary>Serializes this input as UTF-8 JSON for an edit payload; throws if it breaks a hub rule.</summary>
    public string Payload()
    {
        if (!IsValid) throw HubException.InvalidResponse("POST /ui/profiles", "profile input breaks a hub rule");
        return JsonSerializer.Serialize(this, ProfilesJson.Default.ProfileInput);
    }
}

/// <summary>One agent's profile at the hub's revision (<c>GET /ui/profiles</c>).</summary>
public sealed record AgentProfile(
    string Agent,
    string Path,
    string Sha256,
    IReadOnlyList<ProfileSection> Sections,
    string Text)
{
    [JsonIgnore]
    public string Id => Agent;

    /// <summary>The sections in file order, each with its place.</summary>
    [JsonIgnore]
    public IReadOnlyList<ProfileSectionEntry> Entries => ProfileSectionEntry.Entries(Sections);
}

/// <summary>Every agent's profile at one git revision (<c>GET /ui/profiles</c>, owner feature `profiles`).</summary>
public sealed partial record ProfileList(string Db, string Revision, IReadOnlyList<AgentProfile> Profiles)
{
    /// <summary>The hub's feature word for agent profiles.</summary>
    public const string Feature = "profiles";

    /// <summary>The profile of <paramref name="agent"/>, or null when the list does not hold it.</summary>
    public AgentProfile? Of(string agent) => Profiles.FirstOrDefault(p => p is not null && p.Agent == agent);

    /// <summary>What breaks the hub's contract for this reading, or null when it is valid.</summary>
    public string? Problem(string database)
    {
        if (Db != database) return "the profiles are of another generation";
        if (Profiles.Count > 1000) return "more than 1000 profiles";
        if (Profiles.Any(p => p is null)) return "a profile entry is null";
        if (Profiles.Any(p => p.Sections.Any(s => s is null))) return "a profile section is null";
        if (Profiles.Select(p => p.Agent).Distinct(StringComparer.Ordinal).Count() != Profiles.Count)
            return "two profiles have one agent";
        if (!RevisionShape().IsMatch(Revision)) return "the revision is not a commit";
        if (!Profiles.All(p => ShaShape().IsMatch(p.Sha256) && Encoding.UTF8.GetByteCount(p.Text) <= 32_768))
            return "a profile has an invalid SHA-256 or exceeds 32 KiB";
        return null;
    }

    /// <summary>Validates this reading against <paramref name="database"/>, throwing <see cref="HubException"/> on failure.</summary>
    public void Validate(string database)
    {
        if (Problem(database) is { } why) throw HubException.InvalidResponse("GET /ui/profiles", why);
    }

    [GeneratedRegex(@"\A[a-f0-9]{40}\z", RegexOptions.CultureInvariant)]
    private static partial Regex RevisionShape();

    [GeneratedRegex(@"\A[a-f0-9]{64}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ShaShape();
}

/// <summary>The body of <c>POST /ui/profiles/&lt;agent&gt;</c>: the base SHA-256 and the full list of sections.</summary>
public sealed record ProfileSaveAsk(string BaseSha256, IReadOnlyList<ProfileSection> Sections);

/// <summary>The hub's receipt for <c>POST /ui/profiles/&lt;agent&gt;</c>.</summary>
public sealed partial record ProfileReceipt(
    bool Ok,
    string RequestId,
    string Agent,
    string Sha256,
    string Revision,
    bool Unchanged,
    string? Commit = null,
    string? Client = null,
    bool? Replayed = null,
    IReadOnlyList<string>? UpdatesRequested = null)
{
    /// <summary>True when this receipt confirms a profile save of <paramref name="agent"/> for <paramref name="requestId"/>.</summary>
    public bool Matches(string agent, Guid requestId) =>
        Ok &&
        string.Equals(RequestId, requestId.ToString("D"), StringComparison.OrdinalIgnoreCase) &&
        Agent == agent &&
        ShaShape().IsMatch(Sha256) &&
        RevisionShape().IsMatch(Revision) &&
        (Unchanged || (Commit is { } commit && RevisionShape().IsMatch(commit))) &&
        (UpdatesRequested is null || UpdatesRequested.All(u => u is not null));

    [GeneratedRegex(@"\A[a-f0-9]{40}\z", RegexOptions.CultureInvariant)]
    private static partial Regex RevisionShape();

    [GeneratedRegex(@"\A[a-f0-9]{64}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ShaShape();
}

/// <summary>The place of one section in a profile, for the agent's Behaviour tab. A known key is in a profile once, so
/// its occurrence is 0. Other sections count in file order: the second <c>other</c> section has occurrence 1.</summary>
public readonly record struct ProfileSectionID(string Key, int Occurrence = 0);

/// <summary>The plain name of each profile section, the one line that says what to write in it, and the hub's title
/// rules (UI-API.md, "Profiles").</summary>
public static partial class ProfileGuide
{
    /// <summary>The known keys in their usual order, each with the titles that the hub reads as that key. Every other
    /// title makes an <c>other</c> section.</summary>
    public static readonly IReadOnlyList<(string Key, IReadOnlyList<string> Titles)> Known =
    [
        ("character", ["Character"]),
        ("responsible_for", ["Responsible for"]),
        ("may_do", ["May do without asking", "What you may decide without the owner"]),
        ("must_ask", ["Must ask first", "What goes to the owner (Needs you)"]),
        ("knowledge", ["Knowledge"]),
        ("logins", ["Logins it may use", "Logins"]),
        ("knowledge_files", ["Knowledge files"]),
    ];

    /// <summary>The sections that every profile has exactly once. They cannot be deleted.</summary>
    public static readonly IReadOnlySet<string> Required = new HashSet<string>(StringComparer.Ordinal)
    {
        "character", "responsible_for", "may_do", "must_ask",
    };

    /// <summary>The known optional sections that a profile can hold at most once.</summary>
    public static readonly IReadOnlySet<string> Optional = new HashSet<string>(StringComparer.Ordinal)
    {
        "knowledge", "knowledge_files", "logins",
    };

    private static readonly IReadOnlyDictionary<string, string> Names = new Dictionary<string, string>(StringComparer.Ordinal)
    {
        ["character"] = "Character",
        ["responsible_for"] = "Responsible for",
        ["may_do"] = "May do without asking",
        ["must_ask"] = "Asks you first",
        ["knowledge"] = "Knowledge",
        ["logins"] = "Logins it may use",
        ["knowledge_files"] = "Knowledge files",
    };

    /// <summary>The key that the hub gives a title, as its <c>profile_key</c> does: a known title in any case, else <c>other</c>.</summary>
    public static string Key(string forTitle)
    {
        foreach (var (key, titles) in Known)
        {
            foreach (var title in titles)
            {
                if (string.Equals(title, forTitle, StringComparison.OrdinalIgnoreCase)) return key;
            }
        }
        return "other";
    }

    /// <summary>The name of a section in the app: the plain name of a known key, or the section's own title.</summary>
    public static string Name(string key, string title) =>
        Names.TryGetValue(key, out var plain) ? plain : title;

    /// <summary>What to write in a section, in one line.</summary>
    public static string Description(string key) => key switch
    {
        "character" => "How this agent behaves and sounds, in one or two sentences.",
        "responsible_for" => "What this agent owns and delivers.",
        "may_do" => "Decisions it can make alone.",
        "must_ask" => "What it must bring to you before it acts.",
        "knowledge" => "Facts and links that it must know.",
        "logins" => "Saved login names only, never passwords.",
        "knowledge_files" => "Files in knowledge/ that it reads first.",
        _ => "Extra rules for this agent.",
    };

    /// <summary>The files of a "Knowledge files" text, as the hub reads them: one <c>- knowledge/&lt;name&gt;.md</c>
    /// on each line. Null when any non-empty line has another form or traverses <c>..</c>.</summary>
    public static IReadOnlyList<string>? KnowledgePaths(string text)
    {
        var paths = new List<string>();
        foreach (var raw in text.Replace("\r\n", "\n", StringComparison.Ordinal).Split('\n'))
        {
            var item = raw.Trim();
            if (item.Length == 0) continue;
            if (!KnowledgeLineShape().IsMatch(item)) return null;
            var path = item[2..];
            if (path.Split('/').Contains("..", StringComparer.Ordinal)) return null;
            paths.Add(path);
        }
        return paths;
    }

    /// <summary>The text of a "Knowledge files" section with these files, sorted in ordinal order.</summary>
    public static string KnowledgeText(IEnumerable<string> paths) =>
        string.Join("\n", paths.OrderBy(p => p, StringComparer.Ordinal).Select(p => "- " + p));

    [GeneratedRegex(@"\A[-*] knowledge/[A-Za-z0-9._/-]+\.md\z", RegexOptions.CultureInvariant)]
    private static partial Regex KnowledgeLineShape();
}

/// <summary>One section of a profile, with its place, its plain name and what to write in it.</summary>
public sealed record ProfileSectionEntry(ProfileSectionID Id, ProfileSection Section)
{
    public string Name => ProfileGuide.Name(Section.Key, Section.Title);
    public string Description => ProfileGuide.Description(Section.Key);

    /// <summary>Character, Responsible for, May do without asking and Asks you first: a profile has each of them once.</summary>
    public bool IsRequired => ProfileGuide.Required.Contains(Section.Key);

    /// <summary>A rule of the agent's Behaviour: one of the required sections, or one that the owner added (<c>other</c>).
    /// Knowledge, logins and knowledge files are not rules.</summary>
    public bool IsRule => IsRequired || Section.Key == "other";

    /// <summary>Each section in file order, with its place.</summary>
    public static IReadOnlyList<ProfileSectionEntry> Entries(IReadOnlyList<ProfileSection> sections)
    {
        var seen = new Dictionary<string, int>(StringComparer.Ordinal);
        var entries = new List<ProfileSectionEntry>(sections.Count);
        foreach (var section in sections)
        {
            if (section is null) continue;
            var occurrence = seen.GetValueOrDefault(section.Key, 0);
            seen[section.Key] = occurrence + 1;
            entries.Add(new ProfileSectionEntry(new ProfileSectionID(section.Key, occurrence), section));
        }
        return entries;
    }
}

/// <summary>The first lines of a section's text, for its card. Only the editor shows the whole text.</summary>
public sealed record ProfilePreview
{
    /// <summary>The first lines that have text, each with at most the requested width.</summary>
    public ValueList<string> Lines { get; }

    /// <summary>The number of non-blank lines after the shown lines.</summary>
    public int More { get; }

    /// <summary>True when at least one shown line was cut to width.</summary>
    public bool Cut { get; }

    public ProfilePreview(string text, int lines = 4, int width = 240)
    {
        var count = Math.Max(0, lines);
        var limit = Math.Max(1, width);
        var all = text.Replace("\r\n", "\n", StringComparison.Ordinal)
            .Split('\n')
            .Where(line => line.Trim().Length > 0)
            .ToList();
        var shown = all.Take(count).ToList();
        var cutAny = false;
        var trimmed = new List<string>(shown.Count);
        foreach (var line in shown)
        {
            if (line.Length > limit)
            {
                cutAny = true;
                if (limit > 1)
                {
                    var cut = limit - 1;
                    if (cut > 0 && char.IsHighSurrogate(line[cut - 1])) cut--;
                    trimmed.Add(string.Concat(line.AsSpan(0, cut), "…"));
                }
                else
                {
                    trimmed.Add("…");
                }
            }
            else
            {
                trimmed.Add(line);
            }
        }
        Lines = new ValueList<string>(trimmed);
        More = all.Count - shown.Count;
        Cut = cutAny;
    }
}

/// <summary>What a rebase did to an open section edit.</summary>
public enum ProfileRebase
{
    /// <summary>The section is as it was when the edit started. Other sections can have changed.</summary>
    Unchanged,
    /// <summary>The saved title or text of this section also changed meanwhile.</summary>
    SectionChanged,
    /// <summary>The profile does not have this section now.</summary>
    Gone,
}

/// <summary>The owner's edit of one profile section. A save sends every section of the version that the edit is based
/// on, with only this section changed, added or left out, against that version's SHA-256. So the hub refuses it with
/// 409 when the profile changed meanwhile, and no other change is lost.</summary>
public sealed partial class ProfileSectionEdit
{
    public string Agent { get; }
    public ProfileSectionID Id { get; private set; }

    /// <summary>The SHA-256 of the profile version that a save goes against.</summary>
    public string BaseSha256 { get; private set; }

    /// <summary>The saved sections of that version.</summary>
    public IReadOnlyList<ProfileSection> Sections { get; private set; }

    /// <summary>A rule that the profile does not have yet: a save adds it as the last section.</summary>
    public bool IsNew { get; private set; }

    /// <summary>The owner's title. The editor shows it for an <c>other</c> section only.</summary>
    public string Title { get; set; }

    public string Text { get; set; }

    private ProfileSectionEdit(
        string agent,
        ProfileSectionID id,
        string baseSha256,
        IReadOnlyList<ProfileSection> sections,
        bool isNew,
        string title,
        string text)
    {
        Agent = agent;
        Id = id;
        BaseSha256 = baseSha256;
        Sections = sections;
        IsNew = isNew;
        Title = title;
        Text = text;
    }

    /// <summary>Opens an edit for section <paramref name="id"/> in <paramref name="profile"/>; null when absent.</summary>
    public static ProfileSectionEdit? Open(AgentProfile profile, ProfileSectionID id)
    {
        var entry = profile.Entries.FirstOrDefault(e => e.Id == id);
        return entry is null
            ? null
            : new ProfileSectionEdit(profile.Agent, id, profile.Sha256, profile.Sections.ToList(), false, entry.Section.Title, entry.Section.Text);
    }

    /// <summary>Starts a new rule of the owner: an <c>other</c> section after the last section, with no title and no text yet.</summary>
    public static ProfileSectionEdit NewRule(AgentProfile profile) =>
        new(profile.Agent, NextOther(profile.Sections), profile.Sha256, profile.Sections.ToList(), true, "", "");

    /// <summary>An independent copy of this edit, as sent in one save attempt.</summary>
    public ProfileSectionEdit Clone() =>
        new(Agent, Id, BaseSha256, Sections.ToList(), IsNew, Title, Text);

    private static ProfileSectionID NextOther(IReadOnlyList<ProfileSection> sections) =>
        new("other", sections.Count(s => s.Key == "other"));

    private int? Index
    {
        get
        {
            if (IsNew) return null;
            var entries = ProfileSectionEntry.Entries(Sections);
            for (var i = 0; i < entries.Count; i++)
            {
                if (entries[i].Id == Id) return i;
            }
            return null;
        }
    }

    /// <summary>This section as it is saved in the base version; null for a new rule.</summary>
    public ProfileSection? Saved => Index is { } idx ? Sections[idx] : null;

    public string Name => ProfileGuide.Name(Id.Key, NormalizedTitle);

    /// <summary>Every section but the four required ones can be deleted.</summary>
    public bool CanDelete => !ProfileGuide.Required.Contains(Id.Key);

    /// <summary>The title as the hub keeps it: one line without space at its ends and without a final period. A known
    /// section keeps its saved title, so that the hub reads the same key again.</summary>
    public string NormalizedTitle
    {
        get
        {
            if (Id.Key != "other") return Saved?.Title ?? Title;
            var value = Title.Trim();
            if (value.EndsWith('.')) value = value[..^1].Trim();
            return value;
        }
    }

    /// <summary>The text as the hub keeps it: Unix line ends, without empty space at its ends.</summary>
    public string NormalizedText => Text.Replace("\r\n", "\n", StringComparison.Ordinal).Trim();

    /// <summary>The text or title differs from the saved one. A new rule is always a change.</summary>
    public bool IsChanged => IsNew || (Saved is { } s && (s.Title != NormalizedTitle || s.Text != NormalizedText));

    /// <summary>Every section of the base version, with this section changed, added or, with <paramref name="deleting"/>, left out.</summary>
    public ProfileInput Input(bool deleting = false)
    {
        var result = Sections.ToList();
        var section = new ProfileSection(Id.Key, NormalizedTitle, NormalizedText);
        if (IsNew)
        {
            if (!deleting) result.Add(section);
        }
        else if (Index is { } idx)
        {
            if (deleting) result.RemoveAt(idx);
            else result[idx] = section;
        }
        return new ProfileInput(result);
    }

    /// <summary>The JSON payload of <see cref="Input"/>.</summary>
    public string Payload(bool deleting = false) => Input(deleting).Payload();

    /// <summary>The first hub rule that a save would break, in words, or null. <paramref name="catalog"/> holds the paths
    /// of the hub's knowledge catalog, for a "Knowledge files" section.</summary>
    public string? Problem(bool deleting = false, IReadOnlySet<string>? catalog = null)
    {
        if (!IsNew && Saved is null) return "This section is not in the profile now. Reload the profile.";
        if (deleting)
        {
            if (!CanDelete) return $"{Name} cannot be deleted. Every profile has it once.";
        }
        else
        {
            if (Id.Key == "other")
            {
                var title = NormalizedTitle;
                var titleLen = ProfileText.RuneCount(title);
                if (titleLen is 0 or > 80) return "A title has 1 to 80 characters.";
                if (title.IndexOfAny(['\n', '\r', '\u0085', '\u2028', '\u2029']) >= 0) return "A title has one line only.";
                if (title.Contains('*')) return "A title cannot contain *.";
                if (ProfileGuide.Key(title) != "other")
                    return $"“{title}” is the title of another section. Use another title.";
            }
            var text = NormalizedText;
            if (text.Length == 0)
            {
                return IsNew
                    ? "Write the text of this rule."
                    : CanDelete
                        ? "Write a text, or delete this section."
                        : "Write a text. This section cannot be empty.";
            }
            var count = ProfileText.RuneCount(text);
            if (count > 8000)
                return $"A text has at most {8000.ToString("N0", CultureInfo.InvariantCulture)} characters. This text has {count.ToString("N0", CultureInfo.InvariantCulture)}.";
            var heading = text.Split('\n').FirstOrDefault(line => SectionLineShape().IsMatch(line));
            if (heading is not null)
            {
                var cut = Math.Min(heading.Length, 40);
                if (cut > 0 && cut < heading.Length && char.IsHighSurrogate(heading[cut - 1])) cut--;
                var prefix = heading[..cut];
                return $"A line cannot start like a section title: “{prefix}”.";
            }
            if (Id.Key == "knowledge_files")
            {
                var paths = ProfileGuide.KnowledgePaths(text);
                if (paths is null) return "Each line names one file, for example “- knowledge/services.md”.";
                if (paths.Count is < 1 or > 32 || paths.Distinct(StringComparer.Ordinal).Count() != paths.Count)
                    return "Select 1 to 32 different files.";
                if (catalog is not null && paths.FirstOrDefault(p => !catalog.Contains(p)) is { } missing)
                    return $"{missing} is not in the knowledge catalog. Clear it before you save.";
            }
        }
        // The hub checks every section of the profile, not only this one.
        var input = Input(deleting);
        if (input.Sections.FirstOrDefault(s => ProfileGuide.Key(s.Title) != s.Key) is { } other)
            return $"The section “{other.Title}” has the title of another section. The hub cannot save this profile until that title changes.";
        if (input.WireSize > ProfileInput.WireLimit)
            return "The whole profile must stay under 32 KiB. Make this text shorter.";
        if (!input.IsValid)
            return "Another section of this profile breaks a hub rule. Check the profile file.";
        return null;
    }

    /// <summary>Takes a newer version as the base: the other sections become that version's, and the owner's title and
    /// text stay. The section is found at its place. An <c>other</c> section must also keep its saved title there, or it
    /// is found by that title. A new rule goes after the newer version's last section.</summary>
    public ProfileRebase Rebase(AgentProfile profile)
    {
        if (profile.Agent != Agent) return ProfileRebase.Gone;
        if (IsNew)
        {
            Id = NextOther(profile.Sections);
            BaseSha256 = profile.Sha256;
            Sections = profile.Sections.ToList();
            return ProfileRebase.Unchanged;
        }
        if (Saved is not { } before) return ProfileRebase.Gone;
        var entries = profile.Entries;
        var place = Id;
        ProfileSectionEntry? found = place.Key != "other"
            ? entries.FirstOrDefault(e => e.Id == place)
            : entries.FirstOrDefault(e => e.Id == place && e.Section.Title == before.Title)
              ?? entries.FirstOrDefault(e => e.Section.Key == "other" && e.Section.Title == before.Title)
              ?? entries.FirstOrDefault(e => e.Id == place);
        if (found is null) return ProfileRebase.Gone;
        Id = found.Id;
        BaseSha256 = profile.Sha256;
        Sections = profile.Sections.ToList();
        return found.Section == before ? ProfileRebase.Unchanged : ProfileRebase.SectionChanged;
    }

    /// <summary>The hub saved <paramref name="after"/>, this edit as it was sent, as the version <paramref name="sha256"/>.
    /// That version is the new base: a later save goes against it, and the owner's newer text stays.</summary>
    public void Update(ProfileSectionEdit after, string sha256)
    {
        Id = after.Id;
        BaseSha256 = sha256;
        Sections = after.Input().Sections.ToList();
        IsNew = false;
    }

    [GeneratedRegex(@"\A\*\*[^*\n]+?\.\*\*", RegexOptions.CultureInvariant)]
    private static partial Regex SectionLineShape();
}

/// <summary>The outcome of a profile section save attempt.</summary>
public enum ProfileSaveOutcomeKind
{
    /// <summary>The hub saved the edit, or an earlier change already gave the section the same state.</summary>
    Saved,
    /// <summary>HTTP 409: the profile changed meanwhile, or the hub checkout could not take a change now.</summary>
    ChangedMeanwhile,
    /// <summary>HTTP 409 followed by a reload showed that the same section changed elsewhere with conflicting words.</summary>
    ChangedElsewhere,
    /// <summary>HTTP 409 followed by a reload showed that another change removed this section.</summary>
    Gone,
    /// <summary>Another refusal (client validation or non-409 hub refusal), in words. Nothing was saved.</summary>
    Refused,
    /// <summary>The request did not receive a definitive answer yet.</summary>
    Waiting,
    /// <summary>The hub's generation changed; the app must read the fleet again.</summary>
    GenerationChanged,
}

/// <summary>What a profile save means for its editor.</summary>
public sealed record ProfileSaveOutcome(
    ProfileSaveOutcomeKind Kind,
    string? Words = null,
    ProfileReceipt? Receipt = null,
    AgentProfile? Current = null)
{
    public static ProfileSaveOutcome Saved(ProfileReceipt? receipt = null) =>
        new(ProfileSaveOutcomeKind.Saved, Receipt: receipt);

    public static ProfileSaveOutcome ChangedMeanwhile(string words) =>
        new(ProfileSaveOutcomeKind.ChangedMeanwhile, Words: words);

    public static ProfileSaveOutcome ChangedElsewhere(AgentProfile current, string? words = null) =>
        new(ProfileSaveOutcomeKind.ChangedElsewhere, Words: words, Current: current);

    public static ProfileSaveOutcome Gone(string? words = null) =>
        new(ProfileSaveOutcomeKind.Gone, Words: words);

    public static ProfileSaveOutcome Refused(string words) =>
        new(ProfileSaveOutcomeKind.Refused, Words: words);

    public static ProfileSaveOutcome Waiting(string? words = null) =>
        new(ProfileSaveOutcomeKind.Waiting, Words: words);

    public static ProfileSaveOutcome GenerationChanged() =>
        new(ProfileSaveOutcomeKind.GenerationChanged);

    /// <summary>Maps a <see cref="HubException"/> from a profile save to its editor outcome.</summary>
    public static ProfileSaveOutcome FromException(HubException error) => error switch
    {
        { IsGenerationChanged: true } => GenerationChanged(),
        { Kind: HubErrorKind.Refusal, Status: 409 } => ChangedMeanwhile(error.HubWords ?? error.Message),
        { Kind: HubErrorKind.Refusal } => Refused(error.HubWords ?? error.Message),
        _ => Waiting(error.Message),
    };
}

file static class ProfileText
{
    public static int RuneCount(string text)
    {
        var count = 0;
        foreach (var _ in text.EnumerateRunes()) count++;
        return count;
    }
}
