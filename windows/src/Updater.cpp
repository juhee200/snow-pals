#include "Updater.h"

#include <winhttp.h>
#include <algorithm>
#include <cctype>
#include <filesystem>
#include <fstream>
#include <vector>

namespace fs = std::filesystem;

namespace {

std::wstring Utf8ToWide(const std::string& s) {
    if (s.empty()) return {};
    int needed = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), static_cast<int>(s.size()), nullptr, 0);
    if (needed <= 0) return {};
    std::wstring out(static_cast<size_t>(needed), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.c_str(), static_cast<int>(s.size()), out.data(), needed);
    return out;
}

std::vector<int> ParseSemver(const std::wstring& raw) {
    size_t start = 0;
    while (start < raw.size() && (raw[start] == L' ' || raw[start] == L'v' || raw[start] == L'V')) {
        ++start;
    }
    std::vector<int> parts;
    size_t i = start;
    while (i < raw.size()) {
        int val = 0;
        bool hasDigit = false;
        while (i < raw.size() && raw[i] >= L'0' && raw[i] <= L'9') {
            val = val * 10 + (raw[i] - L'0');
            hasDigit = true;
            ++i;
        }
        parts.push_back(hasDigit ? val : 0);
        while (i < raw.size() && raw[i] != L'.') ++i;
        if (i < raw.size() && raw[i] == L'.') ++i;
    }
    return parts;
}

std::string ExtractJsonStringField(const std::string& json, const std::string& key, size_t fromPos = 0) {
    std::string needle = "\"" + key + "\"";
    size_t pos = json.find(needle, fromPos);
    if (pos == std::string::npos) return {};
    pos = json.find(':', pos + needle.size());
    if (pos == std::string::npos) return {};
    pos = json.find('"', pos + 1);
    if (pos == std::string::npos) return {};
    ++pos;
    std::string out;
    while (pos < json.size()) {
        char c = json[pos++];
        if (c == '\\' && pos < json.size()) {
            char next = json[pos++];
            if (next == '"' || next == '\\' || next == '/') out.push_back(next);
            else if (next == 'n') out.push_back('\n');
            else out.push_back(next);
        } else if (c == '"') {
            break;
        } else {
            out.push_back(c);
        }
    }
    return out;
}

