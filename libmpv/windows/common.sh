# shellcheck shell=bash
# Shared by deps.sh and build.sh: target, folders, the llvm-mingw cross
# toolchain and its meson and CMake files, fetch() (from ../fetch.sh).
#
#   arch   x86_64 or aarch64
#   level  empty, or v3 for an x86-64-v3 build (AVX2, FMA, BMI2)
#   WORK   build folder; keep it at the same path between runs so the
#          cached prefix's pkg-config files stay valid
set -euo pipefail

here=$(dirname "$(realpath "${BASH_SOURCE[0]}")")
# shellcheck source=/dev/null
source "$here/../sources.env"
case $arch in
  x86_64 | aarch64) triple=$arch-w64-mingw32 ;;
  *) echo "unknown architecture $arch" >&2; exit 2 ;;
esac
march=
case $level in
  '') ;;
  v3) [[ $arch == x86_64 ]] || { echo "v3 is an x86_64 level" >&2; exit 2; }; march=-march=x86-64-v3 ;;
  *) echo "unknown level $level" >&2; exit 2 ;;
esac
[[ $(uname -sm) == "Linux x86_64" ]] || { echo "the Windows builds cross-compile on Linux x86_64" >&2; exit 2; }

jobs=$(nproc)
work=${WORK:-$(mktemp -d)}
mkdir -p "$work"
work=$(realpath "$work")
src=$work/src
prefix=$work/prefix
mkdir -p "$src" "$prefix"

# The toolchain, pinned by release and checksum, unpacked once into $work.
toolchain=$work/llvm-mingw-$LLVM_MINGW_RELEASE
if [[ ! -x $toolchain/bin/$triple-clang ]]; then
  name=llvm-mingw-$LLVM_MINGW_RELEASE-ucrt-ubuntu-22.04-x86_64
  curl -fsSL --retry 5 -o "$work/$name.tar.xz" \
    "https://github.com/mstorsjo/llvm-mingw/releases/download/$LLVM_MINGW_RELEASE/$name.tar.xz"
  echo "$LLVM_MINGW_SHA256  $work/$name.tar.xz" | sha256sum -c --quiet
  rm -rf "${toolchain:?}" "${work:?}/$name"
  tar -C "$work" -xf "$work/$name.tar.xz"
  mv "$work/$name" "$toolchain"
  rm "$work/$name.tar.xz"
fi
export PATH=$toolchain/bin:$PATH

# Only the prefix's pkg-config files: nothing from the build machine.
export PKG_CONFIG_LIBDIR=$prefix/lib/pkgconfig:$prefix/share/pkgconfig
unset PKG_CONFIG_PATH
# Sections per function and per variable, so the final link can drop what
# libmpv never reaches.
export CFLAGS="-O2 -ffunction-sections -fdata-sections $march -I$prefix/include"
export CXXFLAGS=$CFLAGS
export LDFLAGS="-L$prefix/lib"
mkdir -p "$work/bin"
cat > "$work/bin/pkg-config-static" <<'EOS'
#!/bin/sh
exec pkg-config --static "$@"
EOS
chmod +x "$work/bin/pkg-config-static"

case $arch in
  x86_64) cpu_family=x86_64 ;;
  aarch64) cpu_family=aarch64 ;;
esac
# Meson reads CFLAGS and the rest only for the build machine when it cross
# compiles, so the cross file carries them.
meson_list() { local out='' word; for word in $1; do out+="${out:+, }'$word'"; done; echo "$out"; }
cross=$work/cross-$arch.txt
cat > "$cross" <<EOF
[binaries]
c = '$triple-clang'
cpp = '$triple-clang++'
ar = 'llvm-ar'
nm = 'llvm-nm'
strip = 'llvm-strip'
windres = '$triple-windres'
pkg-config = '$work/bin/pkg-config-static'

[built-in options]
c_args = [$(meson_list "$CFLAGS")]
cpp_args = [$(meson_list "$CXXFLAGS")]
c_link_args = [$(meson_list "$LDFLAGS")]
cpp_link_args = [$(meson_list "$LDFLAGS")]

[properties]
needs_exe_wrapper = true

[host_machine]
system = 'windows'
cpu_family = '$cpu_family'
cpu = '$arch'
endian = 'little'
EOF

cmake_cross=(
  -DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR="$arch"
  -DCMAKE_C_COMPILER="$triple-clang" -DCMAKE_CXX_COMPILER="$triple-clang++"
  -DCMAKE_RC_COMPILER="$triple-windres" -DCMAKE_AR="$toolchain/bin/llvm-ar"
  -DCMAKE_RANLIB="$toolchain/bin/llvm-ranlib"
  -DCMAKE_FIND_ROOT_PATH="$prefix" -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER
  -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_INSTALL_LIBDIR=lib
)

# shellcheck source=../fetch.sh
source "$here/../fetch.sh"

meson_static() { # dir [options]
  local dir=$1; shift
  meson setup "$dir/build" "$dir" --cross-file="$cross" --prefix="$prefix" --libdir=lib \
    --buildtype=release --default-library=static --wrap-mode=nodownload "$@"
  ninja -C "$dir/build" -j"$jobs"
  ninja -C "$dir/build" install
}
