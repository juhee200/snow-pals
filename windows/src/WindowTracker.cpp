#include "WindowTracker.h"
#include <dwmapi.h>
#include <string>

namespace {

struct EnumContext {
    DWORD ownPid;
    std::vector<TrackedWindow>* out;
};

bool IsSystemShellClass(HWND hwnd) {
    wchar_t cls[128] = {};
    if (GetClassNameW(hwnd, cls, 128) == 0) return false;
    std::wstring name(cls);
    return name == L"Progman" ||
           name == L"WorkerW" ||
           name == L"Shell_TrayWnd" ||
           name == L"Shell_SecondaryTrayWnd" ||
           name == L"Windows.UI.Core.CoreWindow" ||
           name == L"ApplicationManager_ImmersiveShellWindow" ||
           name == L"EdgeUiInputTopWndClass" ||
           name == L"ForegroundStaging";
}

BOOL CALLBACK EnumWindowsProc(HWND hwnd, LPARAM lParam) {
    auto* ctx = reinterpret_cast<EnumContext*>(lParam);
    if (!IsWindowVisible(hwnd) || IsIconic(hwnd)) return TRUE;

    DWORD pid = 0;
    GetWindowThreadProcessId(hwnd, &pid);
    if (pid == 0 || pid == ctx->ownPid) return TRUE;

    // Skip cloaked windows (hidden UWP apps or windows on other Virtual Desktops)
    DWORD cloaked = 0;
    if (SUCCEEDED(DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, &cloaked, sizeof(cloaked))) && cloaked != 0) {
        return TRUE;
    }

    LONG_PTR exStyle = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    if ((exStyle & WS_EX_TOOLWINDOW) != 0) return TRUE;
    if ((exStyle & WS_EX_NOACTIVATE) != 0 && (exStyle & WS_EX_TRANSPARENT) != 0) return TRUE;

    // Skip owned floating popups unless they have an appwindow style
    if (GetWindow(hwnd, GW_OWNER) != nullptr && (exStyle & WS_EX_APPWINDOW) == 0) {
        return TRUE;
    }

    if (IsSystemShellClass(hwnd)) return TRUE;

    RECT r{};
    if (FAILED(DwmGetWindowAttribute(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, &r, sizeof(r)))) {
        if (!GetWindowRect(hwnd, &r)) return TRUE;
    }

    float w = static_cast<float>(r.right - r.left);
    float h = static_cast<float>(r.bottom - r.top);
    if (w < 80.0f || h < 50.0f) return TRUE;

    ctx->out->push_back(TrackedWindow{
        reinterpret_cast<uintptr_t>(hwnd),
        pid,
        static_cast<float>(r.left),
        static_cast<float>(r.top),
        w,
        h
    });
    return TRUE;
}

} // namespace

std::vector<TrackedWindow> WindowTracker::VisibleWindows(DWORD ownPid) {
    std::vector<TrackedWindow> result;
    result.reserve(32);
    EnumContext ctx{ ownPid, &result };
    EnumWindows(EnumWindowsProc, reinterpret_cast<LPARAM>(&ctx));
    return result;
}
