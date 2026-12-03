import AppKit
import Foundation
import PipCore
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, WebSocketServerDelegate, PipControllerDelegate {
    private let tokenStore = TokenStore()
    private lazy var wsServer = WebSocketServer(port: 47800, tokenStore: tokenStore)
    private let pipController = PipController()
    private let hotkeyManager = HotkeyManager()

    private var statusItem: NSStatusItem?
    private var statusMenuItem: NSMenuItem?
    private var launchAtLoginItem: NSMenuItem?
    private var hotkeySubmenuItems: [ToggleHotkeyPreset: NSMenuItem] = [:]
    private var skipSubmenuItems: [Int: NSMenuItem] = [:]

    private var skipSeconds: Int = UserDefaults.standard.integer(forKey: "skipSeconds") == 0
        ? 10
        : UserDefaults.standard.integer(forKey: "skipSeconds")
    private var selectedPreset: ToggleHotkeyPreset = {
        if let raw = UserDefaults.standard.string(forKey: "toggleHotkey"),
           let preset = ToggleHotkeyPreset(rawValue: raw) {
            return preset
        }
        return .optionX
    }()

    private var hasControl = false
    private var hasFrames = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMenuBar()

        pipController.delegate = self
        wsServer.delegate = self
        do {
            try wsServer.start()
        } catch {
            NSLog("[pip Helper] Failed to start WebSocket server: %@", String(describing: error))
        }

        hotkeyManager.onAction = { [weak self] action in
            self?.handleHotkeyAction(action)
        }
        hotkeyManager.registerToggleHotkey(selectedPreset)

        updateStatusMenu()
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkeyManager.setPiPActiveHotkeysEnabled(false)
        pipController.stop()
        wsServer.stop()
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            if let img = NSImage(systemSymbolName: "pip", accessibilityDescription: "pip") {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "pip"
            }
        }
        statusItem = item

        let menu = NSMenu()

        let status = NSMenuItem(title: "Status: Waiting for extension", action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        statusMenuItem = status

        menu.addItem(.separator())

        let tokenPreview = maskedToken(tokenStore.token)
        let copyToken = NSMenuItem(title: "Copy Pairing Token (\(tokenPreview))", action: #selector(copyPairingToken), keyEquivalent: "")
        copyToken.target = self
        menu.addItem(copyToken)

        let hotkeyRoot = NSMenuItem(title: "Toggle Hotkey", action: nil, keyEquivalent: "")
        let hotkeyMenu = NSMenu()
        for preset in ToggleHotkeyPreset.allCases {
            let sub = NSMenuItem(title: preset.rawValue, action: #selector(selectHotkey(_:)), keyEquivalent: "")
            sub.target = self
            sub.representedObject = preset.rawValue
            sub.state = (preset == selectedPreset) ? .on : .off
            hotkeyMenu.addItem(sub)
            hotkeySubmenuItems[preset] = sub
        }
        hotkeyRoot.submenu = hotkeyMenu
        menu.addItem(hotkeyRoot)

        let skipRoot = NSMenuItem(title: "Skip Interval", action: nil, keyEquivalent: "")
        let skipMenu = NSMenu()
        for sec in [5, 10, 15, 30] {
            let sub = NSMenuItem(title: "\(sec) seconds", action: #selector(selectSkipSeconds(_:)), keyEquivalent: "")
            sub.target = self
            sub.tag = sec
            sub.state = (sec == skipSeconds) ? .on : .off
            skipMenu.addItem(sub)
            skipSubmenuItems[sec] = sub
        }
        skipRoot.submenu = skipMenu
        menu.addItem(skipRoot)

        let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(loginItem)
        launchAtLoginItem = loginItem

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit pip Helper", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
    }

    private func maskedToken(_ token: String) -> String {
        guard token.count >= 8 else { return "••••" }
        return "\(token.prefix(4))••••\(token.suffix(4))"
    }

    private func updateStatusMenu() {
        let text: String
        if pipController.isActive {
            text = "Status: PiP Active"
        } else if hasControl {
            text = "Status: Connected to extension"
        } else {
            text = "Status: Waiting for extension"
        }
        statusMenuItem?.title = text
    }

    @objc private func copyPairingToken() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(tokenStore.token, forType: .string)
    }

    @objc private func selectHotkey(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let preset = ToggleHotkeyPreset(rawValue: raw) else { return }
        selectedPreset = preset
        UserDefaults.standard.set(preset.rawValue, forKey: "toggleHotkey")
        hotkeyManager.registerToggleHotkey(preset)
        for (p, item) in hotkeySubmenuItems {
            item.state = (p == preset) ? .on : .off
        }
    }

    @objc private func selectSkipSeconds(_ sender: NSMenuItem) {
        let sec = sender.tag
        guard sec > 0 else { return }
        skipSeconds = sec
        UserDefaults.standard.set(sec, forKey: "skipSeconds")
        for (s, item) in skipSubmenuItems {
            item.state = (s == sec) ? .on : .off
        }
        wsServer.sendToControl(WireMessage(type: .state, skipSeconds: sec))
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("[pip Helper] SMAppService toggle failed: %@", String(describing: error))
        }
        launchAtLoginItem?.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    private func handleHotkeyAction(_ action: HotkeyAction) {
        switch action {
        case .toggle:
            if pipController.isActive {
                pipController.stop()
                wsServer.closeFramesSession(reason: "hotkey_toggle")
                wsServer.sendToControl(WireMessage(type: .hotkey, action: .toggle))
            } else {
                wsServer.sendToControl(WireMessage(type: .hotkey, action: .toggle))
            }
        case .seekBack:
            let delta = -Double(skipSeconds)
            wsServer.broadcastControlAndFrames(WireMessage(type: .seek, delta: delta))
        case .seekForward:
            let delta = Double(skipSeconds)
            wsServer.broadcastControlAndFrames(WireMessage(type: .seek, delta: delta))
        case .playPause:
            wsServer.sendToControl(WireMessage(type: .hotkey, action: .playPause))
            wsServer.sendToFrames(WireMessage(type: .hotkey, action: .playPause))
        }
    }

    // MARK: - WebSocketServerDelegate

    nonisolated func serverDidUpdateClientCount(_ count: Int, hasControl: Bool, hasFrames: Bool) async {
        await MainActor.run {
            self.hasControl = hasControl
            self.hasFrames = hasFrames
            self.updateStatusMenu()
        }
    }

    nonisolated func serverDidReceiveControlMessage(_ message: WireMessage, from role: ClientRole) async {
        await MainActor.run {
            switch message.type {
            case .hello:
                if role == .frames {
                    self.pipController.startSession(
                        paused: message.paused ?? false,
                        currentTime: message.currentTime ?? 0,
                        duration: message.duration
                    )
                }
                if let sec = message.skipSeconds, sec > 0 {
                    self.skipSeconds = sec
                    for (s, item) in self.skipSubmenuItems {
                        item.state = (s == sec) ? .on : .off
                    }
                }
            case .state:
                if let sec = message.skipSeconds, sec > 0 {
                    self.skipSeconds = sec
                    for (s, item) in self.skipSubmenuItems {
                        item.state = (s == sec) ? .on : .off
                    }
                }
                if role == .frames {
                    self.pipController.updatePlaybackState(
                        paused: message.paused,
                        currentTime: message.currentTime,
                        duration: message.duration
                    )
                }
            case .close:
                if role == .frames || role == .control {
                    self.pipController.stop()
                    self.wsServer.closeFramesSession(reason: message.reason ?? "client_close")
                }
            default:
                break
            }
        }
    }

    nonisolated func serverDidReceiveVideoFrame(_ frame: BinaryFrame) async {
        await MainActor.run {
            self.pipController.enqueueJPEGFrame(frame.payload)
        }
    }

    nonisolated func serverFramesSessionDidDisconnect() async {
        await MainActor.run {
            self.pipController.stop()
        }
    }

    // MARK: - PipControllerDelegate

    func pipDidBecomeActive(_ active: Bool) {
        hotkeyManager.setPiPActiveHotkeysEnabled(active)
        updateStatusMenu()
    }

    func pipDidRequestPlay(_ playing: Bool) {
        let msg = WireMessage(type: playing ? .play : .pause)
        wsServer.broadcastControlAndFrames(msg)
    }

    func pipDidRequestSeek(delta: Double) {
        wsServer.broadcastControlAndFrames(WireMessage(type: .seek, delta: delta))
    }

    func pipDidClose() {
        wsServer.closeFramesSession(reason: "pip_closed")
        wsServer.sendToControl(WireMessage(type: .close, reason: "pip_closed"))
        updateStatusMenu()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
