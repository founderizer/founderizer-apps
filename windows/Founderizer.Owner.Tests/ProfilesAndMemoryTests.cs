using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization.Metadata;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Agents;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Owner.Tests;

/// <summary>Break-first unit tests for Wave C L7b: agent profiles and section edits (including 409 rebase), agent
/// memory, working notes, Behaviour wake-up triggers (<c>form == "read"</c> and <c>joined</c> runs), default models,
/// and <see cref="ProfilesClient"/>.</summary>
[TestClass]
public sealed class ProfilesAndMemoryTests
{
    private const string Db = "db-1";
    private static readonly string BaseSha = new('a', 64);
    private static readonly string NewerSha = new('b', 64);
    private static readonly string SavedSha = new('d', 64);
    private static readonly string CommitHash = new('c', 40);

    private static IReadOnlyList<ProfileSection> SampleSections() =>
    [
        new("character", "Character", "Calm and exact."),
        new("responsible_for", "Responsible for", "Linux work on the VPS."),
        new("other", "How you work", "Small steps.\n\n- Check first\n- Then act"),
        new("may_do", "What you may decide without the owner", "Read files."),
        new("must_ask", "What goes to the owner (Needs you)", "Anything that costs money."),
        new("logins", "Logins", "`pilot-site-a` (`bws://11111111-2222-4333-8444-55555555555b`)"),
        new("other", "Proof", "A screenshot for each browser task."),
        new("knowledge_files", "Knowledge files", "- knowledge/services.md"),
    ];

    private static AgentProfile SampleProfile(IReadOnlyList<ProfileSection>? sections = null, string? sha256 = null, string agent = "vps") =>
        new(agent, $"profiles/{agent}.md", sha256 ?? BaseSha, sections ?? SampleSections(), "");

    private sealed class StubCalls : IProfilesCalls
    {
        private readonly Func<string, string, string> onGet;
        private readonly Func<string, string, Guid, string> onPost;

        public StubCalls(
            Func<string, string, string>? onGet = null,
            Func<string, string, Guid, string>? onPost = null,
            string? database = Db)
        {
            this.onGet = onGet ?? ((route, _) => throw new InvalidOperationException($"unexpected GET {route}"));
            this.onPost = onPost ?? ((route, _, _) => throw new InvalidOperationException($"unexpected POST {route}"));
            Database = database;
        }

        public string? Database { get; set; }
        public List<(string Route, string Database)> Gets { get; } = [];
        public List<(string Route, string Body, Guid RequestId)> Posts { get; } = [];

        public Task<OwnerAnswer<T>> GetAsync<T>(string route, string database, JsonTypeInfo<T> type, int limit, CancellationToken ct)
            where T : class
        {
            Gets.Add((route, database));
            var raw = onGet(route, database);
            return Task.FromResult(new OwnerAnswer<T>(JsonSerializer.Deserialize(raw, type)));
        }

        public Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(
            string route,
            TBody body,
            JsonTypeInfo<TBody> bodyType,
            JsonTypeInfo<TAnswer> answerType,
            Guid? requestId,
            CancellationToken ct)
            where TAnswer : class
        {
            var id = requestId ?? Guid.NewGuid();
            var serialized = JsonSerializer.Serialize(body, bodyType);
            Posts.Add((route, serialized, id));
            var raw = onPost(route, serialized, id);
            return Task.FromResult(new OwnerAnswer<TAnswer>(JsonSerializer.Deserialize(raw, answerType)));
        }
    }

    /// <summary>Every feature constant matches its exact hub <c>ui_features</c> wire word. Bug: a typo in a feature
    /// constant causes the app to hide profiles, memory, notes, schedules or default models on every hub.</summary>
    [TestMethod]
    public void Feature_names_match_hub_wire_names()
    {
        var actual = new[]
        {
            ProfileList.Feature,
            AgentMemory.Feature,
            AgentNotes.Feature,
            TriggerList.Feature,
            TriggerList.ChecksFeature,
            DefaultModelsPage.Feature,
            DefaultModelsPage.SettingsFeature,
        };
        var expected = new[]
        {
            "profiles",
            "agent_memory",
            "agent_notes",
            "triggers",
            "trigger_checks",
            "default_models",
            "settings",
        };
        CollectionAssert.AreEqual(expected, actual);
    }

    /// <summary><see cref="ProfileGuide"/> maps known titles case-insensitively, keeps app display names apart from
    /// hub titles, rejects path traversal in knowledge files, and <see cref="ProfilePreview"/> keeps only non-blank
    /// leading lines. Bug: treating "Asks you first" as a hub title for <c>must_ask</c> causes the hub to reject a
    /// save, or accepting <c>..</c> in knowledge files lets a bad path reach the hub.</summary>
    [TestMethod]
    public void Profile_guide_maps_known_titles_entries_descriptions_and_knowledge_paths()
    {
        var entries = SampleProfile().Entries;
        CollectionAssert.AreEqual(
            new[]
            {
                new ProfileSectionID("character"),
                new ProfileSectionID("responsible_for"),
                new ProfileSectionID("other", 0),
                new ProfileSectionID("may_do"),
                new ProfileSectionID("must_ask"),
                new ProfileSectionID("logins"),
                new ProfileSectionID("other", 1),
                new ProfileSectionID("knowledge_files"),
            },
            entries.Select(e => e.Id).ToList());
        CollectionAssert.AreEqual(
            new[]
            {
                "Character", "Responsible for", "How you work", "May do without asking",
                "Asks you first", "Logins it may use", "Proof", "Knowledge files",
            },
            entries.Select(e => e.Name).ToList());
        CollectionAssert.AreEqual(
            new[] { "character", "responsible_for", "may_do", "must_ask" },
            entries.Where(e => e.IsRequired).Select(e => e.Section.Key).ToList());
        CollectionAssert.AreEqual(
            new[] { "Character", "Responsible for", "How you work", "May do without asking", "Asks you first", "Proof" },
            entries.Where(e => e.IsRule).Select(e => e.Name).ToList());

        Assert.AreEqual("other", ProfileGuide.Key("Asks you first"), "app display name is not a hub title for must_ask");
        Assert.AreEqual("character", ProfileGuide.Key("character"));
        Assert.AreEqual("must_ask", ProfileGuide.Key("What goes to the owner (Needs you)"));
        Assert.AreEqual("logins", ProfileGuide.Key("LOGINS"));
        Assert.AreEqual("other", ProfileGuide.Key("How you work"));
        Assert.AreEqual("Proof", ProfileGuide.Name("other", "Proof"));
        Assert.AreEqual("Extra rules for this agent.", ProfileGuide.Description("a_future_key"));

        CollectionAssert.AreEqual(
            new[] { "knowledge/brand.md", "knowledge/services.md" },
            ProfileGuide.KnowledgePaths("- knowledge/brand.md\r\n\r\n* knowledge/services.md\n")?.ToList());
        Assert.IsNull(ProfileGuide.KnowledgePaths("- knowledge/../team.md"), "parent traversal must be rejected");
        Assert.IsNull(ProfileGuide.KnowledgePaths("knowledge/services.md"), "missing list bullet must be rejected");
        Assert.AreEqual(
            "- knowledge/brand.md\n- knowledge/services.md",
            ProfileGuide.KnowledgeText(["knowledge/services.md", "knowledge/brand.md"]));

        var preview = new ProfilePreview("One\r\n\r\nTwo\n  - three\n\nFour\nFive\nSix");
        CollectionAssert.AreEqual(new[] { "One", "Two", "  - three", "Four" }, preview.Lines.ToList());
        Assert.AreEqual(2, preview.More);
        Assert.IsFalse(preview.Cut);

        var longPreview = new ProfilePreview(new string('x', 300), width: 240);
        Assert.AreEqual(1, longPreview.Lines.Count);
        Assert.AreEqual(240, longPreview.Lines[0].Length);
        StringAssert.EndsWith(longPreview.Lines[0], "…");
        Assert.IsTrue(longPreview.Cut);
        Assert.AreEqual(0, longPreview.More);
        Assert.AreEqual(0, new ProfilePreview("  \n").Lines.Count);

        // Surrogate-pair-safe truncation never leaves a lone UTF-16 high surrogate before "…".
        var emojiPreview = new ProfilePreview("ab\U0001F600cd", lines: 1, width: 4);
        Assert.IsTrue(emojiPreview.Cut);
        Assert.AreEqual("ab…", emojiPreview.Lines[0]);
    }

