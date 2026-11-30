#include "gpu/d3d11_context.h"
#include "core/half_float.h"
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <fstream>

namespace phos::gpu {

static float halfToFloat(uint16_t h) {
    uint32_t sign = (static_cast<uint32_t>(h & 0x8000u)) << 16;
    uint32_t exp = (h >> 10) & 0x1Fu;
    uint32_t mant = h & 0x3FFu;
    uint32_t out = 0;
    if (exp == 0) {
        if (mant == 0) {
            out = sign;
        } else {
            exp = 1;
            while ((mant & 0x400u) == 0) {
                mant <<= 1;
                --exp;
            }
            mant &= 0x3FFu;
            out = sign | ((exp + (127 - 15)) << 23) | (mant << 13);
        }
    } else if (exp == 31) {
        out = sign | 0x7F800000u | (mant << 13);
    } else {
        out = sign | ((exp + (127 - 15)) << 23) | (mant << 13);
    }
    float res = 0.0f;
    std::memcpy(&res, &out, sizeof(res));
    return res;
}

bool D3D11Context::initialize(const std::filesystem::path& shaderDir, std::string& outError) {
    shaderDir_ = shaderDir;

    HRESULT hr = CreateDXGIFactory1(IID_PPV_ARGS(&factory_));
    if (FAILED(hr)) {
        outError = "CreateDXGIFactory1 failed";
        return false;
    }

    // Prefer high-performance hardware adapter (e.g., AMD Radeon 880M) over Microsoft Basic Render Driver
    ComPtr<IDXGIAdapter1> chosen;
    ComPtr<IDXGIFactory6> factory6;
    if (SUCCEEDED(factory_.As(&factory6))) {
        for (UINT idx = 0;; ++idx) {
            ComPtr<IDXGIAdapter1> cand;
            if (factory6->EnumAdapterByGpuPreference(idx, DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE, IID_PPV_ARGS(&cand)) == DXGI_ERROR_NOT_FOUND)
                break;
            DXGI_ADAPTER_DESC1 desc{};
            cand->GetDesc1(&desc);
            if (desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) continue;
            chosen = cand;
            break;
        }
    }

    UINT createFlags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
    D3D_FEATURE_LEVEL levels[] = { D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0 };
    D3D_FEATURE_LEVEL actualLevel = D3D_FEATURE_LEVEL_11_0;

    if (chosen) {
        hr = D3D11CreateDevice(chosen.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr, createFlags,
                               levels, 2, D3D11_SDK_VERSION, &device_, &actualLevel, &context_);
    } else {
        hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, createFlags,
                               levels, 2, D3D11_SDK_VERSION, &device_, &actualLevel, &context_);
    }

    if (FAILED(hr)) {
        hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_WARP, nullptr, createFlags,
                               levels, 2, D3D11_SDK_VERSION, &device_, &actualLevel, &context_);
    }

    if (FAILED(hr) || !device_ || !context_) {
        outError = "D3D11CreateDevice failed";
        return false;
    }

    ComPtr<IDXGIDevice> dxgiDev;
    if (SUCCEEDED(device_.As(&dxgiDev))) {
        ComPtr<IDXGIAdapter> adp;
        if (SUCCEEDED(dxgiDev->GetAdapter(&adp))) {
            DXGI_ADAPTER_DESC desc{};
            adp->GetDesc(&desc);
            int n = WideCharToMultiByte(CP_UTF8, 0, desc.Description, -1, nullptr, 0, nullptr, nullptr);
            if (n > 1) {
                adapterName_.resize(static_cast<size_t>(n - 1));
                WideCharToMultiByte(CP_UTF8, 0, desc.Description, -1, adapterName_.data(), n, nullptr, nullptr);
            }
        }
    }

    D3D11_SAMPLER_DESC samp{};
    samp.Filter = D3D11_FILTER_MIN_MAG_MIP_LINEAR;
    samp.AddressU = D3D11_TEXTURE_ADDRESS_CLAMP;
    samp.AddressV = D3D11_TEXTURE_ADDRESS_CLAMP;
    samp.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;
    samp.MaxLOD = D3D11_FLOAT32_MAX;
    hr = device_->CreateSamplerState(&samp, &linearClamp_);
    if (FAILED(hr)) {
        outError = "CreateSamplerState failed";
        return false;
    }

    return true;
}

