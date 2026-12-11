#include "SnowScene.h"

#include <algorithm>
#include <cmath>
#include <limits>
#include <map>

namespace {

constexpr float kPi = 3.14159265358979323846f;
constexpr float kFloorOpenMultiplier = 2.5f;
constexpr float kFloorUnderMultiplier = 0.45f;
constexpr double kPileLifetime = 600.0;

} // namespace

SnowScene::SnowScene(float width, float height,
                     float leftInset, float rightInset, float topInset, float bottomInset,
                     float dpiScale, float pointsPerCm)
    : width_(width),
      height_(height),
      leftInset_(leftInset),
      rightInset_(rightInset),
      topInset_(topInset),
      floorY_(height - bottomInset),
      dpiScale_(std::max(1.0f, dpiScale)),
      pointsPerCm_(pointsPerCm),
      maxHeight_(std::max(40.0f * dpiScale_, std::ceil(pointsPerCm * 1.4f))),
      rng_(std::random_device{}()) {
    Surface floorSurf;
    floorSurf.key = kFloorKey;
    floorSurf.y = floorY_;
    floorSurf.left = 0;
    floorSurf.right = width_;
    floorSurf.radius = 0;
    floorSurf.segments = { Segment{ 0.0f, width_ } };
    surfaces_.push_back(std::move(floorSurf));
}

float SnowScene::RandFloat(float lo, float hi) {
    if (hi <= lo) return lo;
    std::uniform_real_distribution<float> dist(lo, hi);
    return dist(rng_);
}

double SnowScene::RandDouble(double lo, double hi) {
    if (hi <= lo) return lo;
    std::uniform_real_distribution<double> dist(lo, hi);
    return dist(rng_);
}

void SnowScene::SetPalCount(int count) {
    count = std::max(0, std::min(20, count));
    if (static_cast<int>(pals_.size()) > count) {
        pals_.resize(count);
    }
    while (static_cast<int>(pals_.size()) < count) {
        pals_.push_back(Pal{});
    }
    AssignPalSkins();
}

void SnowScene::SetSpriteSets(const std::vector<PalSpriteSet>& sets) {
    spriteSets_ = sets;
    AssignPalSkins();
    AssignDiggerSkins();
}

void SnowScene::AssignPalSkins() {
    for (size_t i = 0; i < pals_.size(); ++i) {
        if (spriteSets_.empty()) {
            pals_[i].spriteIndex = -1;
            pals_[i].kind = static_cast<ClassicPalKind>(i % 3);
        } else {
            pals_[i].spriteIndex = static_cast<int>(i % spriteSets_.size());
        }
    }
}

void SnowScene::SetSweeperImage(Microsoft::WRL::ComPtr<ID2D1Bitmap> image) {
    sweeperImage_ = std::move(image);
}

void SnowScene::ClearSnow() {
    piles_.clear();
    pilesDirty_ = true;
    lastPileBuild_ = -1.0;
    sweeperActive_ = false;
    ClearBurrows();
}

bool SnowScene::IsFullScreenCovered(const std::vector<TrackedWindow>& windows) const {
    const float tol = 4.0f * dpiScale_;
    const float effectiveTop = std::max(topInset_, 4.0f * dpiScale_);
    std::unordered_map<DWORD, std::vector<std::pair<float, float>>> spansByPid;

    for (const auto& w : windows) {
        if (w.x <= leftInset_ + tol &&
            w.x + w.width >= width_ - rightInset_ - tol &&
            w.y + w.height > 0 && w.y < height_) {
            spansByPid[w.pid].emplace_back(w.y, w.y + w.height);
        }
    }
    for (auto& kv : spansByPid) {
        auto& spans = kv.second;
        std::sort(spans.begin(), spans.end(), [](const auto& a, const auto& b) {
            return a.first < b.first;
        });
        float curStart = spans[0].first;
        float curEnd = spans[0].second;
        for (size_t i = 1; i < spans.size(); ++i) {
            if (spans[i].first <= curEnd + 2.0f * dpiScale_) {
                curEnd = std::max(curEnd, spans[i].second);
            } else {
                if (curStart <= effectiveTop + tol && curEnd >= floorY_ - tol) return true;
                curStart = spans[i].first;
                curEnd = spans[i].second;
            }
        }
        if (curStart <= effectiveTop + tol && curEnd >= floorY_ - tol) return true;
    }
    return false;
}

std::vector<Segment> SnowScene::SubtractSegment(float cutLo, float cutHi, const std::vector<Segment>& segs) {
    std::vector<Segment> out;
    out.reserve(segs.size() + 1);
    for (const auto& s : segs) {
        if (cutHi <= s.lo || cutLo >= s.hi) {
            out.push_back(s);
            continue;
        }
        if (cutLo > s.lo) out.push_back(Segment{ s.lo, cutLo });
        if (cutHi < s.hi) out.push_back(Segment{ cutHi, s.hi });
    }
    return out;
}

void SnowScene::ShakeIfMoved(intptr_t id, const RectF& rect) {
    auto it = piles_.find(id);
    if (it == piles_.end() || !it->second.hasOrigin) return;
    auto& pile = it->second;

    float dx = rect.x - pile.lastOriginX;
    float dy = rect.y - pile.lastOriginY;
    if (dx == 0.0f && dy == 0.0f && pile.vx == 0.0f && pile.vy == 0.0f) return;

    float elapsed = static_cast<float>(clock_ - pile.lastSeen);
    if (elapsed <= 0.0f || elapsed >= 0.5f) {
        pile.vx = 0.0f;
        pile.vy = 0.0f;
        return;
    }

    float oldVx = pile.vx;
    float oldVy = pile.vy;
    float vx = oldVx + (dx / elapsed - oldVx) * 0.15f;
    float vy = oldVy + (dy / elapsed - oldVy) * 0.15f;
    if (dx == 0.0f && dy == 0.0f && std::hypot(vx, vy) < 5.0f * dpiScale_) {
        vx = 0.0f;
        vy = 0.0f;
    }

    float deadZone = 40.0f * dpiScale_ + 0.1f * std::min(std::hypot(oldVx, oldVy), std::hypot(vx, vy));
    float jolt = std::max(0.0f, std::hypot(vx - oldVx, vy - oldVy) - deadZone);
    float fraction = std::hypot(dx, dy) / (2000.0f * dpiScale_) + jolt / (3000.0f * dpiScale_);
    if (fraction > 0.0f) {
        pile.shedding = std::min(1.0f, pile.shedding + fraction);
        pile.shedVx = oldVx;
        pile.shedVy = oldVy;
    }
    pile.vx = vx;
    pile.vy = vy;
}

void SnowScene::UpdateWindows(const std::vector<TrackedWindow>& windows) {
    bool fullScreen = IsFullScreenCovered(windows);
    if (fullScreen != suspended_) {
        suspended_ = fullScreen;
        if (suspended_) {
            flakes_.clear();
        }
    }
    if (suspended_) return;

    std::vector<RectF> rects;
    rects.reserve(windows.size());
    std::vector<TrackedWindow> bodyWindows;
    bodyWindows.reserve(windows.size());
    for (const auto& w : windows) {
        if (w.height >= 50.0f * dpiScale_) {
            bodyWindows.push_back(w);
            rects.push_back(RectF{ w.x, w.y, w.width, w.height });
        }
    }

    if (rects != windowRects_) {
        lastPileBuild_ = -1.0;
        windowRects_ = std::move(rects);
        maskDirty_ = true;
    }

    const float col = ColumnWidth();
    const float radius = CornerRadius();
    const float minSeg = 12.0f * dpiScale_;

    std::vector<Surface> next;
    next.reserve(bodyWindows.size() + 1);

    for (size_t idx = 0; idx < bodyWindows.size(); ++idx) {
        const auto& w = bodyWindows[idx];
        RectF r{ w.x, w.y, w.width, w.height };
        intptr_t id = static_cast<intptr_t>(w.id);

        ShakeIfMoved(id, r);

        size_t columns = static_cast<size_t>(w.width / col) + 1;
        auto& pile = piles_[id];
        if (pile.heights.size() != columns) {
            pile.heights.resize(columns, 0.0f);
        }
        pile.lastSeen = clock_;
        pile.hasOrigin = true;
        pile.lastOriginX = r.x;
        pile.lastOriginY = r.y;

        if (r.y <= topInset_ + 6.0f * dpiScale_ || r.y >= floorY_ - 4.0f * dpiScale_) continue;
        float lo = std::max(r.x + radius * 0.3f, 0.0f);
        float hi = std::min(r.Right() - radius * 0.3f, width_);
        if (hi - lo < minSeg) continue;

        std::vector<Segment> segs = { Segment{ lo, hi } };
        for (size_t frontIdx = 0; frontIdx < idx; ++frontIdx) {
            const auto& f = bodyWindows[frontIdx];
            if (f.y < r.y + radius && f.y + f.height > r.y - 1.0f) {
                segs = SubtractSegment(f.x, f.x + f.width, segs);
            }
        }
        segs.erase(std::remove_if(segs.begin(), segs.end(), [minSeg](const Segment& s) {
            return (s.hi - s.lo) < minSeg;
        }), segs.end());

        if (!segs.empty()) {
            next.push_back(Surface{ id, r.y, r.x, r.Right(), radius, std::move(segs) });
        }
    }

    // Floor surface (above Windows Taskbar)
    std::vector<Segment> floorSegs = { Segment{ 0.0f, width_ } };
    for (const auto& w : bodyWindows) {
        if (w.y < floorY_ && w.y + w.height > floorY_ - 1.0f) {
            floorSegs = SubtractSegment(w.x, w.x + w.width, floorSegs);
        }
    }
    floorSegs.erase(std::remove_if(floorSegs.begin(), floorSegs.end(), [minSeg](const Segment& s) {
        return (s.hi - s.lo) < minSeg;
    }), floorSegs.end());

    size_t floorCols = static_cast<size_t>(width_ / col) + 1;
    auto& floorPile = piles_[kFloorKey];
    if (floorPile.heights.size() != floorCols) {
        floorPile.heights.resize(floorCols, 0.0f);
    }
    floorPile.lastSeen = clock_;

    if (!floorSegs.empty()) {
        next.push_back(Surface{ kFloorKey, floorY_, 0.0f, width_, 0.0f, std::move(floorSegs) });
    }

    surfaces_ = std::move(next);

    // Expire piles for closed windows after 10 minutes
    for (auto it = piles_.begin(); it != piles_.end(); ) {
        if (clock_ - it->second.lastSeen >= kPileLifetime) {
            it = piles_.erase(it);
        } else {
            ++it;
        }
    }
    pilesDirty_ = true;
}

