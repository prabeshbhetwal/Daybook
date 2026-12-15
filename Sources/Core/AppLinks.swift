import Foundation

/// Hosted public documentation and policy links surfaced in Settings and the Help menu.
/// Kept free of direct binary download pages so both Mac App Store and Direct builds
/// can open them cleanly.
enum DaybookLinks {
    static let privacyPolicyURL = URL(string: "https://prabeshbhetwal.github.io/Daybook/privacy-policy")!
    static let supportURL = URL(string: "https://prabeshbhetwal.github.io/Daybook/support")!
}
