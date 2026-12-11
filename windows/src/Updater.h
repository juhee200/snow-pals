#pragma once

#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>

#include <string>

struct WinReleaseInfo {
    bool ok = false;
    bool hasUpdate = false;
    std::wstring tagName;
    std::wstring version;
    std::wstring exeUrl;
    std::wstring error;
};

class WinUpdater {
public:
    static bool IsNewerVersion(const std::wstring& remote, const std::wstring& local);
    static WinReleaseInfo CheckLatest(const std::wstring& currentVersion);
    static bool DownloadAndLaunchSwap(const std::wstring& exeUrl, std::wstring& outError);
};
