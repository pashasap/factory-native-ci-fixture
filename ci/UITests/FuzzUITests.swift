import CryptoKit
import Foundation
import UIKit
import XCTest

/// The fuzz (D-20261126-p-66, issue #90). `run_fuzz.sh` runs `test_fuzz` once per pass in its own job.
///
/// The app starts the way a user starts it: `app.launch()` with nothing added, or, when the factory names an approved
/// journey as the preamble, by the journey player playing that journey's steps (for example to get past a sign-in).
/// Then the fuzz taps, swipes and goes back for a fixed time (`FUZZ_SECONDS`) or a fixed number of actions
/// (`FUZZ_MAX_ACTIONS`), whichever comes first. Every choice comes from a generator seeded with `FUZZ_SEED`, and the
/// choice depends only on the seed and on the screens seen, so the same seed takes the same path on the same app.
///
/// A screen is known by its signature: the sha256 of the sorted type, identifier and label of its texts and controls.
/// The system keyboard and its suggestion bar are left out, and the fuzz never taps a text field: the suggestions
/// the keyboard offers differ from run to run, so a walk that typed through them could not be replayed. On each screen the fuzz prefers an action it has not yet tried in the current stay on
/// that screen, then one it never tried there. When `FUZZ_BOUND` actions in a row left the screen unchanged and
/// together tried every action the screen offers, the fuzz closes the app and opens it again and goes on.
///
/// After every action it writes the whole trace to `/tmp/fuzz/fuzz-<pass>.json`: the action, the screen signature
/// before and after, whether the app was still in the foreground and still answered, and the timing. The record of
/// an action is written once before the action (with no `after`) and again after it, so a test that XCTest ends in
/// the middle of an action leaves that action open. A screenshot is kept for every new screen and for every action
/// after which the app was gone or did not answer. The fuzz does not judge: the factory does, on the server.
final class FuzzUITests: XCTestCase {
    private struct Action {
        let key: String
        let kind: String
        let words: String
        let point: CGPoint?
    }

    private struct Screen {
        let signature: String
        let name: String
        let actions: [Action]
    }

    private static let signed: Set<XCUIElement.ElementType> = [
        .button, .staticText, .textField, .secureTextField, .switch, .toggle, .slider, .link, .tab, .cell,
        .segmentedControl, .stepper, .searchField, .navigationBar, .alert,
    ]
    private static let tappable: Set<XCUIElement.ElementType> = [
        .button, .switch, .toggle, .link, .tab, .cell,
    ]
    private static let systemInput = "SystemInputAssistantView"

    private var pass = "pass-1"
    private var header: [String: Any] = [:]
    private var steps: [[String: Any]] = []
    private var screens: [String: Any] = [:]
    private let out = URL(fileURLWithPath: "/tmp/fuzz")

    override func setUpWithError() throws { continueAfterFailure = true }

