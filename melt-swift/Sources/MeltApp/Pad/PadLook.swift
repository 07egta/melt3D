#if os(iOS)
// A rehearsal of the iPad app in a window on a Mac (Mac Catalyst): fingers go down, and pictures are taken.
// MELT_PAD_LOOK=<folder> starts it; tools/check-ipad.sh does. On an iPad there is nothing here.
import SwiftUI
import UIKit
import MeltCore

enum PadLook {
    #if targetEnvironment(macCatalyst)
    static let folder = ProcessInfo.processInfo.environment["MELT_PAD_LOOK"]
    #else
    static let folder: String? = nil
    #endif
    static func start(_ model: AppModel) {
        #if targetEnvironment(macCatalyst)
        Task { @MainActor in await Rehearsal(model).run() }
        #endif
    }
}
#endif
