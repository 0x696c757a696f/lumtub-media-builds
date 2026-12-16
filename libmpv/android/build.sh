#!/usr/bin/env bash
# Builds the libmpv jars Lumtub's Android app loads, one per ABI, in the
# layout media_kit_libs_android_video expects: lib/<abi>/libmpv.so,
# libmediakitandroidhelper.so and the libraries libmpv needs beside it.
#
#   build.sh <output folder> <tag>
#
# The work is done by the build scripts ANDROID_BUILDSCRIPTS_REF pins (see
# sources.env), the ones the jars Lumtub used before came from, with mpv
# replaced by MPV_REF. FFmpeg is built LGPL (--disable-gpl) and mpv with
# -Dgpl=false, as before. Every library is linked for 16 KB pages.
#
# Expects the Android SDK in $ANDROID_HOME with the NDK the scripts name
# linked into it, and Debian's build tools (see libmpv-android.yml).
set -euo pipefail

mkdir -p "$1"
out=$(realpath "$1")
tag=$2
here=$(dirname "$(realpath "$0")")
# shellcheck source=../sources.env
source "$here/../sources.env"
[[ $MPV_REF =~ ^[0-9a-f]{40}$ ]] || { echo "MPV_REF must be a full commit: $MPV_REF" >&2; exit 1; }
[[ $ANDROID_BUILDSCRIPTS_REF =~ ^[0-9a-f]{40}$ ]] || { echo "ANDROID_BUILDSCRIPTS_REF must be a full commit" >&2; exit 1; }

work=${WORK:-$(mktemp -d)}
src=$work/buildscripts-src
rm -rf "$src"
git init -q "$src"
git -C "$src" remote add origin "$ANDROID_BUILDSCRIPTS_REPO"
git -C "$src" fetch -q --depth 1 origin "$ANDROID_BUILDSCRIPTS_REF"
git -C "$src" checkout -q FETCH_HEAD
[ "$(git -C "$src" rev-parse HEAD)" = "$ANDROID_BUILDSCRIPTS_REF" ] || { echo "Build scripts commit mismatch" >&2; exit 1; }

cd "$src/buildscripts"
# mpv at the commit being built, and the libplacebo it needs;
# download-deps.sh checks out and verifies v_mpv and v_libplacebo, so each
# pin moves in one place.
[[ $ANDROID_LIBPLACEBO_COMMIT =~ ^[0-9a-f]{40}$ ]] || { echo "ANDROID_LIBPLACEBO_COMMIT must be a full commit" >&2; exit 1; }
for pin in v_mpv v_libplacebo; do
  grep -q "^$pin=" include/depinfo.sh || { echo "No $pin in depinfo.sh" >&2; exit 1; }
done
sed -i -e "s/^v_mpv=.*/v_mpv=$MPV_REF/" -e "s/^v_libplacebo=.*/v_libplacebo=$ANDROID_LIBPLACEBO_COMMIT/" include/depinfo.sh
# Run as the container's root without sudo, with the SDK from the
# environment, and keep the patches applied on a fresh clone.
sed -i -e 's/sudo //g' -e 's/sudo$//' ./*.sh include/*.sh scripts/*.sh
sed -i 's/download-sdk\.sh/download-sdk-debian.sh/' download.sh
sed -i '/git reset --hard/d' patch.sh
mkdir -p sdk
ln -sfn "$ANDROID_HOME" sdk/android-sdk-linux
chmod +x ./*.sh include/*.sh scripts/*.sh
# Lumtub's own patches go with the scripts' (patch.sh applies
# patches/<dep>/* to deps/<dep>).
for dir in "$here"/patches/*/; do
  dep=$(basename "$dir")
  mkdir -p "patches/$dep"
  cp "$dir"*.patch "patches/$dep/"
done
# Gradle reads init.d scripts for every build: Maven Central through
# Google's mirror first (see maven-mirror.gradle).
gradle_home=${GRADLE_USER_HOME:-$HOME/.gradle}
mkdir -p "$gradle_home/init.d"
cp "$here/maven-mirror.gradle" "$gradle_home/init.d/"
./bundle_default.sh

abis=(arm64-v8a armeabi-v7a x86_64 x86)
for abi in "${abis[@]}"; do
  jar=default-$abi.jar
  [ -s "$jar" ] || { echo "Missing $jar" >&2; exit 1; }
  check=$(mktemp -d)
  unzip -q "$jar" -d "$check"
  for lib in libmpv.so libmediakitandroidhelper.so; do
    [ -s "$check/lib/$abi/$lib" ] || { echo "$jar has no lib/$abi/$lib" >&2; exit 1; }
  done
  # Phones with 16 KB memory pages (64-bit only) load a library only if
  # its LOAD segments are aligned to 16 KB or more.
  if [[ $abi == arm64-v8a || $abi == x86_64 ]]; then
    for so in "$check/lib/$abi"/*.so; do
      while read -r align; do
        if (( align < 16384 )); then
          echo "$(basename "$so") in $jar: LOAD segment aligned to $align bytes, not 16 KB" >&2
          exit 1
        fi
      done < <(readelf -lW "$so" | awk '$1 == "LOAD" { print $NF }')
    done
  fi
  ls -l "$check/lib/$abi"
  rm -rf "$check"
  cp "$jar" "$out/libmpv-android-$abi-$tag.jar"
done
# The sources the libraries were built from, for the release notes.
for dep in mpv ffmpeg libplacebo libass; do
  echo "$dep $(git -C "deps/$dep" rev-parse HEAD)"
done > "$out/libmpv-android-$tag-versions.txt"
cat "$out/libmpv-android-$tag-versions.txt"