void D3D11Context::shutdown() {
    clearTexturePool();
    std::lock_guard<std::mutex> lk(cacheMutex_);
    csCache_.clear();
    vsCache_.clear();
    psCache_.clear();
    linearClamp_.Reset();
    context_.Reset();
    device_.Reset();
    factory_.Reset();
}

size_t D3D11Context::bytesPerPixel(DXGI_FORMAT fmt) {
    switch (fmt) {
        case DXGI_FORMAT_R32G32B32A32_FLOAT: return 16;
        case DXGI_FORMAT_R16G16B16A16_FLOAT: return 8;
        case DXGI_FORMAT_R8G8B8A8_UNORM:
        case DXGI_FORMAT_B8G8R8A8_UNORM: return 4;
        default: return 8;
    }
}

bool D3D11Context::borrowTexture2D(int width, int height, DXGI_FORMAT fmt, GpuTexture& outTex) {
    if (!device_ || width <= 0 || height <= 0) return false;
    PoolKey key{width, height, fmt};
    const size_t bytes = static_cast<size_t>(width) * static_cast<size_t>(height) * bytesPerPixel(fmt);
    {
        std::lock_guard<std::mutex> lk(cacheMutex_);
        auto it = texturePool_.find(key);
        if (it != texturePool_.end() && !it->second.empty()) {
            outTex = std::move(it->second.back());
            it->second.pop_back();
            if (it->second.empty()) texturePool_.erase(it);
            if (pooledCount_ > 0) --pooledCount_;
            pooledBytes_ = pooledBytes_ >= bytes ? (pooledBytes_ - bytes) : 0;
            outTex.pooled = true;
            return true;
        }
    }
    if (!createTexture2D(width, height, fmt, true, true, outTex)) return false;
    outTex.pooled = true;
    return true;
}

void D3D11Context::recycleTexture2D(GpuTexture&& tex) {
    if (!tex.pooled || !tex.texture || !tex.uav || !tex.srv || tex.width <= 0 || tex.height <= 0) return;
    tex.pooled = false;
    const size_t bytes = static_cast<size_t>(tex.width) * static_cast<size_t>(tex.height) * bytesPerPixel(tex.format);
    if (bytes == 0 || bytes > kMaxSinglePooledBytes) return;
    PoolKey key{tex.width, tex.height, tex.format};
    std::lock_guard<std::mutex> lk(cacheMutex_);
    if (pooledCount_ < kMaxPooledTextures && pooledBytes_ + bytes <= kMaxPooledBytes) {
        texturePool_[key].push_back(std::move(tex));
        ++pooledCount_;
        pooledBytes_ += bytes;
    }
}

void D3D11Context::clearTexturePool() {
    std::lock_guard<std::mutex> lk(cacheMutex_);
    texturePool_.clear();
    pooledCount_ = 0;
    pooledBytes_ = 0;
}

size_t D3D11Context::pooledTextureCount() const {
    std::lock_guard<std::mutex> lk(cacheMutex_);
    return pooledCount_;
}

size_t D3D11Context::pooledTextureBytes() const {
    std::lock_guard<std::mutex> lk(cacheMutex_);
    return pooledBytes_;
}

bool D3D11Context::loadShaderBlob(const std::string& csoName, std::vector<uint8_t>& outBytes) {
    auto p = shaderDir_ / (csoName + ".cso");
    std::ifstream ifs(p, std::ios::binary | std::ios::ate);
    if (!ifs) return false;
    auto sz = ifs.tellg();
    if (sz <= 0) return false;
    outBytes.resize(static_cast<size_t>(sz));
    ifs.seekg(0);
    ifs.read(reinterpret_cast<char*>(outBytes.data()), sz);
    return ifs.good();
}

ID3D11ComputeShader* D3D11Context::getComputeShader(const std::string& name) {
    std::lock_guard<std::mutex> lk(cacheMutex_);
    auto it = csCache_.find(name);
    if (it != csCache_.end()) return it->second.Get();
    if (!device_) return nullptr;

    std::vector<uint8_t> bytes;
    if (!loadShaderBlob(name, bytes)) return nullptr;

    ComPtr<ID3D11ComputeShader> cs;
    if (FAILED(device_->CreateComputeShader(bytes.data(), bytes.size(), nullptr, &cs))) {
        return nullptr;
    }
    auto* ptr = cs.Get();
    csCache_[name] = std::move(cs);
    return ptr;
}

