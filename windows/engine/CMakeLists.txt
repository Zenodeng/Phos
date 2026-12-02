cmake_minimum_required(VERSION 3.24)
project(PhosEngine VERSION 4.9.2 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

enable_testing()

# Optional third-party clean libheif (built without GPL x265/x264)
set(PHOS_LIBHEIF_DIR "${CMAKE_CURRENT_SOURCE_DIR}/third_party/libheif-clean")
list(PREPEND CMAKE_PREFIX_PATH "${PHOS_LIBHEIF_DIR}")

find_package(PkgConfig QUIET)
find_package(OpenCV REQUIRED)
find_package(nlohmann_json REQUIRED)
find_package(GTest REQUIRED)
find_package(exiv2 QUIET)
find_package(TIFF REQUIRED)
find_package(PNG REQUIRED)
find_package(JPEG REQUIRED)
find_package(libheif CONFIG QUIET)

if(PkgConfig_FOUND)
    pkg_check_modules(LIBRAW REQUIRED IMPORTED_TARGET libraw)
    pkg_check_modules(LIBUHDR REQUIRED IMPORTED_TARGET libuhdr)
    pkg_check_modules(LCMS2 REQUIRED IMPORTED_TARGET lcms2)
    pkg_check_modules(DAV1D QUIET IMPORTED_TARGET dav1d)
    pkg_check_modules(LIBDE265 QUIET IMPORTED_TARGET libde265)
    pkg_check_modules(AOM QUIET IMPORTED_TARGET aom)
endif()

# 1. Build-time HLSL shader compiler (links d3dcompiler)
add_executable(phos_shader_compiler tools/phos_shader_compiler.cpp)
target_link_libraries(phos_shader_compiler PRIVATE d3dcompiler)

set(PHOS_SHADER_OUT_DIR "${CMAKE_CURRENT_BINARY_DIR}/shaders")
file(MAKE_DIRECTORY "${PHOS_SHADER_OUT_DIR}")

set(PHOS_CSO_FILES "")

function(phos_compile_shader hlsl_file entry profile out_name)
    set(src "${CMAKE_CURRENT_SOURCE_DIR}/shaders/${hlsl_file}")
    set(dst "${PHOS_SHADER_OUT_DIR}/${out_name}")
    add_custom_command(
        OUTPUT "${dst}"
        COMMAND $<TARGET_FILE:phos_shader_compiler> "${src}" -E "${entry}" -T "${profile}" -o "${dst}"
        DEPENDS phos_shader_compiler "${src}" "${CMAKE_CURRENT_SOURCE_DIR}/shaders/common_color.hlsli"
        COMMENT "Compiling HLSL ${hlsl_file} (${entry}:${profile}) -> ${out_name}"
        VERBATIM
    )
    list(APPEND PHOS_CSO_FILES "${dst}")
    set(PHOS_CSO_FILES "${PHOS_CSO_FILES}" PARENT_SCOPE)
endfunction()

# The 20 core Phos compute kernels (1:1 parity with MetalEngine.allKernelNames)
phos_compile_shader("contrast_agx.hlsl"            "main"                "cs_5_0" "contrast_agx.cso")
phos_compile_shader("guided_filter.hlsl"           "gf_pack"             "cs_5_0" "gf_pack.cso")
phos_compile_shader("guided_filter.hlsl"           "gf_pack_logluma"     "cs_5_0" "gf_pack_logluma.cso")
phos_compile_shader("guided_filter.hlsl"           "gf_pack_darkchannel" "cs_5_0" "gf_pack_darkchannel.cso")
phos_compile_shader("guided_filter.hlsl"           "gf_box_h"            "cs_5_0" "gf_box_h.cso")
phos_compile_shader("guided_filter.hlsl"           "gf_box_v"            "cs_5_0" "gf_box_v.cso")
phos_compile_shader("guided_filter.hlsl"           "gf_coeff"            "cs_5_0" "gf_coeff.cso")
phos_compile_shader("guided_filter.hlsl"           "gf_apply_mask"       "cs_5_0" "gf_apply_mask.cso")
phos_compile_shader("local_tone_apply.hlsl"        "main"                "cs_5_0" "local_tone_apply.cso")
phos_compile_shader("dehaze_apply.hlsl"            "main"                "cs_5_0" "dehaze_apply.cso")
phos_compile_shader("edge_detail_apply.hlsl"       "main"                "cs_5_0" "edge_detail_apply.cso")
phos_compile_shader("curves_grading_apply.hlsl"    "main"                "cs_5_0" "curves_grading_apply.cso")
phos_compile_shader("oklch_color_apply.hlsl"       "main"                "cs_5_0" "oklch_color_apply.cso")
phos_compile_shader("film_grain_apply.hlsl"        "main"                "cs_5_0" "film_grain_apply.cso")
phos_compile_shader("mask_boolean_combine.hlsl"    "main"                "cs_5_0" "mask_boolean_combine.cso")
phos_compile_shader("clipping_overlay.hlsl"        "main"                "cs_5_0" "clipping_overlay.cso")
phos_compile_shader("bokeh_optical_apply.hlsl"     "main"                "cs_5_0" "bokeh_optical_apply.cso")
phos_compile_shader("depth_visualize_overlay.hlsl" "main"                "cs_5_0" "depth_visualize_overlay.cso")
phos_compile_shader("raw_denoise_apply.hlsl"       "main"                "cs_5_0" "raw_denoise_apply.cso")
phos_compile_shader("super_res_enhance.hlsl"       "main"                "cs_5_0" "super_res_enhance.cso")
phos_compile_shader("film_print.hlsl"              "film_print_expose_density" "cs_5_0" "film_print_expose_density.cso")
phos_compile_shader("film_print.hlsl"              "film_print_blur_h"         "cs_5_0" "film_print_blur_h.cso")
phos_compile_shader("film_print.hlsl"              "film_print_blur_v"         "cs_5_0" "film_print_blur_v.cso")
phos_compile_shader("film_print.hlsl"              "film_print_develop_print"  "cs_5_0" "film_print_develop_print.cso")
phos_compile_shader("pre_lut_shaper.hlsl"          "pre_lut_shaper"            "cs_5_0" "pre_lut_shaper.cso")

# Supporting GPU compute passes & swapchain presentation shaders
phos_compile_shader("basic_ops.hlsl"               "basic_pre_stage"       "cs_5_0" "basic_pre_stage.cso")
phos_compile_shader("basic_ops.hlsl"               "basic_post_stage"      "cs_5_0" "basic_post_stage.cso")
phos_compile_shader("basic_ops.hlsl"               "clut_apply_3d"         "cs_5_0" "clut_apply_3d.cso")
phos_compile_shader("basic_ops.hlsl"               "gaussian_blur_pass"    "cs_5_0" "gaussian_blur_pass.cso")
phos_compile_shader("basic_ops.hlsl"               "unsharp_apply"         "cs_5_0" "unsharp_apply.cso")
phos_compile_shader("basic_ops.hlsl"               "halation_extract"      "cs_5_0" "halation_extract.cso")
phos_compile_shader("basic_ops.hlsl"               "halation_screen_blend" "cs_5_0" "halation_screen_blend.cso")
phos_compile_shader("basic_ops.hlsl"               "mask_blend_local"      "cs_5_0" "mask_blend_local.cso")
phos_compile_shader("lens_clut.hlsl"               "phos_lens"             "cs_5_0" "phos_lens.cso")
phos_compile_shader("lens_clut.hlsl"               "geometry_warp"         "cs_5_0" "geometry_warp.cso")
phos_compile_shader("lens_clut.hlsl"               "split_compare"         "cs_5_0" "split_compare.cso")
phos_compile_shader("swapchain_present.hlsl"       "VSMain"                "vs_5_0" "swapchain_present_vs.cso")
phos_compile_shader("swapchain_present.hlsl"       "PSMain"                "ps_5_0" "swapchain_present_ps.cso")

phos_compile_shader("mask_shape.hlsl" "main" "cs_5_0" "mask_shape.cso")
phos_compile_shader("mask_shape.hlsl" "mask_paint" "cs_5_0" "mask_paint.cso")
phos_compile_shader("mask_shape.hlsl" "mask_apply_alpha" "cs_5_0" "mask_apply_alpha.cso")
phos_compile_shader("mask_shape.hlsl" "mask_red_overlay" "cs_5_0" "mask_red_overlay.cso")

add_custom_target(phos_shaders ALL DEPENDS ${PHOS_CSO_FILES})

# 2. PhosEngine Core (internal C++ engine, shared by PhosEngine.dll and C++ tests)
add_library(PhosEngineCore STATIC
    src/gpu/d3d11_context.cpp
    src/gpu/d3d11_pipeline.cpp
    src/gpu/swapchain_presenter.cpp
    src/core/edit_params.cpp
    src/core/clut_library.cpp
    src/core/film_print.cpp
    src/core/guided_upright.cpp
    src/core/dcp_profile_engine.cpp
    src/core/soft_proof_engine.cpp
    src/core/panorama_engine.cpp
    src/core/lens_engine.cpp
    src/core/geometry_engine.cpp
    src/core/auto_tone.cpp
    src/core/local_masks.cpp
    src/core/brush_mask.cpp
    src/core/retouch.cpp
    src/core/frame_fusion.cpp
    src/ai/super_resolution.cpp
    src/ai/onnx_runtime.cpp
    src/ai/portrait_matte.cpp
    src/ai/portrait_parts.cpp
    src/ai/neural_denoise.cpp
    src/ai/color_match.cpp
    src/ai/smart_culling.cpp
    src/ai/image_map.cpp
    src/ai/sky.cpp
    src/ai/inpainting.cpp
    src/core/depth.cpp
    src/core/render_engine.cpp
    src/io/raw_decoder.cpp
    src/io/image_export.cpp
)

add_dependencies(PhosEngineCore phos_shaders)

target_compile_definitions(PhosEngineCore PRIVATE
    NOMINMAX
    WIN32_LEAN_AND_MEAN
    UNICODE
    _UNICODE
)

target_include_directories(PhosEngineCore
    PUBLIC
        "${CMAKE_CURRENT_SOURCE_DIR}/include"
        "${CMAKE_CURRENT_SOURCE_DIR}/src"
    PRIVATE
        "${PHOS_LIBHEIF_DIR}/include"
        ${OpenCV_INCLUDE_DIRS}
)

target_include_directories(PhosEngineCore SYSTEM PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/third_party/onnxruntime-directml/build/native/include"
)

# Link OpenCV core + imgproc + imgcodecs + photo (+ calib/calib3d depending on OpenCV version)
set(PHOS_OPENCV_LIBS opencv_core opencv_imgproc opencv_imgcodecs opencv_photo)
if(TARGET opencv_calib)
    list(APPEND PHOS_OPENCV_LIBS opencv_calib opencv_features opencv_geometry opencv_video)
elseif(TARGET opencv_calib3d)
    list(APPEND PHOS_OPENCV_LIBS opencv_calib3d opencv_features2d opencv_video)
else()
    list(APPEND PHOS_OPENCV_LIBS ${OpenCV_LIBS})
endif()

target_link_libraries(PhosEngineCore PUBLIC
    ${PHOS_OPENCV_LIBS}
    PkgConfig::LIBRAW
    PkgConfig::LIBUHDR
    PkgConfig::LCMS2
    nlohmann_json::nlohmann_json
    TIFF::TIFF
    PNG::PNG
    JPEG::JPEG
    d3d11
    dxgi
    d3dcompiler
    gdi32
    shlwapi
    windowscodecs
    ole32
    uuid
)

if(TARGET heif)
    target_link_libraries(PhosEngineCore PUBLIC heif)
elseif(EXISTS "${PHOS_LIBHEIF_DIR}/lib/libheif.a")
    target_link_libraries(PhosEngineCore PUBLIC "${PHOS_LIBHEIF_DIR}/lib/libheif.a")
endif()
if(TARGET PkgConfig::DAV1D)
    target_link_libraries(PhosEngineCore PUBLIC PkgConfig::DAV1D)
endif()
if(TARGET PkgConfig::LIBDE265)
    target_link_libraries(PhosEngineCore PUBLIC PkgConfig::LIBDE265)
endif()
if(TARGET PkgConfig::AOM)
    target_link_libraries(PhosEngineCore PUBLIC PkgConfig::AOM)
endif()
if(TARGET Exiv2::exiv2lib)
    target_link_libraries(PhosEngineCore PUBLIC Exiv2::exiv2lib)
    target_compile_definitions(PhosEngineCore PUBLIC PHOS_HAS_EXIV2=1)
elseif(TARGET exiv2lib)
    target_link_libraries(PhosEngineCore PUBLIC exiv2lib)
    target_compile_definitions(PhosEngineCore PUBLIC PHOS_HAS_EXIV2=1)
endif()

if(CMAKE_CXX_COMPILER_ID MATCHES "Clang")
    target_compile_options(PhosEngineCore PRIVATE "-fopenmp=libgomp")
    target_link_options(PhosEngineCore PUBLIC "-fopenmp=libgomp")
endif()

# 3. PhosEngine shared library (strict flat C-ABI export)
add_library(PhosEngine SHARED
    src/capi/phos_capi.cpp
)
target_compile_definitions(PhosEngine PRIVATE
    PHOS_ENGINE_EXPORTS
    NOMINMAX
    WIN32_LEAN_AND_MEAN
    UNICODE
    _UNICODE
)
target_link_libraries(PhosEngine PRIVATE PhosEngineCore)
set_target_properties(PhosEngine PROPERTIES
    PREFIX ""
    OUTPUT_NAME "PhosEngine"
)

# 3b. Lightweight zero-dependency Win32 root launcher (forwards to bin/Phos.exe)
find_program(PHOS_WINDRES NAMES windres llvm-windres REQUIRED)
set(PHOS_LAUNCHER_RES "${CMAKE_CURRENT_BINARY_DIR}/phos_launcher_res.o")
add_custom_command(
    OUTPUT "${PHOS_LAUNCHER_RES}"
    COMMAND "${PHOS_WINDRES}"
        -i "${CMAKE_CURRENT_SOURCE_DIR}/src/launcher/phos_launcher.rc"
        -o "${PHOS_LAUNCHER_RES}"
        -O coff
        -I "${CMAKE_CURRENT_SOURCE_DIR}/../assets/Icons"
    DEPENDS
        "${CMAKE_CURRENT_SOURCE_DIR}/src/launcher/phos_launcher.rc"
        "${CMAKE_CURRENT_SOURCE_DIR}/../assets/Icons/Phos.ico"
    COMMENT "Compiling Phos launcher icon resource"
)
add_executable(PhosLauncher WIN32
    src/launcher/phos_launcher.c
    "${PHOS_LAUNCHER_RES}"
)
target_compile_options(PhosLauncher PRIVATE -municode)
target_link_options(PhosLauncher PRIVATE -municode -mwindows)
target_link_libraries(PhosLauncher PRIVATE kernel32 user32 shell32)

# 4. C++ & Hardware D3D11 GPU Test Suite
add_executable(phos_engine_tests
    tests/test_gpu_kernels.cpp
    tests/test_m2_parity.cpp
    tests/test_m4_ai.cpp
    tests/test_v49_parity.cpp
)
add_dependencies(phos_engine_tests PhosEngine phos_shaders)
target_compile_definitions(phos_engine_tests PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN)
target_include_directories(phos_engine_tests PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/include"
    "${CMAKE_CURRENT_SOURCE_DIR}/src"
)
target_link_libraries(phos_engine_tests PRIVATE
    PhosEngineCore
    PhosEngine
    GTest::gtest_main
)

include(GoogleTest)
gtest_discover_tests(phos_engine_tests
    PROPERTIES ENVIRONMENT "PHOS_SHADER_DIR=${PHOS_SHADER_OUT_DIR};PHOS_ASSETS_DIR=${CMAKE_CURRENT_SOURCE_DIR}/../assets"
)
