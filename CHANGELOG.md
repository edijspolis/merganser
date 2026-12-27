# What is new

Each version has a heading of its own. `tool/release.sh` publishes the text under it, and the app shows it as it is here.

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
