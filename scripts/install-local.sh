#!/usr/bin/env bash
# Build and install the release Spoon from the working tree.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
spoons="$HOME/.hammerspoon/Spoons"
destination="$spoons/10bucks.spoon"

require_hammerspoon_quit() {
  local status
  if pgrep -x Hammerspoon >/dev/null; then
    echo "Quit Hammerspoon completely before installing 10bucks." >&2
    exit 1
  else
    status=$?
    if [[ "$status" -ne 1 ]]; then
      echo "Could not check whether Hammerspoon is running." >&2
      exit 1
    fi
  fi
}

check_destination() {
  if [[ -L "$HOME/.hammerspoon" || -L "$spoons" || -L "$destination" ]]; then
    echo "Refusing to install through a symlink: $destination" >&2
    exit 1
  fi
  if [[ -e "$destination" && ! -d "$destination" ]]; then
    echo "Not a directory: $destination" >&2
    exit 1
  fi
}

require_hammerspoon_quit
check_destination
build="$(mktemp -d)"
stage=""
installed=no
cleanup() {
  if [[ -n "$stage" ]]; then
    if [[ "$installed" == no && -d "$stage/previous" ]]; then
      if [[ -e "$destination" || -L "$destination" ]] || ! mv "$stage/previous" "$destination"; then
        echo "Could not restore the previous Spoon. It is saved at $stage/previous" >&2
        rm -rf "$build"
        return
      fi
    fi
    rm -rf "$stage"
  fi
  rm -rf "$build"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

archive="$(cd "$build" && pwd -P)/10bucks.spoon.zip"
"$root/scripts/package-spoon.sh" "$archive"

check_destination
mkdir -p "$spoons"
# Stage beside the destination so replacement and rollback are directory renames.
stage="$(mktemp -d "$spoons/.10bucks-install.XXXXXXXX")"
unzip -q "$archive" -d "$stage"

require_hammerspoon_quit
check_destination
if [[ -d "$destination" ]]; then
  mv "$destination" "$stage/previous"
fi
mv "$stage/10bucks.spoon" "$destination"
installed=yes
echo "Installed $destination. Hammerspoon was not started."