    /// <summary><see cref="ProfileSectionEdit"/> enforces every hub rule on edit, add and delete before anything goes
    /// over the wire. Bug: letting the owner delete a required section, write a line starting like <c>**Title.**</c>,
    /// overwrite a known section's saved title, or exceed 32 KiB causes a 400 refusal after losing editor context.</summary>
    [TestMethod]
    public void Profile_section_edit_enforces_hub_rules_on_edit_add_and_delete()
    {
        var sections = SampleSections();
        var profile = SampleProfile(sections);
        var catalog = new HashSet<string>(StringComparer.Ordinal) { "knowledge/services.md", "knowledge/brand.md" };

        var edit = ProfileSectionEdit.Open(profile, new ProfileSectionID("character"))!;
        Assert.IsFalse(edit.IsChanged);
        Assert.IsNull(edit.Problem());
        edit.Text = "  Calm and exact.\r\n";
        Assert.IsFalse(edit.IsChanged, "whitespace and CRLF-only edits are unchanged");
        edit.Text = "Calm, exact and brief.\r\nNo jokes.\n";
        Assert.IsTrue(edit.IsChanged);
        Assert.AreEqual(new ProfileSection("character", "Character", "Calm, exact and brief.\nNo jokes."), edit.Input().Sections[0]);
        CollectionAssert.AreEqual(sections.Skip(1).ToList(), edit.Input().Sections.Skip(1).ToList());

        // Known section keeps its saved title even if Title is mutated.
        var mustAsk = ProfileSectionEdit.Open(profile, new ProfileSectionID("must_ask"))!;
        mustAsk.Title = "Must ask first";
        mustAsk.Text = "Anything that costs money or leaves the building.";
        Assert.AreEqual("What goes to the owner (Needs you)", mustAsk.Input().Sections[4].Title);

        // Other section title normalization and validation.
        var proof = ProfileSectionEdit.Open(profile, new ProfileSectionID("other", 1))!;
        Assert.IsTrue(proof.CanDelete);
        proof.Title = "  Evidence. ";
        Assert.AreEqual("Evidence", proof.NormalizedTitle);
        Assert.IsNull(proof.Problem());
        proof.Title = "Character";
        Assert.AreEqual("“Character” is the title of another section. Use another title.", proof.Problem());
        proof.Title = "Two * marks";
        Assert.AreEqual("A title cannot contain *.", proof.Problem());
        proof.Title = "Line 1\nLine 2";
        Assert.AreEqual("A title has one line only.", proof.Problem());
        proof.Title = new string('t', 81);
        Assert.AreEqual("A title has 1 to 80 characters.", proof.Problem());

        // Required sections cannot be deleted; optional sections can.
        foreach (var key in new[] { "character", "responsible_for", "may_do", "must_ask" })
        {
            var req = ProfileSectionEdit.Open(profile, new ProfileSectionID(key))!;
            Assert.IsFalse(req.CanDelete);
            Assert.AreEqual($"{req.Name} cannot be deleted. Every profile has it once.", req.Problem(deleting: true));
        }
        var logins = ProfileSectionEdit.Open(profile, new ProfileSectionID("logins"))!;
        Assert.IsNull(logins.Problem(deleting: true));
        Assert.AreEqual(sections.Count - 1, logins.Input(deleting: true).Sections.Count);
        Assert.IsFalse(logins.Input(deleting: true).Sections.Any(s => s.Key == "logins"));

        // Text limits, section-heading lookalikes, wire limit, and knowledge catalog checks.
        var resp = ProfileSectionEdit.Open(profile, new ProfileSectionID("responsible_for"))!;
        resp.Text = " \n ";
        Assert.AreEqual("Write a text. This section cannot be empty.", resp.Problem());
        resp.Text = new string('w', 8001);
        Assert.AreEqual("A text has at most 8,000 characters. This text has 8,001.", resp.Problem());
        resp.Text = new string('w', 8000);
        Assert.IsNull(resp.Problem());
        resp.Text = "Linux work.\n**Proof.** A screenshot.";
        Assert.AreEqual("A line cannot start like a section title: “**Proof.** A screenshot.”.", resp.Problem());
        resp.Text = "**" + new string('a', 32) + ".** x\U0001F600y";
        var emojiHeadingProblem = resp.Problem()!;
        Assert.IsFalse(emojiHeadingProblem.Any(char.IsSurrogate), "40-char truncation must not split a surrogate pair");

        var large = sections.ToList();
        large.Insert(2, new ProfileSection("other", "Long notes", new string('n', 8000)));
        large.Insert(2, new ProfileSection("other", "More notes", new string('n', 8000)));
        large.Insert(2, new ProfileSection("other", "Old notes", new string('n', 8000)));
        var big = ProfileSectionEdit.Open(SampleProfile(large), new ProfileSectionID("character"))!;
        big.Text = new string('c', 8000);
        Assert.AreEqual("The whole profile must stay under 32 KiB. Make this text shorter.", big.Problem());
        big.Text = "Calm.";
        Assert.IsNull(big.Problem());

        var files = ProfileSectionEdit.Open(profile, new ProfileSectionID("knowledge_files"))!;
        files.Text = "- knowledge/missing.md";
        Assert.AreEqual("knowledge/missing.md is not in the knowledge catalog. Clear it before you save.", files.Problem(catalog: catalog));
        files.Text = "services.md";
        Assert.AreEqual("Each line names one file, for example “- knowledge/services.md”.", files.Problem(catalog: catalog));
        files.Text = "";
        Assert.AreEqual("Write a text, or delete this section.", files.Problem(catalog: catalog));
        files.Text = "- knowledge/services.md\n- knowledge/services.md";
        Assert.AreEqual("Select 1 to 32 different files.", files.Problem(catalog: catalog));

        // Broken title on another section blocks saving any section.
        var broken = sections.ToList();
        broken[2] = new ProfileSection("other", "Knowledge", "A second knowledge section.");
        var onBroken = ProfileSectionEdit.Open(SampleProfile(broken), new ProfileSectionID("character"))!;
        Assert.AreEqual(
            "The section “Knowledge” has the title of another section. The hub cannot save this profile until that title changes.",
            onBroken.Problem());

        // New rule appends after last section and Update advances base while keeping newer owner text.
        var rule = ProfileSectionEdit.NewRule(profile);
        Assert.IsTrue(rule.IsNew);
        Assert.IsTrue(rule.IsChanged);
        Assert.IsNull(rule.Saved);
        Assert.AreEqual(new ProfileSectionID("other", 2), rule.Id);
        Assert.AreEqual("A title has 1 to 80 characters.", rule.Problem());
        rule.Title = "Tone.";
        Assert.AreEqual("Write the text of this rule.", rule.Problem());
        rule.Text = "Short answers.\r\n";
        Assert.IsNull(rule.Problem());
        Assert.AreEqual(sections.Count + 1, rule.Input().Sections.Count);
        Assert.AreEqual(new ProfileSection("other", "Tone", "Short answers."), rule.Input().Sections[^1]);
        Assert.AreEqual(sections.Count, rule.Input(deleting: true).Sections.Count);

        var sent = rule.Clone();
        rule.Text = "Short answers. No jokes.";
        rule.Update(sent, SavedSha);
        Assert.IsFalse(rule.IsNew);
        Assert.AreEqual(SavedSha, rule.BaseSha256);
        Assert.AreEqual(new ProfileSection("other", "Tone", "Short answers."), rule.Saved);
        Assert.IsTrue(rule.IsChanged);
        Assert.AreEqual("Short answers. No jokes.", rule.Input().Sections[^1].Text);
        rule.Text = "Short answers.";
        Assert.IsFalse(rule.IsChanged);
    }

    /// <summary><see cref="ProfileSectionEdit.Rebase"/> distinguishes unrelated changes, conflicts on the same
    /// section, shifted <c>other</c> indices, and deleted sections. Bug: rebasing blindly by index silently overwrites
    /// a different <c>other</c> rule when an earlier one was deleted, or clobbers a concurrent edit on the same rule.</summary>
    [TestMethod]
    public void Profile_section_edit_rebase_handles_unrelated_change_conflict_move_and_removal()
    {
        var sections = SampleSections();
        var edit = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("responsible_for"))!;
        edit.Text = "Linux work on the VPS and its backups.";

        // Unrelated section changed -> Unchanged, owner's edit stays and other section updates.
        var unrelated = sections.ToList();
        unrelated[0] = unrelated[0] with { Text = "Calm, exact and quiet." };
        var rebased = edit.Clone();
        Assert.AreEqual(ProfileRebase.Unchanged, rebased.Rebase(SampleProfile(unrelated, NewerSha)));
        Assert.AreEqual(NewerSha, rebased.BaseSha256);
        Assert.AreEqual("Calm, exact and quiet.", rebased.Input().Sections[0].Text);
        Assert.AreEqual(edit.Text, rebased.Input().Sections[1].Text);

