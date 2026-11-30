#include "gpu/swapchain_presenter.h"
#include <algorithm>

namespace phos::gpu {

SwapChainPresenter::~SwapChainPresenter() {
    std::lock_guard<std::mutex> lk(ctx_.gpuMutex());
    presentCb_.Reset();
    rtv_.Reset();
    swapChain_.Reset();
}

bool SwapChainPresenter::createRtv() {
    rtv_.Reset();
    if (!swapChain_ || !ctx_.device()) return false;
    ComPtr<ID3D11Texture2D> backBuf;
    if (FAILED(swapChain_->GetBuffer(0, IID_PPV_ARGS(&backBuf)))) return false;
    return SUCCEEDED(ctx_.device()->CreateRenderTargetView(backBuf.Get(), nullptr, &rtv_));
}

bool SwapChainPresenter::initialize(int width, int height, bool preferHdr) {
    if (!ctx_.isAvailable()) return false;
    width_ = std::max(1, width);
    height_ = std::max(1, height);

    DXGI_SWAP_CHAIN_DESC1 desc{};
    desc.Width = static_cast<UINT>(width_);
    desc.Height = static_cast<UINT>(height_);
    desc.Format = preferHdr ? DXGI_FORMAT_R16G16B16A16_FLOAT : DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.Stereo = FALSE;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 2;
    desc.Scaling = DXGI_SCALING_STRETCH;
    desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
    desc.AlphaMode = DXGI_ALPHA_MODE_IGNORE;

    HRESULT hr = ctx_.factory()->CreateSwapChainForComposition(ctx_.device(), &desc, nullptr, &swapChain_);
    if (FAILED(hr) && preferHdr) {
        desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
        preferHdr = false;
        hr = ctx_.factory()->CreateSwapChainForComposition(ctx_.device(), &desc, nullptr, &swapChain_);
    }
    if (FAILED(hr) || !swapChain_) return false;

    isHdrScrgb_ = false;
    format_ = desc.Format;
    if (preferHdr) {
        ComPtr<IDXGISwapChain3> sc3;
        if (SUCCEEDED(swapChain_.As(&sc3))) {
            UINT support = 0;
            if (SUCCEEDED(sc3->CheckColorSpaceSupport(DXGI_COLOR_SPACE_RGB_FULL_G10_NONE_P709, &support))
                && (support & DXGI_SWAP_CHAIN_COLOR_SPACE_SUPPORT_FLAG_PRESENT)) {
                if (SUCCEEDED(sc3->SetColorSpace1(DXGI_COLOR_SPACE_RGB_FULL_G10_NONE_P709))) {
                    isHdrScrgb_ = true;
                }
            }
        }
        if (!isHdrScrgb_) {
            swapChain_.Reset();
            desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
            hr = ctx_.factory()->CreateSwapChainForComposition(ctx_.device(), &desc, nullptr, &swapChain_);
            if (FAILED(hr) || !swapChain_) return false;
            format_ = DXGI_FORMAT_B8G8R8A8_UNORM;
        }
    }

    return createRtv();
}

bool SwapChainPresenter::resize(int width, int height, float scaleX, float scaleY) {
    if (!swapChain_) return false;
    width_ = std::max(1, width);
    height_ = std::max(1, height);

    rtv_.Reset();
    HRESULT hr = swapChain_->ResizeBuffers(2, static_cast<UINT>(width_), static_cast<UINT>(height_), format_, 0);
    if (FAILED(hr)) return false;

    if (scaleX > 0.01f && scaleY > 0.01f) {
        ComPtr<IDXGISwapChain2> sc2;
        if (SUCCEEDED(swapChain_.As(&sc2))) {
            DXGI_MATRIX_3X2_F m{};
            m._11 = 1.0f / scaleX;
            m._22 = 1.0f / scaleY;
            sc2->SetMatrixTransform(&m);
        }
    }
    return createRtv();
}

bool SwapChainPresenter::present(const GpuTexture& canvasTex, float normRectX, float normRectY, float normRectW, float normRectH,
                                 bool edrEnabled, float sdrWhiteNitsRatio) {
    if (!swapChain_ || !rtv_ || !ctx_.isAvailable()) return false;
    auto* vs = ctx_.getVertexShader("swapchain_present_vs");
    auto* ps = ctx_.getPixelShader("swapchain_present_ps");
    if (!vs || !ps) return false;

    PresentUniforms u{};
    u.imageRectNorm = {normRectX, normRectY, normRectW, normRectH};
    u.flags = {edrEnabled ? 1.0f : 0.0f, sdrWhiteNitsRatio, isHdrScrgb_ ? 0.0f : 1.0f, 1.0f};
    if (!presentCb_) {
        presentCb_ = ctx_.createConstantBuffer(sizeof(u), &u);
    } else {
        ctx_.updateConstantBuffer(presentCb_.Get(), &u, sizeof(u));
    }
    if (!presentCb_ || !canvasTex.srv) return false;

    auto* c = ctx_.context();
    D3D11_VIEWPORT vp{};
    vp.Width = static_cast<FLOAT>(width_);
    vp.Height = static_cast<FLOAT>(height_);
    vp.MaxDepth = 1.0f;

    float clearCol[4] = {0.0046f, 0.0046f, 0.0046f, 1.0f};
    c->OMSetRenderTargets(1, rtv_.GetAddressOf(), nullptr);
    c->ClearRenderTargetView(rtv_.Get(), clearCol);
    c->RSSetViewports(1, &vp);
    c->IASetInputLayout(nullptr);
    c->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    c->VSSetShader(vs, nullptr, 0);
    c->PSSetShader(ps, nullptr, 0);
    c->PSSetConstantBuffers(0, 1, presentCb_.GetAddressOf());
    ID3D11SamplerState* samp = ctx_.linearClampSampler();
    c->PSSetSamplers(0, 1, &samp);
    c->PSSetShaderResources(0, 1, canvasTex.srv.GetAddressOf());
    c->Draw(3, 0);

    ID3D11ShaderResourceView* nullSrv = nullptr;
    c->PSSetShaderResources(0, 1, &nullSrv);
    ID3D11RenderTargetView* nullRtv = nullptr;
    c->OMSetRenderTargets(1, &nullRtv, nullptr);

    // Composition flip-discard swap chains are already DWM-vsynced; syncInterval=0 prevents blocking VSync stalls during rapid scrubbing
    HRESULT hr = swapChain_->Present(0, 0);
    return SUCCEEDED(hr);
}

} // namespace phos::gpu
