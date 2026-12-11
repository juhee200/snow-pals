#include "Overlay.h"

#include <shellscalingapi.h>
#include <windowsx.h>
#include <algorithm>

namespace {

constexpr wchar_t kOverlayClassName[] = L"SnowPalsOverlayWindow";

} // namespace

LRESULT CALLBACK MonitorOverlay::StaticWndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    MonitorOverlay* self = nullptr;
    if (msg == WM_NCCREATE) {
        auto* cs = reinterpret_cast<CREATESTRUCTW*>(lParam);
        self = reinterpret_cast<MonitorOverlay*>(cs->lpCreateParams);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
    } else {
        self = reinterpret_cast<MonitorOverlay*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    }
    if (self) return self->HandleMessage(hwnd, msg, wParam, lParam);
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

LRESULT MonitorOverlay::HandleMessage(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    switch (msg) {
        case WM_NCHITTEST:
            return (captureMouse_ || mouseDown_) ? HTCLIENT : HTTRANSPARENT;
        case WM_MOUSEACTIVATE:
            return MA_NOACTIVATE;
        case WM_ERASEBKGND:
            return 1;
        case WM_LBUTTONDOWN: {
            if (scene_) {
                float x = static_cast<float>(GET_X_LPARAM(lParam));
                float y = static_cast<float>(GET_Y_LPARAM(lParam));
                mouseDown_ = true;
                SetCapture(hwnd);
                scene_->BurrowMouseDown(x, y);
            }
            return 0;
        }
        case WM_MOUSEMOVE: {
            if (mouseDown_ && scene_) {
                float x = static_cast<float>(GET_X_LPARAM(lParam));
                float y = static_cast<float>(GET_Y_LPARAM(lParam));
                scene_->BurrowMouseDragged(x, y);
            }
            return 0;
        }
        case WM_LBUTTONUP: {
            if (mouseDown_) {
                mouseDown_ = false;
                if (GetCapture() == hwnd) ReleaseCapture();
                if (scene_) {
                    float x = static_cast<float>(GET_X_LPARAM(lParam));
                    float y = static_cast<float>(GET_Y_LPARAM(lParam));
                    scene_->BurrowMouseUp(x, y);
                }
            }
            return 0;
        }
        case WM_CAPTURECHANGED: {
            if (mouseDown_) {
                mouseDown_ = false;
                if (scene_) {
                    POINT pt{};
                    GetCursorPos(&pt);
                    ScreenToClient(hwnd, &pt);
                    scene_->BurrowMouseUp(static_cast<float>(pt.x), static_cast<float>(pt.y));
                }
            }
            return 0;
        }
        default:
            return DefWindowProcW(hwnd, msg, wParam, lParam);
    }
}

void MonitorOverlay::SetMouseCaptureEnabled(bool enabled) {
    if (!hwnd_ || captureMouse_ == enabled) return;
    captureMouse_ = enabled;
    LONG_PTR exStyle = GetWindowLongPtrW(hwnd_, GWL_EXSTYLE);
    if (enabled) {
        exStyle &= ~WS_EX_TRANSPARENT;
    } else {
        exStyle |= WS_EX_TRANSPARENT;
    }
    SetWindowLongPtrW(hwnd_, GWL_EXSTYLE, exStyle);
}

bool GraphicsContext::Initialize() {
    D3D_FEATURE_LEVEL featureLevels[] = {
        D3D_FEATURE_LEVEL_11_1,
        D3D_FEATURE_LEVEL_11_0,
        D3D_FEATURE_LEVEL_10_1,
        D3D_FEATURE_LEVEL_10_0,
    };

    UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
    HRESULT hr = D3D11CreateDevice(
        nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, flags,
        featureLevels, ARRAYSIZE(featureLevels), D3D11_SDK_VERSION,
        &d3dDevice, nullptr, nullptr);
    if (FAILED(hr)) {
        // Fallback to WARP software rasterizer if hardware D3D11 is unavailable
        hr = D3D11CreateDevice(
            nullptr, D3D_DRIVER_TYPE_WARP, nullptr, flags,
            featureLevels, ARRAYSIZE(featureLevels), D3D11_SDK_VERSION,
            &d3dDevice, nullptr, nullptr);
        if (FAILED(hr)) return false;
    }

    if (FAILED(d3dDevice.As(&dxgiDevice))) return false;
    if (FAILED(CreateDXGIFactory2(0, IID_PPV_ARGS(&dxgiFactory)))) return false;

    D2D1_FACTORY_OPTIONS opts{};
    if (FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, __uuidof(ID2D1Factory1), &opts, &d2dFactory))) {
        return false;
    }
    if (FAILED(d2dFactory->CreateDevice(dxgiDevice.Get(), &d2dDevice))) return false;
    if (FAILED(d2dDevice->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE, &loaderDc))) return false;
    if (FAILED(DCompositionCreateDevice(dxgiDevice.Get(), IID_PPV_ARGS(&dcompDevice)))) return false;

    if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wicFactory)))) {
        return false;
    }
    return true;
}