float SnowScene::Baseline(const Surface& s, float x) const {
    float r = s.radius;
    float dist = std::min(x - s.left, s.right - x);
    if (r <= 0.0f || dist >= r) return s.y;
    float k = r - std::max(0.0f, dist);
    return s.y + r - std::sqrt(std::max(0.0f, r * r - k * k));
}

float SnowScene::RawHeight(const Surface& s, float x) const {
    auto it = piles_.find(s.key);
    if (it == piles_.end() || it->second.heights.empty()) return 0.0f;
    int idx = static_cast<int>((x - s.left) / ColumnWidth());
    if (idx < 0 || idx >= static_cast<int>(it->second.heights.size())) return 0.0f;
    return it->second.heights[idx];
}

float SnowScene::Taper(const Segment& seg, float x, float width) {
    float edge = std::min(x - seg.lo, seg.hi - x);
    float t = std::max(0.0f, std::min(1.0f, edge / width));
    return t * (2.0f - t);
}

float SnowScene::HeightAt(const Surface& s, const Segment& seg, float x) const {
    return RawHeight(s, x) * Taper(seg, x, 8.0f * dpiScale_);
}

float SnowScene::FluffyHeight(const Surface& s, const Segment& seg, float x) const {
    const float col = ColumnWidth();
    float sum = 0.0f;
    for (int o = -2; o <= 2; ++o) {
        sum += RawHeight(s, x + static_cast<float>(o) * col);
    }
    float smooth = sum * 0.2f;
    float rel = (x - s.left) / dpiScale_;
    float phase = static_cast<float>(std::abs(static_cast<long long>(s.key)) % 7);
    float puff = (2.6f * std::abs(std::sin(rel * 0.19f + phase)) +
                  1.6f * std::abs(std::sin(rel * 0.11f + 1.3f + phase))) * dpiScale_;
    float ramp = std::min(1.0f, smooth / (4.0f * dpiScale_));
    return std::max(0.0f, smooth + ramp * puff - 1.2f * dpiScale_) * Taper(seg, x, 10.0f * dpiScale_);
}

const Segment* SnowScene::FindSegment(const Surface& s, float x) const {
    for (const auto& seg : s.segments) {
        if (x >= seg.lo && x <= seg.hi) return &seg;
    }
    return nullptr;
}

void SnowScene::Deposit(const Surface& s, float x, float multiplier) {
    auto it = piles_.find(s.key);
    if (it == piles_.end() || it->second.heights.empty()) return;
    auto& heights = it->second.heights;
    int n = static_cast<int>(heights.size());
    int idx = std::max(0, std::min(n - 1, static_cast<int>((x - s.left) / ColumnWidth())));

    const float stepDiff = 1.0f * dpiScale_;
    for (int iter = 0; iter < 4; ++iter) {
        float left = idx > 0 ? heights[idx - 1] : std::numeric_limits<float>::infinity();
        float right = idx < n - 1 ? heights[idx + 1] : std::numeric_limits<float>::infinity();
        float lower = std::min(left, right);
        if (lower >= heights[idx] - stepDiff) break;
        idx += (left < right) ? -1 : 1;
    }

    const float limit = (s.key == kFloorKey && !sweeperEnabled_)
        ? std::max(maxHeight_, floorY_ - topInset_)
        : maxHeight_;
    const std::pair<int, float> deltas[3] = { {0, 0.6f}, {-1, 0.3f}, {1, 0.3f} };
    for (const auto& d : deltas) {
        int i = idx + d.first;
        if (i >= 0 && i < n) {
            heights[i] = std::min(limit, heights[i] + d.second * dpiScale_ * multiplier);
        }
    }
    pilesDirty_ = true;
}

const Surface* SnowScene::FindLanding(float x, float fromY, float toY) const {
    const Surface* best = nullptr;
    float bestTop = std::numeric_limits<float>::infinity();
    for (const auto& s : surfaces_) {
        const Segment* seg = FindSegment(s, x);
        if (!seg) continue;
        float top = Baseline(s, x) - HeightAt(s, *seg, x);
        if (fromY <= top && toY >= top && top < bestTop) {
            best = &s;
            bestTop = top;
        }
    }
    return best;
}

void SnowScene::DriftUnderWindowToFloor(float x) {
    for (const auto& s : surfaces_) {
        if (s.key == kFloorKey) {
            if (FindSegment(s, x) != nullptr) {
                Deposit(s, x, kFloorUnderMultiplier);
            }
            return;
        }
    }
}

void SnowScene::DeflectSideFlakeToFloor(const RectF& hitRect, float x) {
    const Surface* floorSurf = nullptr;
    for (const auto& s : surfaces_) {
        if (s.key == kFloorKey) { floorSurf = &s; break; }
    }
    if (!floorSurf) return;

    float distLeft = std::abs(x - hitRect.x);
    float distRight = std::abs(x - hitRect.Right());
    if (std::min(distLeft, distRight) >= 24.0f * dpiScale_) {
        DriftUnderWindowToFloor(x);
        return;
    }
    float spread = RandFloat(8.0f, 64.0f) * dpiScale_;
    float outsideX = (distLeft <= distRight) ? (hitRect.x - spread) : (hitRect.Right() + spread);
    if (FindSegment(*floorSurf, outsideX) != nullptr) {
        Deposit(*floorSurf, outsideX, kFloorOpenMultiplier);
    }
}

void SnowScene::Step(double dt) {
    if (suspended_) return;
    clock_ += dt;
    StepShedding(dt);
    StepFlakes(dt);
    StepSweeper(dt);
    StepBurrowDiggers(dt);
    StepPals(dt);
}

void SnowScene::StepShedding(double dt) {
    const float col = ColumnWidth();
    for (auto& kv : piles_) {
        auto& pile = kv.second;
        if (pile.shedding <= 0.001f || !pile.hasOrigin) continue;

        float fraction = std::min(pile.shedding, static_cast<float>(dt * 3.0));
        pile.shedding -= fraction;

        struct Candidate { float x; float y; float removed; };
        std::vector<Candidate> candidates;

        for (size_t i = 0; i < pile.heights.size(); ++i) {
            float h = pile.heights[i];
            if (h <= 0.3f * dpiScale_) continue;
            float removed = h * fraction;
            float x = pile.lastOriginX + static_cast<float>(i) * col;
            if (x > 0.0f && x < width_ && RandDouble(0.0, 1.0) < static_cast<double>(removed / (0.75f * dpiScale_))) {
                candidates.push_back(Candidate{ x, pile.lastOriginY - RandFloat(0.0f, h), removed });
            }
            pile.heights[i] -= removed;
        }
        if (candidates.size() > 24) {
            std::shuffle(candidates.begin(), candidates.end(), rng_);
            candidates.resize(24);
        }
        for (const auto& c : candidates) {
            SpawnClump(c.x, c.y, pile.shedVx, pile.shedVy);
            if (c.removed > 0.4f * dpiScale_ && RandDouble(0.0, 1.0) < 0.7) {
                SpawnPowder(c.x + RandFloat(-8.0f, 8.0f) * dpiScale_, c.y, pile.shedVx, pile.shedVy);
            }
        }
        pilesDirty_ = true;
        lastPileBuild_ = -1.0;
    }
}

void SnowScene::StepFlakes(double dt) {
    if (snowing_) {
        spawnDebt_ += dt * intensity_ * static_cast<double>(width_ / dpiScale_) / 60.0;
        while (spawnDebt_ >= 1.0) {
            spawnDebt_ -= 1.0;
            SpawnFlake();
        }
    }

    float wind = 14.0f * dpiScale_ * static_cast<float>(std::sin(clock_ * 0.13));
    size_t idx = 0;
    while (idx < flakes_.size()) {
        auto& f = flakes_[idx];
        if (f.life > 0.0) {
            f.life -= dt;
            float keep = 1.0f - std::min(1.0f, f.drag * static_cast<float>(dt));
            f.vx *= keep;
            f.vy = f.vy * keep + f.gravity * static_cast<float>(dt);
            f.x += f.vx * static_cast<float>(dt);
            f.y += f.vy * static_cast<float>(dt);
            if (f.life <= 0.0) {
                flakes_[idx] = flakes_.back();
                flakes_.pop_back();
                continue;
            }
            f.opacity = static_cast<float>(std::min(1.0, f.life / 0.4));
            ++idx;
            continue;
        }

        float prevY = f.y;
        f.y += f.speed * static_cast<float>(dt);
        f.x += (wind + 10.0f * dpiScale_ * std::sin(f.phase + static_cast<float>(clock_ * 1.4))) * static_cast<float>(dt);

        if (const Surface* landed = FindLanding(f.x, prevY, f.y)) {
            if (landed->key == kFloorKey) {
                Deposit(*landed, f.x, kFloorOpenMultiplier);
            } else {
                Deposit(*landed, f.x, 1.0f);
                DriftUnderWindowToFloor(f.x);
            }
            flakes_[idx] = flakes_.back();
            flakes_.pop_back();
            continue;
        }

        if (f.y > floorY_ + 8.0f * dpiScale_) {
            flakes_[idx] = flakes_.back();
            flakes_.pop_back();
            continue;
        }

        bool hitWindow = false;
        for (const auto& r : windowRects_) {
            if (r.Contains(f.x, f.y)) {
                DeflectSideFlakeToFloor(r, f.x);
                hitWindow = true;
                break;
            }
        }
        if (hitWindow) {
            flakes_[idx] = flakes_.back();
            flakes_.pop_back();
            continue;
        }

        ++idx;
    }
}

