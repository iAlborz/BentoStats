import Testing
import AppKit
import SwiftUI
@testable import AirStatKit
@testable import AirStatUI

/// A card takes two gestures: a click opens its detail, and pressing and holding starts
/// arranging the cards. They are recognised in different places, the click on the card
/// and the hold on the grid, so each has to leave the other alone.
///
/// Driven with events sent straight to a window far off any screen, so nothing moves the
/// real pointer.
@MainActor
@Suite("A click opens a card's detail, and holding it arranges the cards")
struct PanelGestureTests {

    private func spin(_ seconds: Double) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) throws {
        let event = try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        window.sendEvent(event)
    }

    @Test("a click toggles the detail and a hold does not")
    func clickAndHold() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = SettingsStore(directory: directory, saveDebounce: .milliseconds(1))
        let engine = MetricsEngine(settingsStore: store)
        let scenario = OffscreenRenderer.Scenario.nominal
        engine.loadFixture(snapshot: scenario.snapshot, history: scenario.history,
                           dayHistory: scenario.dayHistory(collectedMinutes: nil))

        let layout = PanelLayoutState()
        var opened: [PanelModule] = []
        layout.toggleDetail = { module, _ in opened.append(module) }

        let hosting = NSHostingView(rootView: PanelRootView(engine: engine, settings: store, layout: layout))
        let size = hosting.fittingSize
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        spin(0.2)

        // Well inside the first card, which the designed arrangement gives the CPU.
        let card = NSPoint(x: 80, y: size.height - 120)

        try mouse(.leftMouseDown, at: card, in: window)
        spin(0.05)
        try mouse(.leftMouseUp, at: card, in: window)
        spin(0.2)
        #expect(opened == [.cpu])
        #expect(!layout.isEditing)

        opened = []
        try mouse(.leftMouseDown, at: card, in: window)
        spin(0.8)
        try mouse(.leftMouseUp, at: card, in: window)
        spin(0.2)
        #expect(opened.isEmpty)
        #expect(layout.isEditing)
    }
}
