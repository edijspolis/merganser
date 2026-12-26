# Finds the tools for run.sh and test.sh, which source this.

# The project needs Flutter 3.50 or newer. If the one on the PATH is older, keep a second one in this folder.
own=${MERGANSER_FLUTTER:-$HOME/development/flutter}
[ -x "$own/bin/flutter" ] && PATH="$own/bin:$PATH"
[ -d "$HOME/.cargo/bin" ] && PATH="$HOME/.cargo/bin:$PATH"

# Two versions of Flutter don't share their settings well. Only Flutter itself gets to see these.
settings=${XDG_CONFIG_HOME:-$HOME/.config}
[ -d "$own-settings" ] && settings="$own-settings"
flutter() { XDG_CONFIG_HOME="$settings" command flutter "$@"; }
