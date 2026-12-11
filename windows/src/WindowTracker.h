#pragma once

#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <vector>

struct TrackedWindow {
    uintptr_t id;
    DWORD pid;
    float x;
    float y;
    float width;
    float height;
};

class WindowTracker {
public:
    static std::vector<TrackedWindow> VisibleWindows(DWORD ownPid);
};
