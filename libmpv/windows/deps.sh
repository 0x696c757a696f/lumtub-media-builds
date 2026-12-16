#!/usr/bin/env bash
# Builds everything Windows libmpv links in statically, into $WORK/prefix.
# Only pinned releases from sources.env, so CI caches the prefix and
# rebuilds it only when this file, common.sh, ../fetch.sh or sources.env
# changes; with a complete prefix this does nothing.
#
#   deps.sh <x86_64|aarch64> [v3]
#
# FFmpeg keeps what Lumtub plays: the decoders of the Linux build, every
# demuxer, parser, bitstream filter, protocol and filter, PNG and MJPEG
# encoders for screenshots, no muxers or devices, and the Windows hardware
# decoders Lumtub's menu offers (D3D12VA, D3D11VA, DXVA2, NVDEC, Vulkan,
# AMF and Quick Sync). TLS is Windows' own (Schannel)
# in FFmpeg and libcurl alike, so certificates come from the system store.
# Everything is LGPL or more permissive.
arch=$1
level=${2:-}
# shellcheck source=common.sh
source "$(dirname "$(realpath "$0")")/common.sh"
if [[ -f $prefix/.complete ]]; then
  echo "Dependencies already built in $prefix"
  exit 0
fi
rm -rf "$prefix" "$src"
mkdir -p "$prefix" "$src"

: > "$work/versions.txt"
fetch ffmpeg https://github.com/FFmpeg/FFmpeg.git "$FFMPEG_REF"
fetch dav1d https://github.com/videolan/dav1d.git "$DAV1D_REF"
fetch zlib https://github.com/madler/zlib.git "$ZLIB_REF"
fetch freetype https://github.com/freetype/freetype.git "$FREETYPE_REF"
fetch fribidi https://github.com/fribidi/fribidi.git "$FRIBIDI_REF"
fetch harfbuzz https://github.com/harfbuzz/harfbuzz.git "$HARFBUZZ_REF"
fetch libass https://github.com/libass/libass.git "$LIBASS_REF"
fetch lcms2 https://github.com/mm2/Little-CMS.git "$LCMS2_REF"
fetch libplacebo https://github.com/haasn/libplacebo.git "$LIBPLACEBO_REF"
fetch luajit https://github.com/LuaJIT/LuaJIT.git "$LUAJIT_REF"
fetch curl https://github.com/curl/curl.git "$CURL_REF"
fetch nv-codec-headers https://github.com/FFmpeg/nv-codec-headers.git "$NVCODEC_REF"
fetch vulkan-headers https://github.com/KhronosGroup/Vulkan-Headers.git "$VULKAN_HEADERS_REF"
fetch shaderc https://github.com/google/shaderc.git "$SHADERC_REF"
fetch glslang https://github.com/KhronosGroup/glslang.git "$GLSLANG_COMMIT"
fetch spirv-tools https://github.com/KhronosGroup/SPIRV-Tools.git "$SPIRV_TOOLS_COMMIT"
fetch spirv-headers https://github.com/KhronosGroup/SPIRV-Headers.git "$SPIRV_HEADERS_COMMIT"
fetch spirv-cross https://github.com/KhronosGroup/SPIRV-Cross.git "$SPIRV_CROSS_REF"
fetch libvpl https://github.com/intel/libvpl.git "$LIBVPL_REF"

# AMF: its public headers only (the repository holds large binaries).
amf=$src/amf
git init --quiet "$amf"
git -C "$amf" sparse-checkout set --no-cone /amf/public/include/ /LICENSE.txt
git -C "$amf" fetch --quiet --depth 1 --filter=blob:none https://github.com/GPUOpen-LibrariesAndSDKs/AMF.git "refs/tags/$AMF_REF"
git -C "$amf" -c advice.detachedHead=false checkout --quiet FETCH_HEAD
echo "amf $AMF_REF $(git -C "$amf" rev-parse HEAD)" >> "$work/versions.txt"

# ANGLE: its include/ folder only (the whole tree is large).
angle=$src/angle
git init --quiet "$angle"
git -C "$angle" sparse-checkout set --no-cone /include/ /LICENSE
git -C "$angle" fetch --quiet --depth 1 --filter=blob:none https://github.com/google/angle.git "$ANGLE_COMMIT"
git -C "$angle" -c advice.detachedHead=false checkout --quiet FETCH_HEAD
echo "angle $ANGLE_COMMIT $ANGLE_COMMIT" >> "$work/versions.txt"
mkdir -p "$prefix/include"
cp -r "$angle/include/EGL" "$angle/include/KHR" "$prefix/include/"

