#pragma once
#include "gpu/d3d11_context.h"
#include "gpu/shader_uniforms.h"

namespace phos::gpu {

class SwapChainPresenter {
public:
    explicit SwapChainPresenter(D3D11Context& ctx) : ctx_(ctx) {}
    ~SwapChainPresenter();

    bool initialize(int width, int height, bool preferHdr);
    bool resize(int width, int height, float scaleX, float scaleY);
    bool present(const GpuTexture& canvasTex, float normRectX, float normRectY, float normRectW, float normRectH,
                 bool edrEnabled, float sdrWhiteNitsRatio);

    IDXGISwapChain1* dxgiSwapChain() const { return swapChain_.Get(); }
    bool isHdrScrgb() const { return isHdrScrgb_; }

private:
    bool createRtv();

    D3D11Context& ctx_;
    ComPtr<IDXGISwapChain1> swapChain_;
    ComPtr<ID3D11RenderTargetView> rtv_;
    ComPtr<ID3D11Buffer> presentCb_;
    int width_ = 1;
    int height_ = 1;
    DXGI_FORMAT format_ = DXGI_FORMAT_B8G8R8A8_UNORM;
    bool isHdrScrgb_ = false;
};

} // namespace phos::gpu
