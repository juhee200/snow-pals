import AppKit
import CoreGraphics

/// 화면에 떠 있는 다른 앱의 창 하나. frame은 CG 전역 좌표(주 모니터 좌상단 원점, y 아래 방향).
struct TrackedWindow {
    let id: Int
    let pid: Int
    let frame: CGRect
}

enum WindowTracker {
    private static let ownPID = Int(ProcessInfo.processInfo.processIdentifier)

    /// 현재 Space에 보이는 일반 창 목록을 앞쪽 창부터 순서대로 돌려준다.
    /// 창 위치·크기만 읽으므로 화면 기록 권한이 필요 없다.
    static func visibleWindows() -> [TrackedWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var result: [TrackedWindow] = []
        result.reserveCapacity(list.count)
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? Int, pid != ownPID,
                  let id = info[kCGWindowNumber as String] as? Int,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
            else { continue }
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1
            guard alpha > 0.05, frame.width >= 100, frame.height >= 24 else { continue }
            result.append(TrackedWindow(id: id, pid: pid, frame: frame))
        }
        return result
    }
}
