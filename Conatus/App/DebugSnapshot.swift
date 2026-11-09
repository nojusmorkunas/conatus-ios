#if DEBUG
import UIKit

/// Renders the app's window to a PNG from inside the app, for checking screens from the command
/// line when the simulator isn't drawing to a display. Launch with `-Snapshot <name>`, and
/// `-SnapshotDelay <seconds>` to wait longer than two seconds, for example after opening a link;
/// the file lands in the app's Documents folder (`xcrun simctl get_app_container booted com.useconatus.app data`).
enum DebugSnapshot {
    static func scheduleIfRequested() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "-Snapshot"), arguments.indices.contains(flag + 1) else { return }
        let name = arguments[flag + 1]
        let delay = UserDefaults.standard.double(forKey: "SnapshotDelay")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay > 0 ? delay : 2))
            write(name)
        }
    }

    @MainActor private static func write(_ name: String) {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow })
            .first else { return }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? image.pngData()?.write(to: folder.appendingPathComponent("\(name).png"))
    }
}
#endif
