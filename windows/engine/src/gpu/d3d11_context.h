#pragma once
#include <d3d11_4.h>
#include <dxgi1_6.h>
#include <wrl/client.h>
#include <filesystem>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace phos::gpu {

using Microsoft::WRL::ComPtr;

struct GpuTexture {
    ComPtr<ID3D11Texture2D> texture;
    ComPtr<ID3D11ShaderResourceView> srv;
    ComPtr<ID3D11UnorderedAccessView> uav;
    int width = 0;
    int height = 0;
    DXGI_FORMAT format = DXGI_FORMAT_R16G16B16A16_FLOAT;
    bool pooled = false;
};

class D3D11Context {
public:
    bool initialize(const std::filesystem::path& shaderDir, std::string& outError);
    void shutdown();

    bool isAvailable() const { return device_ != nullptr && context_ != nullptr; }
    ID3D11Device* device() const { return device_.Get(); }
    ID3D11DeviceContext* context() const { return context_.Get(); }
    IDXGIFactory2* factory() const { return factory_.Get(); }
    const std::string& adapterName() const { return adapterName_; }
    const std::filesystem::path& shaderDir() const { return shaderDir_; }

    ID3D11ComputeShader* getComputeShader(const std::string& name);
    ID3D11VertexShader* getVertexShader(const std::string& name);
    ID3D11PixelShader* getPixelShader(const std::string& name);
    ID3D11SamplerState* linearClampSampler() const { return linearClamp_.Get(); }

    bool createTexture2D(int width, int height, DXGI_FORMAT fmt, bool uav, bool srv, GpuTexture& outTex);
    bool borrowTexture2D(int width, int height, DXGI_FORMAT fmt, GpuTexture& outTex);
    void recycleTexture2D(GpuTexture&& tex);
    void clearTexturePool();
    size_t pooledTextureCount() const;
    size_t pooledTextureBytes() const;

    bool uploadRGBA32FToRGBA16F(int width, int height, const float* rgba32f, GpuTexture& outTex);
    bool readHalfTextureRed(const GpuTexture& tex, int x, int y, float& red);
    bool downloadTextureRegionToRGBA32F(const GpuTexture& tex, int x, int y, int rw, int rh, std::vector<float>& outRgba32f);
    bool downloadTextureToRGBA32F(const GpuTexture& tex, std::vector<float>& outRgba32f);

    ComPtr<ID3D11Buffer> createConstantBuffer(UINT byteWidth, const void* initialData = nullptr);
    void updateConstantBuffer(ID3D11Buffer* buf, const void* data, UINT byteWidth);
    ComPtr<ID3D11Buffer> createStructuredBuffer(UINT elemSize, UINT count, const void* data, ComPtr<ID3D11ShaderResourceView>& outSrv);

    std::mutex& gpuMutex() { return gpuMutex_; }

private:
    struct PoolKey {
        int width = 0;
        int height = 0;
        DXGI_FORMAT format = DXGI_FORMAT_R16G16B16A16_FLOAT;
        bool operator==(const PoolKey&) const = default;
    };
    struct PoolKeyHash {
        size_t operator()(const PoolKey& k) const noexcept {
            return (static_cast<size_t>(k.width) * 73856093u) ^
                   (static_cast<size_t>(k.height) * 19349663u) ^
                   (static_cast<size_t>(k.format) * 83492791u);
        }
    };
    static size_t bytesPerPixel(DXGI_FORMAT fmt);
    bool loadShaderBlob(const std::string& csoName, std::vector<uint8_t>& outBytes);

    std::filesystem::path shaderDir_;
    std::string adapterName_;
    ComPtr<IDXGIFactory2> factory_;
    ComPtr<ID3D11Device> device_;
    ComPtr<ID3D11DeviceContext> context_;
    ComPtr<ID3D11SamplerState> linearClamp_;

    mutable std::mutex cacheMutex_;
    std::mutex gpuMutex_;
    std::unordered_map<std::string, ComPtr<ID3D11ComputeShader>> csCache_;
    std::unordered_map<std::string, ComPtr<ID3D11VertexShader>> vsCache_;
    std::unordered_map<std::string, ComPtr<ID3D11PixelShader>> psCache_;

    static constexpr size_t kMaxPooledTextures = 24;
    static constexpr size_t kMaxPooledBytes = 160u * 1024u * 1024u;
    static constexpr size_t kMaxSinglePooledBytes = 36u * 1024u * 1024u;
    std::unordered_map<PoolKey, std::vector<GpuTexture>, PoolKeyHash> texturePool_;
    size_t pooledCount_ = 0;
    size_t pooledBytes_ = 0;
};

struct ScopedPooledTexture {
    D3D11Context* ctx = nullptr;
    GpuTexture tex;
    ScopedPooledTexture() = default;
    ScopedPooledTexture(D3D11Context& c, GpuTexture t) : ctx(&c), tex(std::move(t)) {}
    ~ScopedPooledTexture() { reset(); }
    ScopedPooledTexture(const ScopedPooledTexture&) = delete;
    ScopedPooledTexture& operator=(const ScopedPooledTexture&) = delete;
    ScopedPooledTexture(ScopedPooledTexture&& o) noexcept : ctx(o.ctx), tex(std::move(o.tex)) { o.ctx = nullptr; }
    ScopedPooledTexture& operator=(ScopedPooledTexture&& o) noexcept {
        if (this != &o) { reset(); ctx = o.ctx; tex = std::move(o.tex); o.ctx = nullptr; }
        return *this;
    }
    void reset() {
        if (ctx && tex.texture) ctx->recycleTexture2D(std::move(tex));
        tex = {};
        ctx = nullptr;
    }
    GpuTexture release() { ctx = nullptr; return std::move(tex); }
};

} // namespace phos::gpu
