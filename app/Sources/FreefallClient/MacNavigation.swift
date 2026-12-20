import AppKit
import ApplicationServices
import FreefallCore

/// One verified Drive destination. Run off the main thread. Never type into
/// whichever app happens to have focus, or repeat an unverified launch.
enum MacNavigation {
    struct Result {
        let outcome: ExecOutcome
        var mark: AXNode?
    }

    static func failure(_ message: String) -> Result {
        Result(outcome: ExecOutcome(ok: false, error: message, via: "workspace"))
    }

    static func searchQuery(_ url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host == "www.google.com", parts.path == "/search",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let encoded = parts.percentEncodedQuery else { return nil }
        var query = URLComponents()
        query.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%20")
        let items = query.queryItems?.filter { $0.name == "q" } ?? []
        guard items.count == 1, let text = items.first?.value, !text.isEmpty else { return nil }
        return text
    }

    static func find(_ root: AXNode, until end: TimeInterval, matching match: (AXNode) -> Bool) -> AXNode? {
        var todo = [root]
        for _ in 0..<360 {
            guard ProcessInfo.processInfo.systemUptime < end, let node = todo.popLast() else { break }
            if match(node) { return node }
            // Only browser chrome is authoritative. A page can label its own controls.
            if node.role != "AXWebArea" { todo.append(contentsOf: node.children.reversed()) }
        }
        return nil
    }

    static func tabs(_ window: AXNode, until end: TimeInterval) -> Int? {
        guard let group = find(window, until: end, matching: { $0.role == "AXTabGroup" }) else { return nil }
        let count = group.children.filter { $0.role == "AXRadioButton" || $0.subrole == "AXTabButton" }.count
        return count > 0 ? count : nil
    }

    static func window(_ app: NSRunningApplication) -> AXNode? {
        let node = AXNode.application(pid: app.processIdentifier)
        AXUIElementSetMessagingTimeout(node.element, 0.25)
        return node.node(kAXFocusedWindowAttribute) ?? node.node(kAXMainWindowAttribute)
    }

    // NSWorkspace's cached frontmostApplication can lag a Space/app switch
    // on a worker queue. Ask Accessibility which process has focus now.
    static func focusedApp() -> NSRunningApplication? {
        guard let id = AXNode.systemWide.node(kAXFocusedApplicationAttribute)?.pid else { return nil }
        return NSRunningApplication(processIdentifier: id)
    }

