import SwiftUI

/// SwiftUI's `@State`. From SDK 27 that name is a macro, whose plugin comes only with Xcode; the property wrapper behind it
/// still works, and through this name the Mac app builds against the newest SDK with just the Command Line Tools.
typealias ViewState = SwiftUI.State
