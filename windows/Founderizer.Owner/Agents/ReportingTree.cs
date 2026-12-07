using System;
using System.Collections.Generic;
using System.Linq;
using Founderizer.Owner.Reads;

namespace Founderizer.Owner.Agents;

/// <summary>One point in a <see cref="ReportingTree"/> graph, in logical points from top-left.</summary>
public readonly record struct TreePoint(double X, double Y);

/// <summary>One box in a <see cref="ReportingTree"/> graph, around the agents reporting to one lead.</summary>
public readonly record struct TreeRect(double X, double Y, double Width, double Height)
{
    public double MinX => X;
    public double MinY => Y;
    public double MaxX => X + Width;
    public double MaxY => Y + Height;

    public bool Contains(TreeRect inner) =>
        inner.X >= X && inner.Y >= Y && inner.MaxX <= MaxX && inner.MaxY <= MaxY;
}

/// <summary>**Where each part of the Reporting lines graph stands** (the Mac's <c>ReportingTree</c>): the owner, the
/// manager, the agents that report to it, and each lead's own agents in a box, from left to right, with one line for
/// each reporting line. Agents with no path to the manager (a broken draft, or a cycle between leads) stand in the
/// first column with <see cref="Node.Linked"/> false and no line.</summary>
public sealed record ReportingTree
{
    public sealed record Node(string Agent, int Depth, double Y, bool Linked);

    public sealed record Line(string? Agent, TreePoint From, TreePoint To)
    {
        /// <summary>The two cubic Bezier control points: the line leaves level and arrives level.</summary>
        public (TreePoint First, TreePoint Second) Controls
        {
            get
            {
                var bend = (From.X + To.X) / 2.0;
                return (new TreePoint(bend + 6.0, From.Y), new TreePoint(bend - 6.0, To.Y));
            }
        }
    }

    /// <summary>The minimum card width on a form page (a team of up to two columns under the manager).</summary>
    public const double Least = 680.0;
    internal const double Row = 46.0, Edge = 44.0, TeamGap = 12.0, BoxInset = 20.0;

    /// <summary>The horizontal axis of the owner, the manager, the first column's marks, and the column step.</summary>
    public const double YouX = 42.0, ManagerX = 150.0, FirstX = 238.0, ColumnStep = 224.0;

    /// <summary>Mark sizes and the maximum width reserved for a node's label so a connecting line always has room to bend.</summary>
    public const double ManagerMark = 36.0, Mark = 28.0, WordsGap = 8.0, WordsMost = 150.0;

    public IReadOnlyList<Node> Nodes { get; }
    /// <summary>The box around each lead's team.</summary>
    public IReadOnlyList<TreeRect> Boxes { get; }
    public IReadOnlyList<Line> Lines { get; }
    /// <summary>The centre of the manager's mark; the owner's mark stands on the same vertical axis.</summary>
    public TreePoint ManagerAt { get; }
    public TreePoint YouAt { get; }
    public double Width { get; }
    public double Height { get; }
    public string? Manager { get; }

    /// <summary>The left edge of a column's marks.</summary>
    public static double MarkX(int depth) => FirstX + ColumnStep * (depth - 1);

    /// <summary>The left edge of a column's labels.</summary>
    public static double WordsX(int depth) => MarkX(depth) + Mark + WordsGap;

    /// <summary>Builds the layout from <see cref="TeamLine"/> entries read from GET /ui/team.</summary>
    public ReportingTree(IReadOnlyList<TeamLine> lines, Func<string, double> wordsWidth)
        : this(lines.Select(l => new ReportingLinePosition(l.Agent, l.Role, l.ReportsTo)).ToList(), wordsWidth)
    {
    }