cmake -S "$src/zlib" -B "$src/zlib/build" -G Ninja "${cmake_cross[@]}" \
  -DZLIB_BUILD_SHARED=OFF -DZLIB_BUILD_STATIC=ON -DZLIB_BUILD_TESTING=OFF -DZLIB_INSTALL_COMPAT_DLL=OFF
ninja -C "$src/zlib/build" -j"$jobs" install
# zlib 1.3.2 names its static library zs; FFmpeg and the rest ask for z.
[[ -f $prefix/lib/libz.a ]] || cp "$prefix/lib/libzs.a" "$prefix/lib/libz.a"

meson_static "$src/freetype" -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled -Dpng=disabled \
  -Dzlib=disabled -Dtests=disabled -Derror_strings=false
meson_static "$src/fribidi" -Ddocs=false -Dbin=false -Dtests=false
meson_static "$src/harfbuzz" -Dfreetype=disabled -Dglib=disabled -Dgobject=disabled -Dcairo=disabled \
  -Dchafa=disabled -Dpng=disabled -Dzlib=disabled -Dicu=disabled -Dgraphite=disabled -Draster=disabled \
  -Dvector=disabled -Dgpu=disabled -Dsubset=disabled -Dtests=disabled -Dintrospection=disabled \
  -Ddocs=disabled -Dutilities=disabled -Dbenchmark=disabled -Dicu_builtin=false -Dexperimental_api=false
# Fonts through DirectWrite, Windows' own font list.
meson_static "$src/libass" -Dfontconfig=disabled -Ddirectwrite=enabled -Dcoretext=disabled \
  -Dlibunibreak=disabled -Dtest=disabled -Dcompare=disabled -Dprofile=disabled -Dfuzz=disabled -Dcheckasm=disabled
meson_static "$src/dav1d" -Denable_tools=false -Denable_tests=false
meson_static "$src/lcms2" -Dutils=false -Djpeg=disabled -Dtiff=disabled -Dtests=disabled
# shaderc (GLSL to SPIR-V) as one static library, glslang and SPIRV-Tools
# inside; its pkg-config names that one with the C++ runtime, as mpv and
# libplacebo look for "shaderc".
cmake -S "$src/shaderc" -B "$src/shaderc/build" -G Ninja "${cmake_cross[@]}" \
  -DSHADERC_GLSLANG_DIR="$src/glslang" -DSHADERC_SPIRV_TOOLS_DIR="$src/spirv-tools" \
  -DSHADERC_SPIRV_HEADERS_DIR="$src/spirv-headers" -DSHADERC_SKIP_TESTS=ON -DSHADERC_SKIP_EXAMPLES=ON \
  -DSHADERC_SKIP_COPYRIGHT_CHECK=ON -DENABLE_GLSLANG_BINARIES=OFF -DENABLE_OPT=ON -DSPIRV_SKIP_EXECUTABLES=ON \
  -DSPIRV_SKIP_TESTS=ON -DSPIRV_WERROR=OFF -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF
ninja -C "$src/shaderc/build" -j"$jobs" shaderc_combined
mkdir -p "$prefix/include/shaderc"
cp "$src/shaderc/build/libshaderc/libshaderc_combined.a" "$prefix/lib/"
cp "$src"/shaderc/libshaderc/include/shaderc/*.h "$prefix/include/shaderc/"
cat > "$prefix/lib/pkgconfig/shaderc.pc" <<EOF
prefix=$prefix
includedir=\${prefix}/include
libdir=\${prefix}/lib

Name: shaderc
Description: GLSL to SPIR-V compiler (shaderc_combined)
Version: ${SHADERC_REF#v}
Libs: -L\${libdir} -lshaderc_combined -lc++
Cflags: -I\${includedir}
EOF

# SPIRV-Cross (SPIR-V to HLSL) through its C API, static; named as the
# shared one mpv and libplacebo look for.
cmake -S "$src/spirv-cross" -B "$src/spirv-cross/build" -G Ninja "${cmake_cross[@]}" \
  -DSPIRV_CROSS_SHARED=OFF -DSPIRV_CROSS_STATIC=ON -DSPIRV_CROSS_CLI=OFF -DSPIRV_CROSS_ENABLE_TESTS=OFF \
  -DSPIRV_CROSS_ENABLE_C_API=ON -DSPIRV_CROSS_ENABLE_GLSL=ON -DSPIRV_CROSS_ENABLE_HLSL=ON \
  -DSPIRV_CROSS_ENABLE_MSL=OFF -DSPIRV_CROSS_ENABLE_CPP=OFF -DSPIRV_CROSS_ENABLE_REFLECT=OFF \
  -DSPIRV_CROSS_ENABLE_UTIL=OFF -DSPIRV_CROSS_SKIP_INSTALL=OFF
ninja -C "$src/spirv-cross/build" -j"$jobs" install
cross_major=$(sed -n 's/^set(spirv-cross-abi-major \([0-9]*\)).*/\1/p' "$src/spirv-cross/CMakeLists.txt")
cross_minor=$(sed -n 's/^set(spirv-cross-abi-minor \([0-9]*\)).*/\1/p' "$src/spirv-cross/CMakeLists.txt")
cat > "$prefix/lib/pkgconfig/spirv-cross-c-shared.pc" <<EOF
prefix=$prefix
includedir=\${prefix}/include/spirv_cross
libdir=\${prefix}/lib

