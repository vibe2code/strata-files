import Foundation

/// Text of the features this fork adds. It lives in a strings table of its own (`macos15/Localization`), so upstream's
/// translations, which upstream regenerates, never conflict with it.
package nonisolated func forkText(_ text: String.LocalizationValue) -> String {
    String(localized: text, table: "Fork", bundle: .main)
}
