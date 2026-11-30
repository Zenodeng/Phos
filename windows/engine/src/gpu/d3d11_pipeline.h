#pragma once
#include "gpu/d3d11_context.h"
#include "gpu/shader_uniforms.h"
#include <string>
#include <vector>

namespace phos::gpu {

class D3D11Pipeline {
public:
    explicit D3D11Pipeline(D3D11Context& ctx) : ctx_(ctx) {}

    static const std::vector<std::string>& allKernelNames();
    bool selfTestAllKernels(std::string& outMissing);

    bool dispatchContrastAgX(const GpuTexture& src, GpuTexture& dst, const ContrastAgXUniforms& u);
    bool dispatchLocalTone(const GpuTexture& src, GpuTexture& dst, float highlights, float shadows, float whites, float blacks, float radius);
    bool dispatchDehaze(const GpuTexture& src, GpuTexture& dst, float amount, float radius);
    bool dispatchEdgeDetail(const GpuTexture& src, GpuTexture& dst, float clarity, float texture, float clarityRadius, float textureRadius);
    bool dispatchCurvesGrading(const GpuTexture& src, GpuTexture& dst, const CurvesGradingUniforms& u, const float* luts5x256);
    bool dispatchOKLCHColor(const GpuTexture& src, GpuTexture& dst, const OKLCHColorUniforms& u, const std::vector<PointColorUniform>& points);
    bool dispatchFilmGrain(const GpuTexture& src, GpuTexture& dst, const FilmGrainUniforms& u);
    bool dispatchMaskShape(const GpuTexture& image, GpuTexture& dst, const MaskShapeUniforms& u,
                           const GpuTexture* brush);
    bool dispatchMaskPaint(const GpuTexture& base, const GpuTexture& brush, GpuTexture& dst, bool applyToAlpha = false);
    bool dispatchMaskRedOverlay(const GpuTexture& image, const GpuTexture& mask, GpuTexture& dst);
    bool dispatchLocalMaskBlend(const GpuTexture& base, const GpuTexture& adjusted,
                                const GpuTexture& mask, GpuTexture& dst);
    bool dispatchBoolMask(const GpuTexture& base, const GpuTexture& sub, GpuTexture& dst, const BoolMaskUniforms& u);
    bool dispatchRefineMask(const GpuTexture& guide, const GpuTexture& mask, GpuTexture& dst, float radius, float eps);
    bool dispatchClippingOverlay(const GpuTexture& src, GpuTexture& dst);
    bool dispatchOpticalBokeh(const GpuTexture& src, const GpuTexture& depth, GpuTexture& dst, const OpticalBokehUniforms& u);
    bool dispatchDepthVisualize(const GpuTexture& src, const GpuTexture& depth, GpuTexture& dst, const DepthVisUniforms& u);
    bool dispatchRawDenoise(const GpuTexture& src, GpuTexture& dst, const RawDenoiseUniforms& u);
    bool dispatchSuperResEnhance(const GpuTexture& src, GpuTexture& dst, const SuperResUniforms& u);
    bool dispatchFilmPrint(const GpuTexture& src, GpuTexture& dst,
                           const FilmPrintExposeUniforms& expU,
                           const FilmPrintDevelopUniforms& devU,
                           float dirSigma, int dirRadius);
    bool dispatchPreLutShaper(const GpuTexture& src, GpuTexture& dst);

    bool dispatchBasicPreStage(const GpuTexture& src, GpuTexture& dst, const BasicColorUniforms& u);
    bool dispatchBasicPostStage(const GpuTexture& src, GpuTexture& dst, const BasicColorUniforms& u);
    bool dispatchClut3D(const GpuTexture& src, ID3D11ShaderResourceView* lutSrv, GpuTexture& dst, float strength);
    bool dispatchLinearLut3D(const GpuTexture& src, ID3D11ShaderResourceView* lutSrv, GpuTexture& dst,
                             int dim, float strength, bool clampOutput);
    bool dispatchLensCorrection(const GpuTexture& src, GpuTexture& dst, const LensUniforms& u);
    bool dispatchGeometryWarp(const GpuTexture& src, GpuTexture& dst, const GeometryUniforms& u);
    bool dispatchSplitCompare(const GpuTexture& beforeTex, const GpuTexture& afterTex, GpuTexture& dst, float splitPos);
    bool dispatchGaussianBlur(const GpuTexture& src, GpuTexture& tmp, GpuTexture& dst, float sigma, int radius);
    bool dispatchUnsharpApply(const GpuTexture& src, const GpuTexture& blurred, GpuTexture& dst, float amount, float edgeMaskStrength, float maskPower);
    bool dispatchHalation(const GpuTexture& src, GpuTexture& tmp1, GpuTexture& tmp2, GpuTexture& dst, float amount, float threshold, float radiusPx);

private:
    void unbindCompute();
    void dispatch2D(ID3D11ComputeShader* cs, int w, int h);
    bool runGuidedCoefficients(const GpuTexture& guide, const GpuTexture* target, const std::string& packKernel,
                               float radius, float eps, bool selfGuided, GpuTexture& outCoeff);

    D3D11Context& ctx_;
};

} // namespace phos::gpu