void SnowScene::SpawnFlake() {
    float diameter = RandFloat(3.5f, 7.5f) * dpiScale_;
    Flake f;
    f.x = RandFloat(-20.0f * dpiScale_, width_ + 20.0f * dpiScale_);
    f.y = -10.0f * dpiScale_;
    f.diameter = diameter;
    f.opacity = RandFloat(0.75f, 1.0f);
    f.speed = (30.0f + (diameter / dpiScale_) * 8.0f + RandFloat(0.0f, 15.0f)) * dpiScale_;
    f.phase = RandFloat(0.0f, 2.0f * kPi);
    flakes_.push_back(f);
}

void SnowScene::SpawnClump(float x, float y, float carryVx, float carryVy) {
    bool big = RandDouble(0.0, 1.0) < 0.38;
    Flake f;
    f.x = x;
    f.y = y;
    f.diameter = (big ? RandFloat(6.5f, 13.0f) : RandFloat(3.5f, 6.5f)) * dpiScale_;
    f.opacity = RandFloat(0.8f, 1.0f);
    f.vx = std::max(-520.0f * dpiScale_, std::min(520.0f * dpiScale_, carryVx * 0.65f)) + RandFloat(-115.0f, 115.0f) * dpiScale_;
    f.vy = std::max(-360.0f * dpiScale_, std::min(320.0f * dpiScale_, carryVy * 0.55f)) + RandFloat(-135.0f, -20.0f) * dpiScale_;
    f.life = big ? RandDouble(1.0, 1.6) : RandDouble(0.9, 1.5);
    f.gravity = (big ? 620.0f : 280.0f) * dpiScale_;
    f.drag = big ? 1.1f : 2.4f;
    f.isBurst = true;
    flakes_.push_back(f);
}

void SnowScene::SpawnPowder(float x, float y, float carryVx, float carryVy) {
    Flake f;
    f.x = x;
    f.y = y;
    f.diameter = RandFloat(2.2f, 4.8f) * dpiScale_;
    f.opacity = RandFloat(0.7f, 1.0f);
    f.vx = std::max(-460.0f * dpiScale_, std::min(460.0f * dpiScale_, carryVx * 0.5f)) + RandFloat(-140.0f, 140.0f) * dpiScale_;
    f.vy = std::max(-320.0f * dpiScale_, std::min(260.0f * dpiScale_, carryVy * 0.4f)) + RandFloat(-110.0f, 15.0f) * dpiScale_;
    f.life = RandDouble(1.1, 1.9);
    f.gravity = 145.0f * dpiScale_;
    f.drag = 3.4f;
    f.isBurst = true;
    flakes_.push_back(f);
}

void SnowScene::SpawnSweepSpray(float x, float y, float facing) {
    bool big = RandDouble(0.0, 1.0) < 0.35;
    Flake f;
    f.x = x;
    f.y = y;
    f.diameter = (big ? RandFloat(5.0f, 9.0f) : RandFloat(2.5f, 5.0f)) * dpiScale_;
    f.opacity = RandFloat(0.75f, 1.0f);
    f.vx = facing * RandFloat(70.0f, 170.0f) * dpiScale_;
    f.vy = -RandFloat(80.0f, 185.0f) * dpiScale_;
    f.life = big ? RandDouble(0.55, 0.95) : RandDouble(0.4, 0.75);
    f.gravity = (big ? 620.0f : 420.0f) * dpiScale_;
    f.drag = big ? 1.5f : 2.6f;
    f.isBurst = false;
    flakes_.push_back(f);
}

void SnowScene::StepSweeper(double dt) {
    if (!sweeperEnabled_) {
        sweeperActive_ = false;
        return;
    }
    const float col = ColumnWidth();
    if (!sweeperActive_) {
        const Surface* floorSurf = nullptr;
        for (const auto& s : surfaces_) {
            if (s.key == kFloorKey) { floorSurf = &s; break; }
        }
        auto it = piles_.find(kFloorKey);
        if (!floorSurf || it == piles_.end() || it->second.heights.empty()) return;

        const auto& heights = it->second.heights;
        float peakHeight = 0.0f;
        float peakX = 0.0f;
        bool hasPeak = false;

        for (const auto& seg : floorSurf->segments) {
            int lo = std::max(0, static_cast<int>((seg.lo - floorSurf->left) / col));
            int hi = std::min(static_cast<int>(heights.size()) - 1, static_cast<int>((seg.hi - floorSurf->left) / col));
            for (int i = lo; i <= hi; ++i) {
                if (heights[i] > peakHeight) {
                    peakHeight = heights[i];
                    peakX = floorSurf->left + static_cast<float>(i) * col;
                    hasPeak = true;
                }
            }
        }
        if (!hasPeak || peakHeight < pointsPerCm_) return;

        sweeperActive_ = true;
        sweeperClock_ = 0.0;
        if (peakX <= width_ * 0.5f) {
            sweeperFacing_ = 1.0f;
            sweeperX_ = -38.0f * dpiScale_;
        } else {
            sweeperFacing_ = -1.0f;
            sweeperX_ = width_ + 38.0f * dpiScale_;
        }
    }

    float prevX = sweeperX_;
    sweeperX_ += sweeperFacing_ * 115.0f * dpiScale_ * static_cast<float>(dt);
    sweeperClock_ += dt;

    auto it = piles_.find(kFloorKey);
    if (it != piles_.end() && !it->second.heights.empty()) {
        auto& heights = it->second.heights;
        float lead = sweeperFacing_ * 18.0f * dpiScale_;
        float minX = std::min(prevX, sweeperX_) + lead - 12.0f * dpiScale_;
        float maxX = std::max(prevX, sweeperX_) + lead + 12.0f * dpiScale_;
        int lo = std::max(0, static_cast<int>(std::floor(minX / col)));
        int hi = std::min(static_cast<int>(heights.size()) - 1, static_cast<int>(std::ceil(maxX / col)));
        bool cleared = false;
        int puffs = 0;
        for (int i = lo; i <= hi; ++i) {
            if (heights[i] > 0.1f * dpiScale_) {
                float h = heights[i];
                heights[i] = 0.0f;
                cleared = true;
                if (puffs < 4 && h > 1.5f * dpiScale_ && RandDouble(0.0, 1.0) < 0.6) {
                    ++puffs;
                    SpawnSweepSpray(static_cast<float>(i) * col, floorY_ - RandFloat(0.0f, h), sweeperFacing_);
                }
            }
        }
        if (cleared) {
            pilesDirty_ = true;
            lastPileBuild_ = -1.0;
            PruneBurrowsInClearedSnow();
        }
    }

    if ((sweeperFacing_ > 0.0f && sweeperX_ > width_ + 44.0f * dpiScale_) ||
        (sweeperFacing_ < 0.0f && sweeperX_ < -44.0f * dpiScale_)) {
        sweeperActive_ = false;
    }
}

bool SnowScene::FindPalSpot(const Pal& pal, const Surface*& outSurface, const Segment*& outSeg) const {
    if (!pal.placed) return false;
    for (const auto& s : surfaces_) {
        if (s.key == pal.surfaceKey) {
            const Segment* seg = FindSegment(s, s.left + pal.relX);
            if (seg) {
                outSurface = &s;
                outSeg = seg;
                return true;
            }
            return false;
        }
    }
    return false;
}

void SnowScene::PlacePal(Pal& pal) {
    std::vector<std::pair<const Surface*, Segment>> candidates;
    const float minWidth = 60.0f * dpiScale_;
    for (const auto& s : surfaces_) {
        if (s.key == kFloorKey) continue;
        for (const auto& seg : s.segments) {
            if (seg.hi - seg.lo >= minWidth) {
                candidates.emplace_back(&s, seg);
            }
        }
    }
    if (candidates.empty()) {
        pal.placed = false;
        return;
    }
    std::uniform_int_distribution<size_t> pick(0, candidates.size() - 1);
    const auto& chosen = candidates[pick(rng_)];
    const Surface* s = chosen.first;
    const Segment& seg = chosen.second;

    pal.placed = true;
    pal.surfaceKey = s->key;
    float margin = 15.0f * dpiScale_;
    float x = RandFloat(seg.lo + margin, seg.hi - margin);
    pal.relX = x - s->left;
    pal.facing = (RandDouble(0.0, 1.0) < 0.5) ? 1.0f : -1.0f;
    pal.walking = (RandDouble(0.0, 1.0) < 0.5);
    pal.stateTimer = pal.walking ? RandDouble(3.0, 9.0) : RandDouble(2.0, 4.5);
    pal.fade = 0.0f;
    pal.velocity = 0.0f;
    pal.turn = pal.facing;
    pal.snowDepth = std::max(0.0f, HeightAt(*s, seg, x) - 1.2f * dpiScale_);
}

