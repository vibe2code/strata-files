// Prints, of the names given on standard input (one per line), those that are SF Symbols on this Mac.
// A symbol that exists on macOS 26 and not on macOS 15 draws nothing there.
//
//   python3 macos15/symbol-candidates.py | swift macos15/symbols.swift > symbols.txt
import AppKit

while let name = readLine() {
    if !name.isEmpty, NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil { print(name) }
}
