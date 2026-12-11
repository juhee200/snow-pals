#pragma once

#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d2d1_1.h>
#include <wrl/client.h>

#include <cstdint>
#include <random>
#include <unordered_map>
#include <utility>
#include <vector>

#include "WindowTracker.h"

struct PalSpriteSet {
    Microsoft::WRL::ComPtr<ID2D1Bitmap> walk;
    Microsoft::WRL::ComPtr<ID2D1Bitmap> idle;
};

enum class ClassicPalKind : int {
    Penguin = 0,
    Fox = 1,
    Snowman = 2,
};

struct Segment {
    float lo;
    float hi;
};

struct Surface {
    intptr_t key = 0;
    float y = 0;
    float left = 0;
    float right = 0;
    float radius = 0;
    std::vector<Segment> segments;
};

struct Pile {
    std::vector<float> heights;
    double lastSeen = 0;
    bool hasOrigin = false;
    float lastOriginX = 0;
    float lastOriginY = 0;
    float vx = 0;
    float vy = 0;
    float shedding = 0;
    float shedVx = 0;
    float shedVy = 0;
};

struct Flake {
    float x = 0;
    float y = 0;
    float diameter = 5;
    float opacity = 1;
    float speed = 40;
    float phase = 0;
    float vx = 0;
    float vy = 0;
    double life = 0;
    float gravity = 0;
    float drag = 0;
    bool isBurst = false;
};

struct Pal {
    ClassicPalKind kind = ClassicPalKind::Penguin;
    int spriteIndex = -1;
    bool placed = false;
    bool walking = true;
    intptr_t surfaceKey = 0;
    float relX = 0;
    float facing = 1;
    double stateTimer = 0;
    double animClock = 0;
    float fade = 0;
    float velocity = 0;
    float turn = 1;
    float stride = 0;
    float snowDepth = 0;
};

struct BurrowNode {
    int id = 0;
    float x = 0;
    float y = 0;
};

struct BurrowEdge {
    int from = 0;
    int to = 0;
    float progress = 0;
};

struct BurrowDigger {
    ClassicPalKind kind = ClassicPalKind::Penguin;
    int spriteIndex = -1;
    int diggingEdgeIndex = -1;
    int currentNodeId = -1;
    int targetNodeId = -1;
    float edgeProgress = 0;
    float x = 0;
    float y = 0;
    float facing = 1;
    float turn = 1;
    float slopeAngle = 0;
    float stride = 0;
    double animClock = 0;
    double stateTimer = 0;
    bool walking = true;
    float fade = 0;
    double sprayCooldown = 0;
};

struct RectF {
    float x = 0;
    float y = 0;
    float w = 0;
    float h = 0;
    float Right() const { return x + w; }
    float Bottom() const { return y + h; }
    bool Contains(float px, float py) const {
        return px >= x && px <= x + w && py >= y && py <= y + h;
    }
    bool operator==(const RectF& o) const {
        return x == o.x && y == o.y && w == o.w && h == o.h;
    }
};

class SnowScene {
public:
    static constexpr intptr_t kFloorKey = -1;

    SnowScene(float width, float height,
              float leftInset, float rightInset, float topInset, float bottomInset,
              float dpiScale, float pointsPerCm);

    void SetPalCount(int count);
    void SetSpriteSets(const std::vector<PalSpriteSet>& sets);
    void SetSweeperImage(Microsoft::WRL::ComPtr<ID2D1Bitmap> image);
    void ClearSnow();

    void SetSnowing(bool enabled) { snowing_ = enabled; }
    void SetIntensity(double value) { intensity_ = value; }
    void SetSweeperEnabled(bool enabled) {
        sweeperEnabled_ = enabled;
        if (!sweeperEnabled_) sweeperActive_ = false;
    }
    void SetBurrowEnabled(bool enabled) { burrowEnabled_ = enabled; }

    bool IsPointInFloorSnow(float x, float y) const;
    void BurrowMouseDown(float x, float y);
    void BurrowMouseDragged(float x, float y);
    void BurrowMouseUp(float x, float y);

    void UpdateWindows(const std::vector<TrackedWindow>& windows);
    void Step(double dt);
    void Render(ID2D1DeviceContext* dc, ID2D1Factory1* factory);

    bool IsSuspended() const { return suspended_; }

private:
    float ColumnWidth() const { return 3.0f * dpiScale_; }
    float CornerRadius() const { return 8.0f * dpiScale_; }

    bool IsFullScreenCovered(const std::vector<TrackedWindow>& windows) const;
    void ShakeIfMoved(intptr_t id, const RectF& rect);
    void StepShedding(double dt);
    void StepFlakes(double dt);
    void StepSweeper(double dt);
    void StepBurrowDiggers(double dt);
    void StepPals(double dt);

