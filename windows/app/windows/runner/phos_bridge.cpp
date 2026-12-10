#include "phos_bridge.h"

#include <dwmapi.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <algorithm>
#include <filesystem>
#include <utility>

namespace {

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return L"";
  int needed = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                   static_cast<int>(utf8.size()), nullptr, 0);
  if (needed <= 0) return L"";
  std::wstring wide(static_cast<size_t>(needed), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      wide.data(), needed);
  return wide;
}

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) return "";
  int needed = WideCharToMultiByte(CP_UTF8, 0, wide.data(),
                                   static_cast<int>(wide.size()), nullptr, 0,
                                   nullptr, nullptr);
  if (needed <= 0) return "";
  std::string utf8(static_cast<size_t>(needed), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                      utf8.data(), needed, nullptr, nullptr);
  return utf8;
}

std::string GetStringArg(const flutter::EncodableMap& map, const char* key,
                         const std::string& fallback = "") {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return fallback;
  if (auto* s = std::get_if<std::string>(&it->second)) return *s;
  return fallback;
}

int64_t GetInt64Arg(const flutter::EncodableMap& map, const char* key,
                    int64_t fallback = 0) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return fallback;
  if (auto* v64 = std::get_if<int64_t>(&it->second)) return *v64;
  if (auto* v32 = std::get_if<int32_t>(&it->second)) return *v32;
  return fallback;
}

int32_t GetInt32Arg(const flutter::EncodableMap& map, const char* key,
                    int32_t fallback = 0) {
  return static_cast<int32_t>(GetInt64Arg(map, key, fallback));
}

bool GetBoolArg(const flutter::EncodableMap& map, const char* key,
                bool fallback = false) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return fallback;
  if (auto* b = std::get_if<bool>(&it->second)) return *b;
  if (auto* i = std::get_if<int32_t>(&it->second)) return *i != 0;
  return fallback;
}

double GetDoubleArg(const flutter::EncodableMap& map, const char* key,
                    double fallback = 0.0) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return fallback;
  if (auto* d = std::get_if<double>(&it->second)) return *d;
  if (auto* i = std::get_if<int32_t>(&it->second)) return static_cast<double>(*i);
  if (auto* i64 = std::get_if<int64_t>(&it->second)) return static_cast<double>(*i64);
  return fallback;
}

struct FrameHolder {
  std::shared_ptr<void> ref;
};

void ReleasePixelBuffer(void* context) {
  delete static_cast<FrameHolder*>(context);
}

std::string PickFolderDialog(HWND owner, const std::wstring& title) {
  Microsoft::WRL::ComPtr<IFileOpenDialog> dlg;
  HRESULT hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                                CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dlg));
  if (FAILED(hr) || !dlg) return "";

  DWORD opts = 0;
  dlg->GetOptions(&opts);
  dlg->SetOptions(opts | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST);
  if (!title.empty()) dlg->SetTitle(title.c_str());

  if (FAILED(dlg->Show(owner))) return "";
  Microsoft::WRL::ComPtr<IShellItem> item;
  if (FAILED(dlg->GetResult(&item)) || !item) return "";

  PWSTR path = nullptr;
  if (FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &path)) || !path) return "";
  std::wstring wpath(path);
  CoTaskMemFree(path);
  return WideToUtf8(wpath);
}