ID3D11VertexShader* D3D11Context::getVertexShader(const std::string& name) {
    std::lock_guard<std::mutex> lk(cacheMutex_);
    auto it = vsCache_.find(name);
    if (it != vsCache_.end()) return it->second.Get();
    if (!device_) return nullptr;

    std::vector<uint8_t> bytes;
    if (!loadShaderBlob(name, bytes)) return nullptr;

    ComPtr<ID3D11VertexShader> vs;
    if (FAILED(device_->CreateVertexShader(bytes.data(), bytes.size(), nullptr, &vs))) {
        return nullptr;
    }
    auto* ptr = vs.Get();
    vsCache_[name] = std::move(vs);
    return ptr;
}

ID3D11PixelShader* D3D11Context::getPixelShader(const std::string& name) {
    std::lock_guard<std::mutex> lk(cacheMutex_);
    auto it = psCache_.find(name);
    if (it != psCache_.end()) return it->second.Get();
    if (!device_) return nullptr;

    std::vector<uint8_t> bytes;
    if (!loadShaderBlob(name, bytes)) return nullptr;

    ComPtr<ID3D11PixelShader> ps;
    if (FAILED(device_->CreatePixelShader(bytes.data(), bytes.size(), nullptr, &ps))) {
        return nullptr;
    }
    auto* ptr = ps.Get();
    psCache_[name] = std::move(ps);
    return ptr;
}

bool D3D11Context::createTexture2D(int width, int height, DXGI_FORMAT fmt, bool uav, bool srv, GpuTexture& outTex) {
    if (!device_ || width <= 0 || height <= 0) return false;
    outTex = GpuTexture{};
    outTex.width = width;
    outTex.height = height;
    outTex.format = fmt;

    D3D11_TEXTURE2D_DESC desc{};
    desc.Width = static_cast<UINT>(width);
    desc.Height = static_cast<UINT>(height);
    desc.MipLevels = 1;
    desc.ArraySize = 1;
    desc.Format = fmt;
    desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = (srv ? D3D11_BIND_SHADER_RESOURCE : 0) | (uav ? D3D11_BIND_UNORDERED_ACCESS : 0);

    if (FAILED(device_->CreateTexture2D(&desc, nullptr, &outTex.texture))) return false;
    if (srv && FAILED(device_->CreateShaderResourceView(outTex.texture.Get(), nullptr, &outTex.srv))) return false;
    if (uav && FAILED(device_->CreateUnorderedAccessView(outTex.texture.Get(), nullptr, &outTex.uav))) return false;
    return true;
}

bool D3D11Context::uploadRGBA32FToRGBA16F(int width, int height, const float* rgba32f, GpuTexture& outTex) {
    if (!device_ || !rgba32f || width <= 0 || height <= 0) return false;
    outTex = GpuTexture{};
    outTex.width = width;
    outTex.height = height;
    outTex.format = DXGI_FORMAT_R16G16B16A16_FLOAT;

    const size_t total = static_cast<size_t>(width) * static_cast<size_t>(height) * 4;
    std::vector<uint16_t> halfBuf(total);
    const ptrdiff_t n = static_cast<ptrdiff_t>(total);
#pragma omp parallel for if(n >= 262144) schedule(static)
    for (ptrdiff_t i = 0; i < n; ++i) {
        halfBuf[static_cast<size_t>(i)] = floatToHalf(rgba32f[i]);
    }

    D3D11_TEXTURE2D_DESC desc{};
    desc.Width = static_cast<UINT>(width);
    desc.Height = static_cast<UINT>(height);
    desc.MipLevels = 1;
    desc.ArraySize = 1;
    desc.Format = DXGI_FORMAT_R16G16B16A16_FLOAT;
    desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS;

    D3D11_SUBRESOURCE_DATA init{};
    init.pSysMem = halfBuf.data();
    init.SysMemPitch = static_cast<UINT>(width) * 4 * sizeof(uint16_t);

    if (FAILED(device_->CreateTexture2D(&desc, &init, &outTex.texture))) return false;
    if (FAILED(device_->CreateShaderResourceView(outTex.texture.Get(), nullptr, &outTex.srv))) return false;
    if (FAILED(device_->CreateUnorderedAccessView(outTex.texture.Get(), nullptr, &outTex.uav))) return false;
    return true;
}