Microsoft::WRL::ComPtr<ID2D1Bitmap> GraphicsContext::LoadBitmapFromMemory(const void* data, DWORD size) {
    if (!wicFactory || !loaderDc || !data || size == 0) return nullptr;

    Microsoft::WRL::ComPtr<IWICStream> stream;
    if (FAILED(wicFactory->CreateStream(&stream))) return nullptr;
    if (FAILED(stream->InitializeFromMemory(
            reinterpret_cast<WICInProcPointer>(const_cast<void*>(data)), size))) {
        return nullptr;
    }

    Microsoft::WRL::ComPtr<IWICBitmapDecoder> decoder;
    if (FAILED(wicFactory->CreateDecoderFromStream(
            stream.Get(), nullptr, WICDecodeMetadataCacheOnDemand, &decoder))) {
        return nullptr;
    }

    Microsoft::WRL::ComPtr<IWICBitmapFrameDecode> frame;
    if (FAILED(decoder->GetFrame(0, &frame))) return nullptr;

    Microsoft::WRL::ComPtr<IWICFormatConverter> converter;
    if (FAILED(wicFactory->CreateFormatConverter(&converter))) return nullptr;
    if (FAILED(converter->Initialize(
            frame.Get(), GUID_WICPixelFormat32bppPBGRA,
            WICBitmapDitherTypeNone, nullptr, 0.0, WICBitmapPaletteTypeCustom))) {
        return nullptr;
    }

    Microsoft::WRL::ComPtr<ID2D1Bitmap> bmp;
    if (FAILED(loaderDc->CreateBitmapFromWicBitmap(converter.Get(), nullptr, &bmp))) {
        return nullptr;
    }
    return bmp;
}

Microsoft::WRL::ComPtr<ID2D1Bitmap> GraphicsContext::LoadBitmapFromFile(const std::wstring& path) {
    if (!wicFactory || !loaderDc || path.empty()) return nullptr;

    Microsoft::WRL::ComPtr<IWICBitmapDecoder> decoder;
    if (FAILED(wicFactory->CreateDecoderFromFilename(
            path.c_str(), nullptr, GENERIC_READ, WICDecodeMetadataCacheOnDemand, &decoder))) {
        return nullptr;
    }

    Microsoft::WRL::ComPtr<IWICBitmapFrameDecode> frame;
    if (FAILED(decoder->GetFrame(0, &frame))) return nullptr;

    Microsoft::WRL::ComPtr<IWICFormatConverter> converter;
    if (FAILED(wicFactory->CreateFormatConverter(&converter))) return nullptr;
    if (FAILED(converter->Initialize(
            frame.Get(), GUID_WICPixelFormat32bppPBGRA,
            WICBitmapDitherTypeNone, nullptr, 0.0, WICBitmapPaletteTypeCustom))) {
        return nullptr;
    }

    Microsoft::WRL::ComPtr<ID2D1Bitmap> bmp;
    if (FAILED(loaderDc->CreateBitmapFromWicBitmap(converter.Get(), nullptr, &bmp))) {
        return nullptr;
    }
    return bmp;
}

bool MonitorOverlay::RegisterWindowClass(HINSTANCE hInstance) {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = StaticWndProc;
    wc.hInstance = hInstance;
    wc.lpszClassName = kOverlayClassName;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    return RegisterClassExW(&wc) != 0 || GetLastError() == ERROR_CLASS_ALREADY_EXISTS;
}

