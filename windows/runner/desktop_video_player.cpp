#include "desktop_video_player.h"

#include <d3d11.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <flutter_plugin_registrar.h>
#include <flutter_texture_registrar.h>
#include <mfapi.h>
#include <mfmediaengine.h>
#include <wrl/client.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#pragma comment(lib, "mfplat.lib")
#pragma comment(lib, "mfuuid.lib")
#pragma comment(lib, "d3d11.lib")

namespace {

using Microsoft::WRL::ComPtr;

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return {};
  const int len = MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(),
                                      static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) return {};
  std::wstring out(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), static_cast<int>(utf8.size()),
                      out.data(), len);
  return out;
}

class MediaEngineNotify final : public IMFMediaEngineNotify {
 public:
  MediaEngineNotify() = default;

  STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
    if (!ppv) return E_POINTER;
    if (riid == __uuidof(IUnknown) || riid == __uuidof(IMFMediaEngineNotify)) {
      *ppv = static_cast<IMFMediaEngineNotify*>(this);
      AddRef();
      return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
  }

  STDMETHODIMP_(ULONG) AddRef() override {
    return static_cast<ULONG>(ref_count_.fetch_add(1) + 1);
  }

  STDMETHODIMP_(ULONG) Release() override {
    const ULONG count = static_cast<ULONG>(ref_count_.fetch_sub(1) - 1);
    if (count == 0) {
      delete this;
    }
    return count;
  }

  STDMETHODIMP EventNotify(DWORD event, DWORD_PTR param1,
                           DWORD param2) override {
    if (event == MF_MEDIA_ENGINE_EVENT_ENDED) {
      ended_.store(true);
    } else if (event == MF_MEDIA_ENGINE_EVENT_ERROR) {
      has_error_.store(true);
    }
    return S_OK;
  }

  bool ended() const { return ended_.load(); }
  void clear_ended() { ended_.store(false); }
  bool has_error() const { return has_error_.load(); }

 private:
  ~MediaEngineNotify() = default;
  std::atomic<LONG> ref_count_{1};
  std::atomic<bool> ended_{false};
  std::atomic<bool> has_error_{false};
};

struct PixelBufferState {
  std::mutex mutex;
  std::vector<uint8_t> rgba_pixels;
  FlutterDesktopPixelBuffer pixel_buffer{};
};

const FlutterDesktopPixelBuffer* CopyPixelBufferCallback(size_t /*width*/,
                                                         size_t /*height*/,
                                                         void* user_data) {
  auto* state = static_cast<PixelBufferState*>(user_data);
  if (!state) return nullptr;
  std::lock_guard<std::mutex> lock(state->mutex);
  if (state->pixel_buffer.buffer == nullptr ||
      state->pixel_buffer.width == 0 || state->pixel_buffer.height == 0) {
    return nullptr;
  }
  return &state->pixel_buffer;
}

void ReleasePixelBufferState(void* user_data) {
  delete static_cast<PixelBufferState*>(user_data);
}

class WinVideoInstance {
 public:
  WinVideoInstance(int64_t player_id,
                   FlutterDesktopTextureRegistrarRef registrar)
      : player_id_(player_id), registrar_(registrar) {}

  ~WinVideoInstance() { Dispose(); }

