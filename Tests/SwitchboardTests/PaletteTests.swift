import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Switchboard

/// ⌘E (the desktop's Ctrl+E switcher) and ⌘P (its Ctrl+P project actions).
@MainActor @Suite(.serialized) struct PaletteTests {
    private func seed() -> AppStore {
        _ = NSApplication.shared
        let s = AppStore.shared
        s.projects = [Project(["id": "p1", "name": "Shop"]), Project(["id": "p2", "name": "Docs"])]
        s.inbox = []
        s.threads = [
            "c1": ChatThread(["id": "c1", "project_id": "p1", "kind": "orchestrator", "status": "idle", "created": 1]),
            "a1": ChatThread(["id": "a1", "project_id": "p1", "parent_id": "c1", "kind": "chat", "title": "Tester", "role": "tester", "status": "running", "created": 2]),
            "a2": ChatThread(["id": "a2", "project_id": "p1", "parent_id": "c1", "kind": "chat", "title": "Old", "status": "done", "created": 3]),
            "c2": ChatThread(["id": "c2", "project_id": "p2", "kind": "orchestrator", "status": "running", "created": 1]),
            "b1": ChatThread(["id": "b1", "project_id": "p2", "parent_id": "c2", "kind": "chat", "title": "Writer", "role": "docs", "status": "starting", "created": 2]),
        ]
        s.currentProjectID = "p2"
        s.openThreadID = "c2"
        return s
    }

    @Test func switcher() {
        let s = seed()
        let all = PaletteLogic.switcherRows(s, query: "").rows
        #expect(all.map(\.id) == ["c2", "b1", "c1", "a1"])                 // the open project first; done agents left out
        #expect(PaletteLogic.startIndex(all) == 1)                         // the row after the open chat
        #expect(PaletteLogic.switcherRows(s, query: "shop").rows.map(\.id) == ["c1", "a1"])   // a project's name lists it whole
        #expect(PaletteLogic.switcherRows(s, query: "TEST").rows.map(\.id) == ["a1"])         // title and role
        #expect(PaletteLogic.switcherRows(s, query: "docs").rows.map(\.id) == ["c2", "b1"])
        #expect(PaletteLogic.switcherRows(s, query: "coord").rows.map(\.id) == ["c2", "c1"])
        #expect(PaletteLogic.switcherRows(s, query: "zzz").rows.isEmpty)
    }

    @Test func actions() {
        let s = seed()
        s.chat = nil
        let none = PaletteLogic.actionRows(s, query: "").rows.map(\.id)
        #expect(none == ["tools", "project", "coordinator"])               // no chat: the project's only
        #expect(PaletteLogic.actionRows(s, query: "SETT").rows.map(\.id) == ["project"])
        // what a row does
        PaletteLogic.run("project", s)
        #expect(s.projectSettingsFor?.id == "p2")
        s.projectSettingsFor = nil
        PaletteLogic.run("tools", s)
        #expect(s.projectSettingsFor?.id == "p2" && s.projectSettingsSection == .network)
        s.projectSettingsFor = nil; s.projectSettingsSection = nil
        s.openThreadID = nil
        PaletteLogic.run("coordinator", s)
        #expect(s.openThreadID == "c2")
    }
}

/// The palette in a real window (this process's own): Esc closes it, and the keys move.
@MainActor @Suite(.serialized) struct PaletteKeyTests {
    struct Host: View {
        @Environment(AppStore.self) private var store
        var body: some View {
            @Bindable var s = store
            Color.clear.frame(width: 700, height: 500).sheet(item: $s.palette) { k in PaletteView(kind: k) }
        }
    }

    private func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    private func key(_ w: NSWindow, _ chars: String, _ code: UInt16) {
        for t in [NSEvent.EventType.keyDown, .keyUp] {
            let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                     isARepeat: false, keyCode: code)!
            w.sendEvent(e)
        }
    }

    @Test func escCloses() throws {
        _ = NSApplication.shared
        let s = AppStore.shared
        s.projects = [Project(["id": "p1", "name": "Shop"])]
        s.threads = ["c1": ChatThread(["id": "c1", "project_id": "p1", "kind": "orchestrator", "status": "idle", "created": 1])]
        s.currentProjectID = "p1"
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = NSHostingView(rootView: Host().environment(s))
        w.makeKeyAndOrderFront(nil)
        spin(0.3)
        for kind in [PaletteKind.switcher, .actions] {
            s.palette = kind
            spin(1.0)
            let sheet = try #require(w.attachedSheet, "the palette opened")
            key(sheet, "\u{1B}", 53)                 // Esc
            spin(1.0)
            #expect(s.palette == nil && w.attachedSheet == nil, "Esc closed \(kind)")
        }
        // ↓ then Return: the second row's chat opens and the palette closes
        s.projects.append(Project(["id": "p2", "name": "Docs"]))
        s.threads["c2"] = ChatThread(["id": "c2", "project_id": "p2", "kind": "orchestrator", "status": "idle", "created": 1])
        s.openThreadID = nil
        s.palette = .switcher
        spin(1.0)
        let sheet = try #require(w.attachedSheet)
        let rows = PaletteLogic.switcherRows(s, query: "").rows.map(\.id)
        key(sheet, String(UnicodeScalar(NSDownArrowFunctionKey)!), 125)
        spin(0.3)
        key(sheet, "\r", 36)
        spin(1.0)
        #expect(rows == ["c1", "c2"] && s.openThreadID == "c2" && s.palette == nil)
        w.orderOut(nil)
    }
}
