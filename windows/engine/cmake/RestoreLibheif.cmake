include(FetchContent)

function(phos_configure_libheif)
    set(BUILD_SHARED_LIBS ON)
    set(BUILD_TESTING OFF)
    set(BUILD_DOCUMENTATION OFF)
    set(WITH_EXAMPLES OFF)
    set(WITH_GDK_PIXBUF OFF)
    set(ENABLE_PLUGIN_LOADING OFF)
    set(WITH_X265 OFF)
    set(WITH_X264 OFF)
    set(WITH_FFMPEG_DECODER OFF)
    set(WITH_OpenH264_DECODER OFF)
    set(WITH_LIBSHARPYUV OFF)
    set(WITH_LIBDE265 ON)
    set(WITH_DAV1D ON)
    set(WITH_AOM_DECODER ON)
    set(WITH_AOM_ENCODER ON)

    FetchContent_Declare(phos_libheif
        URL https://codeload.github.com/strukturag/libheif/tar.gz/refs/tags/v1.21.2
        URL_HASH SHA256=79996de959d28ca82ef070c382304683f5cdaf04cbe2953a74587160a3710a36
        DOWNLOAD_EXTRACT_TIMESTAMP TRUE)
    FetchContent_MakeAvailable(phos_libheif)
    target_include_directories(heif INTERFACE
        "$<BUILD_INTERFACE:${phos_libheif_SOURCE_DIR}/libheif/api>"
        "$<BUILD_INTERFACE:${phos_libheif_BINARY_DIR}>")

    # Keep the export definition private to libheif when consuming its DLL.
    get_target_property(heif_definitions heif INTERFACE_COMPILE_DEFINITIONS)
    list(REMOVE_ITEM heif_definitions LIBHEIF_EXPORTS)
    set_property(TARGET heif PROPERTY INTERFACE_COMPILE_DEFINITIONS "${heif_definitions}")
    file(COPY "${phos_libheif_SOURCE_DIR}/COPYING"
        DESTINATION "${CMAKE_CURRENT_BINARY_DIR}/notices/libheif")
endfunction()

phos_configure_libheif()
