import SwiftUI
import UIKit

/// Build 43: whether the phone may sleep, once something that kept it awake for a while ends (Pocket mode, the
/// accelerometer check): the glasses keep it awake while they are connected (Glasses.swift), and so does Pocket mode.
@MainActor
enum KeepAwake {
    /// Pocket mode is up.
    static var pocketMode = false

    static func settle() {
        UIApplication.shared.isIdleTimerDisabled = SpaceController.shared.onGlasses || pocketMode
    }
}

/// Android's Pocket mode: a black, locked phone screen while the glasses keep running, for a phone in a pocket. The
/// phone's screen goes to its lowest brightness and takes no touches but a long hold on the lock. The app stays open
/// (iOS stops the glasses' picture when the phone locks), so the phone does not sleep while it is on.
struct PocketModeView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var brightnessBefore: CGFloat = 0.5
    @State private var holding = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 14) {
                Spacer()
                Image(systemName: holding ? "lock.open.fill" : "lock.fill")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.white.opacity(holding ? 0.6 : 0.25))
                    .frame(width: 96, height: 96)
                    .background(Circle().fill(Color.white.opacity(holding ? 0.12 : 0.05)))
                    .onLongPressGesture(minimumDuration: 1.2, pressing: { holding = $0 }) { leave() }
                    .accessibilityLabel("Hold to leave Pocket mode")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { leave() }
                Text("A black, locked phone screen. The glasses keep running. Hold the lock to leave.")
                    .multilineTextAlignment(.center)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.25))
                Spacer().frame(height: 60)
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            brightnessBefore = UIScreen.main.brightness
            UIScreen.main.brightness = 0
            KeepAwake.pocketMode = true
            KeepAwake.settle()
            AppLog.line("pocket mode: on, the phone's screen black at its lowest brightness (it was \(Int(brightnessBefore * 100)) %)")
        }
        .onDisappear {
            UIScreen.main.brightness = brightnessBefore
            KeepAwake.pocketMode = false
            KeepAwake.settle()
            AppLog.line("pocket mode: off")
        }
    }

    private func leave() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        dismiss()
    }
}
