using System;
using System.IO;
using System.Threading;
using Founderizer.Install;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Windows.Tests;

/// <summary>**One copy of the app for each store folder** (<see cref="OneCopy"/>): the key that the app takes from the
/// Windows App SDK and the name of its store's gate. Example folders only.</summary>
[TestClass]
public sealed class OneCopyTests
{
    private static readonly string Store = Path.Combine(Path.GetTempPath(), "founderizer-one-copy", "Founderizer", "store");

    /// <summary>Bugs that this catches: a second start that spells the same store folder another way (its case, a
    /// separator at its end, a relative part) gets another key and gate, so two copies write one store; another store
    /// folder gets the same key, so a proof's app with a store of its own gives its start to the owner's app; and the
    /// sample, which writes no store, shares a store's key. So: one key and one gate for the folder by any spelling, others
    /// for another folder and for the sample.</summary>
    [TestMethod]
    public void OneStoreFolderHasOneKeyAndOneGate()
    {
        foreach (var spelled in new[] { Store.ToUpperInvariant(), Store.ToLowerInvariant(), Store + Path.DirectorySeparatorChar,
                                        Path.Combine(Store, "..", "store") })
        {
            Assert.AreEqual(OneCopy.Key(Store), OneCopy.Key(spelled), spelled);
            Assert.AreEqual(OneCopy.Gate(Store), OneCopy.Gate(spelled), spelled);
        }
        var other = Path.Combine(Path.GetTempPath(), "founderizer-one-copy", "proof-b", "store");
        Assert.AreNotEqual(OneCopy.Key(Store), OneCopy.Key(other), "another store, another copy");
        Assert.AreNotEqual(OneCopy.Gate(Store), OneCopy.Gate(other));
        Assert.AreNotEqual(OneCopy.SampleKey, OneCopy.Key(Store), "the sample writes no store");
        Assert.AreNotEqual(OneCopy.SampleGate, OneCopy.Gate(Store));
    }

    /// <summary>Bugs that this catches: the store's gate in the namespace of every session (Global\), which a process of a
    /// user may not create (Windows asks for SeCreateGlobalPrivilege), so the gate never opens and another build of the same
    /// store is not kept out; and a gate or a key whose name holds the folder's own words (a user name in its path), which
    /// Windows' object names and the SDK's keys show to any process of the session. So: the gate is a name of this session
    /// (Local\), and the key and the gate carry a hash of the folder, not the folder.</summary>
    [TestMethod]
    public void TheGateIsThisSessionsAndNamesNoPath()
    {
        StringAssert.StartsWith(OneCopy.Gate(Store), @"Local\", "this user's session");
        StringAssert.StartsWith(OneCopy.SampleGate, @"Local\");
        foreach (var name in new[] { OneCopy.Key(Store), OneCopy.Gate(Store) })
        {
            Assert.IsFalse(name.Contains("founderizer-one-copy", StringComparison.OrdinalIgnoreCase), name);
            Assert.IsFalse(name.Contains(Path.GetTempPath().TrimEnd(Path.DirectorySeparatorChar), StringComparison.OrdinalIgnoreCase), name);
        }
    }

    /// <summary>Bugs that this catches: the launcher reads another name than the one copy's gate (its key, or another
    /// store's gate), so it never sees the app that runs, tries the waiting build, and the new build hands its start over;
    /// or it still counts a gate that went with its app, so the update waits for ever; or it does not count a gate whose
    /// copy ends (its ending mark set), so the waiting build starts beside a copy that went on without the gate behind it,
    /// whose key that build cannot see: two writers of the store. So: the gate counts while a copy holds it open, also
    /// while that copy ends, not for another store, and not once it went.</summary>
    [TestMethod]
    public void TheLauncherSeesTheGateOfTheStoreThatRuns()
    {
        var store = Path.Combine(Path.GetTempPath(), "founderizer-one-copy-" + Guid.NewGuid().ToString("N"), "store");
        Assert.IsFalse(OneCopy.GateHeld(store), "no copy runs");
        using (new Mutex(false, OneCopy.Gate(store)))
        {
            Assert.IsTrue(OneCopy.GateHeld(store), "the one copy holds it");
            Assert.IsFalse(OneCopy.GateHeld(store + "-other"), "another store's");
            using (new EventWaitHandle(true, EventResetMode.ManualReset, OneCopy.Ending(OneCopy.Gate(store))))
                Assert.IsTrue(OneCopy.GateHeld(store), "its window closed and it ends: it still counts");
        }
        Assert.IsFalse(OneCopy.GateHeld(store), "it went with its copy");
    }
}
