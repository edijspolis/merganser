import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show Theme;

import '../look/ink.dart';
import '../look/menu.dart';
import 'commit_sheet.dart';

/// Every key that does something, for the list in the app. The README has the same ones.
const allKeys = {
  'Working with git': [
    ('Ctrl+Enter', 'Commit'),
    ('Ctrl+Shift+Enter', 'Commit and push'),
    ('Ctrl+Shift+P', 'Push'),
    ('Ctrl+Shift+L', 'Pull'),
    ('Shift+F5', 'Fetch'),
    ('Ctrl+Shift+B', 'Start a new branch'),
    ('Ctrl+Z', 'Undo what you just did, or pick an earlier step'),
  ],
  'Getting around': [
    ('Ctrl+K', 'Find a commit, a branch, a file or something to do'),
    ('Ctrl+1, 2, 3', 'History, Changes, Merge'),
    ('Ctrl+0', 'Repositories'),
    ('Ctrl+B', 'All branches'),
    ('Ctrl+T', 'All tags'),
    ('Ctrl+R', 'Pull requests and issues'),
    ('Ctrl+F', 'Filter the commits, the files in Changes, or the repositories'),
    ('Ctrl+Shift+F', 'Search the code of all commits'),
    ('Ctrl+Plus, Ctrl+Minus', 'Larger or smaller text'),
    ('Ctrl+E', 'Open the details large, Esc goes back'),
    ('Ctrl+L', 'The git commands that Merganser ran'),
    ('F5', 'Look again'),
  ],
  'In the history': [
    ('↑ ↓', 'Walk through the commits, also with Page Up, Page Down, Home and End'),
    ('Shift+↑ ↓', 'Pick several commits'),
    ('Shift+F10', 'What can be done with this commit, as with a right click'),
  ],
  'In Changes': [
    ('↑ ↓', 'Walk through the files'),
    ('Space', 'Tick or untick'),
    ('Shift+↑ ↓', 'Pick several files'),
    ('Ctrl+A', 'Pick all files'),
    ('← →', 'Fold or open a folder, when they are listed'),
  ],
  'In a merge': [
    ('↑ or ↓', 'Take the upper or the lower side'),
    ('B', 'Keep both'),
    ('E', 'Write the lines yourself, Ctrl+Enter when you are done'),
    ('← or →', 'The decision before, or the next one'),
    ('Enter', 'What the large button says: the next open decision, or finish'),
  ],
  'The window': [
    ('Ctrl+O', 'Open a folder'),
    ('Ctrl+Tab', 'The next tab, with Shift the one before'),
    ('Ctrl+W', 'Close the tab'),
    ('Ctrl+Shift+T', 'Reopen the tab you closed last'),
    ('Ctrl+,', 'Settings'),
    ('F1', 'This list'),
  ],
};

/// Lists the keys of the app.
Future<void> showKeys(BuildContext context) => showPaper(context, label: 'Keys', width: 700, builder: (_) => const _Keys());

class _Keys extends StatefulWidget {
  const _Keys();

  @override
  State<_Keys> createState() => _KeysState();
}

class _KeysState extends State<_Keys> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mac = Theme.of(context).platform == TargetPlatform.macOS;
    // switching tabs is Ctrl there, too
    String said(String keys) => mac && keys != 'Ctrl+Tab' ? keys.replaceFirst('Ctrl', 'Cmd') : keys;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 18, 18, 10),
          child: Row(
            children: [
              Expanded(
                child: Text('Keys', style: Type.display(28, color: Ink.ink)),
              ),
              PaperButton('Close', onTap: () => Navigator.of(context).pop()),
            ],
          ),
        ),
        Container(height: 1.5, color: Ink.hairline),
        Flexible(
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(28, 0, 28, 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final MapEntry(key: title, value: keys) in allKeys.entries) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 20, bottom: 6),
                    child: Semantics(
                      header: true,
                      child: Text(title, style: Type.display(20, color: Ink.plus)),
                    ),
                  ),
                  for (final (key, what) in keys)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: MergeSemantics(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 150,
                              child: Text(
                                said(key),
                                style: Type.ui(weight: FontWeight.w700, color: Ink.ink),
                              ),
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              child: Text(what, style: Type.ui(color: Ink.dim)),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