    static std::vector<Segment> SubtractSegment(float cutLo, float cutHi, const std::vector<Segment>& segs);
    float Baseline(const Surface& s, float x) const;
    float RawHeight(const Surface& s, float x) const;
    static float Taper(const Segment& seg, float x, float width);
    float HeightAt(const Surface& s, const Segment& seg, float x) const;
    float FluffyHeight(const Surface& s, const Segment& seg, float x) const;
    const Segment* FindSegment(const Surface& s, float x) const;

    void Deposit(const Surface& s, float x, float multiplier = 1.0f);
    const Surface* FindLanding(float x, float fromY, float toY) const;
    void DriftUnderWindowToFloor(float x);
    void DeflectSideFlakeToFloor(const RectF& hitRect, float x);

    void SpawnFlake();
    void SpawnClump(float x, float y, float carryVx, float carryVy);
    void SpawnPowder(float x, float y, float carryVx, float carryVy);
    void SpawnSweepSpray(float x, float y, float facing);

    bool FindPalSpot(const Pal& pal, const Surface*& outSurface, const Segment*& outSeg) const;
    void PlacePal(Pal& pal);
    void AssignPalSkins();

    float FloorHeightAt(float x) const;
    bool ClampedToFloorSnow(float x, float y, float& outX, float& outY) const;
    bool HasContinuousFloorSnow(float ax, float ay, float bx, float by) const;
    int AddBurrowNode(float x, float y);
    const BurrowNode* FindBurrowNode(int id) const;
    std::vector<int> NeighborNodes(int nodeId) const;
    int AttachStartNode(float targetX, float targetY, bool preferLastTip);
    void StartClickDig(float targetX, float targetY, int forcedDiggerIdx = -1);
    int AcquireDigger(float nearX, float nearY);
    void AssignDiggerSkins();
    void ClearBurrows();
    void PruneBurrowsInClearedSnow();
    Microsoft::WRL::ComPtr<ID2D1PathGeometry> BuildBurrowGeometry(ID2D1Factory1* factory) const;

    void RebuildGeometries(ID2D1Factory1* factory);
    Microsoft::WRL::ComPtr<ID2D1PathGeometry> BuildPileGeometry(ID2D1Factory1* factory, bool floorOnly) const;
    Microsoft::WRL::ComPtr<ID2D1PathGeometry> BuildOutsideMaskGeometry(ID2D1Factory1* factory) const;

    void DrawClassicPal(ID2D1DeviceContext* dc, ClassicPalKind kind, int pose, float width, float height) const;
    void DrawFlake(ID2D1DeviceContext* dc, ID2D1SolidColorBrush* brush, const Flake& f) const;

    float RandFloat(float lo, float hi);
    double RandDouble(double lo, double hi);

    float width_;
    float height_;
    float leftInset_;
    float rightInset_;
    float topInset_;
    float floorY_;
    float dpiScale_;
    float pointsPerCm_;
    float maxHeight_;

    bool snowing_ = true;
    double intensity_ = 1.0;
    bool sweeperEnabled_ = true;
    bool burrowEnabled_ = true;
    bool suspended_ = false;

    double clock_ = 0.0;
    double spawnDebt_ = 0.0;
    bool pilesDirty_ = true;
    bool maskDirty_ = true;
    bool burrowDirty_ = false;
    double lastPileBuild_ = -1.0;

    std::vector<Surface> surfaces_;
    std::vector<RectF> windowRects_;
    std::unordered_map<intptr_t, Pile> piles_;
    std::vector<Flake> flakes_;
    std::vector<Pal> pals_;
    std::vector<PalSpriteSet> spriteSets_;
    Microsoft::WRL::ComPtr<ID2D1Bitmap> sweeperImage_;

    bool sweeperActive_ = false;
    float sweeperX_ = 0;
    float sweeperFacing_ = 1;
    double sweeperClock_ = 0;

    std::vector<BurrowNode> burrowNodes_;
    std::vector<BurrowEdge> burrowEdges_;
    std::vector<BurrowDigger> burrowDiggers_;
    int nextBurrowNodeId_ = 1;
    int lastBurrowTipNodeId_ = -1;
    std::vector<std::pair<float, float>> pendingBurrowTargets_;
    bool hasBurrowPress_ = false;
    float burrowPressX_ = 0;
    float burrowPressY_ = 0;
    bool burrowDragging_ = false;
    int activeDragNodeId_ = -1;
    int activeDragDiggerIndex_ = -1;

    Microsoft::WRL::ComPtr<ID2D1PathGeometry> windowPileGeom_;
    Microsoft::WRL::ComPtr<ID2D1PathGeometry> floorPileGeom_;
    Microsoft::WRL::ComPtr<ID2D1PathGeometry> outsideMaskGeom_;
    Microsoft::WRL::ComPtr<ID2D1PathGeometry> burrowGeom_;
    Microsoft::WRL::ComPtr<ID2D1StrokeStyle> burrowStrokeStyle_;

    std::mt19937 rng_;
};
