import PocketXRCore
import UIKit

// Pocket XR for iPhone and iPad, phase 0: a probe that shows a test picture on the glasses and reports what iOS lets
// the app reach. Two scenes: the phone's own screen (PhoneSceneDelegate) and the glasses, which iOS hands the app as
// an external display with the role windowExternalDisplayNonInteractive (GlassesSceneDelegate).

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        AppLog.line("Pocket XR \(AppInfo.version) (\(AppInfo.build)) starting on \(UIDevice.current.model), iOS \(UIDevice.current.systemVersion)")
        // 0.2.1: the glasses' control link and settings lines (PocketXRCore's plog) go into this log too, so Send logs
        // to Mike carries them.
        Log.shared.sink = { AppLog.line($0) }
        Probe.shared.start()
        PcCrypto.installGcm()
        UIDeviceName.name = UIDevice.current.name
        _ = SpaceController.shared
        // "Glasses hold the Space": watches its conditions from now on, and runs host render whenever they hold.
        HostRenderLive.shared.setUp()
        // Build 39: the field of view check's button state and ticks (Settings, under the host render test).
        FovCheck.shared.setUp()
        // Build 42: the Eye video probe's (the same place).
        EyeProbe.shared.setUp()
        // Build 43: the accelerometer check's (the same place).
        AccelCheckRun.shared.setUp()
        MouseInput.shared.start()
        SelfTest.runIfAsked()
        SpaceSelfTest.runIfAsked()
        // For finding out how iOS hands over the glasses: every screen it reports, as it comes and goes.
        for name in [UIScreen.didConnectNotification, UIScreen.didDisconnectNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { n in
                let s = n.object as? UIScreen
                AppLog.line("screen: \(n.name.rawValue), \(s.map { "\(Int($0.bounds.width))x\(Int($0.bounds.height))" } ?? "?")")
            }
        }
        NotificationCenter.default.addObserver(forName: UIScene.willConnectNotification, object: nil, queue: .main) { n in
            let s = n.object as? UIScene
            AppLog.line("scene: connected, role \(s?.session.role.rawValue ?? "?")")
        }
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        AppLog.line("scene: iOS offers a scene with role \(session.role.rawValue)")
        if session.role == .windowExternalDisplayNonInteractive {
            let config = UISceneConfiguration(name: "Glasses", sessionRole: session.role)
            config.delegateClass = GlassesSceneDelegate.self
            return config
        }
        let config = UISceneConfiguration(name: "Phone", sessionRole: session.role)
        config.delegateClass = PhoneSceneDelegate.self
        return config
    }
}

/// A string in the phone's language (App/Resources/Localizable.xcstrings: the 11 languages Pocket XR for Android
/// speaks); English when it has no translation.
func L(_ s: String) -> String { NSLocalizedString(s, comment: "") }

enum AppInfo {
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?" }
}

/// A plain log, kept in memory for the report and printed for the Simulator and Xcode console.
enum AppLog {
    private static let lock = NSLock()
    /// The run's first lines, kept whatever follows: the glasses' first connection and their factory calibration
    /// come early, and a long run used to push them out of the report.
    private static var head = [String]()
    private static let headMax = 120
    /// The newest lines after the head.
    private static var lines = [String]()
    private static let linesMax = 400
    /// Lines between the head and the newest ones, left out of the report (the file has them all).
    private static var leftOut = 0
    private static let start = Date()

    static func line(_ s: String) {
        let stamped = String(format: "%7.2f ", Date().timeIntervalSince(start)) + s
        lock.lock()
        if head.count < headMax {
            head.append(stamped)
        } else {
            lines.append(stamped)
            if lines.count > linesMax {
                leftOut += lines.count - linesMax
                lines.removeFirst(lines.count - linesMax)
            }
        }
        if let h = file { h.write(Data((stamped + "\n").utf8)) }
        lock.unlock()
        print("PXR " + stamped)
    }

    /// Documents/pocketxr-log.txt, this run's log: CI reads it from the Simulator, and the Files app shows it.
    static let fileURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("pocketxr-log.txt")
    /// 0.2.1: the run before, kept for Send logs to Mike (a run that ended badly is the one worth sending).
    static let previousURL = fileURL.deletingLastPathComponent().appendingPathComponent("pocketxr-log-previous.txt")

    private static let file: FileHandle? = {
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) {
            try? fm.removeItem(at: previousURL)
            try? fm.moveItem(at: fileURL, to: previousURL)
        }
        fm.createFile(atPath: fileURL.path, contents: nil)
        return try? FileHandle(forWritingTo: fileURL)
    }()

    static var text: String {
        lock.lock(); defer { lock.unlock() }
        let gap: [String] = leftOut > 0 ? ["        ... \(leftOut) lines left out here (Send logs has them all) ..."] : []
        return (head + gap + lines).joined(separator: "\n")
    }
}
