import Combine
import Perception
import SwiftUI
import SwiptermKit

@main
enum SwiptermMain {
    static func main() {
        #if DEBUG || SIDELOAD
            HostExecution.runTerminalHelperIfNeeded()
        #endif
        #if (DEBUG || SIDELOAD) && !targetEnvironment(simulator)
            UnsandboxedPlatform.removeMemoryLimit()
            SwiptJIT.enableUnsandboxedJIT()
        #endif
        SwiptermApp.main()
    }
}

struct SwiptermApp: App {
    @State private var services = AppServices()

    var body: some Scene {
        WindowGroup {
            Group {
                #if SWIPTERM_STORE_SCREENSHOTS && targetEnvironment(simulator)
                    StoreScreenshotBatch { ContentView(services: services) }
                #else
                    ContentView(services: services)
                #endif
            }
            .environment(services.system)
            .environment(services.containers)
            .environment(services.powerUsage)
            .environment(services.settings)
            .environment(services.catalog)
            .environment(services.fonts)
            .environment(services.hostMounts)
            .environment(services.location)
            #if DEBUG || SIDELOAD
                .environment(services.jit)
            #endif
        }
    }
}

private struct ContentView: View {
    let services: AppServices

    @State private var setupDraft = SetupDraft()
    @State private var showSettings = false

    #if SWIPTERM_STORE_SCREENSHOTS && targetEnvironment(simulator)
        @Environment(\.locale) private var screenshotLocale
    #endif

    var body: some View {
        WithPerceptionTracking {
            let system = services.system
            let sessionManager = services.sessionManager!
            let containers = services.containers
            let creation = containers.creations.first
            Group {
                switch system.state {
                case .checking:
                    Color.clear
                case .setup:
                    NavigationStackCompat {
                        if let creation {
                            ProvisioningView(creation: creation)
                                .id(creation.attempt)
                        } else {
                            SetupView(draft: $setupDraft) { _ in }
                        }
                    }
                    #if SWIPTERM_STORE_SCREENSHOTS && targetEnvironment(simulator)
                    .id(screenshotLocale)
                    #endif
                case .booting, .running, .shuttingDown, .halted, .failed:
                    AbacusChatView(services: services, sessionManager: sessionManager, showSettings: $showSettings)
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView { showSettings = false }
            }
            .modifier(KeepScreenAwakeModifier(
                isRequired: system.state == .shuttingDown || containers.creations.contains { $0.state == .running } || !containers.exportProgress.isEmpty
            ))
            .modifier(OpenURLPromptModifier())
            .modifier(BootFailurePromptModifier())
            .onChangeCompat(of: system.state) { state in
                switch state {
                case .running:
                    setupDraft = SetupDraft()
                case .setup, .shuttingDown, .failed:
                    showSettings = false
                default:
                    break
                }
            }
            #if !SWIPTERM_STORE_SCREENSHOTS || !targetEnvironment(simulator)
            .task {
                system.onWillShutdown = {
                    sessionManager.closeAll()
                }
                #if DEBUG || SIDELOAD
                    services.jit.refresh()
                #endif
                await services.fonts.bootstrap()
                system.bootstrap()
            }
            #endif
            #if (DEBUG || SIDELOAD) && (!SWIPTERM_STORE_SCREENSHOTS || !targetEnvironment(simulator))
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                services.jit.refresh()
            }
            #endif
        }
    }
}

private struct KeepScreenAwakeModifier: ViewModifier {
    let isRequired: Bool

    func body(content: Content) -> some View {
        content
            .onChangeCompat(of: isRequired, initial: true) { keepsAwake in
                UIApplication.shared.isIdleTimerDisabled = keepsAwake
            }
    }
}
// MARK: - Abacus chat GUI

import Foundation

@MainActor
final class AbacusChatModel: ObservableObject {
    struct Message: Identifiable, Equatable {
        let id = UUID()
        let isUser: Bool
        var text: String
        var done = true
    }

    @Published var messages: [Message] = []
    @Published var busy = false
    @Published var activity = ""
    @Published var needsSetup = true
    @Published var cliInstalled: Bool?

    private let services: AppServices
    private var hasConversation = false

    init(services: AppServices) {
        self.services = services
    }

    var apiKey: String {
        UserDefaults.standard.string(forKey: "abacus.apiKey") ?? ""
    }

    func saveAPIKey(_ key: String) {
        UserDefaults.standard.set(key, forKey: "abacus.apiKey")
    }

    func clear() {
        messages.removeAll()
        hasConversation = false
    }

    func send(_ raw: String) {
        let prompt = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !busy else { return }
        messages.append(Message(isUser: true, text: prompt))
        run("exec abacusai \(hasConversation ? "-c -p" : "-p") \(Self.quote(prompt))", showPrompt: false)
    }

    /// Check whether the CLI is already inside the guest.
    func probeCLI() {
        Task { [weak self] in
            guard let self else { return }
            do {
                if self.services.system.state != .running {
                    try await self.services.system.waitUntilRunning()
                }
                let handle = try await self.services.system.openSession(
                    columns: 80,
                    rows: 24,
                    workingDirectory: nil,
                    command: "sh -c 'command -v abacusai >/dev/null 2>&1 && echo FOUND || echo MISSING'",
                    environment: [:]
                )
                var text = ""
                while let data = await handle.terminal.read() {
                    text += String(decoding: data, as: UTF8.self)
                }
                handle.terminal.close()
                _ = await handle.process.termination
                self.cliInstalled = text.contains("FOUND")
            } catch {
                self.cliInstalled = nil
            }
        }
    }

    /// Install Node.js and the Abacus CLI inside the Alpine container.
    func installCLI() {
        run("sudo -n sh -c 'apk update && apk add --no-cache nodejs npm && npm install -g @abacus-ai/cli' || sh -c 'apk update && apk add --no-cache nodejs npm && npm install -g @abacus-ai/cli'", showPrompt: true)
    }