void SnowScene::StepPals(double dt) {
    for (auto& pal : pals_) {
        pal.animClock += dt;
        const Surface* surf = nullptr;
        const Segment* seg = nullptr;
        if (!FindPalSpot(pal, surf, seg)) {
            PlacePal(pal);
            if (!FindPalSpot(pal, surf, seg)) continue;
        }

        float x = surf->left + pal.relX;
        pal.stateTimer -= dt;
        if (pal.stateTimer <= 0.0) {
            pal.walking = !pal.walking;
            pal.stateTimer = pal.walking ? RandDouble(4.0, 10.0) : RandDouble(2.0, 4.5);
            if (pal.walking && RandDouble(0.0, 1.0) < 0.5) {
                pal.facing = -pal.facing;
            }
        }

        float margin = 12.0f * dpiScale_;
        float lo = seg->lo + margin;
        float hi = seg->hi - margin;
        if (x < lo) pal.facing = 1.0f;
        else if (x > hi) pal.facing = -1.0f;

        float cruise = 24.0f * dpiScale_;
        float target = (pal.walking && lo < hi) ? (pal.facing * cruise) : 0.0f;
        pal.velocity += (target - pal.velocity) * std::min(1.0f, static_cast<float>(4.0 * dt));
        x += pal.velocity * static_cast<float>(dt);
        pal.relX = x - surf->left;
        pal.stride += (std::abs(pal.velocity) / dpiScale_) * static_cast<float>(dt) * 0.3f;
        pal.turn += (pal.facing - pal.turn) * std::min(1.0f, static_cast<float>(10.0 * dt));
        float depth = std::max(0.0f, HeightAt(*surf, *seg, x) - 1.2f * dpiScale_);
        pal.snowDepth += (depth - pal.snowDepth) * std::min(1.0f, static_cast<float>(8.0 * dt));
        pal.fade = std::min(1.0f, pal.fade + static_cast<float>(dt / 0.4));
    }
}

Microsoft::WRL::ComPtr<ID2D1PathGeometry> SnowScene::BuildPileGeometry(ID2D1Factory1* factory, bool floorOnly) const {
    Microsoft::WRL::ComPtr<ID2D1PathGeometry> geom;
    if (FAILED(factory->CreatePathGeometry(&geom))) return nullptr;
    Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
    if (FAILED(geom->Open(&sink))) return nullptr;

    const float step = ColumnWidth();
    for (const auto& s : surfaces_) {
        if ((s.key == kFloorKey) != floorOnly) continue;
        for (const auto& seg : s.segments) {
            std::vector<D2D1_POINT_2F> topPts;
            std::vector<D2D1_POINT_2F> botPts;
            bool visible = false;
            float x = seg.lo;
            while (x <= seg.hi + 0.01f) {
                float cx = std::min(x, seg.hi);
                float baseY = Baseline(s, cx);
                float h = FluffyHeight(s, seg, cx);
                if (h > 0.25f * dpiScale_) visible = true;
                topPts.push_back(D2D1::Point2F(cx, baseY - h));
                botPts.push_back(D2D1::Point2F(cx, baseY + 1.0f * dpiScale_));
                if (cx >= seg.hi) break;
                x += step;
            }
            if (!visible || topPts.size() < 2) continue;

            sink->BeginFigure(botPts.front(), D2D1_FIGURE_BEGIN_FILLED);
            for (const auto& p : topPts) sink->AddLine(p);
            for (auto it = botPts.rbegin(); it != botPts.rend(); ++it) sink->AddLine(*it);
            sink->EndFigure(D2D1_FIGURE_END_CLOSED);
        }
    }
    sink->Close();
    return geom;
}

Microsoft::WRL::ComPtr<ID2D1PathGeometry> SnowScene::BuildOutsideMaskGeometry(ID2D1Factory1* factory) const {
    Microsoft::WRL::ComPtr<ID2D1RectangleGeometry> fullRect;
    if (FAILED(factory->CreateRectangleGeometry(D2D1::RectF(0, 0, width_, floorY_), &fullRect))) {
        return nullptr;
    }

    Microsoft::WRL::ComPtr<ID2D1PathGeometry> result;
    if (FAILED(factory->CreatePathGeometry(&result))) return nullptr;
    Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
    if (FAILED(result->Open(&sink))) return nullptr;

    if (windowRects_.empty()) {
        fullRect->Simplify(D2D1_GEOMETRY_SIMPLIFICATION_OPTION_LINES, nullptr, sink.Get());
        sink->Close();
        return result;
    }

    std::vector<Microsoft::WRL::ComPtr<ID2D1Geometry>> winGeoms;
    std::vector<ID2D1Geometry*> rawPtrs;
    winGeoms.reserve(windowRects_.size());
    rawPtrs.reserve(windowRects_.size());
    for (const auto& r : windowRects_) {
        Microsoft::WRL::ComPtr<ID2D1RectangleGeometry> rg;
        if (SUCCEEDED(factory->CreateRectangleGeometry(D2D1::RectF(r.x, r.y, r.Right(), r.Bottom()), &rg))) {
            rawPtrs.push_back(rg.Get());
            winGeoms.push_back(std::move(rg));
        }
    }

    Microsoft::WRL::ComPtr<ID2D1GeometryGroup> group;
    if (SUCCEEDED(factory->CreateGeometryGroup(
            D2D1_FILL_MODE_WINDING, rawPtrs.data(), static_cast<UINT32>(rawPtrs.size()), &group))) {
        fullRect->CombineWithGeometry(group.Get(), D2D1_COMBINE_MODE_EXCLUDE, nullptr, sink.Get());
    }
    sink->Close();
    return result;
}

void SnowScene::RebuildGeometries(ID2D1Factory1* factory) {
    if (maskDirty_ || !outsideMaskGeom_) {
        outsideMaskGeom_ = BuildOutsideMaskGeometry(factory);
        maskDirty_ = false;
    }
    if (pilesDirty_ && (clock_ - lastPileBuild_ >= 0.1 || lastPileBuild_ < 0.0)) {
        windowPileGeom_ = BuildPileGeometry(factory, false);
        floorPileGeom_ = BuildPileGeometry(factory, true);
        pilesDirty_ = false;
        lastPileBuild_ = clock_;
    }
    if (burrowDirty_) {
        burrowGeom_ = BuildBurrowGeometry(factory);
        burrowDirty_ = false;
    }
    if (!burrowStrokeStyle_) {
        D2D1_STROKE_STYLE_PROPERTIES props = D2D1::StrokeStyleProperties(
            D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND,
            D2D1_LINE_JOIN_ROUND, 10.0f, D2D1_DASH_STYLE_SOLID, 0.0f);
        factory->CreateStrokeStyle(props, nullptr, 0, &burrowStrokeStyle_);
    }
}

void SnowScene::DrawFlake(ID2D1DeviceContext* dc, ID2D1SolidColorBrush* brush, const Flake& f) const {
    float r = f.diameter * 0.5f;
    // Soft outer halo + crisp snow core
    brush->SetColor(D2D1::ColorF(0.88f, 0.94f, 1.0f, f.opacity * 0.40f));
    dc->FillEllipse(D2D1::Ellipse(D2D1::Point2F(f.x, f.y), r * 1.15f, r * 1.15f), brush);
    brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f, f.opacity));
    dc->FillEllipse(D2D1::Ellipse(D2D1::Point2F(f.x, f.y), r * 0.78f, r * 0.78f), brush);
}

