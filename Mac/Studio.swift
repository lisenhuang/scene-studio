import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import WebKit

let files = FileManager.default
let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SceneStudio")
let python = support.appendingPathComponent("venv/bin/python")
let movieExtensions = ["mov", "mp4", "m4v"]

struct JobStatus: Decodable { let stage: String; let detail: String }
struct SceneReport: Decodable {
    let aligned: Int
    let views: Int
    let splats: Int
    let totalSeconds: Double
}
func readJSON<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
}

@MainActor final class Studio: ObservableObject {
    @Published var inputs: [URL] = []
    @Published var quality = "Preview"
    @Published var busy = false
    @Published var stage = ""
    @Published var detail = ""
    @Published var failure = ""
    @Published var project: URL?
    @Published var report: SceneReport?
    @Published var visible = false
    @Published var elapsed = 0.0
    @Published var reset = 0
    private var process: Process?
    private var timer: Timer?
    private var started: Date?
    private var launched = false
    private var cancelRequested = false
    var video: Bool { inputs.count == 1 && movieExtensions.contains(inputs[0].pathExtension.lowercased()) }
    var canRun: Bool { !busy && (video || inputs.count >= 3) }
    var projectRoot: URL { support.appendingPathComponent("Projects") }

    func choose(video: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = video ? [.quickTimeMovie, .mpeg4Movie, .init(filenameExtension: "m4v")!]
            : [.jpeg, .png, .heic, .heif, .tiff, .webP]
        panel.allowsMultipleSelection = !video
        panel.prompt = video ? "Select Video" : "Select Photos"
        if panel.runModal() == .OK { inputs = panel.urls; failure = "" }
    }

    func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Open Scene Folder"
        panel.directoryURL = projectRoot
        if panel.runModal() == .OK, let url = panel.url { showProject(url) }
    }

    func showProject(_ url: URL) {
        guard let data = readJSON(SceneReport.self, url.appendingPathComponent("scene.json")),
              files.fileExists(atPath: url.appendingPathComponent("scene.ply").path) else {
            failure = "Choose a Scene Studio folder containing scene.json and scene.ply."
            return
        }
        failure = ""; project = url; report = data; stage = "Opening viewer"; visible = false
        UserDefaults.standard.set(url.path, forKey: "lastScene")
    }

    func launch() {
        guard !launched else { return }
        launched = true
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--open-project"), args.indices.contains(i + 1) {
            showProject(URL(fileURLWithPath: args[i + 1])); return
        }
        if let i = args.firstIndex(of: "--inputs") {
            inputs = args.dropFirst(i + 1).map { URL(fileURLWithPath: $0) }
            start(); return
        }
        if let path = UserDefaults.standard.string(forKey: "lastScene"),
           files.fileExists(atPath: path + "/scene.json") { showProject(URL(fileURLWithPath: path)) }
    }

    func start() {
        guard canRun else { failure = "Select at least three overlapping photos, or one video."; return }
        guard files.isExecutableFile(atPath: python.path) else {
            failure = "The local reconstruction runtime is missing. Run Scripts/setup.sh in the source folder."; return
        }
        let folder = projectRoot.appendingPathComponent(UUID().uuidString)
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let proc = Process()
            let log = folder.appendingPathComponent("job.log")
            files.createFile(atPath: log.path, contents: nil)
            let handle = try FileHandle(forWritingTo: log)
            proc.executableURL = python
            proc.arguments = ["-u", Bundle.main.url(forResource: "reconstruct", withExtension: "py")!.path,
                              "--project", folder.path, "--quality", quality, "--"] + inputs.map(\.path)
            proc.standardOutput = handle; proc.standardError = handle
            proc.terminationHandler = { [weak self] child in
                try? handle.close()
                DispatchQueue.main.async { self?.finished(child, folder) }
            }
            try proc.run()
            process = proc; busy = true; failure = ""; visible = false; report = nil; project = folder
            cancelRequested = false; started = Date(); elapsed = 0; stage = "Starting"; detail = ""
            timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.poll(folder) }
            }
        } catch { failure = error.localizedDescription }
    }

    func poll(_ folder: URL) {
        if let start = started { elapsed = Date().timeIntervalSince(start) }
        if let status = readJSON(JobStatus.self, folder.appendingPathComponent("status.json")) {
            stage = status.stage; detail = status.detail
        }
    }

    func finished(_ child: Process, _ folder: URL) {
        guard process === child else { return }
        timer?.invalidate(); timer = nil; poll(folder); busy = false; process = nil
        if cancelRequested { stage = "Cancelled"; detail = ""; started = nil; return }
        guard child.terminationReason == .exit && child.terminationStatus == 0 else {
            failure = detail.isEmpty ? "Reconstruction stopped. Open the project folder to inspect job.log." : detail
            stage = "Reconstruction stopped"; started = nil; return
        }
        showProject(folder)
    }

    func cancel() {
        guard let child = process, child.isRunning else { return }
        cancelRequested = true
        let pid = child.processIdentifier
        if getpgid(pid) == pid { kill(-pid, SIGTERM) } else { child.terminate() }
    }

    func viewerMessage(_ body: Any, folder: URL) {
        guard folder == project, let info = body as? [String: Any] else { return }
        if let error = info["error"] as? String {
            failure = "Viewer: " + error; stage = "Viewer error"; return
        }
        guard let drawn = info["drawn"] as? Int, drawn > 0 else { return }
        var telemetry = info
        if let start = started { telemetry["inputToViewSeconds"] = Date().timeIntervalSince(start) }
        if let data = try? JSONSerialization.data(withJSONObject: telemetry, options: [.prettyPrinted]) {
            try? data.write(to: folder.appendingPathComponent("last-view.json"), options: .atomic)
        }
        started = nil; stage = "Ready"; visible = true
    }
}

