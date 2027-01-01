#include "desktop_video_player.h"

#include <gdk-pixbuf/gdk-pixbuf.h>
#include <gst/app/gstappsink.h>
#include <gst/gst.h>
#include <gst/video/video.h>

#include <algorithm>
#include <cstring>

namespace {

constexpr char kChannelName[] = "com.ferrogram.ferrogram/desktop_video";

// Hard safety cap so malformed video headers cannot trigger gigantic RGBA
// allocations (4K RGBA = ~33 MB, cap comfortably above 4K DCI).
constexpr gint64 kMaxVideoWidth = 4096;
constexpr gint64 kMaxVideoHeight = 4096;

// Triple-buffered RGBA pixel store so Flutter's render thread can safely read
// the previously returned frame pointer while GStreamer writes into a separate
// buffer — preventing use-after-free and torn frames on Linux.
constexpr int kNumBuffers = 3;

struct PixelBufferSlot {
  uint8_t* data = nullptr;
  gsize capacity = 0;
  uint32_t width = 0;
  uint32_t height = 0;
};

struct _FerroVideoTexture {
  FlPixelBufferTexture parent_instance;
  GMutex lock;
  PixelBufferSlot slots[kNumBuffers];
  int read_idx;
  int write_idx;
};

G_DECLARE_FINAL_TYPE(FerroVideoTexture,
                     ferro_video_texture,
                     FERRO,
                     VIDEO_TEXTURE,
                     FlPixelBufferTexture)

G_DEFINE_TYPE(FerroVideoTexture,
              ferro_video_texture,
              fl_pixel_buffer_texture_get_type())

static gboolean ferro_video_texture_copy_pixels(
    FlPixelBufferTexture* texture,
    const uint8_t** out_buffer,
    uint32_t* width,
    uint32_t* height,
    GError** error) {
  FerroVideoTexture* self = FERRO_VIDEO_TEXTURE(texture);
  g_mutex_lock(&self->lock);
  const PixelBufferSlot& slot = self->slots[self->read_idx];
  if (slot.data == nullptr || slot.width == 0 || slot.height == 0) {
    g_mutex_unlock(&self->lock);
    return FALSE;
  }
  *out_buffer = slot.data;
  *width = slot.width;
  *height = slot.height;
  g_mutex_unlock(&self->lock);
  return TRUE;
}

static void ferro_video_texture_finalize(GObject* object) {
  FerroVideoTexture* self = FERRO_VIDEO_TEXTURE(object);
  for (int i = 0; i < kNumBuffers; ++i) {
    g_clear_pointer(&self->slots[i].data, g_free);
    self->slots[i].capacity = 0;
    self->slots[i].width = 0;
    self->slots[i].height = 0;
  }
  g_mutex_clear(&self->lock);
  G_OBJECT_CLASS(ferro_video_texture_parent_class)->finalize(object);
}

static void ferro_video_texture_class_init(FerroVideoTextureClass* klass) {
  FL_PIXEL_BUFFER_TEXTURE_CLASS(klass)->copy_pixels =
      ferro_video_texture_copy_pixels;
  G_OBJECT_CLASS(klass)->finalize = ferro_video_texture_finalize;
}

static void ferro_video_texture_init(FerroVideoTexture* self) {
  g_mutex_init(&self->lock);
  self->read_idx = 0;
  self->write_idx = 1;
  // Seed a 1x1 transparent black pixel so copy_pixels always returns a valid
  // pointer even before the first decoded video frame arrives.
  for (int i = 0; i < kNumBuffers; ++i) {
    self->slots[i].data = static_cast<uint8_t*>(g_malloc0(4));
    self->slots[i].capacity = 4;
    self->slots[i].width = 1;
    self->slots[i].height = 1;
  }
}

struct VideoPlayerState {
  gint ref_count = 1;
  FlTextureRegistrar* registrar = nullptr;
  FerroVideoTexture* texture = nullptr;
  GstElement* pipeline = nullptr;
  GstElement* appsink = nullptr;
  gulong new_sample_handler_id = 0;
  GMutex state_lock;
  gboolean disposed = FALSE;
  gboolean is_playing = FALSE;
  gboolean is_buffering = TRUE;
  gboolean is_completed = FALSE;
  gboolean frame_notify_pending = FALSE;
  gdouble playback_rate = 1.0;
  guint32 video_width = 0;
  guint32 video_height = 0;
  gchar* last_error = nullptr;
  guint bus_watch_id = 0;
  guint notify_source_id = 0;
};

static VideoPlayerState* state_ref(VideoPlayerState* state) {
  g_atomic_int_inc(&state->ref_count);
  return state;
}

static void state_unref(VideoPlayerState* state) {
  if (state == nullptr) return;
  if (g_atomic_int_dec_and_test(&state->ref_count)) {
    g_clear_pointer(&state->last_error, g_free);
    g_mutex_clear(&state->state_lock);
    delete state;
  }
}

static gboolean notify_frame_on_main(gpointer user_data) {
  auto* state = static_cast<VideoPlayerState*>(user_data);
  g_mutex_lock(&state->state_lock);
  state->notify_source_id = 0;
  state->frame_notify_pending = FALSE;
  gboolean alive = !state->disposed && state->registrar != nullptr &&
                   state->texture != nullptr;
  FlTextureRegistrar* registrar =
      alive ? FL_TEXTURE_REGISTRAR(g_object_ref(state->registrar)) : nullptr;
  FlTexture* texture = alive ? FL_TEXTURE(g_object_ref(state->texture)) : nullptr;
  g_mutex_unlock(&state->state_lock);

  if (registrar != nullptr && texture != nullptr) {
    fl_texture_registrar_mark_texture_frame_available(registrar, texture);
  }
  g_clear_object(&texture);
  g_clear_object(&registrar);
  state_unref(state);
  return G_SOURCE_REMOVE;
}

static GstFlowReturn on_new_sample(GstAppSink* sink, gpointer user_data) {
  auto* state = static_cast<VideoPlayerState*>(user_data);
  GstSample* sample = gst_app_sink_pull_sample(sink);
  if (sample == nullptr) {
    return GST_FLOW_OK;
  }

  GstCaps* caps = gst_sample_get_caps(sample);
  GstBuffer* buffer = gst_sample_get_buffer(sample);
  if (caps == nullptr || buffer == nullptr) {
    gst_sample_unref(sample);
    return GST_FLOW_OK;
  }

  GstVideoInfo info;
  if (!gst_video_info_from_caps(&info, caps)) {
    gst_sample_unref(sample);
    return GST_FLOW_OK;
  }

  gint w = GST_VIDEO_INFO_WIDTH(&info);
  gint h = GST_VIDEO_INFO_HEIGHT(&info);
  if (w <= 0 || h <= 0 || w > kMaxVideoWidth || h > kMaxVideoHeight) {
    gst_sample_unref(sample);
    return GST_FLOW_OK;
  }

  // Honor GstVideoMeta strides & plane offsets properly.
  GstVideoFrame frame;
  if (!gst_video_frame_map(&frame, &info, buffer, GST_MAP_READ)) {
    gst_sample_unref(sample);
    return GST_FLOW_OK;
  }

  const gsize expected_stride = static_cast<gsize>(w) * 4;
  const gsize total_bytes = expected_stride * static_cast<gsize>(h);
  const gint src_stride = GST_VIDEO_FRAME_PLANE_STRIDE(&frame, 0);
  const auto* src_data =
      static_cast<const uint8_t*>(GST_VIDEO_FRAME_PLANE_DATA(&frame, 0));

  g_mutex_lock(&state->state_lock);
  if (!state->disposed && state->texture != nullptr && src_data != nullptr &&
      src_stride >= static_cast<gint>(expected_stride)) {
    FerroVideoTexture* tex = state->texture;

    // Pick a write slot distinct from read_idx so copy_pixels never reads the
    // buffer we are writing or reallocating.
    g_mutex_lock(&tex->lock);
    int target_idx = tex->write_idx;
    if (target_idx == tex->read_idx) {
      target_idx = (tex->read_idx + 1) % kNumBuffers;
    }
    PixelBufferSlot& slot = tex->slots[target_idx];
    g_mutex_unlock(&tex->lock);

    if (slot.capacity < total_bytes) {
      g_free(slot.data);
      slot.data = static_cast<uint8_t*>(g_malloc(total_bytes));
      slot.capacity = total_bytes;
    }

    if (static_cast<gsize>(src_stride) == expected_stride) {
      std::memcpy(slot.data, src_data, total_bytes);
    } else {
      for (gint y = 0; y < h; ++y) {
        std::memcpy(slot.data + static_cast<gsize>(y) * expected_stride,
                    src_data + static_cast<gsize>(y) *
                                   static_cast<gsize>(src_stride),
                    expected_stride);
      }
    }
    slot.width = static_cast<uint32_t>(w);
    slot.height = static_cast<uint32_t>(h);

    g_mutex_lock(&tex->lock);
    tex->read_idx = target_idx;
    tex->write_idx = (target_idx + 1) % kNumBuffers;
    g_mutex_unlock(&tex->lock);

    state->video_width = static_cast<guint32>(w);
    state->video_height = static_cast<guint32>(h);
    if (!state->frame_notify_pending) {
      state->frame_notify_pending = TRUE;
      state->notify_source_id =
          g_idle_add(notify_frame_on_main, state_ref(state));
    }
  }
  g_mutex_unlock(&state->state_lock);

  gst_video_frame_unmap(&frame);
  gst_sample_unref(sample);
  return GST_FLOW_OK;
}

static gboolean on_bus_message(GstBus* bus,
                               GstMessage* message,
                               gpointer user_data) {
  auto* state = static_cast<VideoPlayerState*>(user_data);
  switch (GST_MESSAGE_TYPE(message)) {
    case GST_MESSAGE_ERROR: {
      GError* err = nullptr;
      gchar* debug = nullptr;
      gst_message_parse_error(message, &err, &debug);
      g_warning("[FerroGramVideo] GStreamer error: %s (%s)",
                err != nullptr ? err->message : "unknown",
                debug != nullptr ? debug : "no debug info");
      g_mutex_lock(&state->state_lock);
      g_free(state->last_error);
      state->last_error =
          g_strdup(err != nullptr ? err->message : "Video playback error");
      state->is_playing = FALSE;
      state->is_buffering = FALSE;
      g_mutex_unlock(&state->state_lock);
      g_clear_error(&err);
      g_free(debug);
      break;
    }
    case GST_MESSAGE_EOS: {
      g_mutex_lock(&state->state_lock);
      state->is_completed = TRUE;
      state->is_playing = FALSE;
      state->is_buffering = FALSE;
      g_mutex_unlock(&state->state_lock);
      break;
    }
    case GST_MESSAGE_BUFFERING: {
      gint percent = 100;
      gst_message_parse_buffering(message, &percent);
      g_mutex_lock(&state->state_lock);
      state->is_buffering = percent < 100;
      g_mutex_unlock(&state->state_lock);
      break;
    }
    case GST_MESSAGE_STATE_CHANGED: {
      g_mutex_lock(&state->state_lock);
      if (state->pipeline != nullptr &&
          GST_MESSAGE_SRC(message) == GST_OBJECT(state->pipeline)) {
        GstState old_s, new_s, pending;
        gst_message_parse_state_changed(message, &old_s, &new_s, &pending);
        state->is_playing = (new_s == GST_STATE_PLAYING);
        if (new_s == GST_STATE_PLAYING || new_s == GST_STATE_PAUSED) {
          state->is_buffering = FALSE;
        }
      }
      g_mutex_unlock(&state->state_lock);
      break;
    }
    default:
      break;
  }
  return TRUE;
}

static void destroy_player(VideoPlayerState* state) {
  if (state == nullptr) return;

  g_mutex_lock(&state->state_lock);
  state->disposed = TRUE;
  guint notify_id = state->notify_source_id;
  state->notify_source_id = 0;
  guint bus_id = state->bus_watch_id;
  state->bus_watch_id = 0;
  GstElement* pipeline = state->pipeline;
  state->pipeline = nullptr;
  GstElement* appsink = state->appsink;
  state->appsink = nullptr;
  gulong handler_id = state->new_sample_handler_id;
  state->new_sample_handler_id = 0;
  FerroVideoTexture* texture = state->texture;
  state->texture = nullptr;
  FlTextureRegistrar* registrar = state->registrar;
  state->registrar = nullptr;
  g_mutex_unlock(&state->state_lock);

  // Stop emitting samples and disconnect handler before halting pipeline.
  if (appsink != nullptr) {
    gst_app_sink_set_emit_signals(GST_APP_SINK(appsink), FALSE);
    if (handler_id != 0) {
      g_signal_handler_disconnect(appsink, handler_id);
    }
  }
  if (pipeline != nullptr) {
    gst_element_set_state(pipeline, GST_STATE_NULL);
    gst_object_unref(pipeline);
  }
  if (notify_id != 0) {
    if (g_source_remove(notify_id)) {
      // Idle callback never ran, so release the ref it owned.
      state_unref(state);
    }
  }
  if (bus_id != 0) {
    g_source_remove(bus_id);
  }
  if (registrar != nullptr && texture != nullptr) {
    fl_texture_registrar_unregister_texture(registrar, FL_TEXTURE(texture));
  }
  g_clear_object(&texture);
  g_clear_object(&registrar);
  state_unref(state);
}

struct VideoPluginContext {
  FlTextureRegistrar* registrar = nullptr;
  GHashTable* players = nullptr;
  gint64 next_id = 1;
};

static void plugin_context_destroy(gpointer data) {
  auto* ctx = static_cast<VideoPluginContext*>(data);
  if (ctx == nullptr) return;
  if (ctx->players != nullptr) {
    g_hash_table_destroy(ctx->players);
    ctx->players = nullptr;
  }
  g_clear_object(&ctx->registrar);
  delete ctx;
}

static void player_value_destroy(gpointer data) {
  destroy_player(static_cast<VideoPlayerState*>(data));
}

static VideoPlayerState* lookup_player(VideoPluginContext* ctx, FlValue* args) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return nullptr;
  }
  FlValue* id_val = fl_value_lookup_string(args, "playerId");
  if (id_val == nullptr || fl_value_get_type(id_val) != FL_VALUE_TYPE_INT) {
    return nullptr;
  }
  gint64 id = fl_value_get_int(id_val);
  return static_cast<VideoPlayerState*>(
      g_hash_table_lookup(ctx->players, GINT_TO_POINTER(id)));
}