    @MainActor
    func test_fuzz() {
        let env = ProcessInfo.processInfo.environment
        pass = env["FUZZ_PASS"] ?? "pass-1"
        let seed = UInt64(env["FUZZ_SEED"] ?? "") ?? 1
        let seconds = Double(env["FUZZ_SECONDS"] ?? "") ?? 300
        let maxActions = Int(env["FUZZ_MAX_ACTIONS"] ?? "") ?? 400
        let bound = Int(env["FUZZ_BOUND"] ?? "") ?? 6
        let preamble = env["FUZZ_PREAMBLE_ID"] ?? ""
        try? FileManager.default.createDirectory(at: out.appendingPathComponent(pass), withIntermediateDirectories: true)
        header = ["stop_id": pass, "pass": pass, "seed": NSNumber(value: seed), "seconds": seconds,
                  "max_actions": maxActions, "bound": bound, "preamble": preamble.isEmpty ? NSNull() : preamble]
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        let began = Date()
        let opening = preamble.isEmpty ? "open the app" : "open the app and play journey \(preamble)"
        let first = act(kind: "launch", key: "launch", words: opening, before: nil, available: [], began: began, app: app) {
            if preamble.isEmpty {
                app.launch()
            } else {
                JourneyPlayerUITests().play(preamble, list: env["FUZZ_PREAMBLE"] ?? "")
            }
            _ = app.wait(for: .runningForeground, timeout: 15)
        }
        guard var current = first else { return }
        var stay: [String] = []
        var tried: [String: Set<String>] = [:]
        var state = seed ^ 0x9E37_79B9_7F4A_7C15
        var actions = 0
        while actions < maxActions && Date().timeIntervalSince(began) < seconds {
            actions += 1
            let here = current.actions.filter { !stay.contains($0.key) }
            let fresh = here.filter { !(tried[current.signature]?.contains($0.key) ?? false) }
            let pool = !fresh.isEmpty ? fresh : (!here.isEmpty ? here : current.actions)
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let action = pool[Int((state >> 33) % UInt64(pool.count))]
            tried[current.signature, default: []].insert(action.key)
            guard let next = act(kind: action.kind, key: action.key, words: action.words, before: current,
                                 available: current.actions.map { $0.key }, began: began, app: app,
                                 perform: { self.perform(action, app: app) }) else { return }
            stay = next.signature == current.signature ? stay + [action.key] : []
            let offered = Set(current.actions.map { $0.key })
            if stay.count >= bound && offered.isSubset(of: Set(stay)) {
                guard let reopened = act(kind: "relaunch", key: "relaunch", words: "close the app and open it again",
                                         before: next, available: [], began: began, app: app, perform: {
                                             app.terminate()
                                             _ = app.wait(for: .notRunning, timeout: 15)
                                             app.launch()
                                             _ = app.wait(for: .runningForeground, timeout: 15)
                                         }) else { return }
                stay = []
                current = reopened
            } else {
                current = next
            }
        }
        write(end: actions >= maxActions ? "actions" : "time")
    }

    /// Records one action before and after it; returns the screen after it, or nil when the app was gone or did not
    /// answer (the walk then ends).
    @MainActor
    private func act(kind: String, key: String, words: String, before: Screen?, available: [String], began: Date,
                     app: XCUIApplication, perform: () -> Void) -> Screen? {
        let index = steps.count + 1
        var record: [String: Any] = [
            "index": index, "kind": kind, "key": key, "action": words, "available": available,
            "before": before?.signature ?? NSNull(), "after": NSNull(), "started_s": Date().timeIntervalSince(began),
        ]
        steps.append(record)
        write(end: nil)
        let start = Date()
        perform()
        usleep(500_000)
        let running = app.state == .runningForeground
        let next = running ? look(app) : nil
        record["seconds"] = Date().timeIntervalSince(start)
        record["app_running"] = running
        record["answered"] = next != nil
        if let next {
            record["after"] = next.signature
            keep(next)
        } else {
            record["screenshot"] = shot(name: "step-\(index)")
        }
        steps[steps.count - 1] = record
        if !running {
            write(end: "the app left the foreground")
        } else if next == nil {
            write(end: "the app did not answer")
        } else {
            write(end: nil)
        }
        return next
    }

