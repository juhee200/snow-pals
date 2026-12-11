#pragma once

#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d11.h>
#include <dxgi1_3.h>
#include <d2d1_1.h>
#include <dcomp.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <memory>
#include <string>
#include <vector>

#include "SnowScene.h"

struct GraphicsContext {
    Microsoft::WRL::ComPtr<ID3D11Device> d3dDevice;
    Microsoft::WRL::ComPtr<IDXGIDevice> dxgiDevice;
    Microsoft::WRL::ComPtr<IDXGIFactory2> dxgiFactory;
    Microsoft::WRL::ComPtr<ID2D1Factory1> d2dFactory;
    Microsoft::WRL::ComPtr<ID2D1Device> d2dDevice;
    Microsoft::WRL::ComPtr<ID2D1DeviceContext> loaderDc;
    Microsoft::WRL::ComPtr<IDCompositionDevice> dcompDevice;
    Microsoft::WRL::ComPtr<IWICImagingFactory> wicFactory;

    bool Initialize();
    Microsoft::WRL::ComPtr<ID2D1Bitmap> LoadBitmapFromMemory(const void* data, DWORD size);
    Microsoft::WRL::ComPtr<ID2D1Bitmap> LoadBitmapFromFile(const std::wstring& path);
};

class MonitorOverlay {
public:
    MonitorOverlay(GraphicsContext& gfx, HINSTANCE hInstance, HMONITOR hMonitor);
    ~MonitorOverlay();

    MonitorOverlay(const MonitorOverlay&) = delete;
    MonitorOverlay& operator=(const MonitorOverlay&) = delete;

    bool IsValid() const { return valid_; }
    SnowScene& Scene() { return *scene_; }
    float OriginX() const { return originX_; }
    float OriginY() const { return originY_; }

    bool IsMouseDown() const { return mouseDown_; }
    void SetMouseCaptureEnabled(bool enabled);

    void RenderAndPresent();

    static bool RegisterWindowClass(HINSTANCE hInstance);

private:
    static LRESULT CALLBACK StaticWndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam);
    LRESULT HandleMessage(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam);

    GraphicsContext& gfx_;
    HWND hwnd_ = nullptr;
    float originX_ = 0;
    float originY_ = 0;
    int pixelWidth_ = 0;
    int pixelHeight_ = 0;
    bool valid_ = false;
    bool captureMouse_ = false;
    bool mouseDown_ = false;

    Microsoft::WRL::ComPtr<IDXGISwapChain1> swapChain_;
    Microsoft::WRL::ComPtr<ID2D1DeviceContext> d2dDc_;
    Microsoft::WRL::ComPtr<ID2D1Bitmap1> targetBitmap_;
    Microsoft::WRL::ComPtr<IDCompositionTarget> dcompTarget_;
    Microsoft::WRL::ComPtr<IDCompositionVisual> dcompVisual_;
    std::unique_ptr<SnowScene> scene_;
};
