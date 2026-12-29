#ifndef RUNNER_DESKTOP_VIDEO_PLAYER_H_
#define RUNNER_DESKTOP_VIDEO_PLAYER_H_

#include <flutter/flutter_view_controller.h>

// Registers the native Windows Media Foundation video player on the
// `com.ferrogram.ferrogram/desktop_video` MethodChannel using a
// Flutter PixelBufferTexture.
void RegisterDesktopVideoPlayer(flutter::FlutterEngine* engine);
void ShutdownDesktopVideoPlayer();

#endif  // RUNNER_DESKTOP_VIDEO_PLAYER_H_
