import SwiftUI
import UIKit

extension View {
    func cornerRadius(_ radius: CGFloat, corners: UIRectCorner) -> some View { clipShape(RoundedCorner(radius: radius, corners: corners)) }

    /// Dismisses the active software keyboard whenever the user taps anywhere outside a text input.
    func dismissKeyboardOnOutsideTap() -> some View {
        background(
            KeyboardDismissOnOutsideTap()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        )
    }
}

private struct KeyboardDismissOnOutsideTap: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WindowInstallerView {
        let view = WindowInstallerView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onWindowChange = { [weak coordinator = context.coordinator] window in
            coordinator?.install(on: window)
        }
        return view
    }

    func updateUIView(_ uiView: WindowInstallerView, context: Context) {
        uiView.onWindowChange = { [weak coordinator = context.coordinator] window in
            coordinator?.install(on: window)
        }
        if uiView.window != nil {
            context.coordinator.install(on: uiView.window)
        }
    }

    static func dismantleUIView(_ uiView: WindowInstallerView, coordinator: Coordinator) {
        coordinator.remove()
    }

    final class WindowInstallerView: UIView {
        var onWindowChange: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?(window)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private weak var installedWindow: UIWindow?
        private var tapRecognizer: UITapGestureRecognizer?

        func install(on window: UIWindow?) {
            guard let window else {
                remove()
                return
            }
            guard installedWindow !== window else { return }
            remove()

            let tap = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            window.addGestureRecognizer(tap)
            installedWindow = window
            tapRecognizer = tap
        }

        func remove() {
            if let tapRecognizer {
                installedWindow?.removeGestureRecognizer(tapRecognizer)
            }
            installedWindow = nil
            tapRecognizer = nil
        }

        @objc func dismissKeyboard() {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is UITextField || current is UITextView { return false }
                view = current.superview
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

struct RoundedCorner: Shape {
    var radius: CGFloat = .infinity; var corners: UIRectCorner = .allCorners
    func path(in rect: CGRect) -> Path { Path(UIBezierPath(roundedRect: rect, byRoundingCorners: corners, cornerRadii: CGSize(width: radius, height: radius)).cgPath) }
}

extension LinearGradient {
    init(symbols: [Color]) {
        self.init(gradient: Gradient(colors: symbols), startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