void SnowScene::DrawClassicPal(ID2D1DeviceContext* dc, ClassicPalKind kind, int pose, float width, float height) const {
    Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> fillBrush;
    Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> strokeBrush;
    dc->CreateSolidColorBrush(D2D1::ColorF(1, 1, 1, 1), &fillBrush);
    dc->CreateSolidColorBrush(D2D1::ColorF(0.18f, 0.22f, 0.30f, 1.0f), &strokeBrush);

    // Draw inside local rect [-width/2 .. +width/2], [-height .. 0] (anchor at bottom-center 0,0)
    float s = height / 44.0f;
    float bob = (pose == 0) ? 0.0f : -1.4f * s;
    float swing = (pose == 0) ? 0.0f : (pose == 1 ? 2.4f : -2.4f) * s;

    auto drawEllipse = [&](float cx, float cy, float rx, float ry, D2D1::ColorF col, bool outline) {
        fillBrush->SetColor(col);
        auto e = D2D1::Ellipse(D2D1::Point2F(cx * s, -cy * s + bob), rx * s, ry * s);
        dc->FillEllipse(e, fillBrush.Get());
        if (outline) dc->DrawEllipse(e, strokeBrush.Get(), 1.6f * s);
    };

    if (kind == ClassicPalKind::Penguin) {
        drawEllipse(-5 + swing / s, 3, 4.5f, 2.5f, D2D1::ColorF(0.98f, 0.67f, 0.16f), true);
        drawEllipse(5 - swing / s, 3, 4.5f, 2.5f, D2D1::ColorF(0.98f, 0.67f, 0.16f), true);
        drawEllipse(0, 20, 12.5f, 16.0f, D2D1::ColorF(0.24f, 0.31f, 0.44f), true);
        drawEllipse(1.5f, 18, 8.5f, 11.5f, D2D1::ColorF(1, 1, 1), false);
        drawEllipse(0.5f, 24, 1.8f, 2.0f, D2D1::ColorF(0.15f, 0.17f, 0.22f), false);
        drawEllipse(6.5f, 24, 1.8f, 2.0f, D2D1::ColorF(0.15f, 0.17f, 0.22f), false);
        drawEllipse(4.5f, 21, 3.2f, 2.0f, D2D1::ColorF(1.0f, 0.68f, 0.18f), false);
        drawEllipse(-1.5f, 21, 2.2f, 1.3f, D2D1::ColorF(1.0f, 0.64f, 0.72f, 0.75f), false);
    } else if (kind == ClassicPalKind::Fox) {
        drawEllipse(-11, 12, 6.5f, 4.5f, D2D1::ColorF(0.95f, 0.50f, 0.20f), true);
        drawEllipse(-4 + swing / s, 3, 3.5f, 2.3f, D2D1::ColorF(0.32f, 0.20f, 0.16f), false);
        drawEllipse(5 - swing / s, 3, 3.5f, 2.3f, D2D1::ColorF(0.32f, 0.20f, 0.16f), false);
        drawEllipse(0, 17, 11.5f, 12.5f, D2D1::ColorF(0.96f, 0.54f, 0.22f), true);
        drawEllipse(2, 14, 7.5f, 6.5f, D2D1::ColorF(1.0f, 0.96f, 0.90f), false);
        drawEllipse(-5, 29, 3.8f, 5.5f, D2D1::ColorF(0.96f, 0.54f, 0.22f), true);
        drawEllipse(5, 29, 3.8f, 5.5f, D2D1::ColorF(0.96f, 0.54f, 0.22f), true);
        drawEllipse(0, 21, 1.8f, 2.0f, D2D1::ColorF(0.15f, 0.17f, 0.22f), false);
        drawEllipse(6, 21, 1.8f, 2.0f, D2D1::ColorF(0.15f, 0.17f, 0.22f), false);
        drawEllipse(3.5f, 18.5f, 2.0f, 1.5f, D2D1::ColorF(0.22f, 0.15f, 0.14f), false);
    } else {
        // Snowman
        drawEllipse(0, 11, 11.0f, 9.5f, D2D1::ColorF(1, 1, 1), true);
        drawEllipse(0, 24, 8.8f, 8.2f, D2D1::ColorF(1, 1, 1), true);
        // Scarf
        fillBrush->SetColor(D2D1::ColorF(0.32f, 0.74f, 0.64f));
        dc->FillRoundedRectangle(
            D2D1::RoundedRect(D2D1::RectF(-8.5f * s, -18.5f * s + bob, 8.5f * s, -14.5f * s + bob), 2.0f * s, 2.0f * s),
            fillBrush.Get());
        // Hat
        drawEllipse(0, 32, 7.8f, 5.5f, D2D1::ColorF(0.90f, 0.34f, 0.38f), true);
        drawEllipse(0, 38, 2.8f, 2.8f, D2D1::ColorF(1, 1, 1), true);
        drawEllipse(-2.5f, 25, 1.6f, 1.8f, D2D1::ColorF(0.15f, 0.17f, 0.22f), false);
        drawEllipse(3.5f, 25, 1.6f, 1.8f, D2D1::ColorF(0.15f, 0.17f, 0.22f), false);
        drawEllipse(2.5f, 22.5f, 3.0f, 1.5f, D2D1::ColorF(1.0f, 0.60f, 0.20f), false);
    }
}

void SnowScene::Render(ID2D1DeviceContext* dc, ID2D1Factory1* factory) {
    dc->Clear(D2D1::ColorF(0, 0, 0, 0));
    if (suspended_) return;

    RebuildGeometries(factory);

    Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> brush;
    if (FAILED(dc->CreateSolidColorBrush(D2D1::ColorF(1, 1, 1, 1), &brush))) return;

    // 1. Clipped outside-windows pass (falling snowflakes, floor snow pile, sweeper)
    bool pushedClip = false;
    if (outsideMaskGeom_) {
        dc->PushLayer(D2D1::LayerParameters(D2D1::InfiniteRect(), outsideMaskGeom_.Get()), nullptr);
        pushedClip = true;
    }

    for (const auto& f : flakes_) {
        if (!f.isBurst) DrawFlake(dc, brush.Get(), f);
    }

    if (floorPileGeom_) {
        dc->SetTransform(D2D1::Matrix3x2F::Translation(0.0f, -1.5f * dpiScale_));
        brush->SetColor(D2D1::ColorF(0.76f, 0.86f, 0.98f, 0.90f));
        dc->FillGeometry(floorPileGeom_.Get(), brush.Get());

        dc->SetTransform(D2D1::Matrix3x2F::Identity());
        brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f));
        dc->FillGeometry(floorPileGeom_.Get(), brush.Get());

        // 바닥 눈굴(개미굴): 바닥 눈 윤곽으로 클리핑해 눈 표면 밖으로 삐져나오지 않게 그린다.
        if (burrowGeom_ && burrowStrokeStyle_) {
            dc->PushLayer(D2D1::LayerParameters(D2D1::InfiniteRect(), floorPileGeom_.Get()), nullptr);
            brush->SetColor(D2D1::ColorF(0.70f, 0.83f, 0.96f, 0.95f));
            dc->DrawGeometry(burrowGeom_.Get(), brush.Get(), 52.0f * dpiScale_, burrowStrokeStyle_.Get());
            brush->SetColor(D2D1::ColorF(0.16f, 0.28f, 0.45f, 0.68f));
            dc->DrawGeometry(burrowGeom_.Get(), brush.Get(), 44.0f * dpiScale_, burrowStrokeStyle_.Get());
            dc->PopLayer();
        }
    }

    // 지하 눈굴 탐험/굴착 캐릭터
    for (size_t i = 0; i < burrowDiggers_.size(); ++i) {
        const auto& d = burrowDiggers_[i];
        bool isActiveDrag = (static_cast<int>(i) == activeDragDiggerIndex_ && burrowDragging_);
        bool isDigging = (d.diggingEdgeIndex >= 0 && d.diggingEdgeIndex < static_cast<int>(burrowEdges_.size()));
        if (!isActiveDrag && !isDigging && d.currentNodeId < 0) continue;

        ID2D1Bitmap* bmp = nullptr;
        bool hasIdleSprite = false;
        if (d.spriteIndex >= 0 && d.spriteIndex < static_cast<int>(spriteSets_.size())) {
            const auto& set = spriteSets_[d.spriteIndex];
            hasIdleSprite = (set.idle != nullptr);
            bool isIdling = !isActiveDrag && !isDigging && !d.walking;
            bmp = (isIdling && hasIdleSprite) ? set.idle.Get() : set.walk.Get();
        }

        float hop = 0.0f;
        float stretch = 1.0f;
        float angleRad = d.slopeAngle;
        int classicPose = 0;

        if (isActiveDrag) {
            float st = std::sin(d.stride);
            hop = 2.4f * dpiScale_ * std::abs(st);
            classicPose = (st > 0.0f) ? 1 : 2;
        } else if (isDigging) {
            float wiggle = static_cast<float>(std::sin(d.animClock * 18.0));
            hop = 2.6f * dpiScale_ * std::abs(wiggle);
            stretch = 1.0f + 0.05f * std::abs(wiggle);
            angleRad += 0.11f * wiggle;
            classicPose = (wiggle > 0.0f) ? 1 : 2;
        } else if (!d.walking) {
            float dance = hasIdleSprite ? static_cast<float>(std::sin(d.animClock * 6.0)) : 0.0f;
            float breath = 0.025f * static_cast<float>(std::sin(d.animClock * 2.4));
            hop = 1.3f * dpiScale_ * std::abs(dance);
            stretch = 1.0f + breath + 0.025f * std::abs(dance);
            angleRad = 0.05f * dance;
            classicPose = 0;
        } else {
            float st = std::sin(d.stride);
            hop = 2.0f * dpiScale_ * std::abs(st);
            stretch = 1.0f + 0.03f * std::abs(st);
            angleRad += 0.06f * st;
            classicPose = (st > 0.0f) ? 1 : 2;
        }

        float angleDeg = angleRad * (180.0f / kPi);
        D2D1::Matrix3x2F mat =
            D2D1::Matrix3x2F::Scale(d.turn * (2.0f - stretch), stretch) *
            D2D1::Matrix3x2F::Rotation(angleDeg) *
            D2D1::Matrix3x2F::Translation(d.x, d.y - hop);
        dc->SetTransform(mat);

        if (bmp) {
            D2D1_SIZE_F sz = bmp->GetSize();
            float aspect = sz.width / std::max(1.0f, sz.height);
            float baseH = (aspect < 0.75f ? 40.0f : 35.0f) * dpiScale_;
            float h = std::min(baseH, (52.0f * dpiScale_) / std::max(0.2f, aspect));
            float w = h * aspect;
            D2D1_RECT_F dst = D2D1::RectF(-w * 0.5f, -h * 0.5f, w * 0.5f, h * 0.5f);
            dc->DrawBitmap(bmp, &dst, d.fade,
                           D2D1_INTERPOLATION_MODE_HIGH_QUALITY_CUBIC, nullptr, nullptr);
        } else {
            dc->SetTransform(
                D2D1::Matrix3x2F::Translation(0.0f, 18.0f * dpiScale_) * mat);
            DrawClassicPal(dc, d.kind, classicPose, 36.0f * dpiScale_, 36.0f * dpiScale_);
        }
        dc->SetTransform(D2D1::Matrix3x2F::Identity());
    }

    if (sweeperActive_) {
        float phase = static_cast<float>(std::sin(sweeperClock_ * 11.0));
        float hop = 2.8f * dpiScale_ * std::abs(phase);
        float stretch = 1.0f + 0.04f * std::abs(phase);
        float angleDeg = (0.09f * phase) * (180.0f / kPi);

        D2D1::Matrix3x2F mat =
            D2D1::Matrix3x2F::Scale(sweeperFacing_ * (2.0f - stretch), stretch) *
            D2D1::Matrix3x2F::Rotation(angleDeg) *
            D2D1::Matrix3x2F::Translation(sweeperX_, floorY_ + 1.0f * dpiScale_ - hop);
        dc->SetTransform(mat);

        if (sweeperImage_) {
            D2D1_SIZE_F sz = sweeperImage_->GetSize();
            float aspect = sz.width / std::max(1.0f, sz.height);
            float h = 56.0f * dpiScale_;
            float w = h * aspect;
            D2D1_RECT_F dst = D2D1::RectF(-w * 0.5f, -h, w * 0.5f, 0.0f);
            dc->DrawBitmap(sweeperImage_.Get(), &dst, 1.0f,
                           D2D1_INTERPOLATION_MODE_HIGH_QUALITY_CUBIC, nullptr, nullptr);
        } else {
            DrawClassicPal(dc, ClassicPalKind::Snowman, 0, 44.0f * dpiScale_, 48.0f * dpiScale_);
        }
        dc->SetTransform(D2D1::Matrix3x2F::Identity());
    }

    if (pushedClip) {
        dc->PopLayer();
    }

    // 2. Unclipped pass: window roof piles, burst snowballs/powder, and walking pals
    if (windowPileGeom_) {
        dc->SetTransform(D2D1::Matrix3x2F::Translation(0.0f, -1.5f * dpiScale_));
        brush->SetColor(D2D1::ColorF(0.76f, 0.86f, 0.98f, 0.90f));
        dc->FillGeometry(windowPileGeom_.Get(), brush.Get());

        dc->SetTransform(D2D1::Matrix3x2F::Identity());
        brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f));
        dc->FillGeometry(windowPileGeom_.Get(), brush.Get());
    }

    for (const auto& f : flakes_) {
        if (f.isBurst) DrawFlake(dc, brush.Get(), f);
    }

    const float cruise = 24.0f * dpiScale_;
    for (const auto& pal : pals_) {
        const Surface* surf = nullptr;
        const Segment* seg = nullptr;
        if (!FindPalSpot(pal, surf, seg)) continue;

        float x = surf->left + pal.relX;
        float motion = std::min(1.0f, std::abs(pal.velocity) / cruise);
        float stepVal = std::sin(pal.stride);
        bool isIdling = !pal.walking && motion < 0.15f;

        ID2D1Bitmap* bmp = nullptr;
        bool hasIdleSprite = false;
        if (pal.spriteIndex >= 0 && pal.spriteIndex < static_cast<int>(spriteSets_.size())) {
            const auto& set = spriteSets_[pal.spriteIndex];
            hasIdleSprite = (set.idle != nullptr);
            bmp = (isIdling && hasIdleSprite) ? set.idle.Get() : set.walk.Get();
        }

        bool hasActionIdle = isIdling && hasIdleSprite;
        float dance = hasActionIdle ? static_cast<float>(std::sin(pal.animClock * 6.5)) * (1.0f - motion) : 0.0f;
        float hop = (2.2f * std::abs(stepVal) * motion + (hasActionIdle ? 1.4f * std::abs(dance) : 0.0f)) * dpiScale_;
        float breath = 0.025f * static_cast<float>(std::sin(pal.animClock * 2.2)) * (1.0f - motion);
        float stretch = 1.0f + breath + 0.03f * std::abs(stepVal) * motion + (hasActionIdle ? 0.025f * std::abs(dance) : 0.0f);
        float angleDeg = (0.06f * stepVal * motion + 0.05f * dance) * (180.0f / kPi);
        float y = Baseline(*surf, x) - pal.snowDepth;

        D2D1::Matrix3x2F mat =
            D2D1::Matrix3x2F::Scale(pal.turn * (2.0f - stretch), stretch) *
            D2D1::Matrix3x2F::Rotation(angleDeg) *
            D2D1::Matrix3x2F::Translation(x, y + 1.0f * dpiScale_ - hop);
        dc->SetTransform(mat);

        if (bmp) {
            D2D1_SIZE_F sz = bmp->GetSize();
            float aspect = sz.width / std::max(1.0f, sz.height);
            float baseH = (aspect < 0.75f ? 54.0f : 46.0f) * dpiScale_;
            float h = std::min(baseH, (72.0f * dpiScale_) / std::max(0.2f, aspect));
            float w = h * aspect;
            D2D1_RECT_F dst = D2D1::RectF(-w * 0.5f, -h, w * 0.5f, 0.0f);
            dc->DrawBitmap(bmp, &dst, pal.fade,
                           D2D1_INTERPOLATION_MODE_HIGH_QUALITY_CUBIC, nullptr, nullptr);
        } else {
            int pose = (motion < 0.15f) ? 0 : (stepVal > 0.0f ? 1 : 2);
            DrawClassicPal(dc, pal.kind, pose, 44.0f * dpiScale_, 44.0f * dpiScale_);
        }
    }

    dc->SetTransform(D2D1::Matrix3x2F::Identity());
}

