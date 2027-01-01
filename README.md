<div align="center">

<img src="assets/icon/merganser.png" width="112" alt="The Merganser logo, a duck">

# Merganser

**A fast git client where your history is a river, and a duck shows where you are.**

[Download](https://github.com/edijspolis/merganser/releases/latest) · [Pictures](#a-look-around) · [Everything it does](#everything-it-does) · [Keys](#keys) · [What is new](CHANGELOG.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/history-dark.webp">
  <img src="docs/history.webp" alt="The history of a repository: each branch is a coloured stream, and the selected commit is open next to it with its changes">
</picture>

</div>

- **Quick.** A readable history 0.4 seconds after the start, in a repository with 92,000 commits.
- **Forgiving.** Almost everything can be undone, right after you did it or later, with Ctrl+Z.
- **Your own git.** Changes are made by the `git` you have installed, so your hooks, signing and settings work as in a terminal.
- **Discreet.** Merganser keeps passwords and tokens in memory only, until you close it.
- **Free software**, under the [GPL](#licence).

## Install it

Get the file for your system from the [latest release](https://github.com/edijspolis/merganser/releases/latest):

| | |
|---|---|
| Debian, Ubuntu, Mint and their relatives | `merganser_…_amd64.deb` |
| Windows, 64-bit | `merganser_…_windows_x64.zip` |
| macOS 12 or newer, Intel and Apple Silicon | `merganser_…_universal.dmg` |

It needs git 2.34 or newer, and 2.45 or newer for repositories in the reftable format. No repository at hand? "Try a sample repository" makes the one in these pictures.

### Linux

Run this in the folder the package is in:

    sudo apt install ./merganser_*.deb

Merganser is in the menu then, and `merganser .` in a terminal opens the repository you are in. It tells you when there is
a newer version.

### Windows

Install [Git for Windows](https://git-scm.com/downloads/win) if you don't have git yet. Unpack the whole zip to where Merganser can stay, and start
`merganser.exe` in the `merganser` folder. The files next to it have to stay there. Windows may warn about a program it
doesn't know. To remove Merganser, delete the folder.

### macOS

Open the `.dmg` and drag Merganser to Applications. Apple hasn't checked (notarized) it, so macOS blocks it the first time. Try to
open it once, then allow it under Privacy & Security in System Settings.

Git comes with Apple's command line tools, which `xcode-select --install` gets. Started from Finder or the Dock, Merganser only finds
programs in the system's own folders, and not those from Homebrew, such as `git-lfs`. Start it from a terminal to have them, too.
This also opens the repository you are in:

    /Applications/Merganser.app/Contents/MacOS/merganser .

### On Windows and macOS

Merganser hasn't been tried there as much as on Linux. From 1.8.1 on it tells you about new versions there, too, and downloads them. You
then put the new one in place of the old one yourself. If you have an older one, get the [latest release](https://github.com/edijspolis/merganser/releases/latest) once by hand. If something doesn't work, it would be good to [hear about it](https://github.com/edijspolis/merganser/issues).

## A look around

### Commit exactly what you mean

Tick files, or click single lines to leave them out. What you leave out stays uncommitted, can be stashed, or thrown away.

<img src="docs/changes.webp" alt="Changes: three of four files are ticked, and two lines of one file are crossed out as they are left out of the commit">

### Settle conflicts by picking a side

Both versions are on the left, and the finished file is on the right while you decide. When neither side is right, write the lines
yourself.

<img src="docs/merge.webp" alt="A merge: two versions of the same line as cards, the picked one flows into the file next to it">

### Clean up before you push

Drag commits into another order, squash, reword or drop them, split one in two, or put a correction into an older one.

<img src="docs/clean-up.webp" alt="Clean up commits: one commit is dropped and one is squashed into another, five commits will be three">

### Find when a piece of code came or went

Search the code of all commits, and get to the ones that added or removed it.

<img src="docs/search.webp" alt="A search for SOUNDS found two commits, and shows the lines that added it">

## Everything it does

Click a line to open it.

<details>
<summary><b>Looking around</b></summary>

- **History**: every branch as a stream, with the commit you pick on paper next to it. Branch, switch, merge,
  rebase, cherry-pick, revert, push and pull from here. A right click on a commit shows everything that can be done with it.
- **Diffs** mark the words that changed within a line, in one column or side by side, and can ignore spaces.
- **Pictures**: a changed picture is shown as it was and as it is now (PNG, JPEG, GIF, WebP, BMP and ICO).
- **Compare** any two branches, tags or commits: which commits only one of them has, and which files differ. It is in the menu
  of a branch or tag, under More on every commit, and in Ctrl+K. Or select a commit and click another one while holding Ctrl.
- **A single file**: the commits that changed it, also under its earlier names, and who last changed each line (blame).
- **Some lines**: click or drag over the line numbers in Blame, or Shift-click for more, and see every commit that changed those lines and
  what it did to them.
  Open it from a file in History or Changes, or find any file with Ctrl+K. Right-click a file of a commit for this, and to save it as it was.
- **Links** in commit messages open in your browser, and so do numbers such as `#12` when the repository is on GitHub or GitLab.
- **Filter the commits** (Ctrl+F) by words, author, date and file, such as `author:mara since:2026-12-01 file:src/alerts`. The button in the
  field writes that for you. Days can also be `today`, `yesterday`, `7d` or `2026-12`, and a star in a path stands for anything. A merge
  only counts for a file that it changed itself.
- **Search the code of all commits** (Ctrl+Shift+F): type a piece of code, and see every commit that added or removed it, newest
  first, with the place marked, while it still looks through the rest. On all branches or only the current one. As in `git log -S`, a commit counts
  when the code is there more or less often after it, so one that only moves it within a file doesn't, and neither does a merge.
- **All files of an old commit**: Browse files, under More on any commit, shows its folders and files as they were then, with pictures. Find a
  file by a part of its path, see its history from there, and save a copy of it anywhere, also when git runs on a server.
- **Signatures**: a shield on every signed commit, with a tick when git can verify it and a cross when something is wrong.
  Click the badge on a commit to see who signed it and what is missing.
- **Tags** (Ctrl+T): name a commit, with a message if you like, and find any tag again. Compare them with the server's, push
  yours, get the missing ones, and delete them here or there.

</details>

<details>
<summary><b>Committing</b></summary>

- **Changes**: tick files, or click single lines to leave them out, then commit.
  Or amend the last commit: change its message, or add the ticked files to it.
- **Many files**: the arrow keys walk through the changed files, and Space ticks one. Ctrl+F filters them by name. Hold Shift or Ctrl and
  click to pick several, then right-click to tick, stash or throw away the changes to all of them, or save them as a patch.
  With many files, compact rows from the dots at the top show nearly twice as many.
- **Folders**: the dots also list the files in their folders. Fold a folder, tick all in it at once, or right-click it to stash, throw away
  or save what is in it. The files of commits, reviews, comparisons, stashes and pull requests can be listed the same way.
- **Changed lines**: throw one line, one change or everything you left out away, from the menu of a line in Changes.
  All of that can be undone.
- **Stashes**: everything you put aside, from the button under the commit message, or only what is ticked, from the dots at the
  top of Changes. Look inside, bring any of them back,
  keep a copy, open one on a new branch, or delete it.
- **Patches**: save a commit, several of them or what is ticked in Changes as a file, and apply one that someone sent you, as
  commits or only to the files. The dots at the top of Changes have both, and you see what is in a patch before it is applied.
- **Ignoring**: right-click a new file in Changes to ignore only that, everything with the same ending or its whole folder, for
  everyone or just for you.
- **Messages**: Earlier, above the message, brings back one you wrote before. Merganser starts with the template of the repository
  (`commit.template`), if there is one, and says when the first line gets too long.
- **Commit and push** in one go, from the arrow next to the button. When a check of the repository (a git hook) stops a commit, you
  see what it said and can commit anyway.
- **Names for work and private**: under Other names in Settings, write the names and email addresses you use, and where: a server, a company
  or group on one (`github.com/your-company`), or a folder. Each repository you open or clone gets the right one, and the line above the
  commit button says which that is. Click it to pick another. The name goes into the settings of the repository (`user.name` and
  `user.email`), so git uses it in a terminal, too. What you set there yourself is left alone.
- **Co-authors**: add people who wrote a commit with you, from those who have commits here or by name and email.

</details>

<details>
<summary><b>Branches, merging and tidying up</b></summary>

- **Branches** (Ctrl+B): all of them, yours and the server's, however old. Rename, delete here or on the server, clean up
  what is merged, and pull or push a branch without switching to it.
- **Three ways to merge**, in the menu of a branch: the usual one, and under "Merge another way" as one commit (a squash merge,
  and you write what it says) or always with a merge commit (`--no-ff`). Conflicts and undo work the same for all three.
- **Merged is merged**: after a squash merge or a rebase, here or in a pull request, git itself doesn't know that the branch is
  merged. Merganser compares the changes, says "merged", and offers to clean the branch up like any other.
- **Hide branches** you don't need to see, from the menu of a branch or with the eye in the Branches window, or all others at once.
  Their commits leave the history, unless another branch has them, too. Nothing happens to the branches themselves, and the
  one you are on and the main one always stay. The list is kept in the repository's `.git` folder and is never pushed.
- **Merge**: conflicts as a choice between two sides, with the finished file next to it. Click any line of that file to change it,
  in a conflict or around one; everything else stays as it is, to the byte. Or open a file in a merge tool, such as
  Meld, KDiff3, Sublime Merge or VS Code. What you save there counts once you finish the merge, and you can start a file over.
  All of it works without the mouse, too: ↑ and ↓ take a side, Enter goes on.
- **Clean up commits**: before you push, put commits in another order, squash them into one, change their messages or drop
  them. It is under More on every commit that no server has yet.
- **Split or amend an older commit**, also before you push. Split takes files or single lines out of it, which become the next
  commit or are uncommitted again. Amend puts the ticked changes into it. Your files stay as they are on disk.
- **Several commits**: hold Shift and click, or use Shift+↑ and ↓, to pick a stretch of commits. Then hold Ctrl and click to add or
  leave out single ones. Cherry-pick or revert them all in one go, with one Undo. Right-click a commit for the same.
- **Move a branch** to any commit (reset). What the commits after it changed can stay as uncommitted files, and your own
  uncommitted work is never overwritten.

</details>

<details>
<summary><b>When something went wrong</b></summary>

- **Undo** (Ctrl+Z): takes back what the message in the corner is about. When that is gone, it lists what you did since you opened the
  repository, and you pick what to take back. What no longer fits stays on the list and says why, such as a commit that a server has by now.
- **Lost commits**: find commits that are on no branch any more, after a reset, an amend or a deleted branch, look at them
  and bring them back. Deleted stashes, too.
- **Where you've been** (reflog): every step you took, such as a switch, a commit, a pull or a reset, with a way back to each.
  Open it from the Branches window or Ctrl+K.
- **Find what broke** (bisect): pick a commit that works and one that doesn't. Merganser takes you to the ones in between, you
  say whether each works, and a few steps later it shows the commit that broke it. Then you go back to where you began.
- **Git commands** (Ctrl+L): what Merganser ran in this repository since it started, how long it took, and what git said when it
  went wrong. Passwords in addresses are left out.
- **Your own commands**: put what you run often into the menus of commits, branches, changed files or the repository, such as
  `./deploy.sh $BRANCH` or `npm test`. Add them in Settings. They run on this computer, a window shows what they print, and
  they go on when you close it. Names of branches and files are handed over as they are, so none can turn into a command.

</details>

<details>
<summary><b>Servers, GitHub and GitLab</b></summary>

- **Remotes**: add, rename, change or remove the servers of a repository, from the Branches window or Ctrl+K. Fetch from or
  push to any one of them, and forget branches that were deleted there. With a fork, what's new in the original shows up as `upstream/main`.
- **Pull requests and issues** (Ctrl+R) of GitHub and GitLab, also on a server of your own: read them with their checks and
  comments, switch to the branch of one, also when it comes from someone's fork, and create new ones. When yours is a fork,
  you see those of the original.
- **Reviews**: see what a pull request changes, with the comments under the lines they are about. Click the number of a line to
  write about it, answer others, approve or ask for changes (GitHub only), and merge it, squashed or not. Merganser only merges
  the version you looked at. Merging can't be undone from here.
- **Checks (CI)**: a sign on every branch and commit that passed, failed or is still running, and a word when they fail on the
  branch you are on. Click it to see all of them.
- **Your repositories online**: a list of everything you have on GitHub and GitLab, to clone with a click.
- **Fetching by itself**: every ten minutes, or as often as you like, Merganser asks the servers of the repository on screen what
  is new. It never asks for a password then, and waits while you talk to a server yourself. As with any program that does
  this, name the commit you expect when you use `git push --force-with-lease` in a terminal.
- **Folders on a server** (only in Merganser for Linux): when a folder is mounted over SSH (sshfs), git can run on that server
  instead of reading every file over the network. Merganser asks when you open the first folder of a server or clone into
  one, before it reads or writes anything there. Clones then run there, too, with the SSH keys of that server. After a yes, it puts a small program into `.cache/merganser` there and talks to it over one SSH connection, with
  your key. Settings switches it off again, which deletes the program.

</details>

<details>
<summary><b>Bigger projects</b></summary>

- **Several folders** (worktrees): open a branch in a folder of its own, next to what you're working on, and remove the folder
  again. What was changed there can be stashed first.
- **Work in other folders**: programs that write code, such as Claude Code, often do it in a folder (worktree) of their own.
  When there is something in one that you don't have, the history says so. Review shows all of it in one, committed or not,
  against the last commit that both have. You don't have to go there, and looking changes nothing. From there, merge the branch,
  or copy everything into your own files without a commit: all of it or nothing, and Undo takes it back. Once everything is
  here, Merganser offers to remove the other folder.
- **Requests to Claude Code** (only in Merganser for Linux, and for folders on your own computer): see what each request changed in your
  files, committed or not, and undo just that one. What came before and after it stays, unless a later request changed the same lines; then
  Merganser says so and changes nothing. Switch it on in Settings. Claude Code then runs a small part of Merganser when a request begins and
  when it is done, which adds two entries to `~/.claude/settings.json`. That remembers all files that git doesn't ignore, new ones up to
  50 MB, and the first words of what you wrote. All of it stays in the repository's `.git` folder, is never pushed, and is gone after
  ten days. What you change yourself while Claude works counts as a part of the request.
- **Notes for Claude**: click the plus to the left of a line, in Changes, on a commit, in a review of another folder or on a request to
  Claude, and write what should be different. For several lines, drag from there, or hold Shift and click the first and the last. In Changes,
  a right click does it for a changed line or the whole change. Copy takes all notes at once, each with its file, line numbers and the lines
  themselves, to paste to Claude Code or anyone else. A note stays with its lines when they move, and the ones you copied go away when you
  write the next. They are kept in Merganser's settings on your computer.
- **Submodules**: add and remove them (the dots at the top of Changes, or Ctrl+K), download them or bring them to the commit that belongs here, one or all. Merganser offers that after a clone,
  a switch or a pull, and never does it by itself. A changed submodule lists its commits, and commits of yours that are on no
  branch get one before anything moves.
- **Big files** (Git LFS): choose which types of files stay on the server until they are needed, download the missing ones, lock
  a file while you change it, and clear old versions from this computer once the server is sure to have them.

</details>

<details>
<summary><b>The app itself</b></summary>

- **Repositories**: all of them with a small sketch of their recent history, and a field to clone more. From six on, filter them by
  name, folder or branch (Ctrl+F).
  Big ones can come with only their recent history (the last 50 commits of each branch), and you get older commits when you need them.
- **Tabs**: every repository you open stays open. With two or more, they are along the top of the window, each as you left it, and
  they are there again next time. Ctrl+Shift+T brings back the one you closed last.
- **Drop a folder** on the window to open it, or several at once.
- **Other programs**: open a file in your editor from a commit or from Changes, and the repository in a terminal, the editor or the
  file manager from Ctrl+K. Settings has a list of the editors, terminals and merge tools it found, and room for a command of your own.
- **Dark look**: follows your system, or is chosen in Settings or from Ctrl+K. The water is dark either way.
- **Signs of work**: whatever takes longer than a moment shows it, with a line along the edge of the view that is waiting, dots
  in the field that searches, or a word in the corner.
- **New versions**: an installed Merganser asks GitHub at the start and once a day whether there is a newer one, and says so at the edge
  of the window. It shows what is new and downloads the package, but you install it. On Linux, Merganser offers
  to restart once that is done. Settings switches the asking off.
- **Settings** (Ctrl+,): how often to fetch, how changes look, the size of the text, the moving water, your name and email, and where clones go.

</details>

After you amended or rebased commits that were pushed already, the button at the top turns into "Force push". It says first what the
server loses, and stops if anyone pushed in the meantime.

## Keys

| | |
|---|---|
| Ctrl+K | Find a commit, a branch, a tag, a file or something to do |
| Ctrl+B | All branches |
| Ctrl+T | All tags |
| Ctrl+F | Filter the commits, Enter goes to the next one. In Changes, filter the files, and in Repositories, the list |
| Ctrl+Shift+F | Search the code of all commits |
| Ctrl+1, 2, 3 | History, Changes, Merge |
| Ctrl+0 | Repositories |
| Ctrl+Tab, Ctrl+Shift+Tab | The next tab, or the one before (Ctrl on macOS, too) |
| Ctrl+W, or a middle click on a tab | Close the tab |
| Ctrl+Shift+T | Reopen the tab you closed last |
| Ctrl+L | The git commands that Merganser ran |
| Ctrl+O, or drop one on the window | Open a folder |
| Ctrl+, | Settings |
| Ctrl+R | Pull requests and issues |
| Ctrl+Plus, Ctrl+Minus | Larger or smaller text, and everything around it |
| Ctrl+E | Open the details large, over the whole window, Esc goes back |
| Drag the left edge of a commit's details | Make them wider, up to half of the window. A double click sets them back |
| Ctrl+Shift+Enter | Commit and push |
| Ctrl+Enter | Commit. In a merge, done with writing, as with Esc |
| Ctrl+Shift+P | Push. It asks first when that would replace something on the server |
| Ctrl+Shift+L | Pull |
| Shift+F5 | Fetch |
| Ctrl+Shift+B | Start a new branch |
| Ctrl+Z | Undo what you just did, or pick an earlier step (in a field, it takes back typing) |
| ↑ ↓, Page Up, Page Down, Home, End | Walk through the commits |
| ↑ or ↓ in a merge | Take the upper or the lower side |
| B in a merge | Keep both |
| E in a merge | Write the lines yourself, Ctrl+Enter when you are done |
| ← or → in a merge | The decision before, or the next one |
| Enter in a merge | What the large button says: the next open decision, or finish |
| ↑ ↓, Space in Changes | Walk through the files, tick or untick |
| ← → in Changes | Fold or open a folder, when the files are listed in folders |
| Shift+click, Ctrl+click, Shift+↑ ↓, Ctrl+A in Changes | Pick several files |
| Right click on a commit, or Shift+F10 | Everything that can be done with it |
| Shift+click on a commit, Shift+↑ ↓ | Pick all commits up to there |
| Ctrl+click on a commit | Compare it with the selected one, or add it when several are picked |
| F5 | Look again (it also notices by itself) |
| F1 | All keys, in the app |

On macOS it is Cmd in place of Ctrl.

## Build it yourself

    tool/run.sh                 # opens what you had open last
    tool/run.sh ~/code/thing    # opens that repository

That is for Linux. Every system needs Flutter 3.50.4 or newer, Rust 1.101 or newer (from [rustup](https://rustup.rs)) and git 2.34 or newer, and:

| | Also needs | Build it with | The finished program |
|---|---|---|---|
| Linux | `clang cmake ninja-build pkg-config libgtk-3-dev` | `flutter build linux --release` | `build/linux/x64/release/bundle/` |
| Windows | Visual Studio with "Desktop development with C++" | `flutter build windows --release` | `build/windows/x64/runner/Release/` |
| macOS | Xcode and CocoaPods | `flutter build macos --release` | `build/macos/Build/Products/Release/merganser.app` |

On Linux and Windows, that whole folder can be copied elsewhere. The app for macOS runs on Intel and Apple Silicon.

### Make a package for Linux

    tool/package.sh

This makes a package for Debian, Ubuntu, Mint and their relatives in `build/`, and prints the command that installs it.
After that Merganser is in the menu, and in a terminal `merganser .` opens the repository you are in. `sudo apt remove
merganser` takes it off again; your settings stay in `~/.local/share/merganser`. Making the package needs `dpkg-dev`.

### Make a disk image for macOS

    tool/package_macos.sh

This runs on a Mac and makes `build/merganser_<version>_universal.dmg`, for Intel and Apple Silicon.

Without a certificate of its own, Flutter leaves a permission for debuggers in the app, and the script takes it out. To open without
a warning on other computers, the app would need a "Developer ID" certificate and Apple's notarization.

### Make a zip for Windows

    powershell -ExecutionPolicy Bypass -File tool\package_windows.ps1

This runs on Windows and makes `build/merganser_<version>_windows_x64.zip`. It adds the parts of Microsoft's runtime that Merganser
can't start without, as not every computer has them, and takes them from Visual Studio.

### Publish a version

Raise the version in `pubspec.yaml`, write down what is new in `CHANGELOG.md`, commit and push to `main`. Then

    tool/release.sh

builds the package and `latest.json`, the small file by which others hear about it, and says how to publish both on GitHub.
It runs on Linux and only makes the package for Linux. For the others, pull the same commit on a Mac and on Windows, use the scripts above
there, and copy each package with the `.origin` file next to it into `build/release/<version>/`. That file says which commit the package was
made from, and `tool/release.sh` stops when it is another one. It warns when a package is missing, as nobody on that system would hear about
the version, and when the versions of Dart or Rust differ. Don't exchange a file after that: `latest.json` has its checksum. The `.origin`
files aren't published.

Only packages look for new versions; a program started with `tool/run.sh` never does.

## How it is made

The screens are Flutter (`lib/`). The engine is Rust (`engine/`), and the two talk through
[flutter_rust_bridge](https://cjycode.com/flutter_rust_bridge/).

- **Reading** goes through [gitoxide](https://github.com/GitoxideLabs/gitoxide), in the same process. From starting the
  program to a readable history takes 0.4 seconds with 92,000 commits, and 1 second until all of them are read.
  From then on that takes 0.1 seconds, as Merganser has git write its index of the history (`git commit-graph`) when 5,000 commits or
  more aren't in it. To prevent that, set `gc.writeCommitGraph` to `false`.
- **Changing** anything runs the `git` that is installed. Your hooks, signing, credentials and settings work as they
  do in a terminal, and nothing here writes to a repository in its own way. When a server wants a username and password
  that git doesn't have, the app asks for them, keeps them in memory, and gives them to git for that server only. Git
  can remember them for longer if it has a `credential.helper`.

| | |
|---|---|
| `engine/src/git/` | history, lanes, diffs, status, commits, merges |
| `engine/src/far/` | the same engine on a server, and the connection to it |
| `engine/src/api/` | what the app can ask for; generates `lib/engine/` |
| `lib/model/` | what is open, what is ticked, what is going on, and GitHub and GitLab (`forge.dart`) |
| `lib/screens/` | the four screens and the window around them |
| `lib/look/` | colours, the river, the duck, everything that is drawn |

After changing `engine/src/api/`, run `flutter_rust_bridge_codegen generate`. After changing the duck, run
`flutter test tool/draw_icons.dart` for new icons.

## Test it

    tool/test.sh                            # everything, takes a minute or two
    tool/test.sh test/history_test.dart     # of the app, only this
    tool/test.sh --far                      # of the app, with git on a pretended server
    GIT_DEFAULT_HASH=sha256 tool/test.sh    # any of these, with repositories that have SHA-256 hashes
    GIT_DEFAULT_REF_FORMAT=reftable tool/test.sh    # with branches in tables, which needs git 2.45 or newer

All of it works on throwaway repositories in the temporary folder. The app's tests click through real screens with the
real engine, and `monkey_test.dart` clicks at random. `SHOTS=some/folder tool/test.sh` keeps pictures of what they saw.

On macOS some tests fail: those of git on a server, two that wait for a question which only Linux needs before a file is
replaced, and one of fetching with newer versions of git. `tool/test.sh` stops after the engine then; `flutter test` runs those of the app.

`tool/pictures.sh` takes the pictures on this page anew, after the screens have changed. It needs Python with Pillow.

## Good to know

- Git on a server needs Merganser for Linux here. The server needs Linux on a 64-bit Intel or AMD processor, git 2.34 or newer, and an SSH key that works without
  a question. Commits get your name and email address from this computer, unless the repository has its own. They aren't
  signed, because your signing key stays here. When you sign in to fetch or push, the password is sent to that server and
  kept in its memory only, for as long as Merganser is connected.
- For GitHub and GitLab, Merganser needs a personal access token. It stays in memory until you close Merganser, and only goes
  to the server it is for. Without one, public projects can still be read, and GitHub allows 60 questions an hour, so checks
  then only show up on the branch you are on. "Never" for fetching also stops Merganser from asking for checks by itself.
- Big files need `git-lfs`, on this computer or on the server where git runs. Clearing asks the server about each file first and
  keeps those it doesn't have. When a big file can't be downloaded, git leaves a short text in its place, and Merganser offers to
  get it. Files that are already in old commits can't be moved into LFS here. Locks need a server that supports them.
- A merge tool of your own needs `$MERGED` in its command, and can have `$LOCAL`, `$REMOTE` and `$BASE`, as in git's
  `mergetool.<tool>.cmd`. Without a choice in Settings, Merganser takes the one in git's global `merge.tool` when it knows it.
- The list of git commands is in memory only: the last 400 that could change something and the last 400 that only read.
- An older commit can only be split or amended when the commits after it didn't change the same lines. Otherwise nothing
  happens; commit on its own and move that down with "Clean up", where such conflicts can be settled.
- A new file can only be stashed as a whole. While a file has uncommitted changes, git doesn't bring a stash back that changes
  it, too, so commit what stayed first.
- A patch that doesn't fit is not applied at all, not even the parts that would.
- The commits of a submodule you removed stay in `.git/modules`, so that you can undo it. Delete its folder there to free the space.
- `tool/package.sh` builds the program for servers. `tool/run.sh` doesn't, so there you don't get the offer.
- On Linux with X11, Flutter copies every frame through memory. The moving river costs a bit more than half of one
  processor core there while you use the window. It comes to rest after 15 seconds without input and when another
  window is in front, and then costs nothing. "Still the water" in Find (Ctrl+K) switches it off.
- Settings are in `~/.local/share/merganser/settings.json` (`%APPDATA%` on Windows, `~/Library/Application Support`
  on macOS).

## Licence

Copyright (C) 2026 Edijs Polis

Merganser is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as
published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. It comes
without any warranty. The whole text is in [LICENSE](LICENSE).

Parts made by others keep their own licences: the fonts Funnel Display, Funnel Sans and JetBrains Mono are under the Open Font
License (`assets/fonts/`), and `rust_builder/cargokit` has its licence next to it. Merganser brings those
of all libraries along: in `/usr/share/doc/merganser` on Linux, in the folder `licences` on Windows, and in
`Merganser.app/Contents/Resources/licences` on macOS.
