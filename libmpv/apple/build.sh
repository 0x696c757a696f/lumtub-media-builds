#!/usr/bin/env bash
# Builds libmpv for macOS (arm64 and x86_64) from the mpv commit libmpv.yml
# picked, together with the libplacebo that commit needs, so Lumtub's macOS
# app gets the gpu-next renderer of the render API (mpv master, 2026-11-22).
#
#   build.sh <output folder>
#
# MPVKit's build scripts (the release MPVKIT_REF pins, the one Lumtub links
# its other libraries from) do the work, with these changes:
# - mpv is the commit in MPV_REF, with MPVKit's patch that keeps the old
#   Swift front end (static library) and none of its Vulkan or tvOS patches;
# - libplacebo is built from LIBPLACEBO_REF instead of taken prebuilt, with
#   OpenGL and without Vulkan: Lumtub draws through the OpenGL render API,
#   and mpv master needs libplacebo 7.387 or newer;
# - FFmpeg (with dav1d) is our own slim build (ffmpeg.sh: the decoders of
#   the Linux and Windows builds, VideoToolbox, Secure Transport), which
#   Lumtub links in place of MPVKit's;
# - every other library comes from that MPVKit release's prebuilt archives,
#   so they match the ones Lumtub links;
# - only macOS is built, mpv as a library only (no mpv player), LGPL;
# - Lumtub's avfoundation video output (patch/) is added, for HDR.
#
# Leaves <output folder>/lib/libmpv.a, lib/libplacebo.a and FFmpeg's and
# dav1d's static libraries (universal), include/mpv/*.h, licenses/ and
# versions.txt.
set -euo pipefail

