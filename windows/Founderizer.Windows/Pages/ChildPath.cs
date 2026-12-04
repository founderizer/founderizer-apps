using System.Collections.Immutable;
using Founderizer.Core;

namespace Founderizer.Windows.Pages;

/// <summary>**The child agents' threads that he opened over a task's thread** (fifth set, 6b; the Mac's RuntimeActivity
/// childPath), the deepest last: the task's own thread (empty), or one child's thread over another. Immutable: each
/// move gives the next path, so a path never holds a key twice and never stands open under a level that went.</summary>
internal sealed record ChildPath(ImmutableList<ToolKey> Keys)
{
    public static readonly ChildPath Task = new(ImmutableList<ToolKey>.Empty);

    /// <summary>The thread that shows: the deepest child's, or null for the task's own.</summary>
    public ToolKey? Deepest => Keys.Count > 0 ? Keys[^1] : null;

    public bool Holds(ToolKey key) => Keys.Contains(key);

    /// <summary>A child's thread opens over the one that shows (none where it is open already).</summary>
    public ChildPath Open(ToolKey key) => Holds(key) ? this : new(Keys.Add(key));

    /// <summary>One level up (the task's own thread stays).</summary>
    public ChildPath Up() => Keys.Count > 0 ? new(Keys.RemoveAt(Keys.Count - 1)) : this;
}