Name: spirv-cross-c-shared
Description: SPIR-V cross compiler C API (static)
Version: $cross_major.$cross_minor.0
Libs: -L\${libdir} -lspirv-cross-c -lspirv-cross-hlsl -lspirv-cross-glsl -lspirv-cross-core -lc++
Cflags: -I\${includedir}
EOF

meson_static "$src/libplacebo" -Dvulkan=disabled -Dshaderc=enabled -Dglslang=disabled -Dopengl=enabled \
  -Dd3d11=enabled -Dlcms=enabled -Ddovi=disabled -Dlibdovi=disabled -Ddemos=false -Dtests=false -Dbench=false \
  -Dfuzz=false -Dxxhash=disabled -Dunwind=disabled

# libcurl: mpv streams http(s) through it. Schannel, so no TLS library of
# our own and the system's certificate store.
cmake -S "$src/curl" -B "$src/curl/build" -G Ninja "${cmake_cross[@]}" \
  -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON -DBUILD_CURL_EXE=OFF -DBUILD_TESTING=OFF -DBUILD_LIBCURL_DOCS=OFF \
  -DBUILD_MISC_DOCS=OFF -DENABLE_CURL_MANUAL=OFF -DCURL_USE_SCHANNEL=ON -DCURL_USE_OPENSSL=OFF -DCURL_USE_MBEDTLS=OFF \
  -DCURL_USE_LIBPSL=OFF -DCURL_USE_LIBSSH2=OFF -DCURL_ZSTD=OFF -DCURL_BROTLI=OFF -DUSE_NGHTTP2=OFF -DUSE_LIBIDN2=OFF \
  -DUSE_WIN32_IDN=OFF -DCURL_DISABLE_LDAP=ON -DCURL_USE_GSSAPI=OFF -DENABLE_UNIX_SOCKETS=OFF -DHTTP_ONLY=ON \
  -DCURL_ZLIB=ON
ninja -C "$src/curl/build" -j"$jobs" install

# LuaJIT (mpv's ytdl_hook is Lua): its Makefile builds the host tools with
# the build machine's compiler and the library with the cross compiler.
# Installed by hand: `make install` expects a Unix target. One goal only:
# `amalg` next to `libluajit.a` runs two makes that write the same generated
# headers at once. LJCORE_O is what `amalg` sets.
make -C "$src/luajit/src" -j"$jobs" LJCORE_O=ljamalg.o HOST_CC=gcc CROSS="$triple-" TARGET_SYS=Windows \
  BUILDMODE=static CC=clang STATIC_CC="$triple-clang" DYNAMIC_CC="$triple-clang" TARGET_LD="$triple-clang" \
  TARGET_AR="llvm-ar rcus" TARGET_STRIP=llvm-strip XCFLAGS= CFLAGS="$CFLAGS" libluajit.a
mkdir -p "$prefix/include/luajit-2.1"
cp "$src/luajit/src/libluajit.a" "$prefix/lib/libluajit-5.1.a"
cp "$src"/luajit/src/{lua.h,lualib.h,lauxlib.h,luaconf.h,lua.hpp,luajit.h} "$prefix/include/luajit-2.1/"
cat > "$prefix/lib/pkgconfig/luajit.pc" <<EOF
prefix=$prefix
includedir=\${prefix}/include/luajit-2.1
libdir=\${prefix}/lib

Name: LuaJIT
Description: Just-in-time compiler for Lua
Version: 2.1.0
Libs: -L\${libdir} -lluajit-5.1
Cflags: -I\${includedir}
EOF

make -C "$src/nv-codec-headers" PREFIX="$prefix" install > /dev/null
cmake -S "$src/vulkan-headers" -B "$src/vulkan-headers/build" -G Ninja "${cmake_cross[@]}" -DVULKAN_HEADERS_ENABLE_MODULE=OFF
ninja -C "$src/vulkan-headers/build" install > /dev/null
mkdir -p "$prefix/include/AMF"
cp -r "$amf/amf/public/include/." "$prefix/include/AMF/"
# libvpl defines wcscpy_s as a macro for old compilers (_MSC_VER < 1400,
# true for clang); windows.h read first keeps mingw's own inline use of it
# from going through that macro.
CXXFLAGS="$CXXFLAGS -include windows.h" \
  cmake -S "$src/libvpl" -B "$src/libvpl/build" -G Ninja "${cmake_cross[@]}" -DBUILD_SHARED_LIBS=OFF \
  -DBUILD_TESTS=OFF -DBUILD_EXAMPLES=OFF -DBUILD_EXPERIMENTAL=OFF -DINSTALL_EXAMPLES=OFF
