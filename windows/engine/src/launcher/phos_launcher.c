#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif

#include <windows.h>
#include <shellapi.h>
#include <wchar.h>

static const wchar_t* skip_exe_token(const wchar_t* cmd) {
    if (!cmd) return L"";
    const wchar_t* p = cmd;
    while (*p == L' ' || *p == L'\t') ++p;
    if (*p == L'"') {
        ++p;
        while (*p && *p != L'"') ++p;
        if (*p == L'"') ++p;
    } else {
        while (*p && *p != L' ' && *p != L'\t') ++p;
    }
    while (*p == L' ' || *p == L'\t') ++p;
    return p;
}

static int has_wait_flag(const wchar_t* args) {
    if (!args || !*args) return 0;
    return wcsstr(args, L"--self-test") != NULL || wcsstr(args, L"--smoke-ui") != NULL;
}

int WINAPI wWinMain(HINSTANCE hInstance, HINSTANCE hPrevInstance, PWSTR pCmdLine, int nCmdShow) {
    (void)hInstance;
    (void)hPrevInstance;
    (void)pCmdLine;
    (void)nCmdShow;

    wchar_t exePath[32768];
    DWORD len = GetModuleFileNameW(NULL, exePath, (DWORD)(sizeof(exePath) / sizeof(exePath[0])));
    if (len == 0 || len >= (DWORD)(sizeof(exePath) / sizeof(exePath[0]))) {
        MessageBoxW(NULL, L"Failed to resolve launcher directory.", L"Phos", MB_OK | MB_ICONERROR);
        return 1;
    }

    // Replace trailing \Phos.exe with \bin\Phos.exe
    wchar_t* lastSlash = wcsrchr(exePath, L'\\');
    if (!lastSlash) {
        MessageBoxW(NULL, L"Invalid launcher path.", L"Phos", MB_OK | MB_ICONERROR);
        return 1;
    }
    *lastSlash = L'\0';

    const wchar_t* binRel = L"\\bin\\Phos.exe";
    size_t dirLen = wcslen(exePath);
    size_t binRelLen = wcslen(binRel);
    wchar_t* targetExe = (wchar_t*)HeapAlloc(GetProcessHeap(), 0, (dirLen + binRelLen + 1) * sizeof(wchar_t));
    if (!targetExe) return 1;
    wcscpy_s(targetExe, dirLen + binRelLen + 1, exePath);
    wcscat_s(targetExe, dirLen + binRelLen + 1, binRel);

    DWORD attrs = GetFileAttributesW(targetExe);
    if (attrs == INVALID_FILE_ATTRIBUTES || (attrs & FILE_ATTRIBUTE_DIRECTORY)) {
        MessageBoxW(NULL, L"Could not locate bin\\Phos.exe next to Phos.exe.", L"Phos", MB_OK | MB_ICONERROR);
        HeapFree(GetProcessHeap(), 0, targetExe);
        return 1;
    }

    const wchar_t* rawCmd = GetCommandLineW();
    const wchar_t* forwardArgs = skip_exe_token(rawCmd);
    size_t argsLen = wcslen(forwardArgs);
    size_t cmdCap = 1 + wcslen(targetExe) + 2 + argsLen + 1;
    wchar_t* fullCmd = (wchar_t*)HeapAlloc(GetProcessHeap(), 0, cmdCap * sizeof(wchar_t));
    if (!fullCmd) {
        HeapFree(GetProcessHeap(), 0, targetExe);
        return 1;
    }
    fullCmd[0] = L'"';
    wcscpy_s(fullCmd + 1, cmdCap - 1, targetExe);
    wcscat_s(fullCmd, cmdCap, L"\"");
    if (argsLen > 0) {
        wcscat_s(fullCmd, cmdCap, L" ");
        wcscat_s(fullCmd, cmdCap, forwardArgs);
    }

    // Self-contained bin\Phos.exe must ignore any caller-inherited DOTNET_ROOT
    // so hostfxr always resolves bin\hostpolicy.dll next to Phos.dll.
    SetEnvironmentVariableW(L"DOTNET_ROOT", NULL);
    SetEnvironmentVariableW(L"DOTNET_ROOT(x86)", NULL);

    int waitMode = has_wait_flag(forwardArgs);
    STARTUPINFOW si;
    ZeroMemory(&si, sizeof(si));
    si.cb = sizeof(si);
    PROCESS_INFORMATION pi;
    ZeroMemory(&pi, sizeof(pi));

    BOOL ok = CreateProcessW(
        targetExe,
        fullCmd,
        NULL,
        NULL,
        waitMode ? TRUE : FALSE,
        0,
        NULL,
        NULL, // preserve caller working directory for relative photo arguments
        &si,
        &pi);

    HeapFree(GetProcessHeap(), 0, fullCmd);
    HeapFree(GetProcessHeap(), 0, targetExe);

    if (!ok) {
        MessageBoxW(NULL, L"Failed to start bin\\Phos.exe.", L"Phos", MB_OK | MB_ICONERROR);
        return 1;
    }

    DWORD exitCode = 0;
    if (waitMode) {
        WaitForSingleObject(pi.hProcess, INFINITE);
        if (!GetExitCodeProcess(pi.hProcess, &exitCode)) exitCode = 1;
    }
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return (int)exitCode;
}