// MARK: - 바닥 눈굴 (개미굴 클릭·드래그 굴착 & 지하 탐험)

float SnowScene::FloorHeightAt(float x) const {
    for (const auto& s : surfaces_) {
        if (s.key == kFloorKey) {
            const Segment* seg = FindSegment(s, x);
            return seg ? FluffyHeight(s, *seg, x) : 0.0f;
        }
    }
    return 0.0f;
}

bool SnowScene::IsPointInFloorSnow(float x, float y) const {
    if (!burrowEnabled_ || suspended_) return false;
    if (x < 0.0f || x > width_ || y < 0.0f || y > floorY_) return false;
    // Leave the bottom edge pass-through when the Windows Taskbar is auto-hidden.
    if (height_ - floorY_ < 4.0f * dpiScale_ && y >= height_ - 8.0f * dpiScale_) return false;
    for (const auto& r : windowRects_) {
        if (r.Contains(x, y)) return false;
    }
    float h = FloorHeightAt(x);
    if (h < 14.0f * dpiScale_) return false;
    return y >= floorY_ - h - 6.0f * dpiScale_;
}

bool SnowScene::ClampedToFloorSnow(float x, float y, float& outX, float& outY) const {
    float cx = std::max(6.0f * dpiScale_, std::min(width_ - 6.0f * dpiScale_, x));
    float h = FloorHeightAt(cx);
    if (h < 10.0f * dpiScale_) return false;
    float margin = std::min(14.0f * dpiScale_, h * 0.35f);
    float topY = floorY_ - h + margin;
    float botY = floorY_ - margin;
    outX = cx;
    outY = std::max(topY, std::min(botY, y));
    return true;
}

int SnowScene::AddBurrowNode(float x, float y) {
    int id = nextBurrowNodeId_++;
    burrowNodes_.push_back(BurrowNode{ id, x, y });
    return id;
}

const BurrowNode* SnowScene::FindBurrowNode(int id) const {
    for (const auto& n : burrowNodes_) {
        if (n.id == id) return &n;
    }
    return nullptr;
}

std::vector<int> SnowScene::NeighborNodes(int nodeId) const {
    std::vector<int> result;
    for (const auto& e : burrowEdges_) {
        if (e.progress < 0.95f) continue;
        if (e.from == nodeId) result.push_back(e.to);
        else if (e.to == nodeId) result.push_back(e.from);
    }
    return result;
}

bool SnowScene::HasContinuousFloorSnow(float ax, float ay, float bx, float by) const {
    float dist = std::hypot(bx - ax, by - ay);
    int steps = std::max(2, std::min(16, static_cast<int>(dist / (28.0f * dpiScale_))));
    for (int k = 1; k < steps; ++k) {
        float t = static_cast<float>(k) / static_cast<float>(steps);
        float sx = ax + (bx - ax) * t;
        float sy = ay + (by - ay) * t;
        if (FloorHeightAt(sx) < 4.0f * dpiScale_) return false;
        float checkY = std::min(sy, floorY_ - 4.0f * dpiScale_);
        for (const auto& r : windowRects_) {
            if (r.Contains(sx, checkY)) return false;
        }
    }
    return true;
}

int SnowScene::AttachStartNode(float targetX, float targetY, bool preferLastTip) {
    if (lastBurrowTipNodeId_ >= 0) {
        if (const BurrowNode* tip = FindBurrowNode(lastBurrowTipNodeId_)) {
            if (HasContinuousFloorSnow(tip->x, tip->y, targetX, targetY)) {
                if (preferLastTip || std::hypot(tip->x - targetX, tip->y - targetY) <= 220.0f * dpiScale_) {
                    return lastBurrowTipNodeId_;
                }
            }
        }
    }

    float bestSurfX = targetX;
    float bestSurfY = floorY_ - FloorHeightAt(targetX) - 2.0f * dpiScale_;
    float bestSurfDist = std::hypot(bestSurfX - targetX, bestSurfY - targetY);

    float searchR = 120.0f * dpiScale_;
    float step = 12.0f * dpiScale_;
    float startX = std::max(6.0f * dpiScale_, targetX - searchR);
    float endX = std::min(width_ - 6.0f * dpiScale_, targetX + searchR);
    for (float sx = startX; sx <= endX; sx += step) {
        float h = FloorHeightAt(sx);
        if (h >= 12.0f * dpiScale_) {
            float cy = floorY_ - h - 2.0f * dpiScale_;
            float d = std::hypot(sx - targetX, cy - targetY);
            if (d < bestSurfDist) {
                bestSurfDist = d;
                bestSurfX = sx;
                bestSurfY = cy;
            }
        }
    }

    float bestExistDist = std::numeric_limits<float>::infinity();
    float bestExistX = 0.0f, bestExistY = 0.0f;
    int bestExistEdgeIdx = -1;
    float bestExistT = 0.0f;

    for (size_t i = 0; i < burrowEdges_.size(); ++i) {
        const auto& e = burrowEdges_[i];
        if (e.progress < 0.95f) continue;
        const BurrowNode* a = FindBurrowNode(e.from);
        const BurrowNode* b = FindBurrowNode(e.to);
        if (!a || !b) continue;
        float abx = b->x - a->x;
        float aby = b->y - a->y;
        float lenSq = abx * abx + aby * aby;
        float t = (lenSq > 1.0f) ? std::max(0.0f, std::min(1.0f, ((targetX - a->x) * abx + (targetY - a->y) * aby) / lenSq)) : 0.0f;
        float px = a->x + abx * t;
        float py = a->y + aby * t;
        float d = std::hypot(px - targetX, py - targetY);
        if (d < bestExistDist) {
            bestExistDist = d;
            bestExistX = px;
            bestExistY = py;
            bestExistEdgeIdx = static_cast<int>(i);
            bestExistT = t;
        }
    }

    if (bestExistEdgeIdx >= 0 && bestExistDist <= bestSurfDist * 1.25f) {
        BurrowEdge edge = burrowEdges_[bestExistEdgeIdx];
        if (bestExistT < 0.08f) return edge.from;
        if (bestExistT > 0.92f) return edge.to;
        int splitId = AddBurrowNode(bestExistX, bestExistY);
        burrowEdges_[bestExistEdgeIdx] = BurrowEdge{ edge.from, splitId, 1.0f };
        burrowEdges_.push_back(BurrowEdge{ splitId, edge.to, 1.0f });
        return splitId;
    }

    return AddBurrowNode(bestSurfX, bestSurfY);
}