std::vector<std::string> PickFilesDialog(
    HWND owner, const std::wstring& title,
    const std::vector<std::pair<std::wstring, std::wstring>>& filters,
    bool allow_multiple) {
  std::vector<std::string> out;
  Microsoft::WRL::ComPtr<IFileOpenDialog> dlg;
  HRESULT hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                                CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dlg));
  if (FAILED(hr) || !dlg) return out;

  DWORD opts = 0;
  dlg->GetOptions(&opts);
  opts |= FOS_FORCEFILESYSTEM | FOS_FILEMUSTEXIST;
  if (allow_multiple) opts |= FOS_ALLOWMULTISELECT;
  dlg->SetOptions(opts);
  if (!title.empty()) dlg->SetTitle(title.c_str());

  std::vector<COMDLG_FILTERSPEC> specs;
  specs.reserve(filters.size());
  for (const auto& f : filters) {
    specs.push_back(COMDLG_FILTERSPEC{f.first.c_str(), f.second.c_str()});
  }
  if (!specs.empty()) {
    dlg->SetFileTypes(static_cast<UINT>(specs.size()), specs.data());
  }

  if (FAILED(dlg->Show(owner))) return out;
  Microsoft::WRL::ComPtr<IShellItemArray> items;
  if (FAILED(dlg->GetResults(&items)) || !items) return out;

  DWORD count = 0;
  items->GetCount(&count);
  for (DWORD i = 0; i < count; ++i) {
    Microsoft::WRL::ComPtr<IShellItem> item;
    if (SUCCEEDED(items->GetItemAt(i, &item)) && item) {
      PWSTR path = nullptr;
      if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &path)) && path) {
        out.push_back(WideToUtf8(std::wstring(path)));
        CoTaskMemFree(path);
      }
    }
  }
  return out;
}

std::string SaveFileDialog(
    HWND owner, const std::wstring& title, const std::wstring& default_name,
    const std::wstring& default_ext,
    const std::vector<std::pair<std::wstring, std::wstring>>& filters) {
  Microsoft::WRL::ComPtr<IFileSaveDialog> dlg;
  HRESULT hr = CoCreateInstance(CLSID_FileSaveDialog, nullptr,
                                CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dlg));
  if (FAILED(hr) || !dlg) return "";

  DWORD opts = 0;
  dlg->GetOptions(&opts);
  dlg->SetOptions(opts | FOS_FORCEFILESYSTEM | FOS_OVERWRITEPROMPT);
  if (!title.empty()) dlg->SetTitle(title.c_str());
  if (!default_name.empty()) dlg->SetFileName(default_name.c_str());
  if (!default_ext.empty()) dlg->SetDefaultExtension(default_ext.c_str());

  std::vector<COMDLG_FILTERSPEC> specs;
  specs.reserve(filters.size());
  for (const auto& f : filters) {
    specs.push_back(COMDLG_FILTERSPEC{f.first.c_str(), f.second.c_str()});
  }
  if (!specs.empty()) {
    dlg->SetFileTypes(static_cast<UINT>(specs.size()), specs.data());
  }

  if (FAILED(dlg->Show(owner))) return "";
  Microsoft::WRL::ComPtr<IShellItem> item;
  if (FAILED(dlg->GetResult(&item)) || !item) return "";

  PWSTR path = nullptr;
  if (FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &path)) || !path) return "";
  std::wstring wpath(path);
  CoTaskMemFree(path);
  return WideToUtf8(wpath);
}

std::vector<std::pair<std::wstring, std::wstring>> ParseFilters(
    const flutter::EncodableMap& args) {
  std::vector<std::pair<std::wstring, std::wstring>> filters;
  auto it = args.find(flutter::EncodableValue("filters"));
  if (it == args.end()) return filters;
  auto* list = std::get_if<flutter::EncodableList>(&it->second);
  if (!list) return filters;
  for (const auto& entry : *list) {
    auto* m = std::get_if<flutter::EncodableMap>(&entry);
    if (!m) continue;
    std::string label = GetStringArg(*m, "label");
    std::string spec = GetStringArg(*m, "spec");
    if (!label.empty() && !spec.empty()) {
      filters.emplace_back(Utf8ToWide(label), Utf8ToWide(spec));
    }
  }
  return filters;
}

}  // namespace

