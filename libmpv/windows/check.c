// Plays files with the libmpv-2.dll next to it and fails if one does not
// play to its end with both a video and an audio track, or if an https
// address cannot be read. Run by libmpv.yml on Windows (x64 and Arm) after
// the build, so the DLL is known to load and play on the real system.
//
//   check.exe <https address> <file>...
//
// The https address should be any small file that is not media: reading it
// must end with MPV_ERROR_UNKNOWN_FORMAT, which shows that libcurl and
// Schannel fetched it, where a TLS failure ends with MPV_ERROR_LOADING_FAILED.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <mpv/client.h>

static int seen_lua;

static void note_log(const mpv_event_log_message *message) {
  if (strstr(message->text, "ytdl_hook")) seen_lua = 1;
  if (message->log_level <= MPV_LOG_LEVEL_WARN) {
    printf("  [%s] %s", message->prefix, message->text);
  }
}

// Plays one file to its end; returns 1 if it played with video and audio.
static int play(mpv_handle *mpv, const char *file) {
  const char *command[] = {"loadfile", file, NULL};
  if (mpv_command(mpv, command) < 0) return 0;
  char *video = NULL;
  char *audio = NULL;
  int played = 0;
  for (;;) {
    mpv_event *event = mpv_wait_event(mpv, 60);
    if (event->event_id == MPV_EVENT_NONE) {
      printf("%s: no end within 60 s\n", file);
      break;
    }
    if (event->event_id == MPV_EVENT_LOG_MESSAGE) {
      note_log(event->data);
    } else if (event->event_id == MPV_EVENT_PLAYBACK_RESTART) {
      mpv_free(video);
      mpv_free(audio);
      video = mpv_get_property_string(mpv, "video-codec");
      audio = mpv_get_property_string(mpv, "audio-codec-name");
    } else if (event->event_id == MPV_EVENT_END_FILE) {
      const mpv_event_end_file *end = event->data;
      played = end->reason == MPV_END_FILE_REASON_EOF && video && audio;
      printf("%s: %s (video %s, audio %s)\n", file, played ? "played" : "FAILED",
             video ? video : "none", audio ? audio : "none");
      break;
    }
  }
  mpv_free(video);
  mpv_free(audio);
  return played;
}

// Opens [address]; returns 1 if it was read and found not to be media.
static int fetch(mpv_handle *mpv, const char *address) {
  const char *command[] = {"loadfile", address, NULL};
  if (mpv_command(mpv, command) < 0) return 0;
  int read = 0;
  for (;;) {
    mpv_event *event = mpv_wait_event(mpv, 60);
    if (event->event_id == MPV_EVENT_NONE) break;
    if (event->event_id == MPV_EVENT_LOG_MESSAGE) note_log(event->data);
    if (event->event_id == MPV_EVENT_END_FILE) {
      const mpv_event_end_file *end = event->data;
      read = end->reason == MPV_END_FILE_REASON_ERROR && end->error == MPV_ERROR_UNKNOWN_FORMAT;
      printf("%s: %s (%s)\n", address, read ? "read over https" : "FAILED",
             mpv_error_string(end->error));
      break;
    }
  }
  return read;
}

int main(int argc, char **argv) {
  if (argc < 3) {
    fprintf(stderr, "usage: check <https address> <file>...\n");
    return 2;
  }
  mpv_handle *mpv = mpv_create();
  if (!mpv) return 1;
  // No window or sound device on a CI machine; the decoders, filters and
  // demuxers still run. hflip and loudnorm go through libavfilter.
  mpv_set_option_string(mpv, "vo", "null");
  mpv_set_option_string(mpv, "ao", "null");
  mpv_set_option_string(mpv, "vf", "hflip");
  mpv_set_option_string(mpv, "af", "lavfi=[loudnorm]");
  mpv_set_option_string(mpv, "ytdl", "yes");
  mpv_request_log_messages(mpv, "v");
  if (mpv_initialize(mpv) < 0) return 1;

  int ok = fetch(mpv, argv[1]);
  for (int i = 2; i < argc; i++) ok &= play(mpv, argv[i]);

  char *version = mpv_get_property_string(mpv, "mpv-version");
  char *ffmpeg = mpv_get_property_string(mpv, "ffmpeg-version");
  printf("%s, FFmpeg %s, Lua scripts %s\n", version ? version : "?", ffmpeg ? ffmpeg : "?",
         seen_lua ? "loaded" : "NOT loaded");
  ok &= seen_lua;
  mpv_free(version);
  mpv_free(ffmpeg);
  mpv_terminate_destroy(mpv);
  printf(ok ? "All checks passed.\n" : "Checks FAILED.\n");
  return ok ? 0 : 1;
}
