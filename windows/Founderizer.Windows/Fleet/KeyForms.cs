using System;
using System.Collections.Generic;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Vault;

namespace Founderizer.Windows.Fleet;

/// <summary>**The vault's records on this PC that the key card reads**: the central vault's key as this PC pinned it at Set
/// up, and the clock of the owner's signatures. The root rounds (piece U4b) write them, and the key card reads the same
/// files: <c>%LOCALAPPDATA%\Founderizer\setup\vault-pins.json</c> and <c>setup\grant-clock.json</c> (the area session's
/// word of 29 November 2026, from U4b-1's builder). Names and places stay.</summary>
internal static class VaultFiles
{
    public static string Pins => Path.Combine(AppFolders.Setup, "vault-pins.json");
    public static string Clock => Path.Combine(AppFolders.Setup, "grant-clock.json");
}

/// <summary>**The secure forms of the window** (PC piece U5d, the key card): a new form for a preset (a key request, or Save a
/// secret with the key that the guard of a paste held), the forms of the key cards kept by request, and his words of Needs
/// clarification, in memory. The store's source gives real forms (<see cref="StoreKeyForms"/>); the sample fleet gives
/// forms whose calls answer from the sample's own vault (<see cref="SampleSource"/>).</summary>
internal interface IKeyForms
{
    /// <summary>A form of <paramref name="preset"/>, or null where the hub offers none (<see cref="SecretForm.IsOffered"/>).</summary>
    SecretForm? Make(SecretPreset preset);

    /// <summary>The forms of the key cards, by request: the window draws a chat's cards again and again as it scrolls.</summary>
    KeyFormShelf Shelf { get; }

    /// <summary>His words of Needs clarification that he did not send, in memory only.</summary>
    KeyClarifyDrafts Drafts { get; }

    /// <summary>**The owner's read grant of a model account's key, to one agent** (PC piece U5f; the Mac's
    /// <c>ModelAccountGrant.give</c>; owner API 1.430): the signed <c>model_grant</c> with the provider's site of this app's
    /// own table first, then the hub's (<see cref="ModelKeyGrant"/>), with the same calls, owner key and clock as the forms.
    /// The setup of an agent on a key gives it again when the agent's check found no key. False when it did not go (an
    /// account with no provider site, no owner key here, a refusal, no answer): the next check says it.</summary>
    Task<bool> GrantReadAsync(Founderizer.Owner.Reads.ModelAccount account, string agent, CancellationToken cancel = default);
}

/// <summary>**The forms of the store's hub**: each form takes the store's calls held to the hub and the generation of its
/// opening (<see cref="VaultCalls.Of"/>), the pins that this PC keeps (<see cref="VaultFiles.Pins"/>), the owner's signatures
/// with the owner key of the fleet in this PC's TPM, or its software key (<see cref="OwnerKeys"/>; never a new key here: a
/// fleet with no owner key on this PC signs nothing, and the form says so), the hub's clock record
/// (<see cref="VaultFiles.Clock"/>), and the owner's message to a chat's agent through the outbox
/// (<see cref="OwnerStore.SayAsync"/>). A key that a lookup found stays open for the window's life and is disposed with it.</summary>
internal sealed class StoreKeyForms(OwnerStore store, ISecretBox? box) : IKeyForms, IDisposable
{
    private readonly OwnerKeys? keys = box is null ? null : new(box);
    private readonly Dictionary<string, IOwnerKey> held = new(StringComparer.Ordinal);
    private readonly CentralVaultPinsFile pins = new(VaultFiles.Pins);
    private readonly GrantClockFile clock = new(VaultFiles.Clock);

    public KeyFormShelf Shelf { get; } = new();
    public KeyClarifyDrafts Drafts { get; } = new();

    public SecretForm? Make(SecretPreset preset)
    {
        if (!SecretForm.IsOffered(store.State.Fleet?.UiFeatures ?? [])) return null;
        var calls = VaultCalls.Of(store);
        return new SecretForm(preset, calls, pins, new VaultSigning(calls, OwnerKey, clock), KeyInText.Contains,
                              name => store.State.Names.Label(name), store.SayAsync);
    }

    public Task<bool> GrantReadAsync(Founderizer.Owner.Reads.ModelAccount account, string agent, CancellationToken cancel = default)
    {
        // held to the store's hub and generation of now, as each form's calls are: none goes once the store shows another
        var calls = VaultCalls.Of(store).Held();
        return ModelKeyGrant.GiveAsync(calls, new VaultSigning(calls, OwnerKey, clock), account, agent, store.State.Names.Label(agent), cancel);
    }

    /// <summary>The owner key of a fleet on this PC, or null: none, one that cannot be used now, or a fleet id that is no
    /// fleet's. Read once a window's life when found; a lookup that found none is read again at the next signature.</summary>
    private IOwnerKey? OwnerKey(string fleet)
    {
        lock (held)
        {
            if (held.TryGetValue(fleet, out var kept)) return kept;
            try
            {
                if (keys?.Key(fleet) is { State: OwnerKeyState.Held, Key: { } key })
                {
                    held[fleet] = key;
                    return key;
                }
            }
            catch (ArgumentException)
            {
                // not a fleet's id: nothing is signed
            }
            return null;
        }
    }

    public void Dispose()
    {
        Shelf.Empty();
        lock (held)
        {
            foreach (var key in held.Values) (key as IDisposable)?.Dispose();
            held.Clear();
        }
    }
}
