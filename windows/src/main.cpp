#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <shlobj.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <map>
#include <memory>
#include <random>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#include "Overlay.h"
#include "Updater.h"
#include "WindowTracker.h"
#include "EmbeddedResources.h"

namespace fs = std::filesystem;

namespace {

constexpr wchar_t kTrayClassName[] = L"SnowPalsTrayWindow";
constexpr UINT kTrayIconId = 1;
constexpr UINT WM_TRAYICON = WM_APP + 1;
constexpr UINT WM_UPDATE_CHECK_DONE = WM_APP + 2;
constexpr UINT WM_UPDATE_INSTALL_DONE = WM_APP + 3;

enum MenuId : UINT {
    IDM_SNOWING = 1001,
    IDM_SWEEPER = 1002,
    IDM_BURROW = 1003,
    IDM_INTENSITY_LIGHT = 1010,
    IDM_INTENSITY_NORMAL = 1011,
    IDM_INTENSITY_HEAVY = 1012,
    IDM_THEME_CHIIKAWA = 1020,
    IDM_THEME_TWINKLE = 1021,
    IDM_THEME_CUSTOM = 1022,
    IDM_THEME_CLASSIC = 1023,
    IDM_THEME_POKEMON = 1024,
    IDM_PAL_BASE = 1030, // + count (0, 1, 3, 5, 7, 8, 10)
    IDM_OPEN_FOLDER = 1050,
    IDM_RELOAD_CHARS = 1051,
    IDM_CLEAR_SNOW = 1052,
    IDM_CHECK_UPDATE = 1055,
    IDM_STARTUP = 1053,
    IDM_VERSION_INFO = 1054,
    IDM_QUIT = 1099,
};

enum class Theme {
    Chiikawa,
    Twinkle,
    Pokemon,
    Custom,
    Classic,
};

bool IsKoreanLocale() {
    return PRIMARYLANGID(GetUserDefaultUILanguage()) == LANG_KOREAN;
}

const wchar_t* LText(const wchar_t* ko, const wchar_t* en) {
    return IsKoreanLocale() ? ko : en;
}

std::wstring GetAppDataDir() {
    PWSTR raw = nullptr;
    std::wstring base;
    if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_RoamingAppData, 0, nullptr, &raw)) && raw) {
        base = raw;
        CoTaskMemFree(raw);
    } else {
        base = L".";
    }
    return base + L"\\SnowPals";
}

std::wstring GetCharacterFolder() {
    return GetAppDataDir() + L"\\Characters";
}

std::wstring GetSettingsPath() {
    return GetAppDataDir() + L"\\settings.ini";
}

bool IsStartupEnabled() {
    HKEY key = nullptr;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Run", 0, KEY_READ, &key) != ERROR_SUCCESS) {
        return false;
    }
    DWORD type = 0;
    DWORD size = 0;
    bool exists = (RegQueryValueExW(key, L"SnowPals", nullptr, &type, nullptr, &size) == ERROR_SUCCESS);
    RegCloseKey(key);
    return exists;
}

void SetStartupEnabled(bool enable) {
    HKEY key = nullptr;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Run", 0, KEY_SET_VALUE, &key) != ERROR_SUCCESS) {
        return;
    }
    if (enable) {
        wchar_t exePath[MAX_PATH] = {};
        GetModuleFileNameW(nullptr, exePath, MAX_PATH);
        std::wstring value = L"\"";
        value += exePath;
        value += L"\"";
        RegSetValueExW(key, L"SnowPals", 0, REG_SZ,
                       reinterpret_cast<const BYTE*>(value.c_str()),
                       static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t)));
    } else {
        RegDeleteValueW(key, L"SnowPals");
    }
    RegCloseKey(key);
}

class SnowPalsApp {
public:
    bool Init(HINSTANCE hInstance) {
        hInstance_ = hInstance;
        ownPid_ = GetCurrentProcessId();
        LoadSettings();

        if (!gfx_.Initialize()) return false;
        if (!MonitorOverlay::RegisterWindowClass(hInstance_)) return false;

        WNDCLASSEXW wc{};
        wc.cbSize = sizeof(wc);
        wc.lpfnWndProc = TrayWndProc;
        wc.hInstance = hInstance_;
        wc.lpszClassName = kTrayClassName;
        RegisterClassExW(&wc);

        trayHwnd_ = CreateWindowExW(0, kTrayClassName, L"SnowPals", 0, 0, 0, 0, 0,
                                    HWND_MESSAGE, nullptr, hInstance_, this);
        if (!trayHwnd_) return false;

        SetupTrayIcon();
        LoadEmbeddedAssets();
        RebuildOverlays();
        StartUpdateCheckAsync(false, 4000);
        return true;
    }