mkdir -p "$1"
out=$(cd "$1" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../sources.env
source "$here/../sources.env"
[[ $MPV_REF =~ ^[0-9a-f]{40}$ ]] || { echo "MPV_REF must be a full commit: $MPV_REF" >&2; exit 1; }
[[ $MPVKIT_COMMIT =~ ^[0-9a-f]{40}$ ]] || { echo "MPVKIT_COMMIT must be a full commit" >&2; exit 1; }
[[ $LIBPLACEBO_REF =~ ^v[0-9.]+$ ]] || { echo "Unexpected LIBPLACEBO_REF: $LIBPLACEBO_REF" >&2; exit 1; }
MESON_VERSION=1.9.1
MESON_SHA256=f824ab770c041a202f532f69e114c971918ed2daff7ea56583d80642564598d0

# Homebrew's meson pulls in a Python whose links clash with the runner's own
# (brew link fails on bin/idle3.15), so meson comes from PyPI in a venv.
if ! command -v meson > /dev/null; then
  venv=$(mktemp -d)
  python3 -m venv "$venv"
  echo "meson==$MESON_VERSION --hash=sha256:$MESON_SHA256" > "$venv/requirements.txt"
  "$venv/bin/pip" install --quiet --only-binary :all: --require-hashes -r "$venv/requirements.txt"
  export PATH="$venv/bin:$PATH"
fi
for tool in ninja pkg-config wget nasm; do
  command -v "$tool" > /dev/null || brew install "$tool"
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
kit=$work/MPVKit
git init -q "$kit"
git -C "$kit" remote add origin https://github.com/mpvkit/MPVKit.git
git -C "$kit" fetch -q --depth 1 origin "$MPVKIT_COMMIT"
git -C "$kit" checkout -q FETCH_HEAD
[ "$(git -C "$kit" rev-parse HEAD)" = "$MPVKIT_COMMIT" ] || { echo "MPVKit commit mismatch" >&2; exit 1; }

placebo_version=${LIBPLACEBO_REF#v}
mpv_version=${MPV_REF:0:9}

# Our FFmpeg first, for MPVKit's mpv build to compile against.
"$here/ffmpeg.sh" "$work/ffmpeg"
export LUMTUB_FFMPEG_DIR=$work/ffmpeg

python3 - "$MPVKIT_RELEASE" "$mpv_version" "$placebo_version" "$kit" <<'PY'
import re
import sys

release, mpv_version, placebo_version, kit = sys.argv[1:]


def edit(path, swaps):
    with open(path) as f:
        s = f.read()
    for old, new in swaps:
        if s.count(old) != 1:
            sys.exit(f'MPVKit build script changed: {old!r} not found once in {path}')
        s = s.replace(old, new)
    return s


path = f'{kit}/Sources/BuildScripts/XCFrameworkBuild/main.swift'
with open(path) as f:
    s = f.read()

# The folder names the builds use: mpv and libplacebo are checked out there
# by build.sh, so MPVKit's own clone (by tag) is skipped.
s, n = re.subn(r'(case \.libmpv:\s*return )"v[0-9.]+"', rf'\g<1>"{mpv_version}"', s, count=1)
if n != 1:
    sys.exit('MPVKit build script changed: no libmpv version')
s, n = re.subn(r'(case \.libplacebo:\s*return )"[0-9.]+"', rf'\g<1>"{placebo_version}"', s, count=1)
if n != 1:
    sys.exit('MPVKit build script changed: no libplacebo version')

with open(path, 'w') as f:
    f.write(s)

s = edit(path, [
    # FFmpeg: ours, already built by ffmpeg.sh (see BuildFFmpegLumtub).
    ('try BuildFFMPEG().buildALL()', 'try BuildFFmpegLumtub().buildALL()'),
    # libplacebo from source (see BuildPlaceboSource below).
    ('try BuildPlacebo().buildALL()', 'try BuildPlaceboSource().buildALL()'),
    # mpv without Vulkan: the moltenvk option comes from a patch left out,
    # and the Vulkan interop of VideoToolbox needs Vulkan.
    ('            "-Dvulkan=enabled",\n            "-Dmoltenvk=enabled",  // from patch option\n',
     '            "-Dvulkan=disabled",\n'),
    ('            array.append("-Dvideotoolbox-pl=enabled")\n            array.append("-Dlua=luajit")',
     '            array.append("-Dvideotoolbox-pl=disabled")\n            array.append("-Dlua=luajit")'),
    # The library only, never the mpv player.
    ('if !(platform == .macos && arch.executable) {', 'if true {'),
])
s += '''

// Puts the FFmpeg ffmpeg.sh built (LUMTUB_FFMPEG_DIR/<arch>) where MPVKit's
// later builds look for FFmpeg, in place of building it.
private class BuildFFmpegLumtub: BaseBuild {
    init() {
        super.init(library: .FFmpeg)
    }

    override func buildALL() throws {
        guard let from = ProcessInfo.processInfo.environment["LUMTUB_FFMPEG_DIR"] else {
            throw NSError(domain: "lumtub", code: 1, userInfo: [NSLocalizedDescriptionKey: "LUMTUB_FFMPEG_DIR is not set"])
        }
        for platform in BaseBuild.platforms {
            for arch in architectures(platform) {
                let dest = thinDir(platform: platform, arch: arch)
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: URL(fileURLWithPath: from).appendingPathComponent(arch.rawValue), to: dest)
            }
        }
    }
}

private class BuildPlaceboSource: BaseBuild {
    init() {
        super.init(library: .libplacebo)
    }

    override func arguments(platform: PlatformType, arch: ArchType) -> [String] {
        [
            "-Dopengl=enabled",
            "-Dvulkan=disabled",
            "-Dd3d11=disabled",
            "-Dglslang=disabled",
            "-Dshaderc=disabled",
            "-Dlcms=enabled",
            "-Dlibdovi=enabled",
            "-Dxxhash=disabled",
            "-Dunwind=disabled",
            "-Ddemos=false",
            "-Dtests=false",
            "-Dbench=false",
            "-Dfuzz=false",
        ]
    }
}
'''
with open(path, 'w') as f:
    f.write(s)

path = f'{kit}/Sources/BuildScripts/XCFrameworkBuild/base.swift'
s = edit(path, [
    # No Package.swift: it downloads checksums the FFmpeg archive has none of.
    ('    func generatePackageManagerFile() throws {\n',
     '    func generatePackageManagerFile() throws {\n        return\n'),
])
with open(path, 'w') as f:
    f.write(s)
PY

# MPVKit's scripts run in dist/ and use <library>-<version>/ there when it
# exists, without cloning or patching it.
mkdir -p "$kit/dist"
mpv_src=$kit/dist/libmpv-$mpv_version
git init -q "$mpv_src"
git -C "$mpv_src" remote add origin https://github.com/mpv-player/mpv.git
git -C "$mpv_src" fetch -q --depth 1 origin "$MPV_REF"
git -C "$mpv_src" checkout -q FETCH_HEAD
git -C "$mpv_src" apply "$kit/Sources/BuildScripts/patch/libmpv/0002-revert-build-static.patch"
# Lumtub's avfoundation video output (a copy of Lumtub's
# vendor/media_kit_libs_ios_video/ios/patch/0004; keep the two the same):
# the picture goes to an AVSampleBufferDisplayLayer, which macOS shows as
# HDR (EDR) on a screen that can.
for patch in "$here"/patch/*.patch; do
  git -C "$mpv_src" apply "$patch"
done

placebo_src=$kit/dist/libplacebo-$placebo_version
git -c advice.detachedHead=false clone -q --depth 1 --recurse-submodules --shallow-submodules \
  --branch "$LIBPLACEBO_REF" https://github.com/haasn/libplacebo.git "$placebo_src"

cd "$kit"
swift run --build-path ./.build --package-path Sources/BuildScripts build platform=macos "version=$MPVKIT_RELEASE"

mkdir -p "$out/lib" "$out/include"
for lib in libmpv libplacebo; do
  thin=()
  for arch in arm64 x86_64; do
    a=dist/$lib/macos/thin/$arch/lib/$lib.a
    [ -f "$a" ] || { echo "$a was not built" >&2; ls -R "dist/$lib" | head -50 >&2; exit 1; }
    thin+=("$a")
  done
  lipo -create "${thin[@]}" -output "$out/lib/$lib.a"
  lipo -info "$out/lib/$lib.a"
done
cp -R dist/libmpv/macos/thin/arm64/include/mpv "$out/include/mpv"
for lib in libavcodec libavdevice libavfilter libavformat libavutil libswresample libswscale libdav1d; do
  lipo -create "$work/ffmpeg/arm64/lib/$lib.a" "$work/ffmpeg/x86_64/lib/$lib.a" -output "$out/lib/$lib.a"
done
mkdir -p "$out/licenses"
cp "$work"/ffmpeg/licenses/* "$out/licenses/"

# The render API must have the gpu-next renderer, the point of this build.
# grep reads all of nm's output: with -q it would stop early, and pipefail
# would take nm's broken pipe for a missing symbol.
if ! nm "$out/lib/libmpv.a" 2> /dev/null | grep '_render_backend_gpu_next' > /dev/null; then
  echo "libmpv.a has no gpu-next render backend" >&2
  exit 1
fi
if ! nm "$out/lib/libmpv.a" 2> /dev/null | grep '_video_out_avfoundation' > /dev/null; then
  echo "libmpv.a has no avfoundation video output" >&2
  exit 1
fi
grep -q MPV_RENDER_PARAM_RENDERER "$out/include/mpv/render.h" || { echo "render.h has no MPV_RENDER_PARAM_RENDERER" >&2; exit 1; }

# FFmpeg is ours: no MPVKit FFmpeg symbol, and its TLS is Secure Transport.
# (nm names each member of the archive, tls_securetransport.o among them.)
if ! nm "$out/lib/libavformat.a" 2> /dev/null | grep 'tls_securetransport' > /dev/null; then
  echo "libavformat.a has no Secure Transport TLS" >&2
  exit 1
fi

{
  echo "mpv $MPV_REF"
  echo "libplacebo $LIBPLACEBO_REF"
  cat "$work/ffmpeg/versions.txt"
  echo "MPVKit $MPVKIT_RELEASE ($MPVKIT_COMMIT)"
} > "$out/versions.txt"
cat "$out/versions.txt"
