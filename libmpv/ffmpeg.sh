# shellcheck shell=bash
# What every libmpv build here keeps of FFmpeg, in one place: the decoders
# Lumtub can meet (YouTube's H.264, VP9, AV1, AAC and Opus, plus what local
# files and subtitles commonly hold). Sourced by the Linux, Windows and
# Apple builds, which add their own hardware decoders and TLS.

ffmpeg_decoders=(
  h264 hevc vp8 vp9 av1 libdav1d mpeg4 mpeg2video mpeg1video vc1 theora mjpeg png webp gif bmp
  aac aac_latm aac_fixed opus libopus mp3 mp3float mp2 vorbis flac alac ac3 eac3 dca truehd
  pcm_s16le pcm_s16be pcm_s24le pcm_s32le pcm_f32le pcm_u8 pcm_alaw pcm_mulaw
  avif
  webvtt subrip srt ass ssa movtext text dvbsub dvdsub pgssub
)

# ffmpeg_enable <decoder|hwaccel> <FFmpeg's configure> <name>...: prints one
# --enable-<kind>=<name> line for each name this FFmpeg has, and notes the
# ones it lacks.
ffmpeg_enable() {
  local kind=$1 configure=$2 name
  shift 2
  local known
  known=$("$configure" "--list-${kind}s" | tr -s ' \t' '\n' | grep .)
  for name in "$@"; do
    if grep -qx -- "$name" <<< "$known"; then
      echo "--enable-$kind=$name"
    else
      echo "FFmpeg has no $kind $name; skipped" >&2
    fi
  done
}

# The configure options every build shares: static libraries only, no
# programs, encoders (but PNG and MJPEG, for screenshots), muxers or
# devices, and the decoders above. Every demuxer, parser, bitstream filter,
# protocol and filter stays.
ffmpeg_common_options() { # configure
  echo --enable-static --disable-shared --disable-programs --disable-doc --disable-debug
  echo --disable-autodetect --disable-encoders --disable-muxers --disable-devices --disable-decoders
  echo --disable-hwaccels --enable-encoder=png --enable-encoder=mjpeg --enable-libdav1d --enable-version3
  ffmpeg_enable decoder "$1" "${ffmpeg_decoders[@]}"
}