  bool Open(const std::string& uri, std::string* out_error) {
    if (FAILED(MFStartup(MF_VERSION))) {
      if (out_error) *out_error = "Failed to initialize Media Foundation.";
      return false;
    }
    mf_started_ = true;

    D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_11_0;
    const UINT flags = D3D11_CREATE_DEVICE_VIDEO_SUPPORT |
                       D3D11_CREATE_DEVICE_BGRA_SUPPORT;
    HRESULT hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr,
                                   flags, nullptr, 0, D3D11_SDK_VERSION,
                                   &d3d_device_, &level, &d3d_context_);
    if (FAILED(hr)) {
      hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_WARP, nullptr,
                             D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0,
                             D3D11_SDK_VERSION, &d3d_device_, &level,
                             &d3d_context_);
    }
    if (FAILED(hr)) {
      if (out_error) *out_error = "Failed to create D3D11 device.";
      return false;
    }

    ComPtr<ID3D10Multithread> multithread;
    if (SUCCEEDED(d3d_device_.As(&multithread))) {
      multithread->SetMultithreadProtected(TRUE);
    }

    UINT reset_token = 0;
    if (SUCCEEDED(MFCreateDXGIDeviceManager(&reset_token, &dxgi_manager_))) {
      dxgi_manager_->ResetDevice(d3d_device_.Get(), reset_token);
    }

    ComPtr<IMFMediaEngineClassFactory> factory;
    hr = CoCreateInstance(CLSID_MFMediaEngineClassFactory, nullptr,
                          CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory));
    if (FAILED(hr)) {
      if (out_error) *out_error = "Failed to create IMFMediaEngineClassFactory.";
      return false;
    }

    notify_ = new MediaEngineNotify();
    ComPtr<IMFAttributes> attrs;
    if (SUCCEEDED(MFCreateAttributes(&attrs, 4))) {
      attrs->SetUnknown(MF_MEDIA_ENGINE_CALLBACK, notify_);
      if (dxgi_manager_) {
        attrs->SetUnknown(MF_MEDIA_ENGINE_DXGI_MANAGER, dxgi_manager_.Get());
      }
      attrs->SetUINT32(MF_MEDIA_ENGINE_VIDEO_OUTPUT_FORMAT,
                       DXGI_FORMAT_B8G8R8A8_UNORM);
    }

    hr = factory->CreateInstance(0, attrs.Get(), &engine_);
    if (FAILED(hr) || !engine_) {
      if (out_error) *out_error = "Failed to create IMFMediaEngine.";
      return false;
    }

    const std::wstring wide_uri = Utf8ToWide(uri);
    BSTR bstr_uri = SysAllocString(wide_uri.c_str());
    if (!bstr_uri) {
      if (out_error) *out_error = "Out of memory allocating media URI.";
      return false;
    }
    hr = engine_->SetSource(bstr_uri);
    SysFreeString(bstr_uri);
    if (FAILED(hr)) {
      if (out_error) *out_error = "Failed to open media source.";
      return false;
    }

    pixel_state_ = new PixelBufferState();
    FlutterDesktopTextureInfo texture_info{};
    texture_info.type = kFlutterDesktopPixelBufferTexture;
    texture_info.pixel_buffer_config.callback = CopyPixelBufferCallback;
    texture_info.pixel_buffer_config.user_data = pixel_state_;
    texture_id_ = FlutterDesktopTextureRegistrarRegisterExternalTexture(
        registrar_, &texture_info);
    if (texture_id_ < 0) {
      delete pixel_state_;
      pixel_state_ = nullptr;
      if (out_error) *out_error = "Failed to register external video texture.";
      return false;
    }

    engine_->SetAutoPlay(TRUE);
    engine_->Play();

    running_.store(true);
    pump_thread_ = std::thread([this]() { FramePumpLoop(); });
    return true;
  }

  void Play() {
    if (!engine_) return;
    if (notify_) notify_->clear_ended();
    engine_->Play();
  }

  void Pause() {
    if (engine_) engine_->Pause();
  }

  void SeekTo(int64_t position_ms) {
    if (!engine_) return;
    if (notify_) notify_->clear_ended();
    const double seconds = static_cast<double>(std::max<int64_t>(0, position_ms)) / 1000.0;
    engine_->SetCurrentTime(seconds);
  }

  void SetVolume(double volume) {
    if (engine_) engine_->SetVolume(std::clamp(volume, 0.0, 1.0));
  }

  void SetPlaybackRate(double rate) {
    if (engine_) engine_->SetPlaybackRate(std::clamp(rate, 0.25, 4.0));
  }

  flutter::EncodableMap GetState() {
    flutter::EncodableMap map;
    int64_t pos_ms = 0;
    int64_t dur_ms = 0;
    int64_t buf_ms = 0;
    int64_t width = 0;
    int64_t height = 0;
    bool is_playing = false;
    bool is_buffering = false;
    bool is_completed = false;

    if (engine_) {
      const double cur = engine_->GetCurrentTime();
      if (std::isfinite(cur) && cur > 0.0) {
        pos_ms = static_cast<int64_t>(cur * 1000.0);
      }
      const double dur = engine_->GetDuration();
      if (std::isfinite(dur) && dur > 0.0) {
        dur_ms = static_cast<int64_t>(dur * 1000.0);
      }
      DWORD w = 0;
      DWORD h = 0;
      if (SUCCEEDED(engine_->GetNativeVideoSize(&w, &h))) {
        width = static_cast<int64_t>(w);
        height = static_cast<int64_t>(h);
      }
      is_playing = !engine_->IsPaused() && !engine_->IsEnded();
      is_completed = engine_->IsEnded() || (notify_ && notify_->ended());
      const USHORT ready = engine_->GetReadyState();
      is_buffering = !is_completed && ready < MF_MEDIA_ENGINE_READY_HAVE_CURRENT_DATA;

      ComPtr<IMFMediaTimeRange> buffered;
      if (SUCCEEDED(engine_->GetBuffered(&buffered)) && buffered) {
        const DWORD count = buffered->GetLength();
        if (count > 0) {
          double end_sec = 0.0;
          if (SUCCEEDED(buffered->GetEnd(count - 1, &end_sec)) &&
              std::isfinite(end_sec) && end_sec > 0.0) {
            buf_ms = static_cast<int64_t>(end_sec * 1000.0);
          }
        }
      }
    }

    map[flutter::EncodableValue("positionMs")] = flutter::EncodableValue(pos_ms);
    map[flutter::EncodableValue("durationMs")] = flutter::EncodableValue(dur_ms);
    map[flutter::EncodableValue("bufferedMs")] = flutter::EncodableValue(buf_ms);
    map[flutter::EncodableValue("width")] = flutter::EncodableValue(width);
    map[flutter::EncodableValue("height")] = flutter::EncodableValue(height);
    map[flutter::EncodableValue("isPlaying")] = flutter::EncodableValue(is_playing);
    map[flutter::EncodableValue("isBuffering")] = flutter::EncodableValue(is_buffering);
    map[flutter::EncodableValue("isCompleted")] = flutter::EncodableValue(is_completed);
    if (notify_ && notify_->has_error()) {
      map[flutter::EncodableValue("error")] =
          flutter::EncodableValue("Media Foundation playback error.");
    }
    return map;
  }

  int64_t texture_id() const { return texture_id_; }
  int64_t player_id() const { return player_id_; }

  void Dispose() {
    if (disposed_.exchange(true)) return;
    running_.store(false);
    if (pump_thread_.joinable()) {
      pump_thread_.join();
    }
    if (engine_) {
      engine_->Pause();
      engine_->Shutdown();
      engine_.Reset();
    }
    if (texture_id_ >= 0 && registrar_) {
      // Flutter invokes ReleasePixelBufferState once the raster thread finishes
      // accessing the texture, preventing use-after-free during teardown.
      PixelBufferState* state_to_release = pixel_state_;
      pixel_state_ = nullptr;
      FlutterDesktopTextureRegistrarUnregisterExternalTexture(
          registrar_, texture_id_, ReleasePixelBufferState, state_to_release);
      texture_id_ = -1;
    } else if (pixel_state_) {
      delete pixel_state_;
      pixel_state_ = nullptr;
    }
    render_tex_.Reset();
    staging_tex_.Reset();
    dxgi_manager_.Reset();
    d3d_context_.Reset();
    d3d_device_.Reset();
    if (notify_) {
      notify_->Release();
      notify_ = nullptr;
    }
    if (mf_started_) {
      MFShutdown();
      mf_started_ = false;
    }
  }

 private:
  void EnsureTextures(UINT width, UINT height) {
    if (width == tex_width_ && height == tex_height_ && render_tex_ &&
        staging_tex_) {
      return;
    }
    tex_width_ = width;
    tex_height_ = height;

    D3D11_TEXTURE2D_DESC desc{};
    desc.Width = width;
    desc.Height = height;
    desc.MipLevels = 1;
    desc.ArraySize = 1;
    desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
    render_tex_.Reset();
    d3d_device_->CreateTexture2D(&desc, nullptr, &render_tex_);

    desc.Usage = D3D11_USAGE_STAGING;
    desc.BindFlags = 0;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    staging_tex_.Reset();
    d3d_device_->CreateTexture2D(&desc, nullptr, &staging_tex_);
  }

  void FramePumpLoop() {
    while (running_.load()) {
      LONGLONG pts = 0;
      if (engine_ && engine_->OnVideoStreamTick(&pts) == S_OK) {
        DWORD w = 0;
        DWORD h = 0;
        if (SUCCEEDED(engine_->GetNativeVideoSize(&w, &h)) && w > 0 && h > 0) {
          EnsureTextures(w, h);
          if (render_tex_ && staging_tex_) {
            const MFVideoNormalizedRect src{0.0f, 0.0f, 1.0f, 1.0f};
            const RECT dst{0, 0, static_cast<LONG>(w), static_cast<LONG>(h)};
            const MFARGB border{0, 0, 0, 255};
            if (SUCCEEDED(engine_->TransferVideoFrame(render_tex_.Get(), &src,
                                                      &dst, &border))) {
              d3d_context_->CopyResource(staging_tex_.Get(), render_tex_.Get());
              D3D11_MAPPED_SUBRESOURCE mapped{};
              if (SUCCEEDED(d3d_context_->Map(staging_tex_.Get(), 0,
                                              D3D11_MAP_READ, 0, &mapped))) {
                const size_t row_bytes = static_cast<size_t>(w) * 4;
                std::vector<uint8_t> rgba(row_bytes * h);
                const auto* src_base = static_cast<const uint8_t*>(mapped.pData);
                for (DWORD y = 0; y < h; ++y) {
                  const uint8_t* src_row = src_base + y * mapped.RowPitch;
                  uint8_t* dst_row = rgba.data() + y * row_bytes;
                  for (DWORD x = 0; x < w; ++x) {
                    const size_t px = static_cast<size_t>(x) * 4;
                    dst_row[px + 0] = src_row[px + 2];  // R
                    dst_row[px + 1] = src_row[px + 1];  // G
                    dst_row[px + 2] = src_row[px + 0];  // B
                    dst_row[px + 3] = 255;              // A
                  }
                }
                d3d_context_->Unmap(staging_tex_.Get(), 0);
                if (pixel_state_) {
                  std::lock_guard<std::mutex> lock(pixel_state_->mutex);
                  pixel_state_->rgba_pixels.swap(rgba);
                  pixel_state_->pixel_buffer.buffer =
                      pixel_state_->rgba_pixels.data();
                  pixel_state_->pixel_buffer.width = w;
                  pixel_state_->pixel_buffer.height = h;
                }
                if (texture_id_ >= 0 && registrar_) {
                  FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
                      registrar_, texture_id_);
                }
              }
            }
          }
        }
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(16));
    }
  }

  int64_t player_id_ = -1;
  FlutterDesktopTextureRegistrarRef registrar_ = nullptr;
  bool mf_started_ = false;
  std::atomic<bool> running_{false};
  std::atomic<bool> disposed_{false};
  std::thread pump_thread_;

  ComPtr<ID3D11Device> d3d_device_;
  ComPtr<ID3D11DeviceContext> d3d_context_;
  ComPtr<IMFDXGIDeviceManager> dxgi_manager_;
  ComPtr<IMFMediaEngine> engine_;
  ComPtr<ID3D11Texture2D> render_tex_;
  ComPtr<ID3D11Texture2D> staging_tex_;
  MediaEngineNotify* notify_ = nullptr;
  UINT tex_width_ = 0;
  UINT tex_height_ = 0;

  int64_t texture_id_ = -1;
  PixelBufferState* pixel_state_ = nullptr;
};

