# shellcheck shell=bash
# fetch(): clones one source into $src/<name> and notes its version in
# $work/versions.txt. Sourced by the Linux and Windows builds, after they set
# src and work.
#
#   fetch <name> <url> <tag, branch or full commit>
fetch() {
  local dir=$src/$1
  [[ -d $dir/.git ]] && return
  if [[ $3 =~ ^[0-9a-f]{40}$ ]]; then
    # A commit: fetch just that one (GitHub serves any commit by hash).
    git init --quiet "$dir"
    git -C "$dir" fetch --quiet --depth 1 "$2" "$3"
    git -C "$dir" -c advice.detachedHead=false checkout --quiet FETCH_HEAD
    git -C "$dir" submodule update --quiet --init --recursive --depth 1
  else
    git -c advice.detachedHead=false clone --quiet --depth 1 --recurse-submodules --shallow-submodules --branch "$3" "$2" "$dir"
  fi
  echo "$1 $(git -C "$dir" describe --tags --always 2>/dev/null) $(git -C "$dir" rev-parse HEAD)" >> "$work/versions.txt"
}
