import Testing

/// SPEC.md §4.11 / §13.5. Keep environment flags and live timing tests serialized,
/// matching the original XCTest execution contract. Each case retains its own instance.
@Suite(.serialized)
struct GlowTopTests {}
