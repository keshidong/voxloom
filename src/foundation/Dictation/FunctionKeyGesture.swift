public struct FunctionKeyGesture: Sendable {
    public enum Action: Equatable, Sendable { case start, stop, interrupted }

    private enum Phase { case released, pressed, holding }
    private var phase = Phase.released

    public init() {}

    public var isHolding: Bool { phase == .holding }

    public mutating func press() -> Bool {
        guard phase == .released else { return false }
        phase = .pressed
        return true
    }

    public mutating func reachHoldThreshold() -> Action? {
        guard phase == .pressed else { return nil }
        phase = .holding
        return .start
    }

    public mutating func release() -> Action? {
        let wasHolding = phase == .holding
        phase = .released
        return wasHolding ? .stop : nil
    }

    public mutating func interrupt() -> Action? {
        let wasHolding = phase == .holding
        phase = .released
        return wasHolding ? .interrupted : nil
    }
}
