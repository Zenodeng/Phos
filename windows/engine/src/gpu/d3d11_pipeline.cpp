#include "gpu/d3d11_pipeline.h"
#include <algorithm>
#include <cmath>

namespace phos::gpu {

const std::vector<std::string>& D3D11Pipeline::allKernelNames() {
    static const std::vector<std::string> names = {
        "contrast_agx",
        "gf_pack", "gf_pack_logluma", "gf_pack_darkchannel",
        "gf_box_h", "gf_box_v", "gf_coeff", "gf_apply_mask",
        "local_tone_apply", "dehaze_apply", "edge_detail_apply",
        "curves_grading_apply", "oklch_color_apply", "film_grain_apply",
        "mask_boolean_combine", "clipping_overlay",
        "bokeh_optical_apply", "depth_visualize_overlay",
        "raw_denoise_apply", "super_res_enhance",
        "film_print_expose_density", "film_print_blur_h", "film_print_blur_v",
        "film_print_develop_print", "pre_lut_shaper"
    };
    return names;
}

bool D3D11Pipeline::selfTestAllKernels(std::string& outMissing) {
    outMissing.clear();
    for (const auto& k : allKernelNames()) {
        if (!ctx_.getComputeShader(k)) {
            if (!outMissing.empty()) outMissing += ", ";
            outMissing += k;
        }
    }
    return outMissing.empty();
}

void D3D11Pipeline::unbindCompute() {
    auto* c = ctx_.context();
    ID3D11ShaderResourceView* nullSrvs[4] = {nullptr, nullptr, nullptr, nullptr};
    ID3D11UnorderedAccessView* nullUavs[2] = {nullptr, nullptr};
    ID3D11Buffer* nullCbs[2] = {nullptr, nullptr};
    c->CSSetShaderResources(0, 4, nullSrvs);
    c->CSSetUnorderedAccessViews(0, 2, nullUavs, nullptr);
    c->CSSetConstantBuffers(0, 2, nullCbs);
    c->CSSetShader(nullptr, nullptr, 0);
}

void D3D11Pipeline::dispatch2D(ID3D11ComputeShader* cs, int w, int h) {
    auto* c = ctx_.context();
    c->CSSetShader(cs, nullptr, 0);
    UINT gx = static_cast<UINT>((w + 15) / 16);
    UINT gy = static_cast<UINT>((h + 15) / 16);
    c->Dispatch(gx, gy, 1);
}

bool D3D11Pipeline::runGuidedCoefficients(const GpuTexture& guide, const GpuTexture* target, const std::string& packKernel,
                                          float radius, float eps, bool selfGuided, GpuTexture& outCoeff) {
    int sub = 1;
    if (radius > 28.0f) sub = 4;
    else if (radius > 10.0f) sub = 2;

    int sw = std::max(4, (guide.width + sub - 1) / sub);
    int sh = std::max(4, (guide.height + sub - 1) / sub);
    int subR = std::max(1, static_cast<int>(std::lround(radius / static_cast<float>(sub))));

    auto* pPack = ctx_.getComputeShader(packKernel);
    auto* pBoxH = ctx_.getComputeShader("gf_box_h");
    auto* pBoxV = ctx_.getComputeShader("gf_box_v");
    auto* pCoeff = ctx_.getComputeShader("gf_coeff");
    if (!pPack || !pBoxH || !pBoxV || !pCoeff) return false;

    GpuTexture texA, texB, texMean, texCoeff;
    if (!ctx_.borrowTexture2D(sw, sh, DXGI_FORMAT_R32G32B32A32_FLOAT, texA)) return false;
    ScopedPooledTexture guardA(ctx_, std::move(texA));
    if (!ctx_.borrowTexture2D(sw, sh, DXGI_FORMAT_R32G32B32A32_FLOAT, texB)) return false;
    ScopedPooledTexture guardB(ctx_, std::move(texB));
    if (!ctx_.borrowTexture2D(sw, sh, DXGI_FORMAT_R32G32B32A32_FLOAT, texMean)) return false;
    ScopedPooledTexture guardMean(ctx_, std::move(texMean));
    if (!ctx_.borrowTexture2D(sw, sh, DXGI_FORMAT_R32G32B32A32_FLOAT, texCoeff)) return false;
    ScopedPooledTexture guardCoeff(ctx_, std::move(texCoeff));
    if (!ctx_.borrowTexture2D(sw, sh, DXGI_FORMAT_R32G32B32A32_FLOAT, outCoeff)) return false;

    auto* c = ctx_.context();
    ID3D11SamplerState* samp = ctx_.linearClampSampler();
    c->CSSetSamplers(0, 1, &samp);

    // 1) Pack
    {
        ID3D11ShaderResourceView* srvs[2] = {guide.srv.Get(), target ? target->srv.Get() : guide.srv.Get()};
        c->CSSetShaderResources(0, 2, srvs);
        c->CSSetUnorderedAccessViews(0, 1, guardA.tex.uav.GetAddressOf(), nullptr);
        if (packKernel == "gf_pack") {
            GuidedFilterPackUniforms pu{};
            pu.selfGuided = selfGuided ? 1 : 0;
            auto cb = ctx_.createConstantBuffer(sizeof(pu), &pu);
            c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
            dispatch2D(pPack, sw, sh);
        } else {
            dispatch2D(pPack, sw, sh);
        }
        unbindCompute();
    }

    BoxPassUniforms bu{};
    bu.radius = subR;
    auto cbBox = ctx_.createConstantBuffer(sizeof(bu), &bu);

    // 2) Mean(I, p, II, Ip)
    c->CSSetShaderResources(0, 1, guardA.tex.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, guardB.tex.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cbBox.GetAddressOf());
    dispatch2D(pBoxH, sw, sh);
    unbindCompute();

    c->CSSetShaderResources(0, 1, guardB.tex.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, guardMean.tex.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cbBox.GetAddressOf());
    dispatch2D(pBoxV, sw, sh);
    unbindCompute();

    // 3) Coeff(a, b)
    GuidedCoeffUniforms cu{};
    cu.eps = eps;
    auto cbCoeff = ctx_.createConstantBuffer(sizeof(cu), &cu);
    c->CSSetShaderResources(0, 1, guardMean.tex.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, guardCoeff.tex.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cbCoeff.GetAddressOf());
    dispatch2D(pCoeff, sw, sh);
    unbindCompute();

    // 4) Mean(a, b)
    c->CSSetShaderResources(0, 1, guardCoeff.tex.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, guardB.tex.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cbBox.GetAddressOf());
    dispatch2D(pBoxH, sw, sh);
    unbindCompute();

    c->CSSetShaderResources(0, 1, guardB.tex.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, outCoeff.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cbBox.GetAddressOf());
    dispatch2D(pBoxV, sw, sh);
    unbindCompute();

    return true;
}

bool D3D11Pipeline::dispatchContrastAgX(const GpuTexture& src, GpuTexture& dst, const ContrastAgXUniforms& u) {
    auto* cs = ctx_.getComputeShader("contrast_agx");
    if (!cs) return false;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    c->CSSetShaderResources(0, 1, src.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchLocalTone(const GpuTexture& src, GpuTexture& dst, float highlights, float shadows, float whites, float blacks, float radius) {
    auto* cs = ctx_.getComputeShader("local_tone_apply");
    if (!cs) return false;
    ScopedPooledTexture coeffGuard;
    const GpuTexture* coeffPtr = &src;
    if (std::abs(highlights) > 1e-4f || std::abs(shadows) > 1e-4f) {
        GpuTexture coeff;
        if (!runGuidedCoefficients(src, nullptr, "gf_pack_logluma", radius, 0.0025f, true, coeff)) return false;
        coeffGuard = ScopedPooledTexture(ctx_, std::move(coeff));
        coeffPtr = &coeffGuard.tex;
    }
    LocalToneUniforms u{};
    u.highlights = highlights;
    u.shadows = shadows;
    u.whites = whites;
    u.blacks = blacks;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    ID3D11SamplerState* samp = ctx_.linearClampSampler();
    ID3D11ShaderResourceView* srvs[2] = {src.srv.Get(), coeffPtr->srv.Get()};
    c->CSSetSamplers(0, 1, &samp);
    c->CSSetShaderResources(0, 2, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchDehaze(const GpuTexture& src, GpuTexture& dst, float amount, float radius) {
    auto* cs = ctx_.getComputeShader("dehaze_apply");
    if (!cs) return false;
    GpuTexture coeff;
    if (!runGuidedCoefficients(src, nullptr, "gf_pack_darkchannel", radius, 0.004f, true, coeff)) return false;
    ScopedPooledTexture coeffGuard(ctx_, std::move(coeff));
    DehazeUniforms u{};
    u.amount = amount;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    ID3D11SamplerState* samp = ctx_.linearClampSampler();
    ID3D11ShaderResourceView* srvs[2] = {src.srv.Get(), coeffGuard.tex.srv.Get()};
    c->CSSetSamplers(0, 1, &samp);
    c->CSSetShaderResources(0, 2, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchEdgeDetail(const GpuTexture& src, GpuTexture& dst, float clarity, float texture, float clarityRadius, float textureRadius) {
    auto* cs = ctx_.getComputeShader("edge_detail_apply");
    if (!cs) return false;
    ScopedPooledTexture cGuard, tGuard;
    const GpuTexture* cPtr = &src;
    const GpuTexture* tPtr = &src;
    if (std::abs(clarity) > 1e-4f) {
        GpuTexture cCoeff;
        if (!runGuidedCoefficients(src, nullptr, "gf_pack", clarityRadius, 0.018f, true, cCoeff)) return false;
        cGuard = ScopedPooledTexture(ctx_, std::move(cCoeff));
        cPtr = &cGuard.tex;
    }
    if (std::abs(texture) > 1e-4f) {
        GpuTexture tCoeff;
        if (!runGuidedCoefficients(src, nullptr, "gf_pack", textureRadius, 0.008f, true, tCoeff)) return false;
        tGuard = ScopedPooledTexture(ctx_, std::move(tCoeff));
        tPtr = &tGuard.tex;
    }
    EdgeDetailUniforms u{};
    u.clarity = clarity;
    u.texture = texture;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    ID3D11SamplerState* samp = ctx_.linearClampSampler();
    ID3D11ShaderResourceView* srvs[3] = {src.srv.Get(), cPtr->srv.Get(), tPtr->srv.Get()};
    c->CSSetSamplers(0, 1, &samp);
    c->CSSetShaderResources(0, 3, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchCurvesGrading(const GpuTexture& src, GpuTexture& dst, const CurvesGradingUniforms& u, const float* luts5x256) {
    auto* cs = ctx_.getComputeShader("curves_grading_apply");
    if (!cs) return false;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    ComPtr<ID3D11ShaderResourceView> lutSrv;
    auto lutBuf = ctx_.createStructuredBuffer(sizeof(float), 5 * 256, luts5x256, lutSrv);
    if (!lutBuf) return false;

    auto* c = ctx_.context();
    ID3D11ShaderResourceView* srvs[2] = {src.srv.Get(), lutSrv.Get()};
    c->CSSetShaderResources(0, 2, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchOKLCHColor(const GpuTexture& src, GpuTexture& dst, const OKLCHColorUniforms& u, const std::vector<PointColorUniform>& points) {
    auto* cs = ctx_.getComputeShader("oklch_color_apply");
    if (!cs) return false;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    PointColorUniform dummy{};
    const PointColorUniform* ptr = points.empty() ? &dummy : points.data();
    UINT count = points.empty() ? 1u : static_cast<UINT>(points.size());
    ComPtr<ID3D11ShaderResourceView> ptSrv;
    auto ptBuf = ctx_.createStructuredBuffer(sizeof(PointColorUniform), count, ptr, ptSrv);
    if (!ptBuf) return false;

    auto* c = ctx_.context();
    ID3D11ShaderResourceView* srvs[2] = {src.srv.Get(), ptSrv.Get()};
    c->CSSetShaderResources(0, 2, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchFilmGrain(const GpuTexture& src, GpuTexture& dst, const FilmGrainUniforms& u) {
    auto* cs = ctx_.getComputeShader("film_grain_apply");
    if (!cs) return false;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    c->CSSetShaderResources(0, 1, src.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchMaskShape(const GpuTexture& image, GpuTexture& dst, const MaskShapeUniforms& u,
                                     const GpuTexture* brush) {
    auto* cs = ctx_.getComputeShader("mask_shape");
    if (!cs) return false;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    if (!cb) return false;
    auto* c = ctx_.context();
    auto* sampler = ctx_.linearClampSampler();
    c->CSSetSamplers(0, 1, &sampler);
    ID3D11ShaderResourceView* srvs[] = {image.srv.Get(), brush ? brush->srv.Get() : nullptr};
    c->CSSetShaderResources(0, 2, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchMaskPaint(const GpuTexture& base, const GpuTexture& brush, GpuTexture& dst, bool applyToAlpha) {
    auto* cs = ctx_.getComputeShader(applyToAlpha ? "mask_apply_alpha" : "mask_paint");
    if (!cs) return false;
    auto* c = ctx_.context();
    auto* sampler = ctx_.linearClampSampler();
    c->CSSetSamplers(0, 1, &sampler);
    ID3D11ShaderResourceView* srvs[] = {base.srv.Get(), brush.srv.Get()};
    c->CSSetShaderResources(0, 2, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchMaskRedOverlay(const GpuTexture& image, const GpuTexture& mask, GpuTexture& dst) {
    auto* cs = ctx_.getComputeShader("mask_red_overlay");
    if (!cs) return false;
    auto* c = ctx_.context();
    auto* sampler = ctx_.linearClampSampler();
    c->CSSetSamplers(0, 1, &sampler);
    ID3D11ShaderResourceView* srvs[] = {image.srv.Get(), mask.srv.Get()};
    c->CSSetShaderResources(0, 2, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchLocalMaskBlend(const GpuTexture& base, const GpuTexture& adjusted,
                                         const GpuTexture& mask, GpuTexture& dst) {
    auto* cs = ctx_.getComputeShader("mask_blend_local");
    if (!cs) return false;
    auto* c = ctx_.context();
    ID3D11ShaderResourceView* srvs[] = {base.srv.Get(), adjusted.srv.Get(), mask.srv.Get()};
    c->CSSetShaderResources(0, 3, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchBoolMask(const GpuTexture& base, const GpuTexture& sub, GpuTexture& dst, const BoolMaskUniforms& u) {
    auto* cs = ctx_.getComputeShader("mask_boolean_combine");
    if (!cs) return false;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    ID3D11ShaderResourceView* srvs[2] = {base.srv.Get(), sub.srv.Get()};
    c->CSSetShaderResources(0, 2, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchRefineMask(const GpuTexture& guide, const GpuTexture& mask, GpuTexture& dst, float radius, float eps) {
    auto* cs = ctx_.getComputeShader("gf_apply_mask");
    if (!cs) return false;
    GpuTexture coeff;
    if (!runGuidedCoefficients(guide, &mask, "gf_pack", radius, eps, false, coeff)) return false;
    ScopedPooledTexture coeffGuard(ctx_, std::move(coeff));
    OffsetUniforms u{};
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    ID3D11SamplerState* samp = ctx_.linearClampSampler();
    ID3D11ShaderResourceView* srvs[2] = {guide.srv.Get(), coeffGuard.tex.srv.Get()};
    c->CSSetSamplers(0, 1, &samp);
    c->CSSetShaderResources(0, 2, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchClippingOverlay(const GpuTexture& src, GpuTexture& dst) {
    auto* cs = ctx_.getComputeShader("clipping_overlay");
    if (!cs) return false;
    OffsetUniforms u{};
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    c->CSSetShaderResources(0, 1, src.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchOpticalBokeh(const GpuTexture& src, const GpuTexture& depth, GpuTexture& dst, const OpticalBokehUniforms& u) {
    auto* cs = ctx_.getComputeShader("bokeh_optical_apply");
    if (!cs) return false;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    ID3D11ShaderResourceView* srvs[2] = {src.srv.Get(), depth.srv.Get()};
    c->CSSetShaderResources(0, 2, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchDepthVisualize(const GpuTexture& src, const GpuTexture& depth, GpuTexture& dst, const DepthVisUniforms& u) {
    auto* cs = ctx_.getComputeShader("depth_visualize_overlay");
    if (!cs) return false;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    ID3D11ShaderResourceView* srvs[2] = {src.srv.Get(), depth.srv.Get()};
    c->CSSetShaderResources(0, 2, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchRawDenoise(const GpuTexture& src, GpuTexture& dst, const RawDenoiseUniforms& u) {
    auto* cs = ctx_.getComputeShader("raw_denoise_apply");
    if (!cs) return false;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    c->CSSetShaderResources(0, 1, src.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchSuperResEnhance(const GpuTexture& src, GpuTexture& dst, const SuperResUniforms& u) {
    auto* cs = ctx_.getComputeShader("super_res_enhance");
    if (!cs) return false;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    c->CSSetShaderResources(0, 1, src.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchFilmPrint(const GpuTexture& src, GpuTexture& dst,
                                      const FilmPrintExposeUniforms& expU,
                                      const FilmPrintDevelopUniforms& devU,
                                      float dirSigma, int dirRadius) {
    auto* pExpose = ctx_.getComputeShader("film_print_expose_density");
    auto* pDevelop = ctx_.getComputeShader("film_print_develop_print");
    if (!pExpose || !pDevelop) return false;

    const int w = src.width, h = src.height;
    GpuTexture logTex, denTex;
    if (!ctx_.borrowTexture2D(w, h, DXGI_FORMAT_R16G16B16A16_FLOAT, logTex)) return false;
    ScopedPooledTexture guardLog(ctx_, std::move(logTex));
    if (!ctx_.borrowTexture2D(w, h, DXGI_FORMAT_R16G16B16A16_FLOAT, denTex)) return false;
    ScopedPooledTexture guardDen(ctx_, std::move(denTex));

    auto* c = ctx_.context();

    // Pass 1: Expose + Latitude + Log density (2 UAVs)
    {
        auto cb = ctx_.createConstantBuffer(sizeof(expU), &expU);
        ID3D11UnorderedAccessView* uavs[2] = {guardLog.tex.uav.Get(), guardDen.tex.uav.Get()};
        c->CSSetShaderResources(0, 1, src.srv.GetAddressOf());
        c->CSSetUnorderedAccessViews(0, 2, uavs, nullptr);
        c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
        dispatch2D(pExpose, w, h);
        unbindCompute();
    }

    // Pass 2: Separable DIR Gaussian diffusion if active
    ScopedPooledTexture guardBlurTmp, guardBlurOut;
    const GpuTexture* diffused = &guardDen.tex;
    if (std::abs(devU.dirParams.x) > 1e-4f || std::abs(devU.dirParams.y) > 1e-4f) {
        auto* pBlurH = ctx_.getComputeShader("film_print_blur_h");
        auto* pBlurV = ctx_.getComputeShader("film_print_blur_v");
        GpuTexture bt, bo;
        if (pBlurH && pBlurV &&
            ctx_.borrowTexture2D(w, h, DXGI_FORMAT_R16G16B16A16_FLOAT, bt) &&
            ctx_.borrowTexture2D(w, h, DXGI_FORMAT_R16G16B16A16_FLOAT, bo)) {
            guardBlurTmp = ScopedPooledTexture(ctx_, std::move(bt));
            guardBlurOut = ScopedPooledTexture(ctx_, std::move(bo));

            FilmPrintBlurUniforms bu{};
            bu.sigma = std::max(0.5f, dirSigma);
            bu.radius = std::clamp(dirRadius, 1, 14);
            auto cb = ctx_.createConstantBuffer(sizeof(bu), &bu);

            c->CSSetShaderResources(0, 1, guardDen.tex.srv.GetAddressOf());
            c->CSSetUnorderedAccessViews(0, 1, guardBlurTmp.tex.uav.GetAddressOf(), nullptr);
            c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
            dispatch2D(pBlurH, w, h);
            unbindCompute();

            c->CSSetShaderResources(0, 1, guardBlurTmp.tex.srv.GetAddressOf());
            c->CSSetUnorderedAccessViews(0, 1, guardBlurOut.tex.uav.GetAddressOf(), nullptr);
            c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
            dispatch2D(pBlurV, w, h);
            unbindCompute();

            diffused = &guardBlurOut.tex;
        }
    }

    // Pass 3: Develop & Print
    {
        auto cb = ctx_.createConstantBuffer(sizeof(devU), &devU);
        ID3D11ShaderResourceView* srvs[4] = {
            src.srv.Get(), guardLog.tex.srv.Get(), guardDen.tex.srv.Get(), diffused->srv.Get()
        };
        c->CSSetShaderResources(0, 4, srvs);
        c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
        c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
        dispatch2D(pDevelop, dst.width, dst.height);
        unbindCompute();
    }
    return true;
}

bool D3D11Pipeline::dispatchPreLutShaper(const GpuTexture& src, GpuTexture& dst) {
    auto* cs = ctx_.getComputeShader("pre_lut_shaper");
    if (!cs) return false;
    PreLUTShaperUniforms u{};
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    c->CSSetShaderResources(0, 1, src.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchBasicPreStage(const GpuTexture& src, GpuTexture& dst, const BasicColorUniforms& u) {
    auto* cs = ctx_.getComputeShader("basic_pre_stage");
    if (!cs) return false;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    ID3D11SamplerState* samp = ctx_.linearClampSampler();
    c->CSSetSamplers(0, 1, &samp);
    c->CSSetShaderResources(0, 1, src.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchBasicPostStage(const GpuTexture& src, GpuTexture& dst, const BasicColorUniforms& u) {
    auto* cs = ctx_.getComputeShader("basic_post_stage");
    if (!cs) return false;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    c->CSSetShaderResources(0, 1, src.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchGaussianBlur(const GpuTexture& src, GpuTexture& tmp, GpuTexture& dst, float sigma, int radius) {
    auto* cs = ctx_.getComputeShader("gaussian_blur_pass");
    if (!cs) return false;
    BlurUniforms u{};
    u.sigma = std::max(0.4f, sigma);
    u.radius = std::clamp(radius, 1, 48);

    u.horizontal = 1;
    auto cbH = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    c->CSSetShaderResources(0, 1, src.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, tmp.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cbH.GetAddressOf());
    dispatch2D(cs, tmp.width, tmp.height);
    unbindCompute();

    u.horizontal = 0;
    auto cbV = ctx_.createConstantBuffer(sizeof(u), &u);
    c->CSSetShaderResources(0, 1, tmp.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cbV.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchUnsharpApply(const GpuTexture& src, const GpuTexture& blurred, GpuTexture& dst, float amount, float edgeMaskStrength, float maskPower) {
    auto* cs = ctx_.getComputeShader("unsharp_apply");
    if (!cs) return false;
    BlurUniforms u{};
    u.maskPower = maskPower;
    u.params = {amount, edgeMaskStrength, 0.0f, 0.0f};
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    ID3D11ShaderResourceView* srvs[2] = {src.srv.Get(), blurred.srv.Get()};
    c->CSSetShaderResources(0, 2, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchHalation(const GpuTexture& src, GpuTexture& tmp1, GpuTexture& tmp2, GpuTexture& dst, float amount, float threshold, float radiusPx) {
    auto* csEx = ctx_.getComputeShader("halation_extract");
    auto* csBl = ctx_.getComputeShader("halation_screen_blend");
    if (!csEx || !csBl) return false;

    BlurUniforms u{};
    u.params = {amount, threshold, 0.0f, 0.0f};
    auto cbEx = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    c->CSSetShaderResources(0, 1, src.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, tmp1.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cbEx.GetAddressOf());
    dispatch2D(csEx, tmp1.width, tmp1.height);
    unbindCompute();

    int r = std::clamp(static_cast<int>(std::lround(radiusPx)), 2, 48);
    if (!dispatchGaussianBlur(tmp1, tmp2, tmp1, std::max(1.0f, radiusPx * 0.5f), r)) return false;

    auto cbBl = ctx_.createConstantBuffer(sizeof(u), &u);
    ID3D11ShaderResourceView* srvs[2] = {src.srv.Get(), tmp1.srv.Get()};
    c->CSSetShaderResources(0, 2, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cbBl.GetAddressOf());
    dispatch2D(csBl, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchClut3D(const GpuTexture& src, ID3D11ShaderResourceView* lutSrv, GpuTexture& dst, float strength) {
    auto* cs = ctx_.getComputeShader("clut_apply_3d");
    if (!cs || !lutSrv) return false;
    BlurUniforms u{};
    u.params = {std::clamp(strength, 0.0f, 1.0f), 0.0f, 0.0f, 0.0f};
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    ID3D11SamplerState* samp = ctx_.linearClampSampler();
    ID3D11ShaderResourceView* srvs[2] = {src.srv.Get(), lutSrv};
    c->CSSetSamplers(0, 1, &samp);
    c->CSSetShaderResources(0, 2, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchLinearLut3D(const GpuTexture& src, ID3D11ShaderResourceView* lutSrv, GpuTexture& dst,
                                        int dim, float strength, bool clampOutput) {
    auto* cs = ctx_.getComputeShader("clut_apply_3d");
    if (!cs || !lutSrv) return false;
    BlurUniforms u{};
    u.params = {
        std::clamp(strength, 0.0f, 1.0f),
        static_cast<float>(std::max(dim, 2)),
        1.0f,
        clampOutput ? 1.0f : 0.0f
    };
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    ID3D11SamplerState* samp = ctx_.linearClampSampler();
    ID3D11ShaderResourceView* srvs[2] = {src.srv.Get(), lutSrv};
    c->CSSetSamplers(0, 1, &samp);
    c->CSSetShaderResources(0, 2, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchLensCorrection(const GpuTexture& src, GpuTexture& dst, const LensUniforms& u) {
    auto* cs = ctx_.getComputeShader("phos_lens");
    if (!cs) return false;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    ID3D11SamplerState* samp = ctx_.linearClampSampler();
    c->CSSetSamplers(0, 1, &samp);
    c->CSSetShaderResources(0, 1, src.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchGeometryWarp(const GpuTexture& src, GpuTexture& dst, const GeometryUniforms& u) {
    auto* cs = ctx_.getComputeShader("geometry_warp");
    if (!cs) return false;
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    ID3D11SamplerState* samp = ctx_.linearClampSampler();
    c->CSSetSamplers(0, 1, &samp);
    c->CSSetShaderResources(0, 1, src.srv.GetAddressOf());
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

bool D3D11Pipeline::dispatchSplitCompare(const GpuTexture& beforeTex, const GpuTexture& afterTex, GpuTexture& dst, float splitPos) {
    auto* cs = ctx_.getComputeShader("split_compare");
    if (!cs) return false;
    GeometryUniforms u{};
    u.dims.z = std::clamp(splitPos, 0.0f, 1.0f);
    auto cb = ctx_.createConstantBuffer(sizeof(u), &u);
    auto* c = ctx_.context();
    ID3D11ShaderResourceView* srvs[2] = {beforeTex.srv.Get(), afterTex.srv.Get()};
    c->CSSetShaderResources(0, 2, srvs);
    c->CSSetUnorderedAccessViews(0, 1, dst.uav.GetAddressOf(), nullptr);
    c->CSSetConstantBuffers(0, 1, cb.GetAddressOf());
    dispatch2D(cs, dst.width, dst.height);
    unbindCompute();
    return true;
}

} // namespace phos::gpu
