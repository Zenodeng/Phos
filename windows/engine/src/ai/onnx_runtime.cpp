#include <windows.h>
#include "ai/onnx_runtime.h"

#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <unordered_map>

namespace phos::ai {

namespace {

using AttachDirectMl = OrtStatus* (ORT_API_CALL*)(OrtSessionOptions*, int);

struct SessionEntry {
    long long mtime = 0;
    std::unique_ptr<Ort::Session> session;
};

class Runtime {
public:
    Runtime() {
        HMODULE engine = GetModuleHandleW(L"PhosEngine.dll");
        std::wstring name(32768, L'\0');
        const DWORD length = GetModuleFileNameW(engine, name.data(), static_cast<DWORD>(name.size()));
        if (length == 0 || length >= name.size()) throw std::runtime_error("Could not locate the ONNX Runtime directory");
        name.resize(length);
        const auto dll = std::filesystem::path(name).parent_path() / L"onnxruntime.dll";
        module_ = LoadLibraryExW(dll.c_str(), nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
        if (!module_) throw std::runtime_error("ONNX Runtime is unavailable");

        try {
            const auto entry = reinterpret_cast<decltype(&OrtGetApiBase)>(GetProcAddress(module_, "OrtGetApiBase"));
            const OrtApi* api = entry ? entry()->GetApi(ORT_API_VERSION) : nullptr;
            if (!api) throw std::runtime_error("ONNX Runtime API version mismatch");
            Ort::InitApi(api);
            attachDml = reinterpret_cast<AttachDirectMl>(GetProcAddress(module_, "OrtSessionOptionsAppendExecutionProvider_DML"));
            env.emplace(ORT_LOGGING_LEVEL_ERROR, "Phos");
        } catch (...) {
            env.reset();
            FreeLibrary(module_);
            throw;
        }
    }

    ~Runtime() {
        {
            std::lock_guard<std::mutex> lk(sessionMutex);
            sessions.clear();
        }
        env.reset();
        if (module_) FreeLibrary(module_);
    }

    std::optional<Ort::Env> env;
    AttachDirectMl attachDml = nullptr;
    std::mutex sessionMutex;
    std::unordered_map<std::string, SessionEntry> sessions;

private:
    HMODULE module_ = nullptr;
};

Runtime& sharedRuntime() {
    static Runtime runtime;
    return runtime;
}

Ort::Session createSessionLocked(Runtime& runtime, const std::filesystem::path& model, bool useDirectMl) {
    Ort::SessionOptions options;
    options.SetExecutionMode(ORT_SEQUENTIAL);
    options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
    if (useDirectMl) {
        if (!runtime.attachDml) throw std::runtime_error("The DirectML provider is unavailable");
        options.DisableMemPattern();
        Ort::ThrowOnError(runtime.attachDml(options, 0));
    }
    return Ort::Session(*runtime.env, model.c_str(), options);
}

} // namespace

Ort::Session openOnnxSession(const std::filesystem::path& model, bool useDirectMl) {
    auto& runtime = sharedRuntime();
    return createSessionLocked(runtime, model, useDirectMl);
}

CachedOnnxSession acquireOnnxSession(const std::filesystem::path& model, bool useDirectMl) {
    auto& runtime = sharedRuntime();
    std::unique_lock<std::mutex> lock(runtime.sessionMutex);
    std::error_code ec;
    const auto wt = std::filesystem::last_write_time(model, ec);
    const long long mtime = ec ? 0LL : static_cast<long long>(wt.time_since_epoch().count());
    const auto u8 = model.u8string();
    std::string key(reinterpret_cast<const char*>(u8.data()), u8.size());
    key += useDirectMl ? "|dml" : "|cpu";

    auto it = runtime.sessions.find(key);
    if (it != runtime.sessions.end() && it->second.mtime == mtime && it->second.session) {
        return CachedOnnxSession{std::move(lock), it->second.session.get()};
    }

    // Cap cached sessions to prevent excess VRAM residency when switching many models
    if (runtime.sessions.size() >= 6) {
        runtime.sessions.clear();
    }
    auto created = std::make_unique<Ort::Session>(createSessionLocked(runtime, model, useDirectMl));
    Ort::Session* ptr = created.get();
    runtime.sessions[key] = SessionEntry{mtime, std::move(created)};
    return CachedOnnxSession{std::move(lock), ptr};
}

} // namespace phos::ai