static GstElement* build_video_sink(GstElement** out_appsink) {
  GstElement* bin = gst_bin_new("ferro_video_sink_bin");
  GstElement* convert = gst_element_factory_make("videoconvert", nullptr);
  GstElement* appsink = gst_element_factory_make("appsink", nullptr);
  if (bin == nullptr || convert == nullptr || appsink == nullptr) {
    if (bin != nullptr) gst_object_unref(bin);
    if (convert != nullptr) gst_object_unref(convert);
    if (appsink != nullptr) gst_object_unref(appsink);
    return nullptr;
  }

  GstCaps* caps = gst_caps_from_string("video/x-raw,format=RGBA");
  gst_app_sink_set_caps(GST_APP_SINK(appsink), caps);
  gst_caps_unref(caps);
  gst_app_sink_set_emit_signals(GST_APP_SINK(appsink), TRUE);
  gst_app_sink_set_drop(GST_APP_SINK(appsink), TRUE);
  gst_app_sink_set_max_buffers(GST_APP_SINK(appsink), 2);
  g_object_set(G_OBJECT(appsink), "sync", TRUE, "enable-last-sample", FALSE,
               nullptr);

  gst_bin_add_many(GST_BIN(bin), convert, appsink, nullptr);
  if (!gst_element_link(convert, appsink)) {
    gst_object_unref(bin);
    return nullptr;
  }
  GstPad* sink_pad = gst_element_get_static_pad(convert, "sink");
  gst_element_add_pad(bin, gst_ghost_pad_new("sink", sink_pad));
  gst_object_unref(sink_pad);

  *out_appsink = appsink;
  return bin;
}

