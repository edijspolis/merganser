# What is new

Each version has a heading of its own. `tool/release.sh` publishes the text under it, and the app shows it as it is here.

## Next

- Write notes on lines, in Changes, on commits, in reviews of other folders and on requests to Claude, and copy all of them at once to paste to Claude. Click the plus to the left of a line, drag from there over several, or right-click a changed line in Changes.
- See what each request to Claude Code changed in your files, and undo just that one, while everything before and after it stays. Switch it on in Settings, under Requests to Claude Code. In the package for Linux, and for folders on your own computer.

## 2.1.0

- Several names and email addresses, such as one for work and one for your own projects. Say which servers, companies on GitHub or folders each is for, and Merganser sets the right one in every repository you open or clone. The line above the commit button says who commits, and lets you pick another. Add them in Settings, under Other names.
- Repositories that keep their branches in the new reftable format open and work like any other. Git 3.0 will make new repositories that way. Opening them takes git 2.45 or newer, and with an older one the app says so.
- Files that were renamed or moved, staged and then changed again are read in one go, too. With 300 of them it takes a fifth of a second in place of two seconds.
- Changes can list the files in their folders. Fold a folder, tick all in it with one click, or right-click it for more. Switch it on with the dots at the top, or in Settings.
- The files of a commit can be listed in their folders, too. The same goes for reviews, comparisons, stashes and pull requests.
- Files are sorted by the numbers in their names, so that f800 comes before f10400. Commits don't tell capital letters apart any more when sorting, like Changes.
- Changes shows more files in a low window: the message is a single line until you write it, and stashing everything is in the menu under the dots.

## 2.0.0

- When a program such as Claude Code works in another folder of the repository (a worktree), the history says so by itself.
- Review everything that was changed in such a folder, committed or not, without going there.
- Bring that work here: merge its commits, or copy all of it into your files without a commit. Then remove the folder.
- Filter the commits by author, date and file. The button in the filter field helps you with it.
- Larger or smaller text, in Settings or with Ctrl+Plus and Ctrl+Minus. Everything around it grows along.
- Settle conflicts without the mouse: ↑ or ↓ takes a side, B keeps both, E lets you write, ← and → go from one to the next, and Enter goes on.
- Your own commands in the menus of commits, branches and files, such as running the tests or a deploy script. Add them in Settings, and see what they print.
- Merganser asks before it closes when lines that you wrote in a merge would be lost, or when one of your commands still runs.
- Right-click a file of a commit: its history, blame, all of it as it was then, save a copy, open it, copy its path.
- History of lines: pick some by their numbers in Blame, and see every commit that changed them, and only what it did to them.
- Links in commit messages can be clicked, and so can numbers of issues and pull requests such as #12.
- Filter the list of repositories (Ctrl+F) once you have six or more.
- Long histories are read about ten times faster from the second time on. Merganser has git write its own index (`git commit-graph`) in the background.
- Filtering by file is instant after the first time, and blame is up to three times faster in long histories.
- Folders on a server: Merganser asks whether git should run there before it opens the first one or clones into one, so you no longer wait for the slow way first.
- Clones into a folder on a server run on that server when git does.
- Linux (X11): the window is drawn with about half the work, so the moving water takes much less of your processor.
- Huge text files with many changes show at once. One with 200,000 lines took eight seconds or more.
- Repositories with SHA-256 hashes (`git init --object-format=sha256`) open and work like any other.
- A repository in the middle of a merge or rebase opens on Merge, where you left off.
- Reopen the tab you closed last with Ctrl+Shift+T, or from the menu of a tab. Again, and the one before it comes back.
- Drop a folder on the window to open it.
- Merge a branch as one commit (a squash merge), or always with a merge commit. Both are in the menu of the branch, under "Merge another way".
- Branches that were squashed or rebased into another one count as merged, also when that happened in a pull request, and can be cleaned up with the rest.
- Many files that are staged and then changed again are read in one go. With 400 of them in a big repository it takes one second in place of six.
- What you pick in a menu now also works when another program switched the branch while the menu was open.
- Fixed on Windows: a file or folder with a name such as `a&b` could run a part of its name as a command when it was opened in another program. A script in a repository could also be started in place of a program with the same name.
- Fixed on Windows: showing a folder in Explorer opens that folder.

## 1.9.0

- Ctrl+Z undoes what you just did. Later on, it lists what you did since you opened the repository, and you pick what to take back.
- Committing is much faster in repositories with many files, as Merganser only looks at the files you ticked.
- Merge: when neither side is right, write the lines yourself. Click any line of the merged file to change it.
- Changes: walk through the files with the arrow keys, tick with Space, and filter them by name (Ctrl+F).
- Changes: pick several files with Shift or Ctrl, and tick, stash or throw away the changes to all of them.
- Changes: compact rows show nearly twice as many files. The switch is under the dots at the top, and in Settings.
- A commit shows only the buttons you need most. The others are under More.
- On big screens the details of a commit take at least a third of the window. Drag their edge to make them wider, up to half.
- A right click on a commit has everything that can be done with it: cherry-pick, revert, amend, split, branch, tag, move the branch and more. Shift+F10 opens it, too.
- Keys for push (Ctrl+Shift+P), pull (Ctrl+Shift+L), fetch (Shift+F5) and a new branch (Ctrl+Shift+B). F1 lists all keys.
- The commit box brings back your earlier messages, starts with the repository's template, and says when the first line gets too long.
- Commit and push in one go (Ctrl+Shift+Enter), and commit anyway when a check of the repository (a git hook) said no.
- Hide branches from the history: one, or all but the one you care about. They stay hidden until you show them again or switch to them.
- Clone only the recent history of a big repository, which is much quicker. The rest comes when you ask for it, at the end of the history or with Ctrl+K.
- Undo no longer deletes a new branch that got commits in the meantime.

## 1.8.1

- On macOS and Windows, too, Merganser tells you when there is a new version, and downloads it when you want it.
- Fixed: with some versions of git, new files stayed in the folder when everything was stashed, and the stash couldn't be brought back.

## 1.8.0

- Split a commit that no server has yet: untick files or click lines, and they become the next commit or are uncommitted again.
- Amend an older commit, not only the last one: the ticked changes go into it, and its message can be changed.
- Save commits or ticked changes as a patch file, and apply one, as commits or only to the files.
- Stash only what is ticked, down to single lines.
- Add and remove submodules.
- When a new version was installed while Merganser is open, it says so and offers to restart.

## 1.7.0

- Several repositories open in tabs. Ctrl+Tab goes to the next one, Ctrl+W closes one, and they are there again next time.
- Open a file with conflicts in a merge tool such as Meld, KDiff3, Sublime Merge or VS Code. Settings lets you choose which one.
- Start a file with conflicts over when it was settled outside of Merganser.
- See the git commands that Merganser ran (Ctrl+L), how long they took, and what git said when one failed.
- Fixed: while a new version was being checked after its download, git could seem to fail with "No child processes".

## 1.6.0

- Merganser tells you when there is a new version, shows what is new in it, and downloads it when you want it.
- Search the code of all commits (Ctrl+Shift+F): find the commit that added or removed something.
- Browse files: look through all files as they were at any commit, and save a copy of one.