PhosBridge::PhosBridge(HWND hwnd, flutter::FlutterEngine* engine)
    : hwnd_(hwnd) {
  auto registrar_ref = engine->GetRegistrarForPlugin("PhosNativeBridge");
  auto* registrar =
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar_ref);
  texture_registrar_ = registrar->texture_registrar();

  for (int32_t i = 0; i < 2; ++i) {
    slots_[i].variant = std::make_unique<flutter::TextureVariant>(
        flutter::PixelBufferTexture(
            [this, i](size_t /*width*/, size_t /*height*/)
                -> const FlutterDesktopPixelBuffer* {
              return CopySlotBuffer(i);
            }));
    slots_[i].texture_id =
        texture_registrar_->RegisterTexture(slots_[i].variant.get());
  }

  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      registrar->messenger(), "phos/native",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        HandleMethodCall(call, std::move(result));
      });

  worker_ = std::thread([this]() { WorkerLoop(); });
}

PhosBridge::~PhosBridge() {
  StopWorker();
  if (texture_registrar_) {
    for (auto& slot : slots_) {
      if (slot.texture_id >= 0) {
        texture_registrar_->UnregisterTexture(slot.texture_id);
        slot.texture_id = -1;
      }
    }
  }
  channel_.reset();
}

void PhosBridge::StopWorker() {
  {
    std::lock_guard<std::mutex> lk(job_mutex_);
    stopping_ = true;
  }
  job_cv_.notify_one();
  if (worker_.joinable()) worker_.join();
}