    private func run(_ command: String, showPrompt: Bool) {
        guard !busy else { return }
        if showPrompt {
            messages.append(Message(isUser: true, text: "Install the Abacus CLI"))
        }
        messages.append(Message(isUser: false, text: "", done: false))
        let index = messages.count - 1
        busy = true
        activity = services.system.state == .running ? "Working..." : "Booting Linux..."

        var environment: [String: String] = [:]
        if !apiKey.isEmpty {
            environment["ABACUS_API_KEY"] = apiKey
        }
        environment["ABACUS_CLI_NO_TELEMETRY"] = "1"

        Task { [weak self] in
            guard let self else { return }
            do {
                if self.services.system.state != .running {
                    try await self.services.system.waitUntilRunning()
                }
                self.activity = "Working..."
                let handle = try await self.services.system.openSession(
                    columns: 120,
                    rows: 40,
                    workingDirectory: nil,
                    command: command,
                    environment: environment
                )
                let terminal = handle.terminal
                while let data = await terminal.read() {
                    let text = Self.plainText(String(decoding: data, as: UTF8.self))
                    if !text.isEmpty {
                        self.messages[index].text += text
                    }
                }
                terminal.close()
                _ = await handle.process.termination
                if command.contains("abacusai") {
                    self.hasConversation = true
                }
                if command.contains("apk add") {
                    self.probeCLI()
                }
                if self.messages[index].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.messages[index].text = "(no output)"
                }
            } catch {
                self.messages[index].text += "[error] \(error.localizedDescription)"
            }
            self.messages[index].done = true
            self.busy = false
            self.activity = ""
        }
    }

    nonisolated static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    nonisolated static func plainText(_ raw: String) -> String {
        var text = raw
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
        text = text.replacingOccurrences(of: "\r", with: "\n")
        if let regex = try? NSRegularExpression(pattern: "\u{001B}\\][^\u{0007}\u{001B}]*(\u{0007}|\u{001B}\\\\)") {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
        if let regex = try? NSRegularExpression(pattern: "\u{001B}\\[[0-9;?]*[ -/]*[@-~]") {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
        if let regex = try? NSRegularExpression(pattern: "\u{001B}[@-Z\\\\-_]") {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
        return text
    }
}

@MainActor
struct AbacusChatView: View {
    let services: AppServices
    let sessionManager: TerminalSessionManager
    @Binding var showSettings: Bool

    @StateObject private var model: AbacusChatModel
    @State private var input = ""
    @State private var showTerminal = false
    @State private var showCLI = false
    @State private var apiKeyDraft = ""

    init(services: AppServices, sessionManager: TerminalSessionManager, showSettings: Binding<Bool>) {
        self.services = services
        self.sessionManager = sessionManager
        _showSettings = showSettings
        _model = StateObject(wrappedValue: AbacusChatModel(services: services))
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(model.messages) { message in
                                Bubble(message: message)
                                    .id(message.id)
                            }
                        }
                        .padding(16)
                    }
                    .onChange(of: model.messages.count) { _ in
                        if let last = model.messages.last {
                            withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                }
                if model.cliInstalled == false, !model.busy {
                    HStack(spacing: 10) {
                        Text("The Abacus CLI is not installed in Alpine.")
                            .font(.footnote)
                        Spacer()
                        Button("Install") { model.installCLI() }
                            .font(.footnote.bold())
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.yellow.opacity(0.15))
                }
                if model.busy {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(model.activity).font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }
                Divider()
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("Ask Abacus to do something...", text: $input)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(send)
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
                    }
                    .disabled(model.busy || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(12)
            }
            .navigationTitle("Abacus")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Button {
                            apiKeyDraft = model.apiKey
                            showCLI = true
                        } label: {
                            Label("API key and setup", systemImage: "key")
                        }
                        Button {
                            model.installCLI()
                        } label: {
                            Label("Install CLI in Alpine", systemImage: "arrow.down.circle")
                        }
                        Button {
                            model.clear()
                        } label: {
                            Label("New chat", systemImage: "square.and.pencil")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showTerminal = true
                    } label: {
                        Image(systemName: "terminal")
                    }
                }
            }
            .sheet(isPresented: $showTerminal) {
                NavigationView {
                    TerminalContainerView(sessionManager: sessionManager, showSettings: $showSettings)
                        .toolbar {
                            ToolbarItem(placement: .navigationBarLeading) {
                                Button("Close") { showTerminal = false }
                            }
                        }
                }
                .navigationViewStyle(.stack)
            }
            .sheet(isPresented: $showCLI) {
                NavigationView {
                    Form {
                        Section {
                            SecureField("Abacus API key", text: $apiKeyDraft)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } header: {
                            Text("Sign in without /login")
                        } footer: {
                            Text("The key is stored on this iPad and passed to the CLI as ABACUS_API_KEY.")
                        }
                    }
                    .navigationTitle("Abacus setup")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            Button("Cancel") { showCLI = false }
                        }
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("Save") {
                                model.saveAPIKey(apiKeyDraft)
                                showCLI = false
                            }
                        }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .task { model.probeCLI() }
    }

    private func send() {
        let text = input
        input = ""
        model.send(text)
    }
}

private struct Bubble: View {
    let message: AbacusChatModel.Message

    var body: some View {
        HStack {
            if message.isUser { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 4) {
                Text(message.text.isEmpty && !message.done ? "..." : message.text)
                    .font(message.isUser ? .body : .system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                if !message.done {
                    ProgressView()
                }
            }
            .padding(10)
            .background(message.isUser ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            if !message.isUser { Spacer(minLength: 40) }
        }
    }
}