    static func open(_ name: String, backend: Executor, active: () -> Bool) -> Result {
        guard backend.mode == .drive, backend.targetApp == nil, active() else { return failure("mode_unavailable") }
        guard AXPermission.trusted else { return failure("Enable Accessibility to verify the destination.") }
        let workspace = NSWorkspace.shared
        let settings = "com.apple.systempreferences"
        let blank = name == "New Browser Tab"
        let pane = ["Wi-Fi Settings", "Wi-Fi Settings (circle)", "Wi-Fi Network (circle)", "Wi-Fi Address (circle)"].contains(name)
        let url = URL(string: name)
        let query = url.flatMap(searchQuery)
        let target: OpenTarget
        let id: String
        var before: Int?
        var previous: AXNode?
        let start = ProcessInfo.processInfo.systemUptime
        if pane || name == "System Settings" {
            guard let path = workspace.urlForApplication(withBundleIdentifier: settings) else { return failure("open_not_found") }
            id = settings
            // This fixed URL is local. The general open command still rejects arbitrary schemes.
            target = pane ? .link(url: URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension")!, browser: path)
                          : .app(path: path.path)
        } else if blank || query != nil {
            guard let browser = backend.defaultHandler(URL(string: "https://www.google.com/")!),
                  let bundle = Bundle(url: browser)?.bundleIdentifier else { return failure("No default browser found.") }
            id = bundle
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first,
               let window = window(app) {
                previous = window
                before = tabs(window, until: start + 0.8)
            }
            if blank { target = .app(path: browser.path) }
            else {
                guard let url, (try? OpenTarget.linkURL(name)) == url,
                      URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.count == 1 else {
                    return failure("open_invalid_url")
                }
                target = .link(url: url, browser: browser)
            }
        } else { return failure("open_not_found") }

        guard active() else { return failure("stopped") }
        let posted = backend.clock.now()
        if let error = backend.performOpen(target, true) { return failure(error) }
        if active(), focusedApp()?.bundleIdentifier != id,
           let requested = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            // Some browser handlers open the requested URL behind Settings.
            _ = requested.activate(options: [])
            window(requested)?.perform(kAXRaiseAction)
        }
        let end = ProcessInfo.processInfo.systemUptime + 4
        var pressed = false
        func success(_ mark: AXNode? = nil) -> Result {
            Result(outcome: ExecOutcome(ok: true, via: "workspace", postedAt: posted,
                                        observed: ["open": query == nil ? "app" : "url"]), mark: mark)
        }
        while active() && ProcessInfo.processInfo.systemUptime < end {
            defer { Thread.sleep(forTimeInterval: 0.075) }
            guard let app = focusedApp(), app.bundleIdentifier == id,
                  let window = window(app), window.frame != nil else { continue }
            if id == settings {
                if !pane && window.role == "AXWindow" { return success() }
                if window.role == "AXSheet" {
                    guard pressed else { return failure("Close the open Settings dialog and try again.") }
                    if let mac = address(in: window, until: end) { return success(mac) }
                    continue
                }
                guard window.role == "AXWindow", let power = find(window, until: end, matching: {
                    $0.identifier == "wifi-power" && $0.role == "AXCheckBox"
                }) else { continue }
                if name == "Wi-Fi Settings" { return success() }
                if name == "Wi-Fi Settings (circle)" { return success(power) }
                if name == "Wi-Fi Network (circle)" {
                    if let label = find(window, until: end, matching: { $0.identifier == "wifi-current-network-name" }) {
                        return success(label)
                    }
                } else if !pressed, let details = find(window, until: end, matching: {
                    $0.identifier == "wifi-current-network-details" && $0.role == "AXButton"
                }) {
                    guard active(), focusedApp()?.processIdentifier == app.processIdentifier, details.perform(kAXPressAction) else { return failure("Cannot show Wi-Fi details.") }
                    pressed = true
                }
                continue
            }

            if blank && !pressed {
                let ax = AXNode.application(pid: app.processIdentifier)
                guard let menu = ax.node(kAXMenuBarAttribute),
                      let item = find(menu, until: end, matching: {
                          $0.role == "AXMenuItem" && $0.title == "New Tab" && $0.enabled
                      }), active(), focusedApp()?.processIdentifier == app.processIdentifier, item.perform(kAXPressAction) else {
                    return failure("Cannot use the browser’s New Tab menu.")
                }
                pressed = true
                continue
            }
            if let query {
                guard let document = window.string(kAXDocumentAttribute), let actual = URL(string: document),
                      searchQuery(actual) == query, window.title.localizedCaseInsensitiveContains(query) else { continue }
            }
            let newWindow = previous.map { !CFEqual($0.element, window.element) } ?? true
            if let after = tabs(window, until: end), (newWindow || before.map({ after > $0 }) == true) {
                return success()
            }
        }
        return failure(id == settings ? "Could not verify the requested Settings pane or control."
                                      : "Could not verify a new browser tab. Check the browser before trying again.")
    }

    /// Match the Wi-Fi address beside its label. Neither the address nor
    /// any network name is returned to the brain or persisted in history.
    static func address(in sheet: AXNode, until end: TimeInterval) -> AXNode? {
        guard let label = find(sheet, until: end, matching: {
            $0.role == "AXStaticText" && ["Wi-Fi address", "Wi‑Fi address"].contains($0.value ?? "")
        }) else { return nil }
        return label.parent?.children.first {
            $0.role == "AXStaticText" &&
            $0.value?.range(of: #"(?i)^(?:[a-f0-9]{2}:){5}[a-f0-9]{2}$"#, options: .regularExpression) != nil
        }
    }
}
