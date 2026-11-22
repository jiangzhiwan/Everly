import CoreGraphics

/// Centralizes the thresholds used by the root drawer and edge-back gestures.
enum AppShellGesturePolicy {
    static let backEdgeWidth: CGFloat = 44

    /// Maps raw drag translation to drawer progress. A smooth ease curve keeps
    /// the middle of the swipe lively while softly damping the last stretch,
    /// so the drawer lands instead of hitting a hard stop. The curve is
    /// C1-continuous (no derivative kinks), which matters for slow drags: a
    /// piecewise curve makes the content visibly jump as the finger crawls
    /// across the joint.
    static func drawerProgress(
        startProgress: CGFloat,
        translation: CGFloat,
        drawerWidth: CGFloat
    ) -> CGFloat {
        let width = max(drawerWidth, 1)
        let raw = startProgress + translation / width
        return min(1, max(0, EverlyAnimationCurves.smoothstep(raw)))
    }

    static func shouldPresentDrawer(
        startProgress: CGFloat,
        predictedEndTranslation: CGFloat,
        drawerWidth: CGFloat
    ) -> Bool {
        drawerProgress(
            startProgress: startProgress,
            translation: predictedEndTranslation,
            drawerWidth: drawerWidth
        ) >= 0.5
    }

    static func isInBackGestureEdge(_ position: CGFloat) -> Bool {
        (0...backEdgeWidth).contains(position)
    }

    static func canBeginBackGesture(startX: CGFloat, translation: CGFloat) -> Bool {
        isInBackGestureEdge(startX) && translation > 0
    }

    static func shouldNavigateBack(
        translation: CGFloat,
        predictedEndTranslation: CGFloat,
        containerWidth: CGFloat
    ) -> Bool {
        guard translation > 0 else { return false }
        let requiredDistance = max(56, containerWidth * 0.2)
        return max(translation, predictedEndTranslation) >= requiredDistance
    }
}