std::string FindExeDownloadUrl(const std::string& json) {
    size_t pos = 0;
    while (true) {
        size_t keyPos = json.find("\"browser_download_url\"", pos);
        if (keyPos == std::string::npos) return {};
        std::string url = ExtractJsonStringField(json, "browser_download_url", keyPos);
        pos = keyPos + 22;
        if (url.size() >= 4) {
            std::string tail = url.substr(url.size() - 4);
            std::transform(tail.begin(), tail.end(), tail.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
            if (tail == ".exe") return url;
        }
    }
}

bool HttpGetBytes(const std::wstring& fullUrl, std::vector<char>& outData, std::wstring& outError) {
    URL_COMPONENTSW uc{};
    uc.dwStructSize = sizeof(uc);
    wchar_t host[256] = {};
    wchar_t path[2048] = {};
    uc.lpszHostName = host;
    uc.dwHostNameLength = ARRAYSIZE(host);
    uc.lpszUrlPath = path;
    uc.dwUrlPathLength = ARRAYSIZE(path);

    if (!WinHttpCrackUrl(fullUrl.c_str(), 0, 0, &uc)) {
        outError = L"Invalid update URL.";
        return false;
    }

    HINTERNET session = WinHttpOpen(L"SnowPals-Updater/1.0",
                                    WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                                    WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    if (!session) {
        outError = L"Failed to open HTTP session.";
        return false;
    }

    DWORD redirectPolicy = WINHTTP_OPTION_REDIRECT_POLICY_ALWAYS;
    WinHttpSetOption(session, WINHTTP_OPTION_REDIRECT_POLICY, &redirectPolicy, sizeof(redirectPolicy));
    WinHttpSetTimeouts(session, 10000, 10000, 15000, 30000);

    HINTERNET conn = WinHttpConnect(session, host, uc.nPort, 0);
    if (!conn) {
        WinHttpCloseHandle(session);
        outError = L"Failed to connect to GitHub.";
        return false;
    }

    DWORD flags = (uc.nScheme == INTERNET_SCHEME_HTTPS) ? WINHTTP_FLAG_SECURE : 0;
    HINTERNET req = WinHttpOpenRequest(conn, L"GET", path, nullptr,
                                       WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, flags);
    if (!req) {
        WinHttpCloseHandle(conn);
        WinHttpCloseHandle(session);
        outError = L"Failed to create HTTP request.";
        return false;
    }

    WinHttpAddRequestHeaders(req, L"Accept: application/vnd.github+json\r\n", static_cast<DWORD>(-1), WINHTTP_ADDREQ_FLAG_ADD);

    bool ok = false;
    if (WinHttpSendRequest(req, WINHTTP_NO_ADDITIONAL_HEADERS, 0, WINHTTP_NO_REQUEST_DATA, 0, 0, 0) &&
        WinHttpReceiveResponse(req, nullptr)) {
        DWORD status = 0;
        DWORD statusSize = sizeof(status);
        WinHttpQueryHeaders(req, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                            WINHTTP_HEADER_NAME_BY_INDEX, &status, &statusSize, WINHTTP_NO_HEADER_INDEX);
        if (status == 200) {
            outData.clear();
            DWORD avail = 0;
            while (WinHttpQueryDataAvailable(req, &avail) && avail > 0) {
                size_t oldSize = outData.size();
                outData.resize(oldSize + avail);
                DWORD read = 0;
                if (!WinHttpReadData(req, outData.data() + oldSize, avail, &read)) {
                    outData.resize(oldSize);
                    break;
                }
                outData.resize(oldSize + read);
                if (read == 0) break;
            }
            ok = !outData.empty();
            if (!ok) outError = L"Empty response from server.";
        } else {
            outError = L"HTTP status " + std::to_wstring(status);
        }
    } else {
        outError = L"Network error while contacting GitHub.";
    }

    WinHttpCloseHandle(req);
    WinHttpCloseHandle(conn);
    WinHttpCloseHandle(session);
    return ok;
}

bool ResolveLatestTagViaRedirect(std::wstring& outTag, std::wstring& outError) {
    HINTERNET session = WinHttpOpen(L"SnowPals-Updater/1.0",
                                    WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                                    WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    if (!session) {
        outError = L"Failed to open HTTP session.";
        return false;
    }
    WinHttpSetTimeouts(session, 10000, 10000, 15000, 15000);

    HINTERNET conn = WinHttpConnect(session, L"github.com", INTERNET_DEFAULT_HTTPS_PORT, 0);
    if (!conn) {
        WinHttpCloseHandle(session);
        outError = L"Failed to connect to GitHub.";
        return false;
    }

    HINTERNET req = WinHttpOpenRequest(conn, L"HEAD", L"/juhee200/snow-pals/releases/latest", nullptr,
                                       WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, WINHTTP_FLAG_SECURE);
    if (!req) {
        WinHttpCloseHandle(conn);
        WinHttpCloseHandle(session);
        outError = L"Failed to create HTTP request.";
        return false;
    }

    DWORD disableRedirects = WINHTTP_DISABLE_REDIRECTS;
    WinHttpSetOption(req, WINHTTP_OPTION_DISABLE_FEATURE, &disableRedirects, sizeof(disableRedirects));

    bool ok = false;
    if (WinHttpSendRequest(req, WINHTTP_NO_ADDITIONAL_HEADERS, 0, WINHTTP_NO_REQUEST_DATA, 0, 0, 0) &&
        WinHttpReceiveResponse(req, nullptr)) {
        DWORD status = 0;
        DWORD statusSize = sizeof(status);
        WinHttpQueryHeaders(req, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                            WINHTTP_HEADER_NAME_BY_INDEX, &status, &statusSize, WINHTTP_NO_HEADER_INDEX);
        if (status >= 300 && status < 400) {
            DWORD locBytes = 0;
            WinHttpQueryHeaders(req, WINHTTP_QUERY_LOCATION, WINHTTP_HEADER_NAME_BY_INDEX,
                                nullptr, &locBytes, WINHTTP_NO_HEADER_INDEX);
            if (locBytes > 0) {
                std::wstring location(locBytes / sizeof(wchar_t), L'\0');
                if (WinHttpQueryHeaders(req, WINHTTP_QUERY_LOCATION, WINHTTP_HEADER_NAME_BY_INDEX,
                                        location.data(), &locBytes, WINHTTP_NO_HEADER_INDEX)) {
                    while (!location.empty() && location.back() == L'\0') location.pop_back();
                    const std::wstring marker = L"/releases/tag/";
                    size_t pos = location.find(marker);
                    if (pos != std::wstring::npos) {
                        std::wstring tag = location.substr(pos + marker.size());
                        size_t cut = tag.find_first_of(L"/?#");
                        if (cut != std::wstring::npos) tag = tag.substr(0, cut);
                        if (!tag.empty()) {
                            outTag = tag;
                            ok = true;
                        }
                    }
                }
            }
        }
        if (!ok) outError = L"HTTP status " + std::to_wstring(status);
    } else {
        outError = L"Network error while contacting GitHub.";
    }

    WinHttpCloseHandle(req);
    WinHttpCloseHandle(conn);
    WinHttpCloseHandle(session);
    return ok;
}

} // namespace

bool WinUpdater::IsNewerVersion(const std::wstring& remote, const std::wstring& local) {
    auto r = ParseSemver(remote);
    auto l = ParseSemver(local);
    size_t n = std::max(r.size(), l.size());
    for (size_t i = 0; i < n; ++i) {
        int rv = (i < r.size()) ? r[i] : 0;
        int lv = (i < l.size()) ? l[i] : 0;
        if (rv != lv) return rv > lv;
    }
    return false;
}

WinReleaseInfo WinUpdater::CheckLatest(const std::wstring& currentVersion) {
    WinReleaseInfo info;
    std::wstring tagWide;
    std::wstring redirectErr;
    // Prefer the web releases/latest redirect first so shared/corporate IPs avoid GitHub API 60 req/hr 403 limits.
    if (ResolveLatestTagViaRedirect(tagWide, redirectErr)) {
        info.ok = true;
        info.tagName = tagWide;
        info.version = (!info.tagName.empty() && (info.tagName[0] == L'v' || info.tagName[0] == L'V'))
            ? info.tagName.substr(1) : info.tagName;
        info.exeUrl = L"https://github.com/juhee200/snow-pals/releases/download/" +
            info.tagName + L"/SnowPals-" + info.version + L"-win64.exe";
        info.hasUpdate = !info.exeUrl.empty() && IsNewerVersion(info.version, currentVersion);
        return info;
    }

    std::vector<char> body;
    std::wstring err;
    if (!HttpGetBytes(L"https://api.github.com/repos/juhee200/snow-pals/releases/latest", body, err)) {
        info.error = err;
        return info;
    }

    std::string json(body.begin(), body.end());
    std::string tag = ExtractJsonStringField(json, "tag_name");
    if (tag.empty()) {
        info.error = L"Could not parse latest release version.";
        return info;
    }

    std::string exeUrl = FindExeDownloadUrl(json);
    info.ok = true;
    info.tagName = Utf8ToWide(tag);
    info.version = (!info.tagName.empty() && (info.tagName[0] == L'v' || info.tagName[0] == L'V'))
        ? info.tagName.substr(1) : info.tagName;
    info.exeUrl = Utf8ToWide(exeUrl);
    info.hasUpdate = !info.exeUrl.empty() && IsNewerVersion(info.version, currentVersion);
    return info;
}

bool WinUpdater::DownloadAndLaunchSwap(const std::wstring& exeUrl, std::wstring& outError) {
    std::vector<char> exeBytes;
    if (!HttpGetBytes(exeUrl, exeBytes, outError)) {
        return false;
    }
    // Sanity check: must be a valid Windows PE executable ("MZ") and > 100 KB
    if (exeBytes.size() < 100 * 1024 || exeBytes[0] != 'M' || exeBytes[1] != 'Z') {
        outError = L"Downloaded file is not a valid Windows executable.";
        return false;
    }

    wchar_t selfPathBuf[MAX_PATH] = {};
    if (GetModuleFileNameW(nullptr, selfPathBuf, MAX_PATH) == 0) {
        outError = L"Failed to resolve current executable path.";
        return false;
    }
    fs::path selfPath(selfPathBuf);
    fs::path stagingPath = selfPath;
    stagingPath += L".update.exe";

    {
        std::ofstream out{ stagingPath, std::ios::binary | std::ios::trunc };
        if (!out.is_open()) {
            outError = L"Could not write update file next to SnowPals.exe.";
            return false;
        }
        out.write(exeBytes.data(), static_cast<std::streamsize>(exeBytes.size()));
        if (!out.good()) {
            outError = L"Failed while saving update file.";
            return false;
        }
    }

    auto escapePsSingle = [](const std::wstring& s) {
        std::wstring out;
        out.reserve(s.size());
        for (wchar_t c : s) {
            if (c == L'\'') out += L"''";
            else out.push_back(c);
        }
        return out;
    };

    // Spawn hidden PowerShell swapper: wait for current PID to exit, replace exe, relaunch
    DWORD pid = GetCurrentProcessId();
    std::wstring psScript =
        L"$p=" + std::to_wstring(pid) + L"; "
        L"while (Get-Process -Id $p -ErrorAction SilentlyContinue) { Start-Sleep -Milliseconds 150 }; "
        L"Start-Sleep -Milliseconds 250; "
        L"Move-Item -Force -LiteralPath '" + escapePsSingle(stagingPath.wstring()) +
        L"' -Destination '" + escapePsSingle(selfPath.wstring()) + L"'; "
        L"Start-Process -FilePath '" + escapePsSingle(selfPath.wstring()) + L"'";

    std::wstring cmdLine = L"powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command \"" + psScript + L"\"";
    std::vector<wchar_t> mutableCmd(cmdLine.begin(), cmdLine.end());
    mutableCmd.push_back(L'\0');

    STARTUPINFOW si{};
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_HIDE;
    PROCESS_INFORMATION pi{};

    if (!CreateProcessW(nullptr, mutableCmd.data(), nullptr, nullptr, FALSE,
                        CREATE_NO_WINDOW | DETACHED_PROCESS, nullptr, nullptr, &si, &pi)) {
        std::error_code ec;
        fs::remove(stagingPath, ec);
        outError = L"Failed to launch updater helper.";
        return false;
    }
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return true;
}