int SnowScene::AcquireDigger(float nearX, float nearY) {
    int bestIdleIdx = -1;
    float bestDist = std::numeric_limits<float>::infinity();
    int idleCount = 0;
    for (size_t i = 0; i < burrowDiggers_.size(); ++i) {
        const auto& d = burrowDiggers_[i];
        if (d.diggingEdgeIndex < 0 && static_cast<int>(i) != activeDragDiggerIndex_) {
            ++idleCount;
            float dist = std::hypot(d.x - nearX, d.y - nearY);
            if (dist < bestDist) {
                bestDist = dist;
                bestIdleIdx = static_cast<int>(i);
            }
        }
    }

    if (burrowDiggers_.size() < 3 &&
        (idleCount == 0 || burrowEdges_.size() >= burrowDiggers_.size() * 3)) {
        burrowDiggers_.push_back(BurrowDigger{});
        AssignDiggerSkins();
        return static_cast<int>(burrowDiggers_.size()) - 1;
    }
    if (bestIdleIdx >= 0) return bestIdleIdx;
    return 0;
}

void SnowScene::AssignDiggerSkins() {
    for (size_t i = 0; i < burrowDiggers_.size(); ++i) {
        if (spriteSets_.empty()) {
            burrowDiggers_[i].spriteIndex = -1;
            burrowDiggers_[i].kind = static_cast<ClassicPalKind>(i % 3);
        } else {
            burrowDiggers_[i].spriteIndex = static_cast<int>((i + 2) % spriteSets_.size());
        }
    }
}

void SnowScene::BurrowMouseDown(float x, float y) {
    if (!IsPointInFloorSnow(x, y)) {
        hasBurrowPress_ = false;
        burrowDragging_ = false;
        return;
    }
    hasBurrowPress_ = true;
    burrowPressX_ = x;
    burrowPressY_ = y;
    burrowDragging_ = false;
    activeDragNodeId_ = -1;
    activeDragDiggerIndex_ = -1;
}

void SnowScene::BurrowMouseDragged(float x, float y) {
    if (!burrowEnabled_ || suspended_ || !hasBurrowPress_) return;
    for (const auto& r : windowRects_) {
        if (r.Contains(x, y)) return;
    }

    if (!burrowDragging_) {
        if (std::hypot(x - burrowPressX_, y - burrowPressY_) < 7.0f * dpiScale_) return;
        burrowDragging_ = true;
        pendingBurrowTargets_.clear();
        float sx = 0, sy = 0;
        if (!ClampedToFloorSnow(burrowPressX_, burrowPressY_, sx, sy)) return;
        int anchorId = AttachStartNode(sx, sy, false);
        int startId = AddBurrowNode(sx, sy);
        if (const BurrowNode* anchor = FindBurrowNode(anchorId)) {
            if (std::hypot(anchor->x - sx, anchor->y - sy) > 2.0f * dpiScale_) {
                burrowEdges_.push_back(BurrowEdge{ anchorId, startId, 1.0f });
            }
        }
        activeDragNodeId_ = startId;
        lastBurrowTipNodeId_ = startId;
        int dIdx = AcquireDigger(sx, sy);
        activeDragDiggerIndex_ = dIdx;
        auto& d = burrowDiggers_[dIdx];
        d.diggingEdgeIndex = -1;
        d.currentNodeId = startId;
        d.targetNodeId = -1;
        d.x = sx;
        d.y = sy;
        d.walking = true;
        d.fade = 1.0f;
        burrowDirty_ = true;
    }

    const BurrowNode* prev = FindBurrowNode(activeDragNodeId_);
    if (!prev) return;
    float cx = 0, cy = 0;
    if (!ClampedToFloorSnow(x, y, cx, cy)) return;
    float dist = std::hypot(cx - prev->x, cy - prev->y);
    if (dist < 14.0f * dpiScale_) return;

    float prevX = prev->x;
    float prevY = prev->y;
    int newId = AddBurrowNode(cx, cy);
    burrowEdges_.push_back(BurrowEdge{ activeDragNodeId_, newId, 1.0f });
    activeDragNodeId_ = newId;
    lastBurrowTipNodeId_ = newId;
    burrowDirty_ = true;

    if (activeDragDiggerIndex_ >= 0 && activeDragDiggerIndex_ < static_cast<int>(burrowDiggers_.size())) {
        auto& d = burrowDiggers_[activeDragDiggerIndex_];
        float dx = cx - prevX;
        float dy = cy - prevY;
        if (std::abs(dx) > 1.0f * dpiScale_) d.facing = (dx >= 0.0f) ? 1.0f : -1.0f;
        d.x = cx;
        d.y = cy;
        d.currentNodeId = newId;
        d.stride += (dist / dpiScale_) * 0.25f;
        d.slopeAngle = std::max(-0.38f, std::min(0.38f, std::atan2(dy, std::max(12.0f * dpiScale_, std::abs(dx))) * d.facing * 0.6f));
        SpawnSweepSpray(cx, cy, -d.facing);
        SpawnSweepSpray(cx, cy, -d.facing);
    }
}

void SnowScene::BurrowMouseUp(float x, float y) {
    bool wasDragging = burrowDragging_;
    int dragDigger = activeDragDiggerIndex_;
    bool hadPress = hasBurrowPress_;
    float pressX = burrowPressX_;
    float pressY = burrowPressY_;

    hasBurrowPress_ = false;
    burrowDragging_ = false;
    activeDragNodeId_ = -1;
    activeDragDiggerIndex_ = -1;

    if (!burrowEnabled_ || suspended_) return;
    if (wasDragging) {
        if (dragDigger >= 0 && dragDigger < static_cast<int>(burrowDiggers_.size())) {
            burrowDiggers_[dragDigger].walking = false;
            burrowDiggers_[dragDigger].stateTimer = RandDouble(2.0, 4.0);
        }
        return;
    }
    if (!hadPress) return;
    float rawX = IsPointInFloorSnow(x, y) ? x : pressX;
    float rawY = IsPointInFloorSnow(x, y) ? y : pressY;
    float tx = 0, ty = 0;
    if (!ClampedToFloorSnow(rawX, rawY, tx, ty)) return;
    StartClickDig(tx, ty);
}

void SnowScene::StartClickDig(float targetX, float targetY, int forcedDiggerIdx) {
    if (forcedDiggerIdx < 0) {
        for (const auto& d : burrowDiggers_) {
            if (d.diggingEdgeIndex >= 0) {
                if (pendingBurrowTargets_.size() < 12) {
                    pendingBurrowTargets_.emplace_back(targetX, targetY);
                }
                return;
            }
        }
    }

    int startId = AttachStartNode(targetX, targetY, true);
    const BurrowNode* startNode = FindBurrowNode(startId);
    if (!startNode) return;
    float startX = startNode->x;
    float startY = startNode->y;
    float dist = std::hypot(targetX - startX, targetY - startY);
    int targetId = AddBurrowNode(targetX, targetY);
    lastBurrowTipNodeId_ = targetId;

    if (dist < 8.0f * dpiScale_) {
        burrowEdges_.push_back(BurrowEdge{ startId, targetId, 1.0f });
        burrowDirty_ = true;
        int dIdx = (forcedDiggerIdx >= 0 && forcedDiggerIdx < static_cast<int>(burrowDiggers_.size()))
            ? forcedDiggerIdx
            : AcquireDigger(targetX, targetY);
        auto& d = burrowDiggers_[dIdx];
        d.diggingEdgeIndex = -1;
        d.currentNodeId = targetId;
        d.targetNodeId = -1;
        d.x = targetX;
        d.y = targetY;
        d.walking = false;
        d.stateTimer = RandDouble(2.0, 4.0);
        for (int k = 0; k < 4; ++k) SpawnSweepSpray(targetX, targetY, RandDouble(0, 1) < 0.5 ? 1.0f : -1.0f);
        if (!pendingBurrowTargets_.empty()) {
            auto next = pendingBurrowTargets_.front();
            pendingBurrowTargets_.erase(pendingBurrowTargets_.begin());
            StartClickDig(next.first, next.second, dIdx);
        }
        return;
    }

    int edgeIdx = static_cast<int>(burrowEdges_.size());
    burrowEdges_.push_back(BurrowEdge{ startId, targetId, 0.02f });
    burrowDirty_ = true;

    int dIdx = (forcedDiggerIdx >= 0 && forcedDiggerIdx < static_cast<int>(burrowDiggers_.size()))
        ? forcedDiggerIdx
        : AcquireDigger(startX, startY);
    auto& d = burrowDiggers_[dIdx];
    d.diggingEdgeIndex = edgeIdx;
    d.currentNodeId = startId;
    d.targetNodeId = targetId;
    d.x = startX;
    d.y = startY;
    d.facing = (targetX >= startX) ? 1.0f : -1.0f;
    d.turn = d.facing;
    d.walking = true;
    d.fade = std::max(d.fade, 0.4f);
}