    @MainActor
    private func perform(_ action: Action, app: XCUIApplication) {
        switch action.kind {
        case "tap":
            if let p = action.point {
                app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y)).tap()
            }
        case "swipe":
            switch action.key {
            case "swipe up": app.swipeUp()
            case "swipe down": app.swipeDown()
            case "swipe left": app.swipeLeft()
            default: app.swipeRight()
            }
        default:
            if let p = action.point {
                app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y)).tap()
            } else {
                let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
                edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)))
            }
        }
    }

    /// The screen now shown: its signature, a name for people (its first text) and the actions it offers.
    @MainActor
    private func look(_ app: XCUIApplication) -> Screen? {
        guard let snap = try? app.snapshot() else { return nil }
        let window = snap.frame
        var keyboards: [CGRect] = []
        findKeyboards(snap, into: &keyboards)
        var parts: [String] = []
        var texts: [String] = []
        var taps: [Action] = []
        var back: CGPoint?
        var seen: [String: Int] = [:]
        func visit(_ s: XCUIElementSnapshot, inBar: Bool) {
            if s.elementType == .keyboard || s.identifier == FuzzUITests.systemInput { return }
            if s.elementType == .window && holdsSystemInput(s) { return }
            if FuzzUITests.signed.contains(s.elementType) {
                parts.append("\(s.elementType.rawValue)|\(s.identifier)|\(s.label)")
            }
            if s.elementType == .staticText && !s.label.isEmpty { texts.append(s.label) }
            let f = s.frame
            let mid = CGPoint(x: f.midX, y: f.midY)
            let inside = mid.x > window.minX + 2 && mid.x < window.maxX - 2 && mid.y > window.minY + 2
                && mid.y < window.maxY - 2 && f.width >= 4 && f.height >= 4
            let covered = keyboards.contains { $0.contains(mid) }
            if FuzzUITests.tappable.contains(s.elementType) && s.isEnabled && inside && !covered {
                if inBar && s.elementType == .button && back == nil {
                    back = mid
                } else {
                    let base = "tap|\(s.elementType.rawValue)|\(s.identifier)|\(s.label)"
                    let n = (seen[base] ?? 0) + 1
                    seen[base] = n
                    let said = !s.label.isEmpty ? "tap '\(s.label)'"
                        : !s.identifier.isEmpty ? "tap the element '\(s.identifier)'"
                        : "tap the control at \(Int(mid.x)),\(Int(mid.y))"
                    taps.append(Action(key: n == 1 ? base : "\(base)#\(n)", kind: "tap", words: said, point: mid))
                }
            }
            for child in s.children { visit(child, inBar: inBar || s.elementType == .navigationBar) }
        }
        visit(snap, inBar: false)
        let digest = SHA256.hash(data: Data(parts.sorted().joined(separator: "\n").utf8))
        let signature = String(digest.map { String(format: "%02x", $0) }.joined().prefix(12))
        let moves = [
            Action(key: "swipe up", kind: "swipe", words: "swipe up", point: nil),
            Action(key: "swipe down", kind: "swipe", words: "swipe down", point: nil),
            Action(key: "swipe left", kind: "swipe", words: "swipe left", point: nil),
            Action(key: "swipe right", kind: "swipe", words: "swipe right", point: nil),
            Action(key: "back", kind: "back", words: "go back", point: back),
        ]
        return Screen(signature: signature, name: texts.first ?? (taps.first?.words ?? "a screen with no text"),
                      actions: taps + moves)
    }

    /// True when this part of the tree holds the system keyboard or its suggestion bar (a window of its own).
    private func holdsSystemInput(_ s: XCUIElementSnapshot) -> Bool {
        if s.elementType == .keyboard || s.identifier == FuzzUITests.systemInput { return true }
        return s.children.contains { holdsSystemInput($0) }
    }

    private func findKeyboards(_ s: XCUIElementSnapshot, into out: inout [CGRect]) {
        if s.elementType == .keyboard || s.identifier == FuzzUITests.systemInput {
            out.append(s.frame)
            return
        }
        for child in s.children { findKeyboards(child, into: &out) }
    }

    @MainActor
    private func keep(_ screen: Screen) {
        if screens[screen.signature] != nil { return }
        var entry: [String: Any] = ["name": screen.name, "actions": screen.actions.map { $0.key }]
        entry["screenshot"] = shot(name: "screen-\(screen.signature)")
        screens[screen.signature] = entry
    }

    @MainActor
    private func shot(name: String) -> Any {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let file = "\(pass)/\(name).png"
        guard (try? png.write(to: out.appendingPathComponent(file))) != nil else { return NSNull() }
        let hex = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        return ["file": file, "sha256": hex]
    }

    private func write(end: String?) {
        var doc = header
        doc["steps"] = steps
        doc["screens"] = screens
        doc["end"] = end ?? NSNull()
        if let data = try? JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys]) {
            try? data.write(to: out.appendingPathComponent("fuzz-\(pass).json"), options: .atomic)
        }
    }
}
