import Foundation

enum TrackpadSettings {
    private static let suites = [
        "com.apple.AppleMultitouchTrackpad",
        "com.apple.driver.AppleBluetoothMultitouch.trackpad",
    ]

    static func threeFingerDragEnabled(read: (String, String) -> Int? = saved) -> Bool {
        suites.contains { read($0, "TrackpadThreeFingerDrag") == 1 }
    }

    static func spaceSwipeEnabled(fingers: Int, read: (String, String) -> Int? = saved) -> Bool {
        let gestureKey: String
        switch fingers {
        case 3: gestureKey = "TrackpadThreeFingerHorizSwipeGesture"
        case 4: gestureKey = "TrackpadFourFingerHorizSwipeGesture"
        default: return false
        }
        return suites.contains { suite in
            if fingers == 3, read(suite, "TrackpadThreeFingerDrag") == 1 { return false }
            return read(suite, gestureKey) == 2
        }
    }

    private static func saved(suite: String, key: String) -> Int? {
        UserDefaults(suiteName: suite)?.object(forKey: key) as? Int
    }
}
