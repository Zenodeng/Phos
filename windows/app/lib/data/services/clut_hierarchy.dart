class ClutEntry {
  final String label;
  final String fullName;
  const ClutEntry(this.label, this.fullName);
}

class ClutFolderNode {
  final String name;
  final Map<String, ClutFolderNode> dirs = {};
  final List<ClutEntry> files = [];

  ClutFolderNode([this.name = '']);

  static const _priority = {'常用推荐': 0, '我的LUT': 1};

  static ClutFolderNode buildTree(Iterable<String> items) {
    final root = ClutFolderNode();
    for (final raw in items) {
      if (raw.trim().isEmpty) continue;
      final comps = raw.split('/').where((s) => s.isNotEmpty).toList();
      if (comps.isEmpty) continue;
      var node = root;
      for (int i = 0; i < comps.length - 1; i++) {
        node = node.dirs.putIfAbsent(comps[i], () => ClutFolderNode(comps[i]));
      }
      node.files.add(ClutEntry(comps.last, raw));
    }
    return root;
  }

  List<ClutFolderNode> sortedSubfolders({bool topLevel = false}) {
    final list = dirs.values.toList();
    list.sort((a, b) {
      if (topLevel) {
        final pa = _priority[a.name] ?? 100;
        final pb = _priority[b.name] ?? 100;
        if (pa != pb) return pa.compareTo(pb);
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return list;
  }

  bool containsSelection(String selected) {
    if (selected.isEmpty) return false;
    if (files.any((f) => f.fullName == selected)) return true;
    return dirs.values.any((d) => d.containsSelection(selected));
  }
}