struct SplatView: NSViewRepresentable {
    let folder: URL
    let reset: Int
    let receive: (Any, URL) -> Void
    class Coordinator: NSObject, WKScriptMessageHandler {
        let folder: URL
        let receive: (Any, URL) -> Void
        var server: Process?
        var input: Pipe?
        var previousReset: Int
        init(_ view: SplatView) { folder = view.folder; receive = view.receive; previousReset = view.reset }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            receive(message.body, folder)
        }
        func stop() {
            try? input?.fileHandleForWriting.close()
            if server?.isRunning == true { server?.terminate() }
            input = nil; server = nil
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> WKWebView {
        let c = context.coordinator
        let config = WKWebViewConfiguration()
        config.userContentController.add(c, name: "scene")
        let web = WKWebView(frame: .zero, configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        let proc = Process(), output = Pipe(), input = Pipe()
        proc.executableURL = python
        proc.arguments = ["-u", Bundle.main.url(forResource: "serve_viewer", withExtension: "py")!.path,
                          Bundle.main.resourceURL!.appendingPathComponent("Viewer").path, folder.path]
        proc.standardOutput = output; proc.standardInput = input
        c.server = proc; c.input = input
        do {
            try proc.run()
            DispatchQueue.global().async {
                let data = output.fileHandleForReading.availableData
                let address = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                DispatchQueue.main.async {
                    guard let url = URL(string: address), url.host == "127.0.0.1" else {
                        c.receive(["error": "The local viewer did not start."], c.folder); return
                    }
                    web.load(URLRequest(url: url))
                }
            }
        } catch {
            DispatchQueue.main.async { c.receive(["error": error.localizedDescription], c.folder) }
        }
        return web
    }
    func updateNSView(_ web: WKWebView, context: Context) {
        if reset != context.coordinator.previousReset {
            context.coordinator.previousReset = reset
            web.evaluateJavaScript("window.resetView?.()")
        }
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "scene")
        view.stopLoading(); coordinator.stop()
    }
}

struct ContentView: View {
    @ObservedObject var studio: Studio
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                Label("Scene Studio", systemImage: "view.3d").font(.title2.weight(.semibold))
                VStack(alignment: .leading, spacing: 8) {
                    Text("Source").font(.headline)
                    Button { studio.choose(video: false) } label: { Label("Choose photos…", systemImage: "photo.stack").frame(maxWidth: .infinity, alignment: .leading) }
                    Button { studio.choose(video: true) } label: { Label("Choose video…", systemImage: "film").frame(maxWidth: .infinity, alignment: .leading) }
                    Text(studio.inputs.isEmpty ? "Use overlapping views of the same scene, taken from different positions." : studio.inputs.count == 1 ? studio.inputs[0].lastPathComponent : "\(studio.inputs.count) photos selected")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.disabled(studio.busy)
                VStack(alignment: .leading, spacing: 7) {
                    Text("Reconstruction").font(.headline)
                    Picker("Quality", selection: $studio.quality) {
                        Text("Preview").tag("Preview"); Text("Detailed").tag("Detailed")
                    }.pickerStyle(.segmented).labelsHidden()
                    Text(studio.quality == "Preview" ? "1,000 training steps" : "3,000 training steps").font(.caption).foregroundStyle(.secondary)
                }.disabled(studio.busy)
                Button { studio.start() } label: {
                    Label("Build 3D scene", systemImage: "cube.transparent").frame(maxWidth: .infinity)
                }.controlSize(.large).buttonStyle(.borderedProminent).disabled(!studio.canRun)
                if studio.busy {
                    ProgressView().controlSize(.small)
                    Text("\(studio.stage) · \(Int(studio.elapsed)) s").font(.callout.weight(.medium))
                    if studio.stage == "Training Gaussian splats" {
                        Text(studio.detail.components(separatedBy: ":").first ?? "").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Button("Cancel reconstruction") { studio.cancel() }
                }
                if !studio.failure.isEmpty { Text(studio.failure).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
                if let r = studio.report {
                    Divider()
                    Text("Scene details").font(.headline)
                    Text("\(r.aligned) of \(r.views) views aligned\n\(r.splats.formatted()) Gaussian splats\nBuilt in \(r.totalSeconds.formatted(.number.precision(.fractionLength(1)))) s")
                        .font(.callout.monospacedDigit()).lineSpacing(4)
                }
                Spacer()
                Button("Open saved scene…") { studio.chooseProject() }.disabled(studio.busy)
                if let folder = studio.project {
                    Button("Show project in Finder") { NSWorkspace.shared.open(folder) }
                }
            }.padding(20).frame(width: 260).frame(maxHeight: .infinity).background(.regularMaterial)
            Divider()
            VStack(spacing: 0) {
                ZStack {
                    Color(red: 0.08, green: 0.10, blue: 0.10)
                    if studio.report != nil, let folder = studio.project {
                        SplatView(folder: folder, reset: studio.reset, receive: studio.viewerMessage).id(folder)
                    } else {
                        VStack(spacing: 12) {
                            Image(systemName: studio.busy ? "cube.transparent" : "viewfinder").font(.system(size: 40, weight: .light))
                            Text(studio.busy ? studio.stage : "Scene preview").font(.title3.weight(.medium))
                        }.foregroundStyle(.white.opacity(0.68))
                    }
                }
                if studio.report != nil {
                    HStack {
                        Text("Drag to orbit · Scroll to zoom · Right-drag to pan").font(.caption)
                        Spacer()
                        Button("Reset view") { studio.reset += 1 }.disabled(!studio.visible)
                    }.padding(.horizontal, 14).padding(.vertical, 8)
                }
            }
        }.frame(minWidth: 790, minHeight: 540)
    }
}

@MainActor final class Lifecycle: NSObject, NSApplicationDelegate {
    let studio = Studio()
    var window: NSWindow?
    func applicationDidFinishLaunching(_ notification: Notification) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1140, height: 730),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Scene Studio"
        w.minSize = NSSize(width: 790, height: 560)
        w.contentView = NSHostingView(rootView: ContentView(studio: studio))
        w.center()
        w.setFrameAutosaveName("SceneStudioMain")
        window = w
        let menu = NSMenu()
        let item = NSMenuItem()
        menu.addItem(item)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Scene Studio", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = appMenu
        let editItem = NSMenuItem()
        menu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        for (title, action, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
                                      ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            editMenu.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        editItem.submenu = editMenu
        NSApp.mainMenu = menu
        w.makeKeyAndOrderFront(nil)
        studio.launch()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { studio.cancel() }
}
@main @MainActor struct SceneStudioApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = Lifecycle()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