    int Run() {
        LARGE_INTEGER freq{};
        QueryPerformanceFrequency(&freq);
        LARGE_INTEGER lastCounter{};
        QueryPerformanceCounter(&lastCounter);

        MSG msg{};
        while (running_) {
            while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
                if (msg.message == WM_QUIT) {
                    running_ = false;
                    break;
                }
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
            if (!running_) break;

            if (needRebuildOverlays_) {
                needRebuildOverlays_ = false;
                RebuildOverlays();
            }

            LARGE_INTEGER now{};
            QueryPerformanceCounter(&now);
            double dt = static_cast<double>(now.QuadPart - lastCounter.QuadPart) / static_cast<double>(freq.QuadPart);
            lastCounter = now;
            dt = std::max(0.001, std::min(dt, 0.05));

            Tick(dt);

            // Sync smoothly to Desktop Window Manager VSync (~60fps+)
            if (FAILED(DwmFlush())) {
                Sleep(16);
            }
        }

        RemoveTrayIcon();
        overlays_.clear();
        return 0;
    }

private:
    static LRESULT CALLBACK TrayWndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
        SnowPalsApp* self = nullptr;
        if (msg == WM_NCCREATE) {
            auto* cs = reinterpret_cast<CREATESTRUCTW*>(lParam);
            self = reinterpret_cast<SnowPalsApp*>(cs->lpCreateParams);
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
        } else {
            self = reinterpret_cast<SnowPalsApp*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
        }
        if (self) return self->HandleMessage(hwnd, msg, wParam, lParam);
        return DefWindowProcW(hwnd, msg, wParam, lParam);
    }

    LRESULT HandleMessage(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
        switch (msg) {
            case WM_TRAYICON:
                if (LOWORD(lParam) == WM_RBUTTONUP || LOWORD(lParam) == WM_LBUTTONUP || LOWORD(lParam) == WM_CONTEXTMENU) {
                    ShowContextMenu();
                }
                return 0;
            case WM_COMMAND:
                HandleMenuCommand(LOWORD(wParam));
                return 0;
            case WM_DISPLAYCHANGE:
                needRebuildOverlays_ = true;
                return 0;
            case WM_UPDATE_CHECK_DONE: {
                std::unique_ptr<WinReleaseInfo> info(reinterpret_cast<WinReleaseInfo*>(lParam));
                bool userInitiated = (wParam != 0);
                checkingUpdate_ = false;
                if (info && info->ok) {
                    if (info->hasUpdate) {
                        availableUpdate_ = *info;
                        if (userInitiated) PromptAndInstallUpdate();
                    } else {
                        availableUpdate_ = WinReleaseInfo{};
                        if (userInitiated) {
                            std::wstring msg = IsKoreanLocale()
                                ? (L"현재 최신 버전(" + std::wstring(kAppVersionWide) + L")을 사용 중입니다.")
                                : (L"You are already on the latest version (" + std::wstring(kAppVersionWide) + L").");
                            MessageBoxW(nullptr, msg.c_str(), L"SnowPals", MB_OK | MB_ICONINFORMATION);
                        }
                    }
                } else if (userInitiated) {
                    std::wstring err = (info && !info->error.empty()) ? info->error : L"Unknown error";
                    std::wstring msg = IsKoreanLocale()
                        ? (L"최신 버전을 확인하지 못했습니다.\n" + err)
                        : (L"Could not check for updates.\n" + err);
                    MessageBoxW(nullptr, msg.c_str(), L"SnowPals", MB_OK | MB_ICONWARNING);
                }
                return 0;
            }
            case WM_UPDATE_INSTALL_DONE: {
                std::unique_ptr<std::wstring> err(reinterpret_cast<std::wstring*>(lParam));
                installingUpdate_ = false;
                if (wParam != 0) {
                    running_ = false;
                } else {
                    std::wstring detail = err ? *err : L"";
                    std::wstring msg = IsKoreanLocale()
                        ? (L"업데이트에 실패했습니다.\n" + detail)
                        : (L"Update failed.\n" + detail);
                    MessageBoxW(nullptr, msg.c_str(), L"SnowPals", MB_OK | MB_ICONERROR);
                }
                return 0;
            }
            case WM_DESTROY:
                running_ = false;
                PostQuitMessage(0);
                return 0;
            default:
                return DefWindowProcW(hwnd, msg, wParam, lParam);
        }
    }

    void SetupTrayIcon() {
        trayIcon_ = LoadIconW(hInstance_, MAKEINTRESOURCEW(IDI_APP_ICON));
        if (!trayIcon_) trayIcon_ = LoadIconW(nullptr, IDI_APPLICATION);

        NOTIFYICONDATAW nid{};
        nid.cbSize = sizeof(nid);
        nid.hWnd = trayHwnd_;
        nid.uID = kTrayIconId;
        nid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
        nid.uCallbackMessage = WM_TRAYICON;
        nid.hIcon = trayIcon_;
        wcscpy_s(nid.szTip, L"SnowPals");
        Shell_NotifyIconW(NIM_ADD, &nid);
    }

    void RemoveTrayIcon() {
        NOTIFYICONDATAW nid{};
        nid.cbSize = sizeof(nid);
        nid.hWnd = trayHwnd_;
        nid.uID = kTrayIconId;
        Shell_NotifyIconW(NIM_DELETE, &nid);
    }

    Microsoft::WRL::ComPtr<ID2D1Bitmap> LoadEmbeddedPng(UINT resourceId) {
        HRSRC res = FindResourceW(hInstance_, MAKEINTRESOURCEW(resourceId), RT_RCDATA);
        if (!res) return nullptr;
        DWORD size = SizeofResource(hInstance_, res);
        HGLOBAL mem = LoadResource(hInstance_, res);
        if (!mem || size == 0) return nullptr;
        void* ptr = LockResource(mem);
        return gfx_.LoadBitmapFromMemory(ptr, size);
    }

    std::vector<PalSpriteSet> GroupSprites(const std::vector<std::pair<std::wstring, Microsoft::WRL::ComPtr<ID2D1Bitmap>>>& items) {
        std::vector<std::wstring> order;
        struct Pair {
            Microsoft::WRL::ComPtr<ID2D1Bitmap> walk;
            Microsoft::WRL::ComPtr<ID2D1Bitmap> idle;
        };
        std::unordered_map<std::wstring, Pair> grouped;

        for (const auto& item : items) {
            if (!item.second) continue;
            fs::path p(item.first);
            std::wstring stem = p.stem().wstring();
            std::wstring key;
            bool isIdle = false;
            if (stem.size() > 5 && stem.substr(stem.size() - 5) == L"_walk") {
                key = stem.substr(0, stem.size() - 5);
                isIdle = false;
            } else if (stem.size() > 5 && stem.substr(stem.size() - 5) == L"_idle") {
                key = stem.substr(0, stem.size() - 5);
                isIdle = true;
            } else {
                key = p.filename().wstring();
                isIdle = false;
            }
            if (grouped.find(key) == grouped.end()) order.push_back(key);
            auto& entry = grouped[key];
            if (isIdle) entry.idle = item.second;
            else entry.walk = item.second;
        }

        std::vector<PalSpriteSet> sets;
        for (const auto& key : order) {
            const auto& entry = grouped[key];
            auto primary = entry.walk ? entry.walk : entry.idle;
            if (!primary) continue;
            sets.push_back(PalSpriteSet{ primary, entry.walk ? entry.idle : nullptr });
            if (sets.size() >= 20) break;
        }
        return sets;
    }

    void LoadEmbeddedAssets() {
        std::vector<std::pair<std::wstring, Microsoft::WRL::ComPtr<ID2D1Bitmap>>> chiikawaRaw;
        std::vector<std::pair<std::wstring, Microsoft::WRL::ComPtr<ID2D1Bitmap>>> twinkleRaw;
        std::vector<std::pair<std::wstring, Microsoft::WRL::ComPtr<ID2D1Bitmap>>> pokemonRaw;

        for (const auto& entry : kEmbeddedPngs) {
            auto bmp = LoadEmbeddedPng(entry.resourceId);
            if (!bmp) continue;
            std::wstring path(entry.relativePath);
            if (path.rfind(L"Themes/chiikawa/", 0) == 0) {
                chiikawaRaw.emplace_back(path.substr(16), bmp);
            } else if (path.rfind(L"Themes/twinkle/", 0) == 0) {
                twinkleRaw.emplace_back(path.substr(15), bmp);
                if (path == L"Themes/twinkle/06_snowman.png") {
                    twinkleSweeper_ = bmp;
                }
            } else if (path.rfind(L"Themes/pokemon/", 0) == 0) {
                pokemonRaw.emplace_back(path.substr(15), bmp);
                if (path == L"Themes/pokemon/01_pikachu.png") {
                    pokemonSweeper_ = bmp;
                }
            } else if (path == L"Sweeper/usagi_broom.png") {
                chiikawaSweeper_ = bmp;
            }
        }

        std::sort(chiikawaRaw.begin(), chiikawaRaw.end(), [](const auto& a, const auto& b) { return a.first < b.first; });
        std::sort(twinkleRaw.begin(), twinkleRaw.end(), [](const auto& a, const auto& b) { return a.first < b.first; });
        std::sort(pokemonRaw.begin(), pokemonRaw.end(), [](const auto& a, const auto& b) { return a.first < b.first; });

        chiikawaSets_ = GroupSprites(chiikawaRaw);
        twinkleSets_ = GroupSprites(twinkleRaw);
        pokemonSets_ = GroupSprites(pokemonRaw);
    }

    std::vector<PalSpriteSet> LoadCustomSprites() {
        std::wstring dir = GetCharacterFolder();
        std::error_code ec;
        if (!fs::exists(dir, ec)) return {};

        std::vector<fs::path> files;
        for (const auto& entry : fs::directory_iterator(dir, ec)) {
            if (!entry.is_regular_file()) continue;
            auto ext = entry.path().extension().wstring();
            std::transform(ext.begin(), ext.end(), ext.begin(), ::towlower);
            if (ext == L".png" || ext == L".webp" || ext == L".jpg" || ext == L".jpeg") {
                files.push_back(entry.path());
            }
        }
        std::sort(files.begin(), files.end());

        std::vector<std::pair<std::wstring, Microsoft::WRL::ComPtr<ID2D1Bitmap>>> loaded;
        for (const auto& p : files) {
            auto bmp = gfx_.LoadBitmapFromFile(p.wstring());
            if (bmp) loaded.emplace_back(p.filename().wstring(), bmp);
        }
        return GroupSprites(loaded);
    }

    void RebuildOverlays() {
        overlays_.clear();
        struct MonitorEnumCtx {
            SnowPalsApp* app;
        } ctx{ this };

        EnumDisplayMonitors(nullptr, nullptr, [](HMONITOR hMon, HDC, LPRECT, LPARAM lParam) -> BOOL {
            auto* c = reinterpret_cast<MonitorEnumCtx*>(lParam);
            auto overlay = std::make_unique<MonitorOverlay>(c->app->gfx_, c->app->hInstance_, hMon);
            if (overlay->IsValid()) {
                c->app->overlays_.push_back(std::move(overlay));
            }
            return TRUE;
        }, reinterpret_cast<LPARAM>(&ctx));

        ApplySettings();
    }

    void ApplySettings() {
        std::vector<PalSpriteSet> sets;
        Microsoft::WRL::ComPtr<ID2D1Bitmap> sweeper;

        switch (theme_) {
            case Theme::Chiikawa:
                sets = chiikawaSets_;
                sweeper = chiikawaSweeper_;
                break;
            case Theme::Twinkle:
                sets = twinkleSets_;
                sweeper = twinkleSweeper_ ? twinkleSweeper_ : (sets.empty() ? nullptr : sets[0].walk);
                break;
            case Theme::Pokemon:
                sets = pokemonSets_;
                sweeper = pokemonSweeper_ ? pokemonSweeper_ : (sets.empty() ? nullptr : sets[0].walk);
                break;
            case Theme::Custom:
                sets = LoadCustomSprites();
                sweeper = !sets.empty() ? sets[0].walk : chiikawaSweeper_;
                break;
            case Theme::Classic:
                sets.clear();
                sweeper = nullptr;
                break;
        }

        std::mt19937 rng(std::random_device{}());
        for (auto& ov : overlays_) {
            auto assigned = sets;
            if (assigned.size() > 1 && palCount_ < static_cast<int>(assigned.size())) {
                std::shuffle(assigned.begin(), assigned.end(), rng);
            }
            ov->Scene().SetSpriteSets(assigned);
            ov->Scene().SetSweeperImage(sweeper);
            ov->Scene().SetSweeperEnabled(sweeperEnabled_);
            ov->Scene().SetBurrowEnabled(burrowEnabled_);
            ov->Scene().SetSnowing(snowing_);
            ov->Scene().SetIntensity(intensity_);
            ov->Scene().SetPalCount(palCount_);
            if (!burrowEnabled_ && !ov->IsMouseDown()) {
                ov->SetMouseCaptureEnabled(false);
            }
        }
    }

    void Tick(double dt) {
        clock_ += dt;
        ++tickCount_;

        bool queryWindows = (tickCount_ == 1 || tickCount_ % 6 == 0 || (clock_ - windowsMovedAt_) < 1.0);
        std::vector<TrackedWindow> globalWindows;
        if (queryWindows) {
            globalWindows = WindowTracker::VisibleWindows(ownPid_);
            std::vector<RectF> frames;
            frames.reserve(globalWindows.size());
            for (const auto& w : globalWindows) {
                frames.push_back(RectF{ w.x, w.y, w.width, w.height });
            }
            if (frames != lastFrames_) {
                lastFrames_ = std::move(frames);
                windowsMovedAt_ = clock_;
            }
        }

        POINT cursor{};
        bool hasCursor = (GetCursorPos(&cursor) != FALSE);

        for (auto& ov : overlays_) {
            if (queryWindows) {
                std::vector<TrackedWindow> localWindows;
                localWindows.reserve(globalWindows.size());
                for (const auto& w : globalWindows) {
                    localWindows.push_back(TrackedWindow{
                        w.id, w.pid,
                        w.x - ov->OriginX(),
                        w.y - ov->OriginY(),
                        w.width, w.height
                    });
                }
                ov->Scene().UpdateWindows(localWindows);
            }
            ov->Scene().Step(dt);

            bool shouldCapture = false;
            if (ov->IsMouseDown()) {
                shouldCapture = true;
            } else if (burrowEnabled_ && hasCursor) {
                float lx = static_cast<float>(cursor.x) - ov->OriginX();
                float ly = static_cast<float>(cursor.y) - ov->OriginY();
                shouldCapture = ov->Scene().IsPointInFloorSnow(lx, ly);
            }
            ov->SetMouseCaptureEnabled(shouldCapture);

            ov->RenderAndPresent();
        }
    }

    void ShowContextMenu() {
        HMENU menu = CreatePopupMenu();
        AppendMenuW(menu, MF_STRING | (snowing_ ? MF_CHECKED : 0), IDM_SNOWING,
                    LText(L"눈 내리기", L"Snowfall"));
        AppendMenuW(menu, MF_STRING | (sweeperEnabled_ ? MF_CHECKED : 0), IDM_SWEEPER,
                    LText(L"바닥 눈 청소부 (끄면 계속 쌓임)", L"Floor Snow Sweeper"));
        AppendMenuW(menu, MF_STRING | (burrowEnabled_ ? MF_CHECKED : 0), IDM_BURROW,
                    LText(L"바닥 눈굴 파기 (클릭·드래그)", L"Floor Snow Burrow (Click & Drag)"));

        HMENU amountMenu = CreatePopupMenu();
        AppendMenuW(amountMenu, MF_STRING | (intensity_ == 0.5 ? MF_CHECKED : 0), IDM_INTENSITY_LIGHT, LText(L"적게", L"Light"));
        AppendMenuW(amountMenu, MF_STRING | (intensity_ == 1.0 ? MF_CHECKED : 0), IDM_INTENSITY_NORMAL, LText(L"보통", L"Normal"));
        AppendMenuW(amountMenu, MF_STRING | (intensity_ == 2.0 ? MF_CHECKED : 0), IDM_INTENSITY_HEAVY, LText(L"많이", L"Heavy"));
        AppendMenuW(menu, MF_POPUP, reinterpret_cast<UINT_PTR>(amountMenu), LText(L"눈 양", L"Snow Amount"));

        HMENU themeMenu = CreatePopupMenu();
        if (!chiikawaSets_.empty()) {
            AppendMenuW(themeMenu, MF_STRING | (theme_ == Theme::Chiikawa ? MF_CHECKED : 0), IDM_THEME_CHIIKAWA,
                        LText(L"치이카와", L"Chiikawa"));
        }
        if (!twinkleSets_.empty()) {
            AppendMenuW(themeMenu, MF_STRING | (theme_ == Theme::Twinkle ? MF_CHECKED : 0), IDM_THEME_TWINKLE,
                        LText(L"트윙클트윙클", L"Twinkle Twinkle"));
        }
        if (!pokemonSets_.empty()) {
            AppendMenuW(themeMenu, MF_STRING | (theme_ == Theme::Pokemon ? MF_CHECKED : 0), IDM_THEME_POKEMON,
                        LText(L"포켓몬", L"Pokémon"));
        }
        if (!chiikawaSets_.empty() || !twinkleSets_.empty() || !pokemonSets_.empty()) {
            AppendMenuW(themeMenu, MF_SEPARATOR, 0, nullptr);
        }
        AppendMenuW(themeMenu, MF_STRING | (theme_ == Theme::Custom ? MF_CHECKED : 0), IDM_THEME_CUSTOM,
                    LText(L"사용자 폴더", L"Custom Folder"));
        AppendMenuW(themeMenu, MF_STRING | (theme_ == Theme::Classic ? MF_CHECKED : 0), IDM_THEME_CLASSIC,
                    LText(L"기본 도형 (펭귄·여우·눈사람)", L"Classic (Penguin · Fox · Snowman)"));
        AppendMenuW(menu, MF_POPUP, reinterpret_cast<UINT_PTR>(themeMenu), LText(L"캐릭터", L"Characters"));

        HMENU palMenu = CreatePopupMenu();
        const int counts[] = { 0, 1, 3, 5, 7, 8, 10 };
        for (int c : counts) {
            std::wstring label = IsKoreanLocale() ? (std::to_wstring(c) + L"마리") : (std::to_wstring(c) + L" pals");
            AppendMenuW(palMenu, MF_STRING | (palCount_ == c ? MF_CHECKED : 0), IDM_PAL_BASE + c, label.c_str());
        }
        AppendMenuW(menu, MF_POPUP, reinterpret_cast<UINT_PTR>(palMenu), LText(L"친구 수 (모니터당)", L"Pals (per Display)"));

        AppendMenuW(menu, MF_STRING, IDM_OPEN_FOLDER, LText(L"캐릭터 그림 폴더 열기", L"Open Character Folder"));
        AppendMenuW(menu, MF_STRING, IDM_RELOAD_CHARS, LText(L"캐릭터 그림 다시 불러오기", L"Reload Characters"));
        AppendMenuW(menu, MF_STRING, IDM_CLEAR_SNOW, LText(L"쌓인 눈 치우기", L"Clear Snow"));
        AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        if (installingUpdate_) {
            AppendMenuW(menu, MF_STRING | MF_GRAYED, IDM_CHECK_UPDATE,
                        LText(L"업데이트 다운로드 중…", L"Downloading update…"));
        } else if (availableUpdate_.hasUpdate) {
            std::wstring upLabel = IsKoreanLocale()
                ? (L"새 버전 업데이트 (" + availableUpdate_.tagName + L")…")
                : (L"Update to " + availableUpdate_.tagName + L"…");
            AppendMenuW(menu, MF_STRING, IDM_CHECK_UPDATE, upLabel.c_str());
        } else {
            AppendMenuW(menu, MF_STRING, IDM_CHECK_UPDATE,
                        LText(L"업데이트 확인…", L"Check for Updates…"));
        }
        AppendMenuW(menu, MF_STRING | (IsStartupEnabled() ? MF_CHECKED : 0), IDM_STARTUP,
                    LText(L"Windows 시작 시 자동 실행", L"Launch at Startup"));
        AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        std::wstring verLabel = std::wstring(LText(L"눈친구 ", L"SnowPals ")) + kAppVersionWide;
        AppendMenuW(menu, MF_STRING | MF_GRAYED, IDM_VERSION_INFO, verLabel.c_str());
        AppendMenuW(menu, MF_STRING, IDM_QUIT, LText(L"눈친구 종료", L"Quit SnowPals"));

        POINT pt{};
        GetCursorPos(&pt);
        SetForegroundWindow(trayHwnd_);
        TrackPopupMenu(menu, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN, pt.x, pt.y, 0, trayHwnd_, nullptr);
        PostMessageW(trayHwnd_, WM_NULL, 0, 0);
        DestroyMenu(menu);
    }

    void HandleMenuCommand(UINT cmd) {
        switch (cmd) {
            case IDM_SNOWING:
                snowing_ = !snowing_;
                SaveSettings();
                ApplySettings();
                break;
            case IDM_SWEEPER:
                sweeperEnabled_ = !sweeperEnabled_;
                SaveSettings();
                ApplySettings();
                break;
            case IDM_BURROW:
                burrowEnabled_ = !burrowEnabled_;
                SaveSettings();
                ApplySettings();
                break;
            case IDM_INTENSITY_LIGHT:
                intensity_ = 0.5;
                SaveSettings();
                ApplySettings();
                break;
            case IDM_INTENSITY_NORMAL:
                intensity_ = 1.0;
                SaveSettings();
                ApplySettings();
                break;
            case IDM_INTENSITY_HEAVY:
                intensity_ = 2.0;
                SaveSettings();
                ApplySettings();
                break;
            case IDM_THEME_CHIIKAWA:
                theme_ = Theme::Chiikawa;
                SaveSettings();
                ApplySettings();
                break;
            case IDM_THEME_TWINKLE:
                theme_ = Theme::Twinkle;
                SaveSettings();
                ApplySettings();
                break;
            case IDM_THEME_POKEMON:
                theme_ = Theme::Pokemon;
                SaveSettings();
                ApplySettings();
                break;
            case IDM_THEME_CUSTOM:
                theme_ = Theme::Custom;
                if (LoadCustomSprites().empty()) OpenCharacterFolder();
                SaveSettings();
                ApplySettings();
                break;
            case IDM_THEME_CLASSIC:
                theme_ = Theme::Classic;
                SaveSettings();
                ApplySettings();
                break;
            case IDM_OPEN_FOLDER:
                OpenCharacterFolder();
                break;
            case IDM_RELOAD_CHARS:
                ApplySettings();
                break;
            case IDM_CLEAR_SNOW:
                for (auto& ov : overlays_) ov->Scene().ClearSnow();
                break;
            case IDM_CHECK_UPDATE:
                if (installingUpdate_ || checkingUpdate_) break;
                if (availableUpdate_.hasUpdate) {
                    PromptAndInstallUpdate();
                } else {
                    StartUpdateCheckAsync(true, 0);
                }
                break;
            case IDM_STARTUP:
                SetStartupEnabled(!IsStartupEnabled());
                break;
            case IDM_QUIT:
                running_ = false;
                break;
            default:
                if (cmd >= IDM_PAL_BASE && cmd <= IDM_PAL_BASE + 20) {
                    palCount_ = static_cast<int>(cmd - IDM_PAL_BASE);
                    SaveSettings();
                    ApplySettings();
                }
                break;
        }
    }

    void StartUpdateCheckAsync(bool userInitiated, DWORD delayMs) {
        if (checkingUpdate_ || installingUpdate_) return;
        checkingUpdate_ = true;
        HWND targetHwnd = trayHwnd_;
        std::wstring curVer(kAppVersionWide);
        std::thread([targetHwnd, curVer, userInitiated, delayMs]() {
            if (delayMs > 0) Sleep(delayMs);
            auto* result = new WinReleaseInfo(WinUpdater::CheckLatest(curVer));
            if (!PostMessageW(targetHwnd, WM_UPDATE_CHECK_DONE, userInitiated ? 1 : 0, reinterpret_cast<LPARAM>(result))) {
                delete result;
            }
        }).detach();
    }

    void PromptAndInstallUpdate() {
        if (!availableUpdate_.hasUpdate || availableUpdate_.exeUrl.empty() || installingUpdate_) return;
        std::wstring msg = IsKoreanLocale()
            ? (L"새 버전 " + availableUpdate_.tagName + L"이(가) 출시되었습니다. (현재 " +
               std::wstring(kAppVersionWide) + L")\n지금 자동으로 다운로드하고 업데이트할까요?")
            : (L"A new version " + availableUpdate_.tagName + L" is available (current: " +
               std::wstring(kAppVersionWide) + L").\nDownload and install automatically now?");
        int choice = MessageBoxW(nullptr, msg.c_str(), L"SnowPals Update", MB_YESNO | MB_ICONQUESTION);
        if (choice != IDYES) return;

        installingUpdate_ = true;
        HWND targetHwnd = trayHwnd_;
        std::wstring url = availableUpdate_.exeUrl;
        std::thread([targetHwnd, url]() {
            std::wstring err;
            bool ok = WinUpdater::DownloadAndLaunchSwap(url, err);
            auto* errPtr = new std::wstring(err);
            if (!PostMessageW(targetHwnd, WM_UPDATE_INSTALL_DONE, ok ? 1 : 0, reinterpret_cast<LPARAM>(errPtr))) {
                delete errPtr;
            }
        }).detach();
    }

    void OpenCharacterFolder() {
        std::wstring dir = GetCharacterFolder();
        std::error_code ec;
        fs::create_directories(dir, ec);
        ShellExecuteW(nullptr, L"open", dir.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
    }

    void LoadSettings() {
        std::wstring path = GetSettingsPath();
        std::ifstream in{ fs::path(path) };
        if (!in.is_open()) return;
        std::string line;
        while (std::getline(in, line)) {
            auto eq = line.find('=');
            if (eq == std::string::npos) continue;
            std::string k = line.substr(0, eq);
            std::string v = line.substr(eq + 1);
            try {
                if (k == "snowing") snowing_ = (v != "0");
                else if (k == "sweeperEnabled") sweeperEnabled_ = (v != "0");
                else if (k == "burrowEnabled") burrowEnabled_ = (v != "0");
                else if (k == "intensity") {
                    double d = std::stod(v);
                    if (d == 0.5 || d == 1.0 || d == 2.0) intensity_ = d;
                } else if (k == "palCount") {
                    palCount_ = std::max(0, std::min(10, std::stoi(v)));
                } else if (k == "theme") {
                    if (v == "chiikawa") theme_ = Theme::Chiikawa;
                    else if (v == "twinkle") theme_ = Theme::Twinkle;
                    else if (v == "pokemon") theme_ = Theme::Pokemon;
                    else if (v == "custom") theme_ = Theme::Custom;
                    else if (v == "classic") theme_ = Theme::Classic;
                }
            } catch (...) {}
        }
    }

    void SaveSettings() {
        std::error_code ec;
        fs::create_directories(GetAppDataDir(), ec);
        std::ofstream out{ fs::path(GetSettingsPath()), std::ios::trunc };
        if (!out.is_open()) return;
        out << "snowing=" << (snowing_ ? 1 : 0) << "\n";
        out << "sweeperEnabled=" << (sweeperEnabled_ ? 1 : 0) << "\n";
        out << "burrowEnabled=" << (burrowEnabled_ ? 1 : 0) << "\n";
        out << "intensity=" << intensity_ << "\n";
        out << "palCount=" << palCount_ << "\n";
        const char* themeStr = "chiikawa";
        if (theme_ == Theme::Twinkle) themeStr = "twinkle";
        else if (theme_ == Theme::Pokemon) themeStr = "pokemon";
        else if (theme_ == Theme::Custom) themeStr = "custom";
        else if (theme_ == Theme::Classic) themeStr = "classic";
        out << "theme=" << themeStr << "\n";
    }

    HINSTANCE hInstance_ = nullptr;
    HWND trayHwnd_ = nullptr;
    HICON trayIcon_ = nullptr;
    DWORD ownPid_ = 0;
    bool running_ = true;
    bool needRebuildOverlays_ = false;
    bool checkingUpdate_ = false;
    bool installingUpdate_ = false;
    WinReleaseInfo availableUpdate_;

    GraphicsContext gfx_;
    std::vector<std::unique_ptr<MonitorOverlay>> overlays_;

    std::vector<PalSpriteSet> chiikawaSets_;
    std::vector<PalSpriteSet> twinkleSets_;
    std::vector<PalSpriteSet> pokemonSets_;
    Microsoft::WRL::ComPtr<ID2D1Bitmap> chiikawaSweeper_;
    Microsoft::WRL::ComPtr<ID2D1Bitmap> twinkleSweeper_;
    Microsoft::WRL::ComPtr<ID2D1Bitmap> pokemonSweeper_;

    bool snowing_ = true;
    bool sweeperEnabled_ = true;
    bool burrowEnabled_ = true;
    double intensity_ = 1.0;
    int palCount_ = 3;
    Theme theme_ = Theme::Chiikawa;

    double clock_ = 0.0;
    uint64_t tickCount_ = 0;
    double windowsMovedAt_ = 0.0;
    std::vector<RectF> lastFrames_;
};

} // namespace

int WINAPI wWinMain(HINSTANCE hInstance, HINSTANCE, PWSTR, int) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);

    HANDLE mutex = CreateMutexW(nullptr, TRUE, L"Local\\SnowPalsSingleInstanceMutex");
    if (mutex && GetLastError() == ERROR_ALREADY_EXISTS) {
        CloseHandle(mutex);
        return 0;
    }

    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

    int exitCode = 0;
    {
        SnowPalsApp app;
        if (app.Init(hInstance)) {
            exitCode = app.Run();
        } else {
            MessageBoxW(nullptr,
                        L"Failed to initialize SnowPals graphics engine (Direct2D / DirectComposition).",
                        L"SnowPals", MB_OK | MB_ICONERROR);
            exitCode = 1;
        }
    }

    CoUninitialize();
    if (mutex) CloseHandle(mutex);
    return exitCode;
}
