#ifndef RUNNER_PHOS_BRIDGE_H_
#define RUNNER_PHOS_BRIDGE_H_

#include <flutter/flutter_engine.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <flutter/texture_registrar.h>
#include <windows.h>

#include <array>
#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

constexpr UINT WM_APP_PHOS_FRAME_READY = WM_APP + 101;

class PhosBridge {
 public:
  PhosBridge(HWND hwnd, flutter::FlutterEngine* engine);
  ~PhosBridge();

  void OnFrameReadyMessage();

 private:
  struct FrameBuffer {
    int32_t width = 0;
    int32_t height = 0;
    std::vector<uint8_t> rgba;
  };

  struct RenderJob {
    bool valid = false;
    int32_t slot = 0;
    int64_t engine_ptr = 0;
    int64_t image_ptr = 0;
    std::string params_json;
    int32_t full_res = 0;
    int32_t interactive_draft = 0;
    int32_t crop_mode = 0;
    int32_t before_original = 0;
    int32_t lens_compare = 0;
    int32_t split_comparison = 0;
    float split_position = 0.5f;
    int32_t clipping_overlay = 0;
    std::string soft_proof_json;
    std::string mask_overlay_id;
    int64_t request_id = 0;
  };

  struct RenderCompletion {
    int32_t slot = 0;
    int32_t width = 0;
    int32_t height = 0;
    int64_t request_id = 0;
    std::string error;
  };

  struct TextureSlot {
    int64_t texture_id = -1;
    std::unique_ptr<flutter::TextureVariant> variant;
    std::mutex frame_mutex;
    std::shared_ptr<FrameBuffer> latest_frame;
    FlutterDesktopPixelBuffer pixel_buffer{};
  };

  using RenderPreviewFn = int32_t (*)(
      void* engine,
      void* image,
      const char* params_json,
      int32_t full_res,
      int32_t interactive_draft,
      int32_t crop_mode,
      int32_t before_original,
      int32_t lens_compare,
      int32_t split_comparison,
      float split_position,
      int32_t clipping_overlay,
      const char* soft_proof_json,
      const char* mask_overlay_id,
      int32_t* out_width,
      int32_t* out_height,
      uint8_t* out_rgba_buffer,
      int32_t max_byte_count,
      char* out_error_utf8,
      int32_t out_error_cap);

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void WorkerLoop();
  void StopWorker();
  bool EnsureEngineDllLoaded();
  const FlutterDesktopPixelBuffer* CopySlotBuffer(int32_t slot);

  HWND hwnd_ = nullptr;
  flutter::TextureRegistrar* texture_registrar_ = nullptr;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  std::array<TextureSlot, 2> slots_;

  HMODULE engine_dll_ = nullptr;
  RenderPreviewFn render_preview_fn_ = nullptr;
  void (*release_image_fn_)(void*) = nullptr;
  std::mutex dll_mutex_;

  std::mutex job_mutex_;
  std::condition_variable job_cv_;
  std::array<RenderJob, 2> pending_jobs_;
  std::vector<int64_t> retired_images_;
  bool stopping_ = false;
  std::thread worker_;

  std::mutex completion_mutex_;
  std::vector<RenderCompletion> completions_;
};

#endif  // RUNNER_PHOS_BRIDGE_H_