ninja -C "$src/libvpl/build" -j"$jobs" install > /dev/null
# The dispatcher is C++: a static link needs the C++ runtime too.
sed -i 's/^Libs: .*-lvpl/& -lc++/' "$prefix/lib/pkgconfig/vpl.pc"

# shellcheck source=../ffmpeg.sh
source "$here/../ffmpeg.sh"
mapfile -t common < <(ffmpeg_common_options "$src/ffmpeg/configure" | tr ' ' '\n')
hwaccels=()
for api in d3d12va d3d11va d3d11va2 dxva2 nvdec vulkan; do
  for codec in h264 hevc vp9 av1 mpeg2 vc1 vp8; do
    hwaccels+=("${codec}_$api")
  done
done
mapfile -t enable_hw < <(ffmpeg_enable hwaccel "$src/ffmpeg/configure" "${hwaccels[@]}" 2> /dev/null)
# AMF and Quick Sync decode through wrapper decoders, not hwaccels.
wrappers=()
for codec in h264 hevc vp9 av1 mpeg2 vc1 vp8; do
  wrappers+=("${codec}_amf" "${codec}_qsv")
done
mapfile -t enable_wrap < <(ffmpeg_enable decoder "$src/ffmpeg/configure" "${wrappers[@]}" 2> /dev/null)

mkdir -p "$src/ffmpeg/build"
(cd "$src/ffmpeg/build" && ../configure --prefix="$prefix" --pkg-config="$work/bin/pkg-config-static" \
  --enable-cross-compile --target-os=mingw32 --arch="$arch" --cross-prefix="$triple-" \
  --cc="$triple-clang" --cxx="$triple-clang++" --ar=llvm-ar --nm=llvm-nm --ranlib=llvm-ranlib \
  --strip=llvm-strip --windres="$triple-windres" \
  "${common[@]}" --enable-w32threads --enable-schannel --enable-zlib \
  --enable-d3d12va --enable-d3d11va --enable-dxva2 --enable-ffnvcodec --enable-nvdec --enable-vulkan \
  --enable-amf --enable-libvpl "${enable_hw[@]}" "${enable_wrap[@]}" \
  --extra-cflags="$CFLAGS" --extra-ldflags="$LDFLAGS")
make -C "$src/ffmpeg/build" -j"$jobs"
make -C "$src/ffmpeg/build" install

# Their licenses and versions go into the prefix, which is what gets cached.
mkdir -p "$prefix/licenses"
lic() { local name=$1; shift; for f in "$@"; do [[ -f $f ]] && { cp "$f" "$prefix/licenses/$name-$(basename "$f")"; return; }; done; echo "no license file for $name" >&2; exit 1; }
lic ffmpeg "$src/ffmpeg/COPYING.LGPLv3"
lic amf "$amf/LICENSE.txt"
lic libvpl "$src/libvpl/LICENSE"
lic nv-codec-headers "$src/nv-codec-headers/include/ffnvcodec/dynlink_loader.h"
lic vulkan-headers "$src/vulkan-headers/LICENSE.md"
lic angle "$angle/LICENSE"
lic dav1d "$src/dav1d/COPYING"
lic zlib "$src/zlib/LICENSE"
lic freetype "$src/freetype/LICENSE.TXT"
lic fribidi "$src/fribidi/COPYING"
lic harfbuzz "$src/harfbuzz/COPYING"
lic libass "$src/libass/COPYING"
lic lcms2 "$src/lcms2/LICENSE"
lic libplacebo "$src/libplacebo/LICENSE"
lic shaderc "$src/shaderc/LICENSE"
lic glslang "$src/glslang/LICENSE.txt"
lic spirv-tools "$src/spirv-tools/LICENSE"
lic spirv-headers "$src/spirv-headers/LICENSE"
lic spirv-cross "$src/spirv-cross/LICENSE"
lic luajit "$src/luajit/COPYRIGHT"
lic curl "$src/curl/COPYING"
echo "ffmpeg_describe=$(git -C "$src/ffmpeg" describe --tags --always)" > "$prefix/deps.txt"
cp "$work/versions.txt" "$prefix/versions.txt"
touch "$prefix/.complete"
