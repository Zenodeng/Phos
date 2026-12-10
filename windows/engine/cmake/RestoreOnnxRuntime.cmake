# Phos uses the native x64 libraries and loads ONNX Runtime on demand.
function(phos_restore_nuget package version sha256 destination)
    set(archive "${CMAKE_CURRENT_BINARY_DIR}/${package}.${version}.nupkg")
    file(DOWNLOAD
        "https://api.nuget.org/v3-flatcontainer/${package}/${version}/${package}.${version}.nupkg"
        "${archive}"
        EXPECTED_HASH "SHA256=${sha256}"
        TLS_VERIFY ON
        TIMEOUT 240
        INACTIVITY_TIMEOUT 30)
    file(ARCHIVE_EXTRACT INPUT "${archive}" DESTINATION "${destination}")
endfunction()

set(onnx_package "${CMAKE_CURRENT_BINARY_DIR}/onnxruntime-directml")
set(directml_package "${CMAKE_CURRENT_BINARY_DIR}/directml")
phos_restore_nuget(microsoft.ml.onnxruntime.directml 1.24.4
    57e9f11b73437bef7a309496135d4c1f96b1a8e9ddba60013fa27bfc1d788681 "${onnx_package}")
phos_restore_nuget(microsoft.ai.directml 1.15.4
    4e7cb7ddce8cf837a7a75dc029209b520ca0101470fcdf275c1f49736a3615b9 "${directml_package}")

set(PHOS_ONNX_INCLUDE_DIR "${onnx_package}/build/native/include")
file(COPY
    "${onnx_package}/runtimes/win-x64/native/onnxruntime.dll"
    "${onnx_package}/runtimes/win-x64/native/onnxruntime_providers_shared.dll"
    "${directml_package}/bin/x64-win/DirectML.dll"
    DESTINATION "${CMAKE_CURRENT_BINARY_DIR}")
file(COPY "${onnx_package}/LICENSE" "${onnx_package}/ThirdPartyNotices.txt"
    DESTINATION "${CMAKE_CURRENT_BINARY_DIR}/notices/ONNX-Runtime")
file(COPY "${directml_package}/LICENSE.txt" "${directml_package}/LICENSE-CODE.txt"
    "${directml_package}/ThirdPartyNotices.txt"
    DESTINATION "${CMAKE_CURRENT_BINARY_DIR}/notices/DirectML")
