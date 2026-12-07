using System;
using System.IO;
using System.Threading.Tasks;
using Founderizer.Owner.Agents;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>**The decode twin of profiles, agent memory, working notes, Behaviour triggers, and default models**
/// (Wave C L7b): <c>GET /ui/profiles</c>, <c>GET /ui/memory/vps</c>, <c>GET /ui/notes/vps</c>, <c>GET /ui/triggers</c>,
/// and <c>GET /ui/settings</c> of the scratch hub of <c>app_decode.py</c>, read through <see cref="OwnerStore"/> and
/// <see cref="ProfilesClient"/> as the owner's computer, with all contract validations. Runs only from
/// <c>python3 app_decode.py --windows</c> (or <c>--windows-only</c>); otherwise it is inconclusive.</summary>
[TestClass]
[TestCategory("OwnerDecode")]
public sealed class ProfilesTwin
{
    private static readonly string? HubText = Environment.GetEnvironmentVariable("FLEET_E2E_HUB");
    private static Uri Hub => new(HubText!.TrimEnd('/') + "/");
    private static string Database => Environment.GetEnvironmentVariable("FLEET_E2E_DB") ?? "";

    /// <summary>All five Behaviour and Default models reads decode and pass validation against the real scratch hub: a
    /// field retyped by the hub, a missing required field, or a validator that rejects the hub's own response fails
    /// here before any PC reads it.</summary>
    [TestMethod]
    public async Task profiles_memory_notes_triggers_and_settings_as_the_owners_computer()
    {
        if (HubText is null) Assert.Inconclusive("FLEET_E2E_HUB is not set: the twin runs from app_decode.py --windows");
        var key = Environment.GetEnvironmentVariable("FLEET_E2E_OWNER_KEY");
        if (string.IsNullOrEmpty(key)) Assert.Fail("FLEET_E2E_OWNER_KEY is not set: app_decode.py gives the owner run's key");
        var box = new MemorySecretBox();
        OwnerPcKey.Promote(box, Hub, key);
        var folder = Directory.CreateTempSubdirectory("founderizer-profiles-twin-").FullName;
        try
        {
            await using var store = new OwnerStore(new StoreSettings
            {
                Folder = folder,
                Keys = new MemoryKeyStore(),
                Box = box,
                ClientLabel = "Founderizer for Windows (decode twin)",
            });
            await store.ConnectOwnerAsync(Hub);
            if (store.State.ReadError is { } e) Assert.Fail($"{e.Read ?? e.Kind.ToString()}: {e.Message} {e.HubWords}");

            var client = ProfilesClient.On(store);

            var profiles = (await client.ProfilesAsync(Database)).Value;
            Assert.IsNotNull(profiles);
            Assert.AreEqual(Database, profiles.Db);
            Assert.IsTrue(profiles.Profiles.Count > 0, "the scratch hub has agent profiles");
            var vpsProfile = profiles.Of("vps");
            Assert.IsNotNull(vpsProfile, "the scratch hub has vps's profile");
            Assert.IsTrue(vpsProfile.Entries.Count > 0, "vps's profile parses into sections");

            var memory = (await client.MemoryAsync(Database, "vps")).Value;
            Assert.IsNotNull(memory);
            Assert.AreEqual(Database, memory.Db);
            Assert.AreEqual("vps", memory.Agent);
            Assert.IsTrue(memory.Lessons.Count > 0, "the scratch hub seeds standing lessons for vps");

            var notes = (await client.NotesAsync(Database, "vps")).Value;
            Assert.IsNotNull(notes);
            Assert.AreEqual(Database, notes.Db);
            Assert.AreEqual("vps", notes.Agent);
            Assert.IsTrue(notes.Revision >= 0, "notes revision is non-negative");

            var triggers = (await client.TriggersAsync(Database)).Value;
            Assert.IsNotNull(triggers);
            Assert.AreEqual(Database, triggers.Db);
            Assert.IsTrue(triggers.Triggers.Count > 0, "the scratch hub seeds wake-up rules");

            var settings = (await client.SettingsAsync(Database)).Value;
            Assert.IsNotNull(settings);
            Assert.AreEqual(Database, settings.Db);
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }
}
