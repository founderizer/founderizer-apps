using System;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using Founderizer.Owner.Vault;
using Founderizer.Windows.Fleet;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Windows.Tests;

/// <summary>**The key card's forms in the window** (PC piece U5d): the vault's records that it reads, and the sample
/// states of its pictures.</summary>
[TestClass]
public sealed class KeyFormsTests
{
    /// <summary>**The key card reads the vault's records where the root rounds write them** (the area session's word of 29
    /// November 2026, from U4b-1: <c>%LOCALAPPDATA%\Founderizer\setup\vault-pins.json</c> and <c>setup\grant-clock.json</c>).
    /// Bug: the round pins the central vault's key in one file and the card reads another, so every key card says
    /// "Founderizer Vault does not answer" on a fleet whose vault answers; or two clocks of the owner's signatures, so a
    /// signature dates itself before the last one and the vault refuses it.</summary>
    [TestMethod]
    public void The_key_card_reads_the_vault_records_that_the_root_rounds_write()
    {
        var setup = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Founderizer", "setup");
        Assert.AreEqual((Path.Combine(setup, "vault-pins.json"), Path.Combine(setup, "grant-clock.json")), (VaultFiles.Pins, VaultFiles.Clock));
    }

    /// <summary>**Each key state of the pictures is the form's own state of that moment** (SampleKeyForms): at rest, a vault
    /// that does not answer, the ring of a save that runs, its check, and a step that failed, each from the library's own
    /// form over the sample's vault. Bug: a picture named for the check that shows the ring, so the owner says yes to a state
    /// that he never saw.</summary>
    [TestMethod]
    public async Task Each_key_state_of_the_pictures_is_the_forms_own_state_of_that_moment()
    {
        foreach (var (state, phase, look) in new (string, SecretFormPhase, KeySaveLook?)[]
                 {
                     ("key", SecretFormPhase.Form, null), ("key-novault", SecretFormPhase.NoVault, null),
                     ("key-saving", SecretFormPhase.Saved, KeySaveLook.Goes), ("key-saved", SecretFormPhase.Saved, KeySaveLook.Saved),
                     ("key-failed", SecretFormPhase.Saved, KeySaveLook.Failed),
                 })
        {
            Environment.SetEnvironmentVariable("FOUNDERIZER_SAMPLE_STATE", state);
            try
            {
                await using var source = new SampleSource();
                var need = source.State.Fleet!.Needs.Single(n => n.AsksForSecret);
                var form = source.Make(SecretPreset.Of(need)!)!;
                await form.StartAsync();
                for (var i = 0; i < 200 && (form.Phase, form.Look) != (phase, look); i++) await Task.Delay(25);
                Assert.AreEqual((phase, look), (form.Phase, form.Look), state);
            }
            finally
            {
                Environment.SetEnvironmentVariable("FOUNDERIZER_SAMPLE_STATE", null);
            }
        }
    }
}