static void handle_method_call(FlMethodChannel* channel,
                               FlMethodCall* method_call,
                               gpointer user_data) {
  auto* ctx = static_cast<VideoPluginContext*>(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);

  if (g_strcmp0(method, "create") == 0) {
    if (!gst_is_initialized()) {
      g_autoptr(GError) gst_err = nullptr;
      if (!gst_init_check(nullptr, nullptr, &gst_err)) {
        fl_method_call_respond_error(
            method_call, "GSTREAMER_INIT_FAILED",
            gst_err != nullptr ? gst_err->message : "GStreamer init failed",
            nullptr, nullptr);
        return;
      }
    }
    if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
      fl_method_call_respond_error(method_call, "BAD_ARGS", "Expected map",
                                   nullptr, nullptr);
      return;
    }
    FlValue* uri_val = fl_value_lookup_string(args, "uri");
    if (uri_val == nullptr || fl_value_get_type(uri_val) != FL_VALUE_TYPE_STRING) {
      fl_method_call_respond_error(method_call, "BAD_ARGS", "Missing uri",
                                   nullptr, nullptr);
      return;
    }
    const gchar* raw_uri = fl_value_get_string(uri_val);

    GstElement* pipeline = gst_element_factory_make("playbin", nullptr);
    GstElement* appsink = nullptr;
    GstElement* video_sink = build_video_sink(&appsink);
    if (pipeline == nullptr || video_sink == nullptr || appsink == nullptr) {
      if (pipeline != nullptr) gst_object_unref(pipeline);
      if (video_sink != nullptr) gst_object_unref(video_sink);
      fl_method_call_respond_error(
          method_call, "GSTREAMER_UNAVAILABLE",
          "GStreamer playbin/videoconvert/appsink plugins are not available.",
          nullptr, nullptr);
      return;
    }

    auto* state = new VideoPlayerState();
    g_mutex_init(&state->state_lock);
    state->registrar = FL_TEXTURE_REGISTRAR(g_object_ref(ctx->registrar));
    state->texture = FERRO_VIDEO_TEXTURE(
        g_object_new(ferro_video_texture_get_type(), nullptr));
    state->pipeline = pipeline;
    state->appsink = appsink;

    if (!fl_texture_registrar_register_texture(
            state->registrar, FL_TEXTURE(state->texture))) {
      gst_object_unref(video_sink);
      destroy_player(state);
      fl_method_call_respond_error(method_call, "TEXTURE_ERROR",
                                   "Could not register Flutter texture.",
                                   nullptr, nullptr);
      return;
    }

    state->new_sample_handler_id = g_signal_connect(
        appsink, "new-sample", G_CALLBACK(on_new_sample), state);

    g_object_set(G_OBJECT(pipeline), "uri", raw_uri, "video-sink", video_sink,
                 nullptr);

    GstBus* bus = gst_element_get_bus(pipeline);
    state->bus_watch_id = gst_bus_add_watch(bus, on_bus_message, state);
    gst_object_unref(bus);

    gst_element_set_state(pipeline, GST_STATE_PLAYING);

    gint64 id = ctx->next_id++;
    g_hash_table_insert(ctx->players, GINT_TO_POINTER(id), state);

    g_autoptr(FlValue) result = fl_value_new_map();
    fl_value_set_string_take(result, "playerId", fl_value_new_int(id));
    fl_value_set_string_take(
        result, "textureId",
        fl_value_new_int(fl_texture_get_id(FL_TEXTURE(state->texture))));
    fl_method_call_respond_success(method_call, result, nullptr);
    return;
  }

  if (g_strcmp0(method, "saveThumbnail") == 0) {
    VideoPlayerState* state = lookup_player(ctx, args);
    FlValue* path_val =
        args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
            ? fl_value_lookup_string(args, "path")
            : nullptr;
    if (state == nullptr || path_val == nullptr ||
        fl_value_get_type(path_val) != FL_VALUE_TYPE_STRING) {
      fl_method_call_respond_error(method_call, "BAD_ARGS",
                                   "Expected playerId and output path.",
                                   nullptr, nullptr);
      return;
    }

    uint8_t* pixels = nullptr;
    guint32 width = 0;
    guint32 height = 0;
    g_mutex_lock(&state->state_lock);
    FerroVideoTexture* texture = state->texture;
    if (!state->disposed && texture != nullptr) {
      g_mutex_lock(&texture->lock);
      const PixelBufferSlot& slot = texture->slots[texture->read_idx];
      if (slot.data != nullptr && slot.width > 1 && slot.height > 1) {
        width = slot.width;
        height = slot.height;
        const gsize byte_count = static_cast<gsize>(width) * height * 4;
        pixels = static_cast<uint8_t*>(g_malloc(byte_count));
        std::memcpy(pixels, slot.data, byte_count);
      }
      g_mutex_unlock(&texture->lock);
    }
    g_mutex_unlock(&state->state_lock);

    if (pixels == nullptr) {
      fl_method_call_respond_error(method_call, "NO_VIDEO_FRAME",
                                   "No decoded video frame is available.",
                                   nullptr, nullptr);
      return;
    }

    GdkPixbuf* image =
        gdk_pixbuf_new(GDK_COLORSPACE_RGB, TRUE, 8, width, height);
    if (image == nullptr) {
      g_free(pixels);
      fl_method_call_respond_error(method_call, "THUMBNAIL_FAILED",
                                   "Could not allocate thumbnail image.",
                                   nullptr, nullptr);
      return;
    }
    const gint rowstride = gdk_pixbuf_get_rowstride(image);
    guchar* image_pixels = gdk_pixbuf_get_pixels(image);
    for (guint32 y = 0; y < height; ++y) {
      std::memcpy(image_pixels + static_cast<gsize>(y) * rowstride,
                  pixels + static_cast<gsize>(y) * width * 4,
                  static_cast<gsize>(width) * 4);
    }
    g_free(pixels);

    const gdouble scale =
        std::min(1.0, 320.0 / std::max(width, height));
    if (scale < 1.0) {
      const gint scaled_width = std::max(1, static_cast<gint>(width * scale));
      const gint scaled_height = std::max(1, static_cast<gint>(height * scale));
      GdkPixbuf* scaled = gdk_pixbuf_scale_simple(
          image, scaled_width, scaled_height, GDK_INTERP_BILINEAR);
      g_object_unref(image);
      image = scaled;
    }

    g_autoptr(GError) save_error = nullptr;
    const gboolean saved = image != nullptr && gdk_pixbuf_save(
        image, fl_value_get_string(path_val), "jpeg", &save_error, "quality",
        "85", nullptr);
    g_clear_object(&image);
    if (!saved) {
      fl_method_call_respond_error(
          method_call, "THUMBNAIL_FAILED",
          save_error != nullptr ? save_error->message
                                : "Could not encode thumbnail.",
          nullptr, nullptr);
      return;
    }
    fl_method_call_respond_success(method_call, fl_value_new_bool(TRUE),
                                   nullptr);
    return;
  }

  VideoPlayerState* state = lookup_player(ctx, args);
  if (state == nullptr) {
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  if (g_strcmp0(method, "play") == 0) {
    g_mutex_lock(&state->state_lock);
    state->is_completed = FALSE;
    g_mutex_unlock(&state->state_lock);
    gst_element_set_state(state->pipeline, GST_STATE_PLAYING);
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  if (g_strcmp0(method, "pause") == 0) {
    gst_element_set_state(state->pipeline, GST_STATE_PAUSED);
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  if (g_strcmp0(method, "seekTo") == 0) {
    FlValue* pos_val = fl_value_lookup_string(args, "positionMs");
    gint64 pos_ms = (pos_val != nullptr &&
                     fl_value_get_type(pos_val) == FL_VALUE_TYPE_INT)
                        ? fl_value_get_int(pos_val)
                        : 0;
    if (pos_ms < 0) pos_ms = 0;
    g_mutex_lock(&state->state_lock);
    gdouble rate = state->playback_rate;
    state->is_completed = FALSE;
    g_mutex_unlock(&state->state_lock);
    gst_element_seek(
        state->pipeline, rate, GST_FORMAT_TIME,
        static_cast<GstSeekFlags>(GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_KEY_UNIT),
        GST_SEEK_TYPE_SET, pos_ms * GST_MSECOND,
        GST_SEEK_TYPE_NONE, GST_CLOCK_TIME_NONE);
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  if (g_strcmp0(method, "setPlaybackRate") == 0) {
    FlValue* rate_val = fl_value_lookup_string(args, "rate");
    gdouble rate = 1.0;
    if (rate_val != nullptr &&
        fl_value_get_type(rate_val) == FL_VALUE_TYPE_FLOAT) {
      rate = fl_value_get_float(rate_val);
    } else if (rate_val != nullptr &&
               fl_value_get_type(rate_val) == FL_VALUE_TYPE_INT) {
      rate = static_cast<gdouble>(fl_value_get_int(rate_val));
    }
    if (rate < 0.25) rate = 0.25;
    if (rate > 4.0) rate = 4.0;
    gint64 pos_ns = 0;
    gst_element_query_position(state->pipeline, GST_FORMAT_TIME, &pos_ns);
    if (pos_ns < 0) pos_ns = 0;
    g_mutex_lock(&state->state_lock);
    state->playback_rate = rate;
    g_mutex_unlock(&state->state_lock);
    gst_element_seek(
        state->pipeline, rate, GST_FORMAT_TIME,
        static_cast<GstSeekFlags>(GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_ACCURATE),
        GST_SEEK_TYPE_SET, pos_ns,
        GST_SEEK_TYPE_NONE, GST_CLOCK_TIME_NONE);
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  if (g_strcmp0(method, "setVolume") == 0) {
    FlValue* vol_val = fl_value_lookup_string(args, "volume");
    gdouble vol = 1.0;
    if (vol_val != nullptr &&
        fl_value_get_type(vol_val) == FL_VALUE_TYPE_FLOAT) {
      vol = fl_value_get_float(vol_val);
    } else if (vol_val != nullptr &&
               fl_value_get_type(vol_val) == FL_VALUE_TYPE_INT) {
      vol = static_cast<gdouble>(fl_value_get_int(vol_val));
    }
    if (vol < 0.0) vol = 0.0;
    if (vol > 1.0) vol = 1.0;
    g_object_set(G_OBJECT(state->pipeline), "volume", vol, nullptr);
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  if (g_strcmp0(method, "getState") == 0) {
    gint64 pos_ns = 0;
    gint64 dur_ns = 0;
    gint64 buffered_ns = 0;
    gst_element_query_position(state->pipeline, GST_FORMAT_TIME, &pos_ns);
    gst_element_query_duration(state->pipeline, GST_FORMAT_TIME, &dur_ns);
    if (dur_ns > 0) {
      GstQuery* bq = gst_query_new_buffering(GST_FORMAT_PERCENT);
      if (gst_element_query(state->pipeline, bq)) {
        gint64 start_pct = 0;
        gint64 stop_pct = 0;
        gst_query_parse_buffering_range(bq, nullptr, &start_pct, &stop_pct,
                                        nullptr);
        if (stop_pct > 0) {
          gdouble frac = static_cast<gdouble>(stop_pct) /
                         static_cast<gdouble>(GST_FORMAT_PERCENT_MAX);
          if (frac > 1.0) frac = 1.0;
          buffered_ns = static_cast<gint64>(dur_ns * frac);
        }
      }
      gst_query_unref(bq);
    }

    g_mutex_lock(&state->state_lock);
    gboolean playing = state->is_playing;
    gboolean buffering = state->is_buffering;
    gboolean completed = state->is_completed;
    guint32 w = state->video_width;
    guint32 h = state->video_height;
    g_autofree gchar* err =
        state->last_error != nullptr ? g_strdup(state->last_error) : nullptr;
    g_mutex_unlock(&state->state_lock);

    g_autoptr(FlValue) result = fl_value_new_map();
    fl_value_set_string_take(
        result, "positionMs",
        fl_value_new_int(pos_ns > 0 ? pos_ns / GST_MSECOND : 0));
    fl_value_set_string_take(
        result, "durationMs",
        fl_value_new_int(dur_ns > 0 ? dur_ns / GST_MSECOND : 0));
    fl_value_set_string_take(
        result, "bufferedMs",
        fl_value_new_int(buffered_ns > 0 ? buffered_ns / GST_MSECOND : 0));
    fl_value_set_string_take(result, "width", fl_value_new_int(w));
    fl_value_set_string_take(result, "height", fl_value_new_int(h));
    fl_value_set_string_take(result, "isPlaying", fl_value_new_bool(playing));
    fl_value_set_string_take(result, "isBuffering",
                             fl_value_new_bool(buffering));
    fl_value_set_string_take(result, "isCompleted",
                             fl_value_new_bool(completed));
    if (err != nullptr) {
      fl_value_set_string_take(result, "error", fl_value_new_string(err));
    }
    fl_method_call_respond_success(method_call, result, nullptr);
    return;
  }

  if (g_strcmp0(method, "dispose") == 0) {
    FlValue* id_val = fl_value_lookup_string(args, "playerId");
    if (id_val != nullptr && fl_value_get_type(id_val) == FL_VALUE_TYPE_INT) {
      gint64 id = fl_value_get_int(id_val);
      g_hash_table_remove(ctx->players, GINT_TO_POINTER(id));
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  fl_method_call_respond_not_implemented(method_call, nullptr);
}

}  // namespace

void desktop_video_player_register(FlView* view) {
  FlEngine* engine = fl_view_get_engine(view);
  auto* ctx = new VideoPluginContext();
  ctx->registrar =
      FL_TEXTURE_REGISTRAR(g_object_ref(fl_engine_get_texture_registrar(engine)));
  ctx->players = g_hash_table_new_full(g_direct_hash, g_direct_equal, nullptr,
                                       player_value_destroy);

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlMethodChannel* channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(engine), kChannelName,
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, handle_method_call, ctx,
                                            plugin_context_destroy);
  g_object_unref(channel);
}
