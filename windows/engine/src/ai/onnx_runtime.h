#pragma once

#define ORT_API_MANUAL_INIT
#include <onnxruntime_cxx_api.h>
#include <filesystem>
#include <mutex>

namespace phos::ai {

struct CachedOnnxSession {
    std::unique_lock<std::mutex> lock;
    Ort::Session* session = nullptr;
    Ort::Session& operator*() const { return *session; }
    Ort::Session* operator->() const { return session; }
};

Ort::Session openOnnxSession(const std::filesystem::path& model, bool useDirectMl);
CachedOnnxSession acquireOnnxSession(const std::filesystem::path& model, bool useDirectMl);

} // namespace phos::ai
