import SwiftUI

/// Opens a cafe's card from anywhere: the Tap tab asks for it after a successful tap, and Home pushes the cafe's
/// page (switching to the Home tab first).
@MainActor @Observable
final class CardRouter {
    /// The cafe to open; Home clears it once the page is shown.
    var request: Place?

    func open(_ place: Place) { request = place }
}