MonitorOverlay::MonitorOverlay(GraphicsContext& gfx, HINSTANCE hInstance, HMONITOR hMonitor)
    : gfx_(gfx) {
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    if (!GetMonitorInfoW(hMonitor, &mi)) return;

    const RECT& mon = mi.rcMonitor;
    const RECT& work = mi.rcWork;
    originX_ = static_cast<float>(mon.left);
    originY_ = static_cast<float>(mon.top);
    pixelWidth_ = mon.right - mon.left;
    pixelHeight_ = mon.bottom - mon.top;
    if (pixelWidth_ <= 0 || pixelHeight_ <= 0) return;

    UINT dpiX = 96, dpiY = 96;
    if (FAILED(GetDpiForMonitor(hMonitor, MDT_EFFECTIVE_DPI, &dpiX, &dpiY))) {
        dpiX = 96;
        dpiY = 96;
    }
    float dpiScale = std::max(1.0f, static_cast<float>(dpiX) / 96.0f);
    float rawPxPerCm = static_cast<float>(dpiY) / 2.54f;
    float pointsPerCm = std::max(28.0f * dpiScale, std::min(65.0f * dpiScale, rawPxPerCm));

    float leftInset = static_cast<float>(std::max<LONG>(0, work.left - mon.left));
    float rightInset = static_cast<float>(std::max<LONG>(0, mon.right - work.right));
    float topInset = static_cast<float>(std::max<LONG>(0, work.top - mon.top));
    float bottomInset = static_cast<float>(std::max<LONG>(0, mon.bottom - work.bottom));

    DWORD exStyle = WS_EX_NOREDIRECTIONBITMAP | WS_EX_LAYERED | WS_EX_TRANSPARENT |
                    WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE;
    hwnd_ = CreateWindowExW(
        exStyle, kOverlayClassName, L"SnowPals Overlay", WS_POPUP,
        mon.left, mon.top, pixelWidth_, pixelHeight_,
        nullptr, nullptr, hInstance, this);
    if (!hwnd_) return;

    DXGI_SWAP_CHAIN_DESC1 scDesc{};
    scDesc.Width = static_cast<UINT>(pixelWidth_);
    scDesc.Height = static_cast<UINT>(pixelHeight_);
    scDesc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    scDesc.SampleDesc.Count = 1;
    scDesc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    scDesc.BufferCount = 2;
    scDesc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
    scDesc.AlphaMode = DXGI_ALPHA_MODE_PREMULTIPLIED;
    scDesc.Scaling = DXGI_SCALING_STRETCH;

    if (FAILED(gfx_.dxgiFactory->CreateSwapChainForComposition(
            gfx_.dxgiDevice.Get(), &scDesc, nullptr, &swapChain_))) {
        return;
    }

    if (FAILED(gfx_.d2dDevice->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE, &d2dDc_))) {
        return;
    }
    d2dDc_->SetDpi(96.0f, 96.0f); // Work directly in physical pixels

    Microsoft::WRL::ComPtr<IDXGISurface> backBuffer;
    if (FAILED(swapChain_->GetBuffer(0, IID_PPV_ARGS(&backBuffer)))) return;

    D2D1_BITMAP_PROPERTIES1 bmpProps = D2D1::BitmapProperties1(
        D2D1_BITMAP_OPTIONS_TARGET | D2D1_BITMAP_OPTIONS_CANNOT_DRAW,
        D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED),
        96.0f, 96.0f);
    if (FAILED(d2dDc_->CreateBitmapFromDxgiSurface(backBuffer.Get(), &bmpProps, &targetBitmap_))) {
        return;
    }
    d2dDc_->SetTarget(targetBitmap_.Get());
    d2dDc_->SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);

    if (FAILED(gfx_.dcompDevice->CreateTargetForHwnd(hwnd_, TRUE, &dcompTarget_))) return;
    if (FAILED(gfx_.dcompDevice->CreateVisual(&dcompVisual_))) return;
    if (FAILED(dcompVisual_->SetContent(swapChain_.Get()))) return;
    if (FAILED(dcompTarget_->SetRoot(dcompVisual_.Get()))) return;
    if (FAILED(gfx_.dcompDevice->Commit())) return;

    scene_ = std::make_unique<SnowScene>(
        static_cast<float>(pixelWidth_), static_cast<float>(pixelHeight_),
        leftInset, rightInset, topInset, bottomInset,
        dpiScale, pointsPerCm);

    ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
    // Keep overlay above normal windows while staying below the Windows Taskbar.
    HWND taskbar = FindWindowW(L"Shell_TrayWnd", nullptr);
    SetWindowPos(hwnd_, taskbar ? taskbar : HWND_TOPMOST, mon.left, mon.top, pixelWidth_, pixelHeight_,
                 SWP_NOACTIVATE | SWP_SHOWWINDOW);
    valid_ = true;
}

MonitorOverlay::~MonitorOverlay() {
    if (d2dDc_) d2dDc_->SetTarget(nullptr);
    targetBitmap_.Reset();
    d2dDc_.Reset();
    dcompVisual_.Reset();
    dcompTarget_.Reset();
    swapChain_.Reset();
    if (hwnd_) {
        DestroyWindow(hwnd_);
        hwnd_ = nullptr;
    }
}

void MonitorOverlay::RenderAndPresent() {
    if (!valid_ || !d2dDc_ || !swapChain_ || !scene_) return;

    d2dDc_->BeginDraw();
    scene_->Render(d2dDc_.Get(), gfx_.d2dFactory.Get());
    HRESULT hr = d2dDc_->EndDraw();
    if (SUCCEEDED(hr)) {
        swapChain_->Present(0, 0);
    }
}