        // Same section changed -> SectionChanged, owner's text preserved alongside new Saved.
        var conflicting = unrelated.ToList();
        conflicting[1] = conflicting[1] with { Text = "Linux work and the nightly backup." };
        var conflicted = edit.Clone();
        Assert.AreEqual(ProfileRebase.SectionChanged, conflicted.Rebase(SampleProfile(conflicting, NewerSha)));
        Assert.AreEqual(edit.Text, conflicted.Text);
        Assert.AreEqual("Linux work and the nightly backup.", conflicted.Saved?.Text);

        // Deleted optional section -> Gone.
        var logins = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("logins"))!;
        Assert.AreEqual(ProfileRebase.Gone, logins.Rebase(SampleProfile(sections.Where(s => s.Key != "logins").ToList(), NewerSha)));

        // Other section moved earlier when first other section was removed -> matched by saved title.
        var proof = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("other", 1))!;
        var moved = sections.ToList();
        moved.RemoveAt(2);
        Assert.AreEqual(ProfileRebase.Unchanged, proof.Rebase(SampleProfile(moved, NewerSha)));
        Assert.AreEqual(new ProfileSectionID("other", 0), proof.Id);
        Assert.AreEqual("Proof", proof.Saved?.Title);

        // Different agent -> Gone.
        Assert.AreEqual(ProfileRebase.Gone, edit.Clone().Rebase(SampleProfile(sections, NewerSha, agent: "studio")));

        // Outcome mapping for HubException.
        Assert.AreEqual(ProfileSaveOutcomeKind.ChangedMeanwhile,
            ProfileSaveOutcome.FromException(HubException.Refusal(409, null, "the profile changed meanwhile; reload it")).Kind);
        Assert.AreEqual(ProfileSaveOutcomeKind.GenerationChanged,
            ProfileSaveOutcome.FromException(HubException.Refusal(409, null, "hub changed", code: "hub_changed")).Kind);
        Assert.AreEqual(ProfileSaveOutcomeKind.Refused,
            ProfileSaveOutcome.FromException(HubException.Refusal(400, null, "bad section")).Kind);
        Assert.AreEqual(ProfileSaveOutcomeKind.Waiting,
            ProfileSaveOutcome.FromException(HubException.NoAnswer()).Kind);
    }

    /// <summary><see cref="AgentMemory"/> decodes hub evidence, formats row news in left-to-right order, tolerates
    /// unknown kinds and retyped marks from newer hubs, and refuses contradictory readings. Bug: strict decoding of
    /// optional evidence fields hides every lesson when a hub adds a new kind or removes <c>stale</c>.</summary>
    [TestMethod]
    public void Agent_memory_decodes_evidence_and_tolerates_unknown_kinds_and_retyped_marks()
    {
        const string json = """
            {"db":"db-1","agent":"vps","total":4,"lessons":[
              {"id":4,"kind":"lesson","about":"the pool","text":"Retire a signed-out account before the next run.",
               "prevents":"The same outage again","at":1789444000.0,"task":16,"contradicted":0,"contradicted_at":null,
               "stale":false,"held":1,"held_until":1797220000.0,"cost_minutes":null,"recheck":null},
              {"id":3,"kind":"dead_end","about":"stripe","text":"A test key cannot refund a live charge.",
               "prevents":"paying for this dead end a second time","at":1792896400.0,"task":15,"contradicted":0,
               "contradicted_at":null,"stale":false,"held":0,"held_until":null,"cost_minutes":180,
               "recheck":"One refund with the test key: a 400 says the wall stands."},
              {"id":2,"kind":"lesson","about":"the shop","text":"The deploy fails when the lock file is stale.",
               "prevents":"R-1 opening a case","at":1792468000.0,"task":14,"contradicted":1,"contradicted_at":1792813600.0,
               "stale":false,"held":0,"held_until":null,"cost_minutes":null,"recheck":null},
              {"id":1,"kind":"lesson","about":"the pool","text":"Check the signed-in pool count first.",
               "prevents":"Twenty minutes in the logs","at":1786852000.0,"task":12,"contradicted":0,
               "contradicted_at":null,"stale":true,"held":0,"held_until":null,"cost_minutes":null,"recheck":null}]}
            """;
        var memory = JsonSerializer.Deserialize(json, ProfilesJson.Default.AgentMemory)!;
        memory.Validate(Db, "vps");
        Assert.AreEqual(4, memory.Total);
        CollectionAssert.AreEqual(new[] { 4L, 3L, 2L, 1L }, memory.Lessons.Select(l => l.Id).ToList());
        Assert.AreEqual(0, memory.Lessons[0].News.Count);
        CollectionAssert.AreEqual(new[] { LessonNews.DeadEnd }, memory.Lessons[1].News.ToList());
        Assert.AreEqual(180, memory.Lessons[1].CostMinutes);
        CollectionAssert.AreEqual(new[] { LessonNews.Contradicted(1) }, memory.Lessons[2].News.ToList());
        CollectionAssert.AreEqual(new[] { LessonNews.Stale }, memory.Lessons[3].News.ToList());

        var aged = new MemoryLesson(9, "x", Kind: MemoryKind.DeadEnd, About: "stripe", Contradicted: 3, Stale: true);
        CollectionAssert.AreEqual(
            new[] { "Dead end", "Stale", "Contradicted 3 times" },
            aged.News.Select(n => n.Words).ToList());
        Assert.AreEqual("Contradicted", LessonNews.Contradicted(1).Words);

        // Unknown kind, retyped marks, minimal fields, and numeric kind never fail decode.
        const string futureJson = """
            {"db":"db-1","agent":"vps","total":3,"lessons":[
              {"id":3,"kind":"rule","about":"the fleet","text":"A kind from a newer hub.","stale":"maybe",
               "contradicted":null,"surprise":{"new":true}},
              {"id":2,"text":"Only the lesson itself."},
              {"id":1,"kind":7,"about":"x","text":"A kind that is not text.","held":2}]}
            """;
        var future = JsonSerializer.Deserialize(futureJson, ProfilesJson.Default.AgentMemory)!;
        future.Validate(Db, "vps");
        Assert.AreEqual(MemoryKind.Other("rule"), future.Lessons[0].Kind);
        Assert.AreEqual(0, future.Lessons[0].News.Count);
        Assert.IsFalse(future.Lessons[0].Stale);
        Assert.AreEqual(0, future.Lessons[0].Contradicted);
        Assert.AreEqual(MemoryKind.Lesson, future.Lessons[1].Kind);
        Assert.AreEqual("", future.Lessons[1].About);
        Assert.AreEqual(MemoryKind.Other(""), future.Lessons[2].Kind);
        Assert.AreEqual(2, future.Lessons[2].Held);

        // Invalid readings are refused.
        foreach (var bad in new[]
                 {
                     """{"db":"other","agent":"vps","total":0,"lessons":[]}""",
                     """{"db":"db-1","agent":"studio","total":0,"lessons":[]}""",
                     """{"db":"db-1","agent":"vps","total":0,"lessons":[{"id":1,"text":"x"}]}""",
                     """{"db":"db-1","agent":"vps","total":2,"lessons":[{"id":1,"text":"x"},{"id":1,"text":"y"}]}""",
                     """{"db":"db-1","agent":"vps","total":1,"lessons":[{"id":0,"text":"x"}]}""",
                 })
        {
            var decoded = JsonSerializer.Deserialize(bad, ProfilesJson.Default.AgentMemory)!;
            Assert.ThrowsExactly<HubException>(() => decoded.Validate(Db, "vps"));
        }
        Assert.ThrowsExactly<JsonException>(() =>
            JsonSerializer.Deserialize("""{"db":"db-1","agent":"vps","total":1,"lessons":[{"id":1}]}""", ProfilesJson.Default.AgentMemory));
    }

    /// <summary><see cref="AgentNotes"/> decodes current notes and earlier versions, treats empty notes cleanly, and
    /// refuses contradictory revision histories. Bug: showing text with revision 0 or a newest version whose revision
    /// differs from the current revision displays unbacked notes.</summary>
    [TestMethod]
    public void Agent_notes_decodes_versions_and_rejects_contradictory_revisions()
    {
        const string written = """
            {"db":"db-1","agent":"vps","text":"  Read the check first.\n","revision":2,"versions":[
              {"revision":2,"text":"Read the check first.","why":"the daily review","by":"vps","at":1000.5,"task":90,"duty_case":7},
              {"revision":1,"text":"Start with the queue.","why":"first notes","by":"vps","at":900.0,"task":81,"duty_case":null}]}
            """;
        var notes = JsonSerializer.Deserialize(written, ProfilesJson.Default.AgentNotes)!;
        notes.Validate(Db, "vps");
        Assert.AreEqual("Read the check first.", notes.NoteSaid);
        Assert.AreEqual("Read the check first.", notes.Said);
        CollectionAssert.AreEqual(new[] { 1 }, notes.NoteEarlier.Select(v => v.Revision).ToList());
        Assert.AreEqual(7L, notes.Versions[0].DutyCase);
        Assert.IsNull(notes.Versions[1].DutyCase);

        var empty = JsonSerializer.Deserialize("""{"db":"db-1","agent":"vps","text":null,"revision":0,"versions":[]}""",
            ProfilesJson.Default.AgentNotes)!;
        empty.Validate(Db, "vps");
        Assert.IsNull(empty.NoteSaid);
        Assert.AreEqual(0, empty.NoteEarlier.Count);

        foreach (var bad in new[]
                 {
                     """{"db":"other","agent":"vps","text":null,"revision":0,"versions":[]}""",
                     """{"db":"db-1","agent":"studio","text":null,"revision":0,"versions":[]}""",
                     """{"db":"db-1","agent":"vps","text":"x","revision":2,"versions":[]}""",
                     """{"db":"db-1","agent":"vps","text":null,"revision":0,"versions":[{"revision":1,"text":"x"}]}""",
                     """{"db":"db-1","agent":"vps","text":"x","revision":2,"versions":[{"revision":1,"text":"x"}]}""",
                     """{"db":"db-1","agent":"vps","text":"x","revision":1,"versions":[{"revision":1,"text":"x"},{"revision":1,"text":"y"}]}""",
                     """{"db":"db-1","agent":"vps","text":"","revision":0,"versions":[]}""",
                 })
        {
            var decoded = JsonSerializer.Deserialize(bad, ProfilesJson.Default.AgentNotes)!;
            Assert.ThrowsExactly<HubException>(() => decoded.Validate(Db, "vps"));
        }
    }

    /// <summary><see cref="TriggerList"/> decodes hub read checks (<c>form == "read"</c>, UI-API.md 1.191), saved
    /// lines checks, and pinned checks; treats <c>joined</c> runs as no trouble (PARITY.md); and formats Behaviour
    /// summaries. Bug: refusing <c>form == "read"</c> hides every rule on a hub with Gmail reads, and flagging
    /// <c>joined</c> as trouble marks healthy busy watches as broken.</summary>
    [TestMethod]
    public void Triggers_decode_read_form_checks_joined_runs_and_behaviour_summaries()
    {
        var json = $$$"""
            {"db":"db-1","triggers":[
              {"id":6,"agent":"vps","state":"active","revision":1,
               "schedule":{"kind":"every","minutes":15},
               "task":{"title":"Read mail","details":"","done_when":"triaged","needs":"none"},
               "check":{"form":"read","read":"gmail_label","args":{"labels":["INBOX"],"hours":48},
                        "path":"checks/no_file_read_by_the_hub.py","commit":"{{{new string('0', 40)}}}","sha256":"{{{NewerSha}}}"},
               "last_run":{"id":12,"due":1763700000,"manual":false,"revision":1,"state":"joined","created":1763700001},
               "created":1763600000,"updated":1763600000,"request_id":"r-read","created_by":"support"},
              {"id":5,"agent":"vps","state":"active","revision":2,
               "schedule":{"kind":"daily","time":"09:00","days":["mon","fri"],"timezone":"UTC"},
               "task":{"title":"Open tickets","details":"","done_when":"answered","needs":"none",
                       "send":{"to":"owner","name":null}},
               "check":{"form":"lines","code":"saved","sha256":"{{{BaseSha}}}","bytes":42,"code_by":"vps",
                        "args":{},"timeout_seconds":60,"approval":{"prompt":0,"approver":"INVALID"}},
               "last_run":{"id":11,"due":1763700000,"manual":true,"check_now":true,"revision":2,"state":"not_started","value":3,"created":1763700001},
               "next_due":1763715600,"created":1763600000,"updated":1763600000,"request_id":"r-lines","created_by":"vps"},
              {"id":4,"agent":"vps","state":"paused","revision":1,"paused_reason":"Waiting on provider",
               "schedule":{"kind":"monthly","day":15,"time":"08:30","timezone":"Europe/Madrid"},
               "task":{"title":"Invoices","details":"","done_when":"sent","needs":"none"},
               "created":1763600000,"updated":1763600000,"request_id":"r-paused","created_by":null},
              {"id":3,"agent":"studio","state":"active","revision":1,
               "schedule":{"kind":"once","at":"2026-12-01T10:00","timezone":"UTC"},
               "task":{"title":"One-off","details":"","done_when":"done","needs":"none"},
               "last_run":{"id":9,"due":1763700000,"manual":false,"revision":1,"state":"error","reason":"Check failed","created":1763700001},
               "created":1763600000,"updated":1763600000,"request_id":"r-once"}]}
            """;
        var list = JsonSerializer.Deserialize(json, ProfilesJson.Default.TriggerList)!;
        list.Validate(Db);

        var readRule = list.Triggers.Single(t => t.Id == 6);
        Assert.IsTrue(readRule.Check!.IsRead);
        Assert.AreEqual("gmail_label", readRule.Check.Read);
        Assert.IsFalse(readRule.Check.IsSaved);
        Assert.IsNull(readRule.Check.Condition);
        Assert.IsTrue(readRule.LastRun!.IsGood, "joined run is no trouble");
        Assert.IsNull(TriggerBehaviour.Trouble(readRule));

        // Future hub read check without compat path/commit also decodes and validates.
        var minimalRead = JsonSerializer.Deserialize(
            $$"""{"form":"read","read":"gmail_label","args":{"hours":24},"sha256":"{{NewerSha}}"}""",
            ProfilesJson.Default.TriggerCheck)!;
        Assert.IsTrue(minimalRead.IsRead);
        Assert.IsTrue(minimalRead.IsValid);

        // Saved lines check tolerates malformed approval without failing decode.
        var linesRule = list.Triggers.Single(t => t.Id == 5);
        Assert.IsTrue(linesRule.Check!.IsSaved);
        Assert.IsTrue(linesRule.Check.IsLines);
        Assert.IsNull(linesRule.Check.Approval);
        Assert.AreEqual("Send to you", linesRule.DisplayTitle);
        Assert.IsTrue(linesRule.LastRun!.IsCheckMatch);
        Assert.IsNull(TriggerBehaviour.Trouble(linesRule));

        // Good states vs trouble states.
        foreach (var state in new[] { "started", "quiet", "sent", "joined" })
            Assert.IsTrue(new TriggerRun(1, 10, false, 1, state, 10).IsGood, state);
        foreach (var state in new[] { "error", "waiting", "not_started", "missed", "obsolete" })
            Assert.IsFalse(new TriggerRun(1, 10, false, 1, state, 10).IsGood, state);

        // Behaviour rows and summaries.
        var vpsRows = TriggerBehaviour.RowsForAgent(list, "vps");
        CollectionAssert.AreEqual(new[] { 6L, 5L, 4L }, vpsRows.Select(t => t.Id).ToList());
        Assert.AreEqual("Waiting on provider", TriggerBehaviour.Trouble(vpsRows[2]));
        Assert.AreEqual("Check failed", TriggerBehaviour.Trouble(list.Triggers.Single(t => t.Id == 3)));
        Assert.AreEqual("Send to Ops", new TriggerSend("chat", "Ops").Title);
        Assert.AreEqual("Reminder for Pat", new TriggerSend("conversation", "Pat").Title);
        Assert.IsNull(new TriggerSend("future_target", "x").Title);

        var now = new DateTimeOffset(2025, 11, 21, 8, 0, 0, TimeSpan.Zero);
        Assert.AreEqual("Every 15 minutes · set by Support", TriggerBehaviour.When(readRule, "vps", AgentBook.Empty, now, TimeZoneInfo.Utc));
        Assert.AreEqual("Day 15 · 08:30 · Europe/Madrid · set by you", TriggerBehaviour.When(vpsRows[2], "vps", AgentBook.Empty, now, TimeZoneInfo.Utc));
        Assert.AreEqual("09:00", TriggerBehaviour.ScheduleDate(new DateTimeOffset(2025, 11, 21, 9, 0, 0, TimeSpan.Zero).ToUnixTimeSeconds(), "UTC", now, TimeZoneInfo.Utc));
        Assert.AreEqual("tomorrow 09:00", TriggerBehaviour.ScheduleDate(new DateTimeOffset(2025, 11, 22, 9, 0, 0, TimeSpan.Zero).ToUnixTimeSeconds(), "UTC", now, TimeZoneInfo.Utc));

        // Schedule and check validation catches malformed rules.
        Assert.IsTrue(new TriggerSchedule("monthly", Day: 31, Time: "09:00", Timezone: "UTC").IsValid);
        Assert.IsFalse(new TriggerSchedule("monthly", Day: 32, Time: "09:00", Timezone: "UTC").IsValid);
        Assert.IsFalse(new TriggerSchedule("daily", Time: "25:00", Timezone: "UTC").IsValid);
        Assert.IsFalse(new TriggerSchedule("daily", Time: "09:00", Days: [], Timezone: "UTC").IsValid);
        Assert.IsFalse(new TriggerSchedule("daily", Time: "09:00", Days: ["mon", "mon"], Timezone: "UTC").IsValid);
        Assert.IsFalse(new TriggerSchedule("daily", Time: "09:00", Timezone: "not/a/zone").IsValid);
        Assert.IsFalse(new TriggerSchedule("every", Minutes: 0).IsValid);
        CollectionAssert.AreEqual(
            new[] { "mon", "fri" },
            new TriggerSchedule("daily", Time: "09:00", Days: ["fri", "mon"], Timezone: "UTC").Normalized.Days!.ToList());
    }

    /// <summary><see cref="DefaultModelsPage"/> decodes provider defaults and merged server models, computes provider
    /// ordering and effort lists, resolves effective session settings, and always serializes both <c>model</c> and
    /// <c>effort</c> keys. Bug: omitting a null key when <c>WhenWritingNull</c> is enabled causes <c>hub.py</c>'s
    /// <c>routine_check</c> to reject the save with HTTP 400.</summary>
    [TestMethod]
    public void Default_models_page_efforts_session_resolution_and_wire_serialization()
    {
        const string json = """
            {"db":"db-1",
             "settings":{"model_changes":{"value":true,"default":true,"set":false,"about":"x"}},
             "runtime_facts":{
               "claude":{"default_model":{"value":{"model":"opus","effort":"high"},"default":null,"set":true},
                         "token_weights":{"value":{"default":{"input":1}},"default":null,"set":false}},
               "codex":{"default_model":{"value":null,"default":null,"set":false}},
               "grok":{"routine":{"value":null,"default":null,"set":false}},
               "gemini":{"default_model":{"value":{"model":null,"effort":"low"},"default":null,"set":true}}},
             "models":{
               "codex":[
                 {"model":"gpt-6-luna","display_name":"GPT-6-Luna","default":true,"efforts":["low","medium","high"],"default_effort":"medium"},
                 {"model":"gpt-5.6-terra","display_name":"GPT-5.6-Terra","default":false,"efforts":["low","ultra"],"default_effort":"low"}],
               "claude":[
                 {"model":"opus","display_name":"Opus","default":false,"efforts":["low","high","max"],"default_effort":null},
                 {"model":"sonnet","display_name":"Sonnet","default":false,"efforts":["low","high","max"],"default_effort":null}],
               "grok":[]}}
            """;
        var page = JsonSerializer.Deserialize(json, ProfilesJson.Default.DefaultModelsPage)!;
        page.Validate(Db);
        Assert.AreEqual(new ModelDefaultSetting("opus", "high"), page.Defaults["claude"]);
        Assert.AreEqual(new ModelDefaultSetting(null, "low"), page.Defaults["gemini"]);
        Assert.IsFalse(page.Defaults.ContainsKey("codex"));
        CollectionAssert.AreEqual(new[] { "claude", "codex", "gemini" }, page.Runtimes.ToList());
        CollectionAssert.AreEqual(new[] { "low", "medium", "high" }, page.Efforts("codex", null).ToList());
        CollectionAssert.AreEqual(new[] { "low", "ultra" }, page.Efforts("codex", "gpt-5.6-terra").ToList());
        CollectionAssert.AreEqual(new[] { "low", "high", "max" }, page.Efforts("claude", null).ToList());

        // Older hub without runtime_facts or models still decodes cleanly.
        var older = JsonSerializer.Deserialize("""{"db":"db-1"}""", ProfilesJson.Default.DefaultModelsPage)!;
        Assert.AreEqual(0, older.Runtimes.Count);

        // Session resolution follows DefaultModels.swift rules.
        var codexList = new ProviderModelList("codex", true, 1000, "test", false, page.Models["codex"]);
        var claudeList = new ProviderModelList("claude", true, 1000, "test", true, page.Models["claude"]);
        var chosen = new ModelDefaultSetting("gpt-5.6-terra", "ultra");
        Assert.AreEqual(chosen, DefaultModels.Session(chosen, null, null, codexList, "codex", takes: true));
        Assert.AreEqual(new ModelDefaultSetting("gpt-6-luna", null), DefaultModels.Session(chosen, "gpt-6-luna", null, codexList, "codex", takes: true));
        Assert.AreEqual(new ModelDefaultSetting("gpt-6-luna", "high"), DefaultModels.Session(new ModelDefaultSetting(null, "high"), "gpt-6-luna", null, codexList, "codex", takes: true));
        Assert.AreEqual(new ModelDefaultSetting("gpt-5.6-terra", "low"), DefaultModels.Session(chosen, null, "low", codexList, "codex", takes: true));
        Assert.AreEqual(new ModelDefaultSetting("gpt-6-luna", null), DefaultModels.Session(new ModelDefaultSetting("gpt-6-luna", null), null, "ultra", codexList, "codex", takes: true));
        Assert.AreEqual(new ModelDefaultSetting(null, null), DefaultModels.Session(new ModelDefaultSetting("gpt-9", null), null, null, codexList, "codex", takes: true));
        Assert.AreEqual(new ModelDefaultSetting(null, null), DefaultModels.Session(chosen, null, null, codexList, "codex", takes: false));
        Assert.AreEqual(new ModelDefaultSetting("claude-opus-5-5", "max"), DefaultModels.Session(new ModelDefaultSetting("claude-opus-5-5", "max"), null, null, claudeList, "claude", takes: true));

        Assert.AreEqual("Extra high", DefaultModels.ReasoningName("xhigh"));
        Assert.AreEqual("High", DefaultModels.ReasoningName("high"));

        // ModelDefaultSetting MUST write both keys even when one is null, despite WhenWritingNull on ProfilesJson.
        var modelOnlyJson = JsonSerializer.Serialize(new ModelDefaultSetting("opus", null), ProfilesJson.Default.ModelDefaultSetting);
        Assert.AreEqual("""{"model":"opus","effort":null}""", modelOnlyJson);
        var effortOnlyJson = JsonSerializer.Serialize(new ModelDefaultSetting(null, "high"), ProfilesJson.Default.ModelDefaultSetting);
        Assert.AreEqual("""{"model":null,"effort":"high"}""", effortOnlyJson);
    }

    /// <summary><see cref="ProfilesClient"/> hits the exact hub routes, rejects unsafe agent names and invalid bases
    /// before touching the network, rebases on 409 <c>profile_changed</c>, detects conflicts on the same section, and
    /// posts default models to <c>POST /ui/settings</c> without <c>base_sha256</c>. Bug: sending <c>base_sha256</c> to
    /// <c>/ui/settings</c> is refused with 400 by <c>hub.py</c>, and retrying a 409 without rebasing loses concurrent
    /// edits on other sections.</summary>
    [TestMethod]
    public async Task Profiles_client_validates_routes_bodies_receipts_and_rebases_on_409_profile_changed()
    {
        var sections = SampleSections();
        static string ProfileListJson(string sha256, IReadOnlyList<ProfileSection> list) =>
            JsonSerializer.Serialize(
                new ProfileList(Db, CommitHash, [new AgentProfile("vps", "profiles/vps.md", sha256, list, "ok")]),
                ProfilesJson.Default.ProfileList);

        // 1. Read routes and client-side agent name validation.
        var readCalls = new StubCalls(onGet: (route, _) => route switch
        {
            "ui/profiles" => ProfileListJson(BaseSha, sections),
            "ui/memory/vps" => """{"db":"db-1","agent":"vps","total":0,"lessons":[]}""",
            "ui/notes/vps" => """{"db":"db-1","agent":"vps","text":null,"revision":0,"versions":[]}""",
            "ui/triggers" => """{"db":"db-1","triggers":[]}""",
            "ui/settings" => """{"db":"db-1","runtime_facts":{},"models":{}}""",
            _ => throw new InvalidOperationException(route),
        });
        var readClient = ProfilesClient.On(readCalls);
        Assert.AreEqual("vps", (await readClient.ProfilesAsync(Db)).Value!.Of("vps")!.Agent);
        Assert.AreEqual(0, (await readClient.MemoryAsync(Db, "vps")).Value!.Total);
        Assert.AreEqual(0, (await readClient.NotesAsync(Db, "vps")).Value!.Revision);
        Assert.AreEqual(0, (await readClient.TriggersAsync(Db)).Value!.Triggers.Count);
        Assert.AreEqual(Db, (await readClient.SettingsAsync(Db)).Value!.Db);
        CollectionAssert.AreEqual(
            new[] { "ui/profiles", "ui/memory/vps", "ui/notes/vps", "ui/triggers", "ui/settings" },
            readCalls.Gets.Select(g => g.Route).ToList());

        readCalls.Gets.Clear();
        foreach (var badAgent in new[] { "", "VPS", "../state", "vps/notes", "9vps" })
        {
            await Assert.ThrowsExactlyAsync<ArgumentException>(() => readClient.MemoryAsync(Db, badAgent));
            await Assert.ThrowsExactlyAsync<ArgumentException>(() => readClient.NotesAsync(Db, badAgent));
        }
        Assert.AreEqual(0, readCalls.Gets.Count, "invalid agent names must never touch the network");

        // 2. SaveProfileAsync validates agent, base_sha256, input, and receipt.
        var saveCalls = new StubCalls(onPost: (_, _, id) =>
            $$"""{"ok":true,"request_id":"{{id:D}}","client":"pc","replayed":false,"agent":"vps","sha256":"{{NewerSha}}","commit":"{{CommitHash}}","revision":"{{CommitHash}}","unchanged":false,"updates_requested":["vps"]}""");
        var saveClient = ProfilesClient.On(saveCalls);
        var validInput = new ProfileInput(sections);
        var saved = (await saveClient.SaveProfileAsync("vps", BaseSha, validInput)).Value!;
        Assert.AreEqual(NewerSha, saved.Sha256);
        Assert.AreEqual("ui/profiles/vps", saveCalls.Posts[0].Route);
        Assert.Contains($"\"base_sha256\":\"{BaseSha}\"", saveCalls.Posts[0].Body);

        await Assert.ThrowsExactlyAsync<ArgumentException>(() => saveClient.SaveProfileAsync("BAD", BaseSha, validInput));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => saveClient.SaveProfileAsync("vps", "not-a-sha", validInput));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => saveClient.SaveProfileAsync("vps", BaseSha, new ProfileInput([])));

        var badReceiptClient = ProfilesClient.On(new StubCalls(onPost: (_, _, id) =>
            $$"""{"ok":true,"request_id":"{{id:D}}","agent":"other","sha256":"{{NewerSha}}","commit":"{{CommitHash}}","revision":"{{CommitHash}}","unchanged":false}"""));
        await Assert.ThrowsExactlyAsync<HubException>(() => badReceiptClient.SaveProfileAsync("vps", BaseSha, validInput));

        // 3. SaveSectionEditWithRebaseAsync: 409 when another section changed -> rebases and succeeds on attempt 2.
        var postCount = 0;
        var rebasedSections = sections.ToList();
        rebasedSections[0] = rebasedSections[0] with { Text = "Updated character elsewhere." };
        var rebaseCalls = new StubCalls(
            onGet: (_, _) => ProfileListJson(NewerSha, rebasedSections),
            onPost: (_, _, id) =>
            {
                postCount++;
                if (postCount == 1)
                    throw HubException.Refusal(409, null, "the profile changed meanwhile; reload it", code: "profile_changed");
                return $$"""{"ok":true,"request_id":"{{id:D}}","client":"pc","replayed":false,"agent":"vps","sha256":"{{SavedSha}}","commit":"{{CommitHash}}","revision":"{{CommitHash}}","unchanged":false}""";
            });
        var edit = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("responsible_for"))!;
        edit.Text = "Linux work and backups.";
        var outcome = await ProfilesClient.On(rebaseCalls).SaveSectionEditWithRebaseAsync(edit);
        Assert.AreEqual(ProfileSaveOutcomeKind.Saved, outcome.Kind);
        Assert.AreEqual(SavedSha, outcome.Receipt!.Sha256);
        Assert.AreEqual(2, rebaseCalls.Posts.Count);
        Assert.AreNotEqual(rebaseCalls.Posts[0].RequestId, rebaseCalls.Posts[1].RequestId, "rebased retry must use a fresh request_id");
        Assert.Contains($"\"base_sha256\":\"{NewerSha}\"", rebaseCalls.Posts[1].Body);
        Assert.Contains("Updated character elsewhere.", rebaseCalls.Posts[1].Body);
        Assert.Contains("Linux work and backups.", rebaseCalls.Posts[1].Body);
        Assert.AreEqual(SavedSha, edit.BaseSha256);

        // 4. SaveSectionEditWithRebaseAsync: 409 when same section changed elsewhere -> ChangedElsewhere, no second POST.
        var conflictSections = sections.ToList();
        conflictSections[1] = conflictSections[1] with { Text = "Someone else edited this section." };
        var conflictCalls = new StubCalls(
            onGet: (_, _) => ProfileListJson(NewerSha, conflictSections),
            onPost: (_, _, _) => throw HubException.Refusal(409, null, "the profile changed meanwhile; reload it"));
        var conflictEdit = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("responsible_for"))!;
        conflictEdit.Text = "My conflicting edit.";
        var conflictOutcome = await ProfilesClient.On(conflictCalls).SaveSectionEditWithRebaseAsync(conflictEdit);
        Assert.AreEqual(ProfileSaveOutcomeKind.ChangedElsewhere, conflictOutcome.Kind);
        Assert.AreEqual(NewerSha, conflictOutcome.Current!.Sha256);
        Assert.AreEqual(1, conflictCalls.Posts.Count);

        // 5. SaveSectionEditWithRebaseAsync: 409 when same section already has the owner's exact text -> Saved.
        var matchingEdit = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("responsible_for"))!;
        matchingEdit.Text = "Someone else edited this section.";
        var matchingOutcome = await ProfilesClient.On(conflictCalls).SaveSectionEditWithRebaseAsync(matchingEdit);
        Assert.AreEqual(ProfileSaveOutcomeKind.Saved, matchingOutcome.Kind);

        // 6. SaveSectionEditWithRebaseAsync: 409 when edited section was removed elsewhere -> Gone on save, Saved on delete.
        var withoutLogins = sections.Where(s => s.Key != "logins").ToList();
        var goneCalls = new StubCalls(
            onGet: (_, _) => ProfileListJson(NewerSha, withoutLogins),
            onPost: (_, _, _) => throw HubException.Refusal(409, null, "the profile changed meanwhile; reload it"));
        var goneSaveEdit = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("logins"))!;
        goneSaveEdit.Text = "`other-site`";
        Assert.AreEqual(ProfileSaveOutcomeKind.Gone, (await ProfilesClient.On(goneCalls).SaveSectionEditWithRebaseAsync(goneSaveEdit)).Kind);
        var goneDeleteEdit = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("logins"))!;
        Assert.AreEqual(ProfileSaveOutcomeKind.Saved, (await ProfilesClient.On(goneCalls).SaveSectionEditWithRebaseAsync(goneDeleteEdit, deleting: true)).Kind);

        // 7. SaveSectionEditWithRebaseAsync: 409 when profile SHA did NOT change -> ChangedMeanwhile, no retry loop.
        var sameShaCalls = new StubCalls(
            onGet: (_, _) => ProfileListJson(BaseSha, sections),
            onPost: (_, _, _) => throw HubException.Refusal(409, null, "checkout busy"));
        var sameShaEdit = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("responsible_for"))!;
        sameShaEdit.Text = "Another edit.";
        var sameShaOutcome = await ProfilesClient.On(sameShaCalls).SaveSectionEditWithRebaseAsync(sameShaEdit);
        Assert.AreEqual(ProfileSaveOutcomeKind.ChangedMeanwhile, sameShaOutcome.Kind);
        Assert.AreEqual(1, sameShaCalls.Posts.Count);

        // 8. SaveSectionEditWithRebaseAsync: local validation failure makes zero network calls.
        var reqEdit = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("character"))!;
        var localRefused = await ProfilesClient.On(new StubCalls()).SaveSectionEditWithRebaseAsync(reqEdit, deleting: true);
        Assert.AreEqual(ProfileSaveOutcomeKind.Refused, localRefused.Kind);

        // 9. SaveDefaultModelsAsync: exact POST /ui/settings wire body (runtime_facts only, no base_sha256, null for clear).
        var settingsCalls = new StubCalls(onPost: (_, _, id) =>
            $$"""{"ok":true,"request_id":"{{id:D}}","client":"pc","changed":["claude.default_model","codex.default_model"]}""");
        var settingsClient = ProfilesClient.On(settingsCalls);
        var settingsReceipt = (await settingsClient.SaveDefaultModelsAsync(new Dictionary<string, ModelDefaultSetting>
        {
            ["claude"] = new("opus", null),
            ["codex"] = new(null, null),
        })).Value!;
        Assert.IsTrue(settingsReceipt.Ok);
        Assert.AreEqual("ui/settings", settingsCalls.Posts[0].Route);
        Assert.IsFalse(settingsCalls.Posts[0].Body.Contains("base_sha256", StringComparison.Ordinal),
            "hub.py ui_settings_save rejects base_sha256 with HTTP 400");
        Assert.AreEqual(
            """{"runtime_facts":{"claude":{"default_model":{"model":"opus","effort":null}},"codex":{"default_model":null}}}""",
            settingsCalls.Posts[0].Body);

        await Assert.ThrowsExactlyAsync<ArgumentException>(() =>
            settingsClient.SaveDefaultModelsAsync(new Dictionary<string, ModelDefaultSetting>()));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() =>
            settingsClient.SaveDefaultModelAsync("BAD!", new ModelDefaultSetting("opus", "high")));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() =>
            settingsClient.SaveDefaultModelAsync("claude", new ModelDefaultSetting("bad model!", null)));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() =>
            settingsClient.SaveDefaultModelAsync("claude", new ModelDefaultSetting(null, "HIGH")));
    }

    /// <summary>Every STJ-decoded list rejects JSON <c>[null]</c> elements without throwing
    /// <see cref="NullReferenceException"/>, and defensive helpers tolerate null entries. Bug: STJ's
    /// <c>RespectNullableAnnotations</c> validates properties but does not reject <c>null</c> inside
    /// <c>IReadOnlyList&lt;T&gt;</c>, so a malformed hub payload like <c>"profiles": [null]</c> crashes validators
    /// with NRE instead of surfacing a clean refusal.</summary>
    [TestMethod]
    public async Task Null_elements_inside_json_arrays_are_rejected_without_null_reference_exceptions()
    {
        var nullProfile = JsonSerializer.Deserialize(
            $$$"""{"db":"db-1","revision":"{{{CommitHash}}}","profiles":[null]}""",
            ProfilesJson.Default.ProfileList)!;
        Assert.IsNull(nullProfile.Of("vps"));
        Assert.ThrowsExactly<HubException>(() => nullProfile.Validate(Db));

        var nullSection = JsonSerializer.Deserialize(
            $$$"""{"db":"db-1","revision":"{{{CommitHash}}}","profiles":[{"agent":"vps","path":"profiles/vps.md","sha256":"{{{BaseSha}}}","sections":[null],"text":"ok"}]}""",
            ProfilesJson.Default.ProfileList)!;
        Assert.ThrowsExactly<HubException>(() => nullSection.Validate(Db));
        var nullInput = new ProfileInput([null!]);
        Assert.AreEqual(0, nullInput.WireSize);
        Assert.IsFalse(nullInput.IsValid);

        Assert.ThrowsExactly<JsonException>(() =>
            JsonSerializer.Deserialize("""{"db":"db-1","agent":"vps","total":1,"lessons":[null]}""", ProfilesJson.Default.AgentMemory));
        Assert.ThrowsExactly<HubException>(() => new AgentMemory(Db, "vps", 1, [null!]).Validate(Db, "vps"));

        var nullVersion = JsonSerializer.Deserialize(
            """{"db":"db-1","agent":"vps","text":"x","revision":1,"versions":[null]}""",
            ProfilesJson.Default.AgentNotes)!;
        Assert.AreEqual(0, nullVersion.NoteEarlier.Count);
        Assert.ThrowsExactly<HubException>(() => nullVersion.Validate(Db, "vps"));

        var nullTrigger = JsonSerializer.Deserialize(
            """{"db":"db-1","triggers":[null]}""",
            ProfilesJson.Default.TriggerList)!;
        Assert.AreEqual(0, TriggerBehaviour.RowsForAgent(nullTrigger, "vps").Count);
        Assert.ThrowsExactly<HubException>(() => nullTrigger.Validate(Db));

        var badProfileReceipt = ProfilesClient.On(new StubCalls(onPost: (_, _, id) =>
            $$$"""{"ok":true,"request_id":"{{{id:D}}}","agent":"vps","sha256":"{{{NewerSha}}}","commit":"{{{CommitHash}}}","revision":"{{{CommitHash}}}","unchanged":false,"updates_requested":["vps",null]}"""));
        await Assert.ThrowsExactlyAsync<HubException>(() => badProfileReceipt.SaveProfileAsync("vps", BaseSha, new ProfileInput(SampleSections())));

        var badSettingsReceipt = ProfilesClient.On(new StubCalls(onPost: (_, _, id) =>
            $$$"""{"ok":true,"request_id":"{{{id:D}}}","client":"pc","changed":["claude.default_model",null]}"""));
        await Assert.ThrowsExactlyAsync<HubException>(() =>
            badSettingsReceipt.SaveDefaultModelAsync("claude", new ModelDefaultSetting("opus", null)));

        // DefaultModelsPage drops malformed models arrays containing null options or null efforts without crashing.
        var nullModelOption = JsonSerializer.Deserialize(
            """{"db":"db-1","models":{"claude":[null]}}""",
            ProfilesJson.Default.DefaultModelsPage)!;
        Assert.AreEqual(0, nullModelOption.Models.Count);
        var nullEffort = JsonSerializer.Deserialize(
            """{"db":"db-1","models":{"claude":[{"model":"opus","display_name":"Opus","default":false,"efforts":[null]}]}}""",
            ProfilesJson.Default.DefaultModelsPage)!;
        Assert.AreEqual(0, nullEffort.Models.Count);

        // Defensive guards on model and trigger helpers tolerate null items without NRE.
        var withNullOption = new ProviderModelList("claude", true, 1000, "test", false, [null!]);
        Assert.IsFalse(withNullOption.Offers("opus"));
        Assert.AreEqual(0, DefaultModels.Efforts([null!], null).Count);
        Assert.IsNull(DefaultModels.Entry([null!], null));
        Assert.AreEqual(" · 09:00", TriggerBehaviour.ShortSchedule(new TriggerSchedule("daily", Time: "09:00", Days: [null!])));
    }

    /// <summary><see cref="ProfileList.Validate"/> and <see cref="TriggerList.Validate"/> reject mismatched
    /// generations, duplicate agents/ids, bad commit/SHA digests, oversized profile texts, negative fleet trigger
    /// limits, and owner-authored saved checks. Bug: accepting a profile over 32 KiB or an owner-authored saved check
    /// violates the hub contract and breaks downstream editors.</summary>
    [TestMethod]
    public void Profile_list_and_trigger_list_validate_reject_contract_violations()
    {
        var profile = SampleProfile();
        Assert.ThrowsExactly<HubException>(() => new ProfileList("other", CommitHash, [profile]).Validate(Db));
        Assert.ThrowsExactly<HubException>(() => new ProfileList(Db, CommitHash, [profile, profile]).Validate(Db));
        Assert.ThrowsExactly<HubException>(() => new ProfileList(Db, "not-a-commit", [profile]).Validate(Db));
        Assert.ThrowsExactly<HubException>(() => new ProfileList(Db, CommitHash, [profile with { Sha256 = "short" }]).Validate(Db));
        Assert.ThrowsExactly<HubException>(() => new ProfileList(Db, CommitHash, [profile with { Text = new string('x', 32_769) }]).Validate(Db));

        var schedule = new TriggerSchedule("every", Minutes: 15);
        var task = new TriggerTask("Check queue", "", "Queue empty", "none");
        var rule = new FleetTrigger(1, "vps", "active", 1, schedule, task, 1000, 1000, "req-1");
        new TriggerList(Db, [rule]).Validate(Db);

        Assert.ThrowsExactly<HubException>(() => new TriggerList("other", [rule]).Validate(Db));
        Assert.ThrowsExactly<HubException>(() => new TriggerList(Db, [rule, rule]).Validate(Db));
        Assert.ThrowsExactly<HubException>(() => new TriggerList(Db, [rule], new TriggerLimits(-1, 0)).Validate(Db));
        Assert.ThrowsExactly<HubException>(() => new TriggerList(Db, [rule], new TriggerLimits(10, -1)).Validate(Db));

        var savedCheck = new TriggerCheck("", "", BaseSha, new Dictionary<string, JsonElement>(), Code: "saved", Bytes: 12, CodeBy: "vps");
        var ownerSavedRule = rule with { Check = savedCheck, CreatedBy = null };
        Assert.ThrowsExactly<HubException>(() => new TriggerList(Db, [ownerSavedRule]).Validate(Db));
        new TriggerList(Db, [ownerSavedRule with { CreatedBy = "vps" }]).Validate(Db);
    }

    /// <summary><see cref="ProfilesClient.SaveSectionEditWithRebaseAsync"/> guards null edits, stops immediately on
    /// <c>hub_changed</c>, handles every reload <see cref="HubException"/> without leaking an unhandled exception,
    /// caps consecutive 409 rebases at 3 attempts, and maps invalid receipts to <c>Waiting</c>. Bug: an unhandled 503
    /// or <c>NoAnswer</c> during the 409 reload crashes the Behaviour editor, and uncapped retries spin forever.</summary>
    [TestMethod]
    public async Task Save_section_edit_with_rebase_handles_generation_change_reload_failures_retry_cap_and_invalid_response()
    {
        var sections = SampleSections();
        static string ProfileListJson(string sha256, IReadOnlyList<ProfileSection> list) =>
            JsonSerializer.Serialize(
                new ProfileList(Db, CommitHash, [new AgentProfile("vps", "profiles/vps.md", sha256, list, "ok")]),
                ProfilesJson.Default.ProfileList);

        await Assert.ThrowsExactlyAsync<ArgumentNullException>(() =>
            ProfilesClient.On(new StubCalls()).SaveSectionEditWithRebaseAsync(null!));

        // 1. 409 hub_changed -> GenerationChanged immediately with 1 POST and 0 GETs.
        var genChangedCalls = new StubCalls(
            onGet: (_, _) => throw new InvalidOperationException("must not reload on hub_changed"),
            onPost: (_, _, _) => throw HubException.Refusal(409, null, "generation changed", code: "hub_changed"));
        var edit1 = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("responsible_for"))!;
        edit1.Text = "Updated.";
        Assert.AreEqual(ProfileSaveOutcomeKind.GenerationChanged, (await ProfilesClient.On(genChangedCalls).SaveSectionEditWithRebaseAsync(edit1)).Kind);
        Assert.AreEqual(1, genChangedCalls.Posts.Count);
        Assert.AreEqual(0, genChangedCalls.Gets.Count);

        // 2. Reload fails with 503 -> ChangedMeanwhile; NoAnswer -> Waiting; InvalidResponse -> Waiting; hub_changed -> GenerationChanged.
        var reload503 = new StubCalls(
            onGet: (_, _) => throw HubException.Refusal(503, null, "hub busy"),
            onPost: (_, _, _) => throw HubException.Refusal(409, null, "the profile changed meanwhile; reload it"));
        var edit2 = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("responsible_for"))!;
        edit2.Text = "Updated.";
        var out503 = await ProfilesClient.On(reload503).SaveSectionEditWithRebaseAsync(edit2);
        Assert.AreEqual(ProfileSaveOutcomeKind.ChangedMeanwhile, out503.Kind);
        Assert.AreEqual("the profile changed meanwhile; reload it", out503.Words);

        var reloadNoAnswer = new StubCalls(
            onGet: (_, _) => throw HubException.NoAnswer(),
            onPost: (_, _, _) => throw HubException.Refusal(409, null, "the profile changed meanwhile; reload it"));
        var edit3 = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("responsible_for"))!;
        edit3.Text = "Updated.";
        Assert.AreEqual(ProfileSaveOutcomeKind.Waiting, (await ProfilesClient.On(reloadNoAnswer).SaveSectionEditWithRebaseAsync(edit3)).Kind);

        var reloadGenChanged = new StubCalls(
            onGet: (_, _) => throw HubException.Refusal(409, null, "hub changed", code: "hub_changed"),
            onPost: (_, _, _) => throw HubException.Refusal(409, null, "the profile changed meanwhile; reload it"));
        var edit4 = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("responsible_for"))!;
        edit4.Text = "Updated.";
        Assert.AreEqual(ProfileSaveOutcomeKind.GenerationChanged, (await ProfilesClient.On(reloadGenChanged).SaveSectionEditWithRebaseAsync(edit4)).Kind);

        var reloadInvalid = new StubCalls(
            onGet: (_, _) => $$$"""{"db":"wrong-db","revision":"{{{CommitHash}}}","profiles":[]}""",
            onPost: (_, _, _) => throw HubException.Refusal(409, null, "the profile changed meanwhile; reload it"));
        var edit4b = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("responsible_for"))!;
        edit4b.Text = "Updated.";
        Assert.AreEqual(ProfileSaveOutcomeKind.Waiting, (await ProfilesClient.On(reloadInvalid).SaveSectionEditWithRebaseAsync(edit4b)).Kind);

        // 3. 3 consecutive 409s with advancing SHAs stop after exactly 3 POSTs with ChangedMeanwhile.
        var shas = new[] { NewerSha, new string('e', 64), new string('f', 64) };
        var reloadIndex = 0;
        var capCalls = new StubCalls(
            onGet: (_, _) =>
            {
                var idx = reloadIndex++;
                var next = sections.ToList();
                next[0] = next[0] with { Text = $"Character v{idx + 2}." };
                return ProfileListJson(shas[idx], next);
            },
            onPost: (_, _, _) => throw HubException.Refusal(409, null, "the profile changed meanwhile; reload it"));
        var edit5 = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("responsible_for"))!;
        edit5.Text = "Updated.";
        var capped = await ProfilesClient.On(capCalls).SaveSectionEditWithRebaseAsync(edit5);
        Assert.AreEqual(ProfileSaveOutcomeKind.ChangedMeanwhile, capped.Kind);
        Assert.AreEqual(3, capCalls.Posts.Count);

        // 4. InvalidResponse from SaveProfileAsync maps cleanly to Waiting instead of escaping unhandled.
        var badReceiptCalls = new StubCalls(onPost: (_, _, id) =>
            $$$"""{"ok":true,"request_id":"{{{id:D}}}","agent":"wrong-agent","sha256":"{{{NewerSha}}}","commit":"{{{CommitHash}}}","revision":"{{{CommitHash}}}","unchanged":false}""");
        var edit6 = ProfileSectionEdit.Open(SampleProfile(sections), new ProfileSectionID("responsible_for"))!;
        edit6.Text = "Updated.";
        Assert.AreEqual(ProfileSaveOutcomeKind.Waiting, (await ProfilesClient.On(badReceiptCalls).SaveSectionEditWithRebaseAsync(edit6)).Kind);
    }

    /// <summary><see cref="TriggerBehaviour.ScheduleSummary(TriggerSchedule, string, string)"/> converts Windows
    /// timezone IDs to IANA and treats UTC aliases as equal so local schedules never show a redundant timezone suffix
    /// on Windows. Bug: comparing <c>"Romance Standard Time"</c> to <c>"Europe/Madrid"</c> verbatim displays the user's
    /// own timezone on every schedule row on Windows.</summary>
    [TestMethod]
    public void Trigger_schedule_summary_matches_windows_timezone_ids_and_utc_aliases_to_iana()
    {
        var madrid = new TriggerSchedule("monthly", Day: 15, Time: "08:30", Timezone: "Europe/Madrid");
        var losAngeles = new TriggerSchedule("daily", Time: "09:00", Timezone: "America/Los_Angeles");
        var utc = new TriggerSchedule("daily", Time: "10:00", Timezone: "UTC");
        var etcUtc = new TriggerSchedule("daily", Time: "10:00", Timezone: "Etc/UTC");

        Assert.AreEqual("Day 15 · 08:30", TriggerBehaviour.ScheduleSummary(madrid, "Romance Standard Time", "ES"));
        Assert.AreEqual("Daily · 09:00", TriggerBehaviour.ScheduleSummary(losAngeles, "Pacific Standard Time"));
        Assert.AreEqual("Day 15 · 08:30 · Europe/Madrid", TriggerBehaviour.ScheduleSummary(madrid, "Pacific Standard Time", "US"));
        Assert.AreEqual("Daily · 10:00", TriggerBehaviour.ScheduleSummary(utc, "Etc/UTC"));
        Assert.AreEqual("Daily · 10:00", TriggerBehaviour.ScheduleSummary(utc, "Etc/GMT"));
        Assert.AreEqual("Daily · 10:00", TriggerBehaviour.ScheduleSummary(etcUtc, "UTC"));
    }
}