bool D3D11Context::readHalfTextureRed(const GpuTexture& tex, int x, int y, float& red) {
    if (!device_ || !context_ || !tex.texture || x < 0 || y < 0 || x >= tex.width || y >= tex.height) return false;
    D3D11_TEXTURE2D_DESC desc{};
    tex.texture->GetDesc(&desc);
    if (desc.Format != DXGI_FORMAT_R16G16B16A16_FLOAT) return false;
    desc.Width = desc.Height = 1;
    desc.Usage = D3D11_USAGE_STAGING;
    desc.BindFlags = desc.MiscFlags = 0;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    ComPtr<ID3D11Texture2D> staging;
    if (FAILED(device_->CreateTexture2D(&desc, nullptr, &staging))) return false;
    const UINT left = static_cast<UINT>(x), top = static_cast<UINT>(y);
    const D3D11_BOX pixel{left, top, 0, left + 1, top + 1, 1};
    context_->CopySubresourceRegion(staging.Get(), 0, 0, 0, 0, tex.texture.Get(), 0, &pixel);
    D3D11_MAPPED_SUBRESOURCE map{};
    if (FAILED(context_->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &map))) return false;
    red = halfToFloat(*static_cast<const uint16_t*>(map.pData));
    context_->Unmap(staging.Get(), 0);
    return true;
}

bool D3D11Context::downloadTextureRegionToRGBA32F(const GpuTexture& tex, int x, int y, int rw, int rh, std::vector<float>& outRgba32f) {
    if (!device_ || !context_ || !tex.texture || tex.width <= 0 || tex.height <= 0 || rw <= 0 || rh <= 0) return false;
    int x0 = std::clamp(x, 0, tex.width - 1);
    int y0 = std::clamp(y, 0, tex.height - 1);
    int x1 = std::clamp(x + rw, x0 + 1, tex.width);
    int y1 = std::clamp(y + rh, y0 + 1, tex.height);
    int w = x1 - x0;
    int h = y1 - y0;

    D3D11_TEXTURE2D_DESC desc{};
    tex.texture->GetDesc(&desc);
    desc.Width = static_cast<UINT>(w);
    desc.Height = static_cast<UINT>(h);
    desc.MipLevels = 1;
    desc.ArraySize = 1;
    desc.Usage = D3D11_USAGE_STAGING;
    desc.BindFlags = 0;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    desc.MiscFlags = 0;

    ComPtr<ID3D11Texture2D> staging;
    if (FAILED(device_->CreateTexture2D(&desc, nullptr, &staging))) return false;
    D3D11_BOX box{static_cast<UINT>(x0), static_cast<UINT>(y0), 0u, static_cast<UINT>(x1), static_cast<UINT>(y1), 1u};
    context_->CopySubresourceRegion(staging.Get(), 0, 0, 0, 0, tex.texture.Get(), 0, &box);

    D3D11_MAPPED_SUBRESOURCE mapped{};
    if (FAILED(context_->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &mapped))) return false;

    outRgba32f.resize(static_cast<size_t>(w) * static_cast<size_t>(h) * 4);
    const uint8_t* rowPtr = static_cast<const uint8_t*>(mapped.pData);

    if (desc.Format == DXGI_FORMAT_R16G16B16A16_FLOAT) {
        for (int row = 0; row < h; ++row) {
            const uint16_t* srcRow = reinterpret_cast<const uint16_t*>(rowPtr + static_cast<size_t>(row) * mapped.RowPitch);
            float* dstRow = outRgba32f.data() + static_cast<size_t>(row) * w * 4;
            for (int i = 0; i < w * 4; ++i) dstRow[i] = halfToFloat(srcRow[i]);
        }
    } else if (desc.Format == DXGI_FORMAT_R32G32B32A32_FLOAT) {
        for (int row = 0; row < h; ++row) {
            const float* srcRow = reinterpret_cast<const float*>(rowPtr + static_cast<size_t>(row) * mapped.RowPitch);
            float* dstRow = outRgba32f.data() + static_cast<size_t>(row) * w * 4;
            std::memcpy(dstRow, srcRow, static_cast<size_t>(w) * 4 * sizeof(float));
        }
    } else {
        context_->Unmap(staging.Get(), 0);
        return false;
    }

    context_->Unmap(staging.Get(), 0);
    return true;
}

