import Foundation

extension Duration {
    /// This duration in milliseconds as a `Double`. `nonisolated` so the off-main import
    /// pipeline can time itself (the app target defaults to main-actor isolation).
    nonisolated var milliseconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) * 1_000 + Double(attoseconds) * 1e-15
    }
}
