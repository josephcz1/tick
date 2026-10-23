import Carbon.HIToolbox
import Foundation
import SwiftUI
import TickCore

/// Which Tick this is: the one Joseph uses every day, or a preview built beside it for
/// trying a branch before it ships.
///
/// Everything that would let two Ticks on one Mac touch each other's data, or each
/// other's keys, comes from here: the folder the database lives in, whether sync and
/// self-update run, the Quick Capture chord and every place that chord is shown, and
/// the window title. `Scripts/make-app.sh --preview` writes the `TickFlavor` key into
/// the bundle's Info.plist; a bundle without it is the standard Tick.
enum AppFlavor: String, Sendable, CaseIterable {
    case standard
    case preview

    /// The Info.plist key `Scripts/make-app.sh --preview` sets.
    static let infoKey = "TickFlavor"

    /// The flavor `bundle` was built as.
    static func current(bundle: Bundle = .main) -> AppFlavor {
        (bundle.object(forInfoDictionaryKey: infoKey) as? String).flatMap(AppFlavor.init(rawValue:)) ?? .standard
    }

    /// The window title. The menu bar's name comes from the bundle's `CFBundleName`,
    /// which `Scripts/make-app.sh` sets to the same.
    var displayName: String {
        switch self {
        case .standard: "Tick"
        case .preview: "Tick Preview"
        }
    }

    /// The folder inside Application Support that holds the database. A preview never
    /// names the standard folder, so it can never open, or even create, the real list.
    var dataFolderName: String {
        switch self {
        case .standard: "Tick"
        case .preview: "Tick Preview"
        }
    }

    /// Only the standard Tick syncs through iCloud Drive. A preview writing to the real
    /// `Tick Sync` folder would reach the other Mac. Self-update rides on sync, so a
    /// Tick that does not sync never updates either.
    var syncs: Bool { self == .standard }

    /// The letter Quick Capture's `Control-Option` chord uses. The preview's own letter
    /// leaves `Control-Option-T` to the standard Tick when both run.
    ///
    /// T for Tick, and for task. `Control-Option-Space` was the first choice and was
    /// rejected: macOS ships it, enabled by default, as "Select next source in Input
    /// menu". Anyone with a second input source would find the chord switching keyboards
    /// instead of summoning Tick, and the system shortcut wins without
    /// `RegisterEventHotKey` reporting any error.
    var quickCaptureLetter: Character {
        switch self {
        case .standard: "t"
        case .preview: "y"
        }
    }

    /// The chord as Carbon registers it. `kVK_ANSI_*` is a physical key position, so on
    /// a non-QWERTY layout the chord is the key where QWERTY has the letter.
    var quickCaptureCombo: GlobalHotKey.Combo {
        let keyCode = switch self {
        case .standard: kVK_ANSI_T
        case .preview: kVK_ANSI_Y
        }
        return GlobalHotKey.Combo(keyCode: UInt32(keyCode), modifiers: UInt32(controlKey | optionKey))
    }

    /// The chord as the shortcut sheet draws it.
    var quickCaptureChord: KeyChord {
        .letter(quickCaptureLetter, [.control, .option])
    }

    /// The chord as the File menu shows it.
    var quickCaptureShortcut: KeyboardShortcut {
        KeyboardShortcut(KeyEquivalent(quickCaptureLetter), modifiers: [.control, .option])
    }

    /// `~/Library/Application Support`, creating nothing beneath it.
    static func applicationSupport() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }

    /// Where this flavor's database lives under `support`, creating its folder.
    func databaseURL(in support: URL) throws -> URL {
        try TaskDatabase.defaultURL(in: support, folder: dataFolderName)
    }
}
