import AVFoundation
import Core
import Foundation
import SwiftUI

@main
struct FixtureApp: App {
    private let stop = UserDefaults.standard.string(forKey: "auditStop") ?? ""

    var body: some Scene {
        WindowGroup {
            StopView(stop: stop)
        }
    }
}

/// The screen a locked level falls back to when saved progress is ignored.
struct TrailView: View {
    var body: some View {
        VStack(spacing: 24) {
            Button("Level one") {}
            Button("Level two") {}
            Button("Settings") {}
        }
    }
}

/// A screen whose `root` identifier sits on the view that renders it (on its title), as the conventions ask.
struct HomeView: View {
    var body: some View {
        VStack(spacing: 24) {
            Text("Home").accessibilityIdentifier("fixture.home")
            Button("Home level one") {}
            Button("Home level two") {}
            Button("Home settings") {}
        }
    }
}

struct SheetView: View {
    var body: some View {
        VStack(spacing: 24) {
            Text("A sheet").accessibilityIdentifier("fixture.sheet")
            Button("Close sheet") {}
        }
        .padding()
    }
}

/// What a normal launch shows (no `-auditStop`): a small flow for the journey player (issue #86). Journey J-01 goes
/// Welcome > name > greeting > All done and can be finished; J-02 goes to Settings, whose Save button does nothing.
/// Issue #88: "Say hello" speaks and logs a `spoke` event (J-03 passes); "Stay quiet" does neither (J-04 fails).
/// Issue #89: on "Profile", "Keep" saves the nickname to a file, so it survives a relaunch (J-05 passes), and keeps the
/// motto in memory only, so a relaunch loses it (J-06 fails at its last step).
/// Issue #90: "Help" opens a screen with no way out: no control, and no swipe or back gesture leaves it, so the fuzz
/// must report it as a dead end. Every other screen has a way back, so it is the only dead end of the fixture.
struct FlowView: View {
    @State private var screen = "welcome"
    @State private var name = ""
    @State private var voice = AVSpeechSynthesizer()
    @State private var nickname = KeptNickname.load()
    @State private var motto = ""
    @State private var draftNickname = ""
    @State private var draftMotto = ""

    var body: some View {
        switch screen {
        case "name":
            VStack(spacing: 24) {
                Text("What is your name?")
                TextField("Your name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("name.field")
                    .padding(.horizontal, 32)
                Button("Continue") { screen = "hello" }
            }
        case "hello":
            VStack(spacing: 24) {
                Text("Hello, \(name)")
                Button("Finish") { screen = "done" }
            }
        case "done":
            VStack(spacing: 24) {
                Text("All done")
                Button("Start again") { screen = "welcome" }
            }
        case "settings":
            VStack(spacing: 24) {
                Text("Settings")
                Button("Save") {}
                Button("Back") { screen = "welcome" }
            }
        case "lost":
            Text("There is no way out of here")
        case "profile":
            VStack(spacing: 24) {
                TextField("Nickname", text: $draftNickname)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("nickname.field")
                    .padding(.horizontal, 32)
                TextField("Motto", text: $draftMotto)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("motto.field")
                    .padding(.horizontal, 32)
                Button("Keep") { keep() }
            }
        default:
            VStack(spacing: 24) {
                Text("Welcome")
                Button("Start") { screen = "name" }
                Button("Settings") { screen = "settings" }
                Button("Say hello") {
                    FactoryEvents.log("spoke", "hello")
                    voice.speak(AVSpeechUtterance(string: "hello"))
                }
                Button("Stay quiet") {}
                Button("Profile") { screen = "profile" }
                Button("Help") { screen = "lost" }
                if !nickname.isEmpty { Text("Kept nickname: \(nickname)") }
                if !motto.isEmpty { Text("Kept motto: \(motto)") }
            }
        }
    }

    private func keep() {
        if !draftNickname.isEmpty {
            nickname = draftNickname
            KeptNickname.save(draftNickname)
            FactoryEvents.log("saved", "nickname")
        }
        if !draftMotto.isEmpty { motto = draftMotto }
        screen = "welcome"
    }
}

/// The one value the fixture saves (issue #89): an atomically written file in Application Support.
enum KeptNickname {
    private static var file: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("kept-nickname.txt")
    }

    static func load() -> String {
        guard let file, let data = try? Data(contentsOf: file) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func save(_ value: String) {
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(value.utf8).write(to: file, options: .atomic)
    }
}

struct StopView: View {
    let stop: String

    var body: some View {
        switch stop {
        case "":
            FlowView()
        case "good":
            Button("Play") {}
                .accessibilityIdentifier("fixture.good")
        case "silent":
            Button {} label: { Image(systemName: "star.fill") }
                .accessibilityLabel(Text(""))
                .accessibilityIdentifier("fixture.silent")
        case "offscreen":
            Button("Far away") {}
                .accessibilityIdentifier("fixture.offscreen")
                .offset(x: 320)
        case "scrolled":
            ScrollView {
                VStack(spacing: 24) {
                    ForEach(0..<20, id: \.self) { index in
                        Button("Row \(index)") {}
                            .frame(height: 80)
                    }
                }
            }
            .accessibilityIdentifier("fixture.scrolled")
        case "frozen":
            Text("Frozen")
                .accessibilityIdentifier("fixture.frozen")
                .onAppear { Thread.sleep(forTimeInterval: 900) }
        case "sheet":
            Text("Behind the sheet")
                .sheet(isPresented: .constant(true)) { SheetView() }
        case "locked":
            // the stop tries to open a locked level, the audit launch does not unlock it, and the app shows the trail:
            // the root identifier sits on the outer wrapper, so the root check passes on the wrong screen
            TrailView()
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("fixture.locked")
        case "trail":
            TrailView()
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("fixture.trail")
        case "home":
            HomeView()
        case "home-locked":
            // tries to open a locked level and falls back to the home screen: the fallback carries the home screen's
            // own root, so the home stop is right and this one is the wrong one
            HomeView()
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("fixture.home-locked")
        default:
            Text("No stop \(AuditStops.all.count)")
                .accessibilityIdentifier("fixture.none")
        }
    }
}