class DesktopVideoManager {
 public:
  DesktopVideoManager(flutter::BinaryMessenger* messenger,
                      FlutterDesktopTextureRegistrarRef registrar)
      : registrar_(registrar) {
    channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
        messenger, "com.ferrogram.ferrogram/desktop_video",
        &flutter::StandardMethodCodec::GetInstance());
    channel_->SetMethodCallHandler(
        [this](const flutter::MethodCall<flutter::EncodableValue>& call,
               std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                   result) { HandleCall(call, std::move(result)); });
  }

  ~DesktopVideoManager() {
    players_.clear();
  }

 private:
  static int64_t ExtractPlayerId(const flutter::EncodableMap& args) {
    const auto it = args.find(flutter::EncodableValue("playerId"));
    if (it == args.end()) return -1;
    if (const auto* i32 = std::get_if<int32_t>(&it->second)) return *i32;
    if (const auto* i64 = std::get_if<int64_t>(&it->second)) return *i64;
    return -1;
  }

  static double ExtractDouble(const flutter::EncodableMap& args,
                              const char* key, double fallback) {
    const auto it = args.find(flutter::EncodableValue(key));
    if (it == args.end()) return fallback;
    if (const auto* d = std::get_if<double>(&it->second)) return *d;
    if (const auto* i32 = std::get_if<int32_t>(&it->second)) return *i32;
    if (const auto* i64 = std::get_if<int64_t>(&it->second)) return static_cast<double>(*i64);
    return fallback;
  }

  void HandleCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    const std::string& method = call.method_name();

    if (method == "create") {
      if (!args) {
        result->Error("BAD_ARGS", "Missing arguments map.");
        return;
      }
      const auto it = args->find(flutter::EncodableValue("uri"));
      const auto* uri =
          (it != args->end()) ? std::get_if<std::string>(&it->second) : nullptr;
      if (!uri || uri->empty()) {
        result->Error("BAD_ARGS", "Missing uri.");
        return;
      }

      const int64_t id = next_id_++;
      auto instance = std::make_unique<WinVideoInstance>(id, registrar_);
      std::string err;
      if (!instance->Open(*uri, &err)) {
        result->Error("CREATE_FAILED", err);
        return;
      }
      const int64_t texture_id = instance->texture_id();
      players_[id] = std::move(instance);

      flutter::EncodableMap resp;
      resp[flutter::EncodableValue("playerId")] = flutter::EncodableValue(id);
      resp[flutter::EncodableValue("textureId")] = flutter::EncodableValue(texture_id);
      result->Success(flutter::EncodableValue(resp));
      return;
    }

    if (!args) {
      result->Error("BAD_ARGS", "Missing arguments map.");
      return;
    }
    const int64_t id = ExtractPlayerId(*args);
    const auto it = players_.find(id);
    if (it == players_.end()) {
      if (method == "dispose") {
        result->Success();
      } else {
        result->Error("NOT_FOUND", "Unknown playerId.");
      }
      return;
    }

    WinVideoInstance* player = it->second.get();
    if (method == "getState") {
      result->Success(flutter::EncodableValue(player->GetState()));
    } else if (method == "play") {
      player->Play();
      result->Success();
    } else if (method == "pause") {
      player->Pause();
      result->Success();
    } else if (method == "seekTo") {
      const double pos_ms = ExtractDouble(*args, "positionMs", 0.0);
      player->SeekTo(static_cast<int64_t>(pos_ms));
      result->Success();
    } else if (method == "setVolume") {
      player->SetVolume(ExtractDouble(*args, "volume", 1.0));
      result->Success();
    } else if (method == "setPlaybackRate") {
      player->SetPlaybackRate(ExtractDouble(*args, "rate", 1.0));
      result->Success();
    } else if (method == "dispose") {
      players_.erase(it);
      result->Success();
    } else {
      result->NotImplemented();
    }
  }

  FlutterDesktopTextureRegistrarRef registrar_ = nullptr;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  int64_t next_id_ = 1;
  std::map<int64_t, std::unique_ptr<WinVideoInstance>> players_;
};

std::unique_ptr<DesktopVideoManager> g_manager;

}  // namespace

void RegisterDesktopVideoPlayer(flutter::FlutterEngine* engine) {
  if (!engine) return;
  auto* registrar_ref = engine->GetRegistrarForPlugin("FerroGramDesktopVideo");
  if (!registrar_ref) return;
  auto* texture_registrar =
      FlutterDesktopRegistrarGetTextureRegistrar(registrar_ref);
  if (!texture_registrar) return;
  g_manager = std::make_unique<DesktopVideoManager>(engine->messenger(),
                                                    texture_registrar);
}

void ShutdownDesktopVideoPlayer() {
  g_manager.reset();
}
