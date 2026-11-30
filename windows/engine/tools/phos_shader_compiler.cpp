#include <windows.h>
#include <d3dcompiler.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <fstream>
#include <filesystem>

namespace fs = std::filesystem;

static std::wstring toWide(const char* s) {
    if (!s || !*s) return L"";
    int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, nullptr, 0);
    std::wstring out(n > 0 ? n - 1 : 0, L'\0');
    if (n > 1) MultiByteToWideChar(CP_UTF8, 0, s, -1, out.data(), n);
    return out;
}

int main(int argc, char** argv) {
    std::string inputPath;
    std::string outputPath;
    std::string entry = "main";
    std::string profile = "cs_5_0";
    std::vector<std::string> defines;

    for (int i = 1; i < argc; ++i) {
        std::string a = argv[i];
        if (a == "-E" && i + 1 < argc) entry = argv[++i];
        else if (a == "-T" && i + 1 < argc) profile = argv[++i];
        else if (a == "-o" && i + 1 < argc) outputPath = argv[++i];
        else if (a == "-D" && i + 1 < argc) defines.push_back(argv[++i]);
        else if (inputPath.empty()) inputPath = a;
    }

    if (inputPath.empty() || outputPath.empty()) {
        std::fprintf(stderr, "Usage: phos_shader_compiler <input.hlsl> -E <entry> -T <profile> -o <output.cso>\n");
        return 2;
    }

    std::vector<D3D_SHADER_MACRO> macros;
    std::vector<std::pair<std::string, std::string>> defPairs;
    for (const auto& d : defines) {
        auto eq = d.find('=');
        if (eq == std::string::npos) defPairs.emplace_back(d, "1");
        else defPairs.emplace_back(d.substr(0, eq), d.substr(eq + 1));
    }
    for (const auto& kv : defPairs) {
        macros.push_back({kv.first.c_str(), kv.second.c_str()});
    }
    macros.push_back({nullptr, nullptr});

    std::wstring wInput = toWide(inputPath.c_str());
    ID3DBlob* code = nullptr;
    ID3DBlob* err = nullptr;
    UINT flags = D3DCOMPILE_ENABLE_STRICTNESS | D3DCOMPILE_OPTIMIZATION_LEVEL3;

    HRESULT hr = D3DCompileFromFile(
        wInput.c_str(),
        macros.data(),
        D3D_COMPILE_STANDARD_FILE_INCLUDE,
        entry.c_str(),
        profile.c_str(),
        flags,
        0,
        &code,
        &err
    );

    if (err) {
        std::fwrite(err->GetBufferPointer(), 1, err->GetBufferSize(), stderr);
        std::fprintf(stderr, "\n");
        err->Release();
    }

    if (FAILED(hr) || !code) {
        std::fprintf(stderr, "Failed compiling %s (%s:%s), hr=0x%08X\n",
                     inputPath.c_str(), entry.c_str(), profile.c_str(), (unsigned)hr);
        if (code) code->Release();
        return 1;
    }

    fs::create_directories(fs::path(outputPath).parent_path());
    std::ofstream ofs(outputPath, std::ios::binary);
    if (!ofs) {
        std::fprintf(stderr, "Failed opening output: %s\n", outputPath.c_str());
        code->Release();
        return 1;
    }
    ofs.write(reinterpret_cast<const char*>(code->GetBufferPointer()),
              static_cast<std::streamsize>(code->GetBufferSize()));
    ofs.close();
    code->Release();
    return 0;
}
