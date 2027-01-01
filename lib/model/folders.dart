/// Puts a sorted list of files into their folders.
library;

/// One line of that list.
sealed class ListLine {
  const ListLine(this.depth);

  /// How many folders it is in, as they are shown.
  final int depth;
}

class ListedFile extends ListLine {
  const ListedFile(super.depth, this.at);

  /// Its place among the files.
  final int at;
}

class FolderHead extends ListLine {
  const FolderHead(super.depth, this.path, this.name, this.from, this.to, {required this.folded});
  final String path;

  /// What isn't said by the folder around it. A folder with nothing in it but another one shares its line.
  final String name;

  /// Its files are those from one place up to the other.
  final int from, to;
  final bool folded;
  int get length => to - from;
}

/// The files and their folders from top to bottom, in the order the files came in. Folded folders hide what is in them.
List<ListLine> folderLines(List<String> paths, Set<String> folded) {
  final all = <ListLine>[];
  void walk(int from, int to, int known, int depth) {
    for (var i = from; i < to;) {
      final path = paths[i], slash = path.indexOf('/', known);
      if (slash < 0) {
        all.add(ListedFile(depth, i++));
        continue;
      }
      var end = slash + 1, inside = path.substring(0, end), last = i + 1;
      while (last < to && paths[last].startsWith(inside)) {
        last++;
      }
      while (true) {
        final next = path.indexOf('/', end);
        if (next < 0) break;
        final deeper = path.substring(0, next + 1);
        if (!paths.getRange(i, last).every((p) => p.startsWith(deeper))) break;
        inside = deeper;
        end = next + 1;
      }
      final folder = inside.substring(0, end - 1), hides = folded.contains(folder);
      all.add(FolderHead(depth, folder, folder.substring(known), i, last, folded: hides));
      if (!hides) walk(i, last, end, depth + 1);
      i = last;
    }
  }

  walk(0, paths.length, 0, 0);
  return all;
}