void SnowScene::ClearBurrows() {
    burrowNodes_.clear();
    burrowEdges_.clear();
    burrowDiggers_.clear();
    lastBurrowTipNodeId_ = -1;
    pendingBurrowTargets_.clear();
    hasBurrowPress_ = false;
    burrowDragging_ = false;
    activeDragNodeId_ = -1;
    activeDragDiggerIndex_ = -1;
    burrowGeom_.Reset();
    burrowDirty_ = false;
}

void SnowScene::PruneBurrowsInClearedSnow() {
    if (burrowEdges_.empty()) return;
    std::vector<BurrowEdge> kept;
    bool changed = false;
    const float minH = 6.0f * dpiScale_;

    for (const auto& e : burrowEdges_) {
        const BurrowNode* a = FindBurrowNode(e.from);
        const BurrowNode* b = FindBurrowNode(e.to);
        if (!a || !b) { changed = true; continue; }
        float midX = (a->x + b->x) * 0.5f;
        if (FloorHeightAt(a->x) >= minH || FloorHeightAt(b->x) >= minH || FloorHeightAt(midX) >= minH) {
            kept.push_back(e);
        } else {
            changed = true;
        }
    }
    if (!changed) return;

    burrowEdges_ = std::move(kept);
    std::unordered_map<int, bool> used;
    for (const auto& e : burrowEdges_) {
        used[e.from] = true;
        used[e.to] = true;
    }
    burrowNodes_.erase(std::remove_if(burrowNodes_.begin(), burrowNodes_.end(),
        [&used](const BurrowNode& n) { return used.find(n.id) == used.end(); }), burrowNodes_.end());
    if (lastBurrowTipNodeId_ >= 0 && used.find(lastBurrowTipNodeId_) == used.end()) {
        lastBurrowTipNodeId_ = burrowNodes_.empty() ? -1 : burrowNodes_.back().id;
    }
    burrowDirty_ = true;

    if (burrowEdges_.empty()) {
        lastBurrowTipNodeId_ = -1;
        pendingBurrowTargets_.clear();
        burrowDiggers_.clear();
    } else {
        for (auto& d : burrowDiggers_) {
            d.diggingEdgeIndex = -1;
            if (used.find(d.currentNodeId) == used.end() && !burrowNodes_.empty()) {
                d.currentNodeId = burrowNodes_[0].id;
                d.targetNodeId = -1;
                d.x = burrowNodes_[0].x;
                d.y = burrowNodes_[0].y;
            }
        }
    }
}

Microsoft::WRL::ComPtr<ID2D1PathGeometry> SnowScene::BuildBurrowGeometry(ID2D1Factory1* factory) const {
    if (burrowEdges_.empty()) return nullptr;
    Microsoft::WRL::ComPtr<ID2D1PathGeometry> geom;
    if (FAILED(factory->CreatePathGeometry(&geom))) return nullptr;
    Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
    if (FAILED(geom->Open(&sink))) return nullptr;

    for (const auto& e : burrowEdges_) {
        if (e.progress <= 0.005f) continue;
        const BurrowNode* a = FindBurrowNode(e.from);
        const BurrowNode* b = FindBurrowNode(e.to);
        if (!a || !b) continue;
        float ex = a->x + (b->x - a->x) * e.progress;
        float ey = a->y + (b->y - a->y) * e.progress;
        sink->BeginFigure(D2D1::Point2F(a->x, a->y), D2D1_FIGURE_BEGIN_HOLLOW);
        sink->AddLine(D2D1::Point2F(ex, ey));
        sink->EndFigure(D2D1_FIGURE_END_OPEN);
    }
    sink->Close();
    return geom;
}

void SnowScene::StepBurrowDiggers(double dt) {
    if (burrowDiggers_.empty()) return;
    const float digSpeed = 125.0f * dpiScale_;
    const float wanderSpeed = 30.0f * dpiScale_;

    for (size_t i = 0; i < burrowDiggers_.size(); ++i) {
        auto& d = burrowDiggers_[i];
        d.animClock += dt;
        d.sprayCooldown = std::max(0.0, d.sprayCooldown - dt);
        d.fade = std::min(1.0f, d.fade + static_cast<float>(dt / 0.25));

        if (static_cast<int>(i) == activeDragDiggerIndex_ && burrowDragging_) {
            d.turn += (d.facing - d.turn) * std::min(1.0f, static_cast<float>(14.0 * dt));
            continue;
        }

        if (d.diggingEdgeIndex >= 0 && d.diggingEdgeIndex < static_cast<int>(burrowEdges_.size())) {
            auto& e = burrowEdges_[d.diggingEdgeIndex];
            const BurrowNode* a = FindBurrowNode(e.from);
            const BurrowNode* b = FindBurrowNode(e.to);
            if (!a || !b) {
                d.diggingEdgeIndex = -1;
                continue;
            }
            float dx = b->x - a->x;
            float dy = b->y - a->y;
            float len = std::max(1.0f, std::hypot(dx, dy));
            e.progress = std::min(1.0f, e.progress + (digSpeed * static_cast<float>(dt)) / len);
            burrowDirty_ = true;

            d.x = a->x + dx * e.progress;
            d.y = a->y + dy * e.progress;
            if (std::abs(dx) > 1.0f * dpiScale_) d.facing = (dx >= 0.0f) ? 1.0f : -1.0f;
            d.turn += (d.facing - d.turn) * std::min(1.0f, static_cast<float>(14.0 * dt));
            d.stride += (digSpeed / dpiScale_) * static_cast<float>(dt) * 0.24f;
            d.slopeAngle = std::max(-0.42f, std::min(0.42f, std::atan2(dy, std::max(12.0f * dpiScale_, std::abs(dx))) * d.facing * 0.65f));

            if (d.sprayCooldown <= 0.0) {
                d.sprayCooldown = 0.055;
                SpawnSweepSpray(d.x, d.y, -d.facing);
            }
            if (e.progress >= 1.0f) {
                int endNodeId = e.to;
                d.diggingEdgeIndex = -1;
                d.currentNodeId = endNodeId;
                d.targetNodeId = -1;
                d.walking = false;
                d.stateTimer = RandDouble(2.2, 4.5);
                d.slopeAngle = 0.0f;
                lastBurrowTipNodeId_ = endNodeId;
                if (!pendingBurrowTargets_.empty()) {
                    auto next = pendingBurrowTargets_.front();
                    pendingBurrowTargets_.erase(pendingBurrowTargets_.begin());
                    StartClickDig(next.first, next.second, static_cast<int>(i));
                }
            }
            continue;
        }

        const BurrowNode* curNode = FindBurrowNode(d.currentNodeId);
        if (!curNode) continue;

        if (!d.walking) {
            d.stateTimer -= dt;
            d.slopeAngle += (0.0f - d.slopeAngle) * std::min(1.0f, static_cast<float>(8.0 * dt));
            if (d.stateTimer <= 0.0) {
                auto neighbors = NeighborNodes(d.currentNodeId);
                if (!neighbors.empty()) {
                    std::uniform_int_distribution<size_t> pick(0, neighbors.size() - 1);
                    d.targetNodeId = neighbors[pick(rng_)];
                    d.edgeProgress = 0.0f;
                    d.walking = true;
                } else {
                    d.stateTimer = RandDouble(2.0, 4.0);
                }
            }
        } else {
            const BurrowNode* targetNode = FindBurrowNode(d.targetNodeId);
            if (!targetNode) {
                d.walking = false;
                d.stateTimer = RandDouble(1.5, 3.5);
                continue;
            }
            float dx = targetNode->x - curNode->x;
            float dy = targetNode->y - curNode->y;
            float len = std::max(1.0f, std::hypot(dx, dy));
            d.edgeProgress += (wanderSpeed * static_cast<float>(dt)) / len;
            if (std::abs(dx) > 1.0f * dpiScale_) d.facing = (dx >= 0.0f) ? 1.0f : -1.0f;
            d.turn += (d.facing - d.turn) * std::min(1.0f, static_cast<float>(10.0 * dt));
            d.stride += (wanderSpeed / dpiScale_) * static_cast<float>(dt) * 0.3f;
            float desiredSlope = std::max(-0.32f, std::min(0.32f, std::atan2(dy, std::max(12.0f * dpiScale_, std::abs(dx))) * d.facing * 0.55f));
            d.slopeAngle += (desiredSlope - d.slopeAngle) * std::min(1.0f, static_cast<float>(8.0 * dt));

            if (d.edgeProgress >= 1.0f) {
                int prevId = d.currentNodeId;
                d.currentNodeId = d.targetNodeId;
                d.x = targetNode->x;
                d.y = targetNode->y;
                d.edgeProgress = 0.0f;
                auto neighbors = NeighborNodes(d.currentNodeId);
                std::vector<int> forward;
                for (int nid : neighbors) {
                    if (nid != prevId) forward.push_back(nid);
                }
                if (RandDouble(0.0, 1.0) < 0.45 || neighbors.empty()) {
                    d.walking = false;
                    d.targetNodeId = -1;
                    d.stateTimer = RandDouble(2.0, 4.8);
                } else {
                    const auto& pool = forward.empty() ? neighbors : forward;
                    std::uniform_int_distribution<size_t> pick(0, pool.size() - 1);
                    d.targetNodeId = pool[pick(rng_)];
                }
            } else {
                d.x = curNode->x + dx * d.edgeProgress;
                d.y = curNode->y + dy * d.edgeProgress;
            }
        }
    }
}