    /// <summary>Builds the layout from reporting positions. <paramref name="wordsWidth"/> returns the rendered width of
    /// an agent's label so lines to a lead's direct reports leave after its text.</summary>
    public ReportingTree(IReadOnlyList<ReportingLinePosition> lines, Func<string, double> wordsWidth)
    {
        var manager = lines.FirstOrDefault(l => l.Role == "manager")?.Agent;
        var known = new Dictionary<string, ReportingLinePosition>(StringComparer.Ordinal);
        foreach (var line in lines) known.TryAdd(line.Agent, line);

        // A reporting line counts only when it ends at the manager or at a lead, and not at the agent itself.
        var kids = new Dictionary<string, List<string>>(StringComparer.Ordinal);
        foreach (var line in lines)
        {
            if (line.Agent == manager) continue;
            if (line.ReportsTo is not { } parent || parent == line.Agent ||
                !known.TryGetValue(parent, out var above) || above.Role is not ("manager" or "lead"))
                continue;
            if (!kids.TryGetValue(parent, out var list)) kids[parent] = list = [];
            list.Add(line.Agent);
        }

        var nodes = new List<Node>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var deepest = 1;
        var teams = new List<(double Left, double Top, double Height, int Level)>();
        var y = Edge;

        void Lay(string parent, int depth)
        {
            if (!kids.TryGetValue(parent, out var children)) return;
            foreach (var child in children)
            {
                if (!seen.Add(child)) continue;
                if (depth > deepest) deepest = depth;
                var hasOwn = kids.TryGetValue(child, out var sub) && sub.Any(k => !seen.Contains(k));
                if (!hasOwn)
                {
                    nodes.Add(new Node(child, depth, y, true));
                    y += Row;
                    continue;
                }
                if (y != Edge || depth > 1) y += TeamGap;
                var top = y;
                var first = nodes.Count;
                Lay(child, depth + 1);
                double? firstRow = null, lastRow = null;
                for (var i = first; i < nodes.Count; i++)
                {
                    if (nodes[i].Depth != depth + 1) continue;
                    firstRow ??= nodes[i].Y;
                    lastRow = nodes[i].Y;
                }
                teams.Add((MarkX(depth + 1) - 10.0, top - BoxInset, y - Row - top + 2.0 * BoxInset, depth));
                var leadY = Math.Floor(((firstRow ?? top) + (lastRow ?? top)) / 2.0);
                nodes.Add(new Node(child, depth, leadY, true));
                y += TeamGap;
            }
        }

        if (manager is not null)
        {
            seen.Add(manager);
            Lay(manager, 1);
        }

        // An agent with no path to the manager: in the first column, under the others, with no line.
        foreach (var line in lines)
        {
            if (line.Agent == manager || !seen.Add(line.Agent)) continue;
            nodes.Add(new Node(line.Agent, 1, y, false));
            y += Row;
        }

        var width = Math.Max(Least, MarkX(deepest) + ColumnStep - 6.0);
        // A box ends 18 points before the graph's right edge, and a box in a box 8 points before that one.
        var boxes = teams.Select(t => new TreeRect(t.Left, t.Top, width - 18.0 - 8.0 * (t.Level - 1) - t.Left, t.Height)).ToList();

        var firsts = nodes.Where(n => n.Depth == 1).Select(n => n.Y).ToList();
        var middle = firsts.Count == 0 ? Edge : Math.Floor((firsts.Min() + firsts.Max()) / 2.0);
        var low = Math.Max(nodes.Count > 0 ? nodes.Max(n => n.Y) : Edge,
                           boxes.Count > 0 ? boxes.Max(b => b.MaxY - BoxInset) : 0.0);

        Height = Math.Max(low + Edge + 6.0, middle + 62.0);
        Width = width;
        Manager = manager;
        ManagerAt = new TreePoint(ManagerX, middle);
        YouAt = new TreePoint(YouX, middle);
        Nodes = nodes;
        Boxes = boxes;

        var drawn = new List<Line>();
        if (manager is not null)
            drawn.Add(new Line(null, new TreePoint(YouX + 26.0, middle), new TreePoint(ManagerX - 26.0, middle)));

        var at = new Dictionary<string, Node>(StringComparer.Ordinal);
        foreach (var node in nodes) at.TryAdd(node.Agent, node);

        foreach (var node in nodes)
        {
            if (!node.Linked || !known.TryGetValue(node.Agent, out var line) || line.ReportsTo is not { } parent) continue;
            if (parent == manager)
            {
                drawn.Add(new Line(node.Agent, new TreePoint(ManagerX + 26.0, middle), new TreePoint(FirstX - 10.0, node.Y)));
            }
            else if (at.TryGetValue(parent, out var lead))
            {
                var leave = WordsX(lead.Depth) + Math.Min(wordsWidth(parent), WordsMost) + 14.0;
                drawn.Add(new Line(node.Agent, new TreePoint(leave, lead.Y), new TreePoint(MarkX(node.Depth) - 14.0, node.Y)));
            }
        }
        Lines = drawn;
    }

    public bool Equals(ReportingTree? other) =>
        other is not null && Manager == other.Manager && ManagerAt == other.ManagerAt && YouAt == other.YouAt &&
        Width.Equals(other.Width) && Height.Equals(other.Height) &&
        AgentPatterns.SequenceEquals(Nodes, other.Nodes) &&
        AgentPatterns.SequenceEquals(Boxes, other.Boxes) &&
        AgentPatterns.SequenceEquals(Lines, other.Lines);

    public override int GetHashCode() =>
        HashCode.Combine(Manager, ManagerAt, YouAt, Width, Height,
                         AgentPatterns.SequenceHash(Nodes), AgentPatterns.SequenceHash(Boxes), AgentPatterns.SequenceHash(Lines));
}