bool D3D11Context::downloadTextureToRGBA32F(const GpuTexture& tex, std::vector<float>& outRgba32f) {
    if (!device_ || !context_ || !tex.texture || tex.width <= 0 || tex.height <= 0) return false;

    D3D11_TEXTURE2D_DESC desc{};
    tex.texture->GetDesc(&desc);
    desc.Usage = D3D11_USAGE_STAGING;
    desc.BindFlags = 0;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    desc.MiscFlags = 0;

    ComPtr<ID3D11Texture2D> staging;
    if (FAILED(device_->CreateTexture2D(&desc, nullptr, &staging))) return false;
    context_->CopyResource(staging.Get(), tex.texture.Get());

    D3D11_MAPPED_SUBRESOURCE mapped{};
    if (FAILED(context_->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &mapped))) return false;

    outRgba32f.resize(static_cast<size_t>(tex.width) * static_cast<size_t>(tex.height) * 4);
    const uint8_t* rowPtr = static_cast<const uint8_t*>(mapped.pData);

    if (desc.Format == DXGI_FORMAT_R16G16B16A16_FLOAT) {
        const int h = tex.height;
        const int rowElems = tex.width * 4;
#pragma omp parallel for if(static_cast<size_t>(tex.width) * h >= 65536) schedule(static)
        for (int y = 0; y < h; ++y) {
            const uint16_t* srcRow = reinterpret_cast<const uint16_t*>(rowPtr + static_cast<size_t>(y) * mapped.RowPitch);
            float* dstRow = outRgba32f.data() + static_cast<size_t>(y) * rowElems;
            for (int i = 0; i < rowElems; ++i) {
                dstRow[i] = halfToFloat(srcRow[i]);
            }
        }
    } else if (desc.Format == DXGI_FORMAT_R32G32B32A32_FLOAT) {
        for (int y = 0; y < tex.height; ++y) {
            const float* srcRow = reinterpret_cast<const float*>(rowPtr + static_cast<size_t>(y) * mapped.RowPitch);
            float* dstRow = outRgba32f.data() + static_cast<size_t>(y) * tex.width * 4;
            std::memcpy(dstRow, srcRow, static_cast<size_t>(tex.width) * 4 * sizeof(float));
        }
    } else {
        context_->Unmap(staging.Get(), 0);
        return false;
    }

    context_->Unmap(staging.Get(), 0);
    return true;
}

ComPtr<ID3D11Buffer> D3D11Context::createConstantBuffer(UINT byteWidth, const void* initialData) {
    if (!device_) return nullptr;
    UINT aligned = (byteWidth + 15u) & ~15u;
    D3D11_BUFFER_DESC desc{};
    desc.ByteWidth = aligned;
    desc.Usage = D3D11_USAGE_DYNAMIC;
    desc.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;

    D3D11_SUBRESOURCE_DATA init{};
    init.pSysMem = initialData;
    ComPtr<ID3D11Buffer> buf;
    device_->CreateBuffer(&desc, initialData ? &init : nullptr, &buf);
    return buf;
}

void D3D11Context::updateConstantBuffer(ID3D11Buffer* buf, const void* data, UINT byteWidth) {
    if (!context_ || !buf || !data) return;
    D3D11_MAPPED_SUBRESOURCE mapped{};
    if (SUCCEEDED(context_->Map(buf, 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped))) {
        std::memcpy(mapped.pData, data, byteWidth);
        context_->Unmap(buf, 0);
    }
}

ComPtr<ID3D11Buffer> D3D11Context::createStructuredBuffer(UINT elemSize, UINT count, const void* data, ComPtr<ID3D11ShaderResourceView>& outSrv) {
    if (!device_ || count == 0) return nullptr;
    D3D11_BUFFER_DESC desc{};
    desc.ByteWidth = elemSize * count;
    desc.Usage = D3D11_USAGE_IMMUTABLE;
    desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    desc.MiscFlags = D3D11_RESOURCE_MISC_BUFFER_STRUCTURED;
    desc.StructureByteStride = elemSize;

    D3D11_SUBRESOURCE_DATA init{};
    init.pSysMem = data;
    ComPtr<ID3D11Buffer> buf;
    if (FAILED(device_->CreateBuffer(&desc, &init, &buf))) return nullptr;

    D3D11_SHADER_RESOURCE_VIEW_DESC srvDesc{};
    srvDesc.Format = DXGI_FORMAT_UNKNOWN;
    srvDesc.ViewDimension = D3D11_SRV_DIMENSION_BUFFER;
    srvDesc.Buffer.FirstElement = 0;
    srvDesc.Buffer.NumElements = count;
    if (FAILED(device_->CreateShaderResourceView(buf.Get(), &srvDesc, &outSrv))) return nullptr;
    return buf;
}

} // namespace phos::gpu
