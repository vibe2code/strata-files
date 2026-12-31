nonisolated extension Half {
    /// Whether an IEEE half's bits are a number rather than an infinity or a NaN: its exponent isn't all ones.
    /// `Float16` would say the same, but Intel Macs have no `Float16`.
    package static func isFinite(_ bits: UInt16) -> Bool {
        bits & 0x7C00 != 0x7C00
    }
}