bool PhosBridge::EnsureEngineDllLoaded() {
  std::lock_guard<std::mutex> lk(dll_mutex_);
  if (render_preview_fn_ != nullptr) return true;

  engine_dll_ = GetModuleHandleW(L"PhosEngine.dll");
  if (!engine_dll_) {
    wchar_t exe_path[MAX_PATH]{};
    GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
    std::filesystem::path base = std::filesystem::path(exe_path).parent_path();
    std::vector<std::filesystem::path> candidates = {
        base / L"PhosEngine.dll",
        base / L"bin" / L"PhosEngine.dll",
        base.parent_path().parent_path().parent_path().parent_path().parent_path().parent_path() /
            L"engine" / L"build" / L"PhosEngine.dll",
    };
    for (const auto& p : candidates) {
      std::error_code ec;
      if (std::filesystem::exists(p, ec) && !ec) {
        engine_dll_ =
            LoadLibraryExW(p.c_str(), nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
        if (!engine_dll_) {
          engine_dll_ = LoadLibraryW(p.c_str());
        }
        if (engine_dll_) break;
      }
    }
  }
  if (!engine_dll_) {
    engine_dll_ = LoadLibraryW(L"PhosEngine.dll");
  }
  if (!engine_dll_) return false;
  render_preview_fn_ = reinterpret_cast<RenderPreviewFn>(
      GetProcAddress(engine_dll_, "phos_render_preview_rgba8"));
  release_image_fn_ = reinterpret_cast<decltype(release_image_fn_)>(
      GetProcAddress(engine_dll_, "phos_image_release"));
  return render_preview_fn_ != nullptr;
}

const FlutterDesktopPixelBuffer* PhosBridge::CopySlotBuffer(int32_t slot) {
  if (slot < 0 || slot >= 2) return nullptr;
  auto& s = slots_[slot];
  std::shared_ptr<FrameBuffer> frame;
  {
    std::lock_guard<std::mutex> lk(s.frame_mutex);
    frame = s.latest_frame;
  }
  if (!frame || frame->width <= 0 || frame->height <= 0 || frame->rgba.empty()) {
    return nullptr;
  }
  auto* holder = new FrameHolder{std::static_pointer_cast<void>(frame)};
  s.pixel_buffer.buffer = frame->rgba.data();
  s.pixel_buffer.width = static_cast<size_t>(frame->width);
  s.pixel_buffer.height = static_cast<size_t>(frame->height);
  s.pixel_buffer.release_callback = ReleasePixelBuffer;
  s.pixel_buffer.release_context = holder;
  return &s.pixel_buffer;
}

void PhosBridge::WorkerLoop() {
  std::vector<uint8_t> scratch;
  scratch.resize(16 * 1024 * 1024);

  while (true) {
    RenderJob job{};
    std::vector<int64_t> retired;
    bool stopping;
    {
      std::unique_lock<std::mutex> lk(job_mutex_);
      job_cv_.wait(lk, [this]() {
        return stopping_ || !retired_images_.empty() ||
               pending_jobs_[0].valid || pending_jobs_[1].valid;
      });
      stopping = stopping_;
      retired.swap(retired_images_);
      if (!stopping && pending_jobs_[0].valid) {
        job = std::move(pending_jobs_[0]);
        pending_jobs_[0].valid = false;
      } else if (!stopping && pending_jobs_[1].valid) {
        job = std::move(pending_jobs_[1]);
        pending_jobs_[1].valid = false;
      }
    }

    for (const auto image : retired) {
      release_image_fn_(reinterpret_cast<void*>(static_cast<uintptr_t>(image)));
    }
    if (stopping) break;
    if (!job.valid) continue;

    RenderCompletion comp{};
    comp.slot = job.slot;
    comp.request_id = job.request_id;

    if (!EnsureEngineDllLoaded() || job.engine_ptr == 0 || job.image_ptr == 0) {
      comp.error = "PhosEngine.dll unavailable";
    } else {
      int32_t out_w = 0;
      int32_t out_h = 0;
      char err_buf[512]{};
      auto invoke = [&]() -> int32_t {
        return render_preview_fn_(
            reinterpret_cast<void*>(static_cast<uintptr_t>(job.engine_ptr)),
            reinterpret_cast<void*>(static_cast<uintptr_t>(job.image_ptr)),
            job.params_json.c_str(),
            job.full_res,
            job.interactive_draft,
            job.crop_mode,
            job.before_original,
            job.lens_compare,
            job.split_comparison,
            job.split_position,
            job.clipping_overlay,
            job.soft_proof_json.empty() ? nullptr : job.soft_proof_json.c_str(),
            job.mask_overlay_id.empty() ? nullptr : job.mask_overlay_id.c_str(),
            &out_w,
            &out_h,
            scratch.data(),
            static_cast<int32_t>(scratch.size()),
            err_buf,
            static_cast<int32_t>(sizeof(err_buf)));
      };

      int32_t rc = invoke();
      if (rc == 3 && out_w > 0 && out_h > 0) {
        const size_t needed =
            static_cast<size_t>(out_w) * static_cast<size_t>(out_h) * 4ULL;
        if (needed <= 512ULL * 1024ULL * 1024ULL) {
          scratch.resize(needed);
          rc = invoke();
        }
      }

      if (rc == 0 && out_w > 0 && out_h > 0) {
        const size_t bytes =
            static_cast<size_t>(out_w) * static_cast<size_t>(out_h) * 4ULL;
        auto frame = std::make_shared<FrameBuffer>();
        frame->width = out_w;
        frame->height = out_h;
        frame->rgba.assign(scratch.begin(),
                           scratch.begin() + static_cast<ptrdiff_t>(bytes));
        {
          std::lock_guard<std::mutex> lk(slots_[job.slot].frame_mutex);
          slots_[job.slot].latest_frame = std::move(frame);
        }
        if (texture_registrar_ && slots_[job.slot].texture_id >= 0) {
          texture_registrar_->MarkTextureFrameAvailable(
              slots_[job.slot].texture_id);
        }
        comp.width = out_w;
        comp.height = out_h;
      } else {
        comp.error = err_buf[0] ? std::string(err_buf) : "Native render failed";
      }
    }

    {
      std::lock_guard<std::mutex> lk(completion_mutex_);
      completions_.push_back(std::move(comp));
    }
    if (hwnd_) {
      PostMessageW(hwnd_, WM_APP_PHOS_FRAME_READY, 0, 0);
    }
  }
}

void PhosBridge::OnFrameReadyMessage() {
  std::vector<RenderCompletion> ready;
  {
    std::lock_guard<std::mutex> lk(completion_mutex_);
    ready.swap(completions_);
  }
  if (!channel_) return;
  for (const auto& c : ready) {
    flutter::EncodableMap payload;
    payload[flutter::EncodableValue("slot")] = flutter::EncodableValue(c.slot);
    payload[flutter::EncodableValue("width")] = flutter::EncodableValue(c.width);
    payload[flutter::EncodableValue("height")] =
        flutter::EncodableValue(c.height);
    payload[flutter::EncodableValue("requestId")] =
        flutter::EncodableValue(c.request_id);
    payload[flutter::EncodableValue("error")] =
        flutter::EncodableValue(c.error);
    channel_->InvokeMethod(
        "onFrameRendered",
        std::make_unique<flutter::EncodableValue>(std::move(payload)));
  }
}

void PhosBridge::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  const auto* args_map =
      call.arguments()
          ? std::get_if<flutter::EncodableMap>(call.arguments())
          : nullptr;

  if (method == "getTextures") {
    flutter::EncodableMap resp;
    resp[flutter::EncodableValue("mainTextureId")] =
        flutter::EncodableValue(slots_[0].texture_id);
    resp[flutter::EncodableValue("secondaryTextureId")] =
        flutter::EncodableValue(slots_[1].texture_id);
    result->Success(flutter::EncodableValue(std::move(resp)));
    return;
  }

  if (method == "submitRenderFrame" && args_map) {
    int32_t slot = std::clamp(GetInt32Arg(*args_map, "slot", 0), 0, 1);
    RenderJob job{};
    job.valid = true;
    job.slot = slot;
    job.engine_ptr = GetInt64Arg(*args_map, "enginePtr", 0);
    job.image_ptr = GetInt64Arg(*args_map, "imagePtr", 0);
    job.params_json = GetStringArg(*args_map, "paramsJson");
    job.full_res = GetBoolArg(*args_map, "fullRes", false) ? 1 : 0;
    job.interactive_draft =
        GetBoolArg(*args_map, "interactiveDraft", false) ? 1 : 0;
    job.crop_mode = GetBoolArg(*args_map, "cropMode", false) ? 1 : 0;
    job.before_original =
        GetBoolArg(*args_map, "beforeOriginal", false) ? 1 : 0;
    job.lens_compare = GetBoolArg(*args_map, "lensCompare", false) ? 1 : 0;
    job.split_comparison =
        GetBoolArg(*args_map, "splitComparison", false) ? 1 : 0;
    job.split_position =
        static_cast<float>(GetDoubleArg(*args_map, "splitPosition", 0.5));
    job.clipping_overlay = GetInt32Arg(*args_map, "clippingOverlay", 0);
    job.soft_proof_json = GetStringArg(*args_map, "softProofJson");
    job.mask_overlay_id = GetStringArg(*args_map, "maskOverlayId");
    job.request_id = GetInt64Arg(*args_map, "requestId", 0);

    {
      std::lock_guard<std::mutex> lk(job_mutex_);
      if (stopping_) {
        result->Success(flutter::EncodableValue(false));
        return;
      }
      pending_jobs_[slot] = std::move(job);
    }
    job_cv_.notify_one();
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "retireRenderImage" && args_map) {
    const auto image = GetInt64Arg(*args_map, "imagePtr", 0);
    bool accepted = false;
    if (image != 0 && EnsureEngineDllLoaded() && release_image_fn_) {
      std::lock_guard<std::mutex> lk(job_mutex_);
      if (!stopping_) {
        for (auto& pending : pending_jobs_) {
          if (pending.image_ptr == image) pending.valid = false;
        }
        // The render worker releases the image only after its active frame ends.
        retired_images_.push_back(image);
        accepted = true;
      }
    }
    if (accepted) job_cv_.notify_one();
    result->Success(flutter::EncodableValue(accepted));
    return;
  }

  if (method == "stopRenders") {
    StopWorker();
    result->Success();
    return;
  }

  if (method == "clearTexture" && args_map) {
    int32_t slot = std::clamp(GetInt32Arg(*args_map, "slot", 0), 0, 1);
    {
      std::lock_guard<std::mutex> lk(slots_[slot].frame_mutex);
      slots_[slot].latest_frame.reset();
    }
    if (texture_registrar_ && slots_[slot].texture_id >= 0) {
      texture_registrar_->MarkTextureFrameAvailable(slots_[slot].texture_id);
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "startDrag") {
    if (hwnd_) {
      ReleaseCapture();
      SendMessageW(hwnd_, WM_NCLBUTTONDOWN, HTCAPTION, 0);
    }
    result->Success();
    return;
  }

  if (method == "minimize") {
    if (hwnd_) ShowWindow(hwnd_, SW_MINIMIZE);
    result->Success();
    return;
  }

  if (method == "toggleMaximize") {
    if (hwnd_) {
      WINDOWPLACEMENT wp{};
      wp.length = sizeof(wp);
      GetWindowPlacement(hwnd_, &wp);
      ShowWindow(hwnd_,
                 wp.showCmd == SW_MAXIMIZE ? SW_RESTORE : SW_MAXIMIZE);
    }
    result->Success();
    return;
  }

  if (method == "isMaximized") {
    bool is_max = false;
    if (hwnd_) {
      WINDOWPLACEMENT wp{};
      wp.length = sizeof(wp);
      is_max = GetWindowPlacement(hwnd_, &wp) && wp.showCmd == SW_MAXIMIZE;
    }
    result->Success(flutter::EncodableValue(is_max));
    return;
  }

  if (method == "close") {
    if (hwnd_) PostMessageW(hwnd_, WM_CLOSE, 0, 0);
    result->Success();
    return;
  }

  if (method == "setTitle" && args_map) {
    std::wstring title = Utf8ToWide(GetStringArg(*args_map, "title", "Phos"));
    if (hwnd_) SetWindowTextW(hwnd_, title.c_str());
    result->Success();
    return;
  }

  if (method == "setDarkMode" && args_map) {
    BOOL dark = GetBoolArg(*args_map, "dark", true) ? TRUE : FALSE;
    if (hwnd_) {
      DwmSetWindowAttribute(hwnd_, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark,
                            sizeof(dark));
    }
    result->Success();
    return;
  }

  if (method == "pickFolder") {
    std::wstring title =
        args_map ? Utf8ToWide(GetStringArg(*args_map, "title", "Select Folder"))
                 : L"Select Folder";
    std::string chosen = PickFolderDialog(hwnd_, title);
    result->Success(flutter::EncodableValue(chosen));
    return;
  }

  if (method == "pickFiles") {
    std::wstring title =
        args_map ? Utf8ToWide(GetStringArg(*args_map, "title", "Select Files"))
                 : L"Select Files";
    bool multi = args_map ? GetBoolArg(*args_map, "multiple", true) : true;
    auto filters = args_map ? ParseFilters(*args_map)
                            : std::vector<std::pair<std::wstring, std::wstring>>{};
    auto chosen = PickFilesDialog(hwnd_, title, filters, multi);
    flutter::EncodableList list;
    list.reserve(chosen.size());
    for (auto& s : chosen) list.emplace_back(std::move(s));
    result->Success(flutter::EncodableValue(std::move(list)));
    return;
  }

  if (method == "saveFile" && args_map) {
    std::wstring title = Utf8ToWide(GetStringArg(*args_map, "title", "Export Photo"));
    std::wstring def_name =
        Utf8ToWide(GetStringArg(*args_map, "defaultName", "output.jpg"));
    std::wstring def_ext = Utf8ToWide(GetStringArg(*args_map, "defaultExt", "jpg"));
    auto filters = ParseFilters(*args_map);
    std::string chosen =
        SaveFileDialog(hwnd_, title, def_name, def_ext, filters);
    result->Success(flutter::EncodableValue(chosen));
    return;
  }

  if (method == "revealInExplorer" && args_map) {
    std::wstring path = Utf8ToWide(GetStringArg(*args_map, "path"));
    if (!path.empty()) {
      std::wstring arg = L"/select,\"" + path + L"\"";
      ShellExecuteW(hwnd_, L"open", L"explorer.exe", arg.c_str(), nullptr,
                    SW_SHOWNORMAL);
    }
    result->Success();
    return;
  }

  result->NotImplemented();
}
