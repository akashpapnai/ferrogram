#ifndef RUNNER_DESKTOP_VIDEO_PLAYER_H_
#define RUNNER_DESKTOP_VIDEO_PLAYER_H_

#include <flutter_linux/flutter_linux.h>

// Registers the `com.ferrogram.ferrogram/desktop_video` method channel backed
// by GStreamer (`playbin` + `appsink`) rendering into a Flutter pixel-buffer
// texture on Linux.
void desktop_video_player_register(FlView* view);

#endif  // RUNNER_DESKTOP_VIDEO_PLAYER_H_
