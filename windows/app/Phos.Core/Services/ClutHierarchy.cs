namespace Phos.Core.Services;

public sealed class ClutFolderNode
{
    public string Name { get; }
    public Dictionary<string, ClutFolderNode> Dirs { get; } = new(StringComparer.Ordinal);
    public List<(string Label, string FullName)> Files { get; } = new();

    public ClutFolderNode(string name = "") => Name = name;

    private static readonly Dictionary<string, int> PriorityOrder = new(StringComparer.Ordinal)
    {
        ["常用推荐"] = 0,
        ["我的LUT"] = 1
    };

    public static ClutFolderNode BuildTree(IEnumerable<string> items)
    {
        var root = new ClutFolderNode();
        foreach (var raw in items)
        {
            if (string.IsNullOrWhiteSpace(raw)) continue;
            var comps = raw.Split('/', StringSplitOptions.RemoveEmptyEntries);
            if (comps.Length == 0) continue;
            var node = root;
            for (int i = 0; i < comps.Length - 1; i++)
            {
                if (!node.Dirs.TryGetValue(comps[i], out var next))
                {
                    next = new ClutFolderNode(comps[i]);
                    node.Dirs[comps[i]] = next;
                }
                node = next;
            }
            node.Files.Add((comps[^1], raw));
        }
        return root;
    }

    public IReadOnlyList<ClutFolderNode> SortedSubfolders(bool topLevel)
    {
        var list = Dirs.Values.ToList();
        list.Sort((a, b) =>
        {
            if (topLevel)
            {
                int pa = PriorityOrder.TryGetValue(a.Name, out var va) ? va : 100;
                int pb = PriorityOrder.TryGetValue(b.Name, out var vb) ? vb : 100;
                if (pa != pb) return pa.CompareTo(pb);
            }
            return StringComparer.CurrentCultureIgnoreCase.Compare(a.Name, b.Name);
        });
        return list;
    }

    public bool ContainsSelection(string selectedName)
    {
        if (string.IsNullOrEmpty(selectedName)) return false;
        if (Files.Any(f => string.Equals(f.FullName, selectedName, StringComparison.Ordinal)))
            return true;
        return Dirs.Values.Any(d => d.ContainsSelection(selectedName));
    }
}
