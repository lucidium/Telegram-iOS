import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import MtProtoKit
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
import AccountContext
import UrlEscaping
import UrlHandling
import QrCodeUI
import LegacyMediaPickerUI

private final class ProxyServerSettingsControllerArguments {
    let updateState: ((ProxyServerSettingsControllerState) -> ProxyServerSettingsControllerState) -> Void
    var importKey: () -> Void = {}
    var unlockKey: () -> Void = {}
    let share: () -> Void
    let usePasteboardSettings: () -> Void
    
    init(updateState: @escaping ((ProxyServerSettingsControllerState) -> ProxyServerSettingsControllerState) -> Void, share: @escaping () -> Void, usePasteboardSettings: @escaping () -> Void) {
        self.updateState = updateState
        self.share = share
        self.usePasteboardSettings = usePasteboardSettings
    }
}

private enum ProxySettingsSection: Int32 {
    case pasteboard
    case mode
    case connection
    case credentials
    case share
}

private enum ProxySettingsEntry: ItemListNodeEntry {
    case usePasteboardSettings(PresentationTheme, String)
    case usePasteboardInfo(PresentationTheme, String)
    
    case modeSocks5(PresentationTheme, String, Bool)
    case modeMtp(PresentationTheme, String, Bool)
    case modeWeb(PresentationTheme, String, Bool)
    case modeWebSocketRelay(PresentationTheme, String, Bool)
    
    case modeSSH(PresentationTheme, String, Bool)
    case sshPin(PresentationTheme, String, String)
    case sshImport(PresentationTheme, String)
    case sshFingerprint(PresentationTheme, String)
    case sshUnlock(PresentationTheme, String)
    case connectionHeader(PresentationTheme, String)
    case connectionServer(PresentationTheme, PresentationStrings, String, String)
    case connectionPort(PresentationTheme, PresentationStrings, String, String)
    
    case credentialsHeader(PresentationTheme, String)
    case credentialsUsername(PresentationTheme, PresentationStrings, String, String)
    case credentialsPassword(PresentationTheme, PresentationStrings, String, String)
    case credentialsSecret(PresentationTheme, PresentationStrings, String, String)
    case credentialsPath(PresentationTheme, PresentationStrings, String, String)
    case credentialsToken(PresentationTheme, PresentationStrings, String, String)
    
    case share(PresentationTheme, String, Bool)
    
    var section: ItemListSectionId {
        switch self {
            case .usePasteboardSettings, .usePasteboardInfo:
                return ProxySettingsSection.pasteboard.rawValue
            case .modeSocks5, .modeMtp, .modeWeb, .modeWebSocketRelay, .modeSSH:
                return ProxySettingsSection.mode.rawValue
            case .connectionHeader, .connectionServer, .connectionPort:
                return ProxySettingsSection.connection.rawValue
            case .credentialsHeader, .credentialsUsername, .credentialsPassword, .credentialsSecret, .credentialsPath, .credentialsToken, .sshPin, .sshImport, .sshFingerprint, .sshUnlock:
                return ProxySettingsSection.credentials.rawValue
            case .share:
                return ProxySettingsSection.share.rawValue
        }
    }
    
    var stableId: Int32 {
        switch self {
            case .usePasteboardSettings:
                return 0
            case .usePasteboardInfo:
                return 1
            case .modeSocks5:
                return 2
            case .modeMtp:
                return 3
            case .modeWeb:
                return 4
            case .modeWebSocketRelay:
                return 5
            case .modeSSH:
                return 6
            case .connectionHeader:
                return 7
            case .connectionServer:
                return 8
            case .connectionPort:
                return 9
            case .credentialsHeader:
                return 10
            case .credentialsUsername:
                return 11
            case .credentialsPassword:
                return 12
            case .credentialsSecret:
                return 13
            case .credentialsPath:
                return 14
            case .credentialsToken:
                return 15
            case .share:
                return 20
            case .sshPin: return 16
            case .sshImport: return 17
            case .sshFingerprint: return 18
            case .sshUnlock: return 19
        }
    }
    
    static func <(lhs: ProxySettingsEntry, rhs: ProxySettingsEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }
    
    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! ProxyServerSettingsControllerArguments
        switch self {
            case let .usePasteboardSettings(_, title):
                return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                    arguments.usePasteboardSettings()
                })
            case let .usePasteboardInfo(_, text):
                return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
            case let .modeSocks5(_, text, value):
                return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: text, style: .left, checked: value, zeroSeparatorInsets: false, sectionId: self.section, action: {
                    arguments.updateState { state in
                        return state.withMode(.socks5)
                    }
                })
            case let .modeMtp(_, text, value):
                return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: text, style: .left, checked: value, zeroSeparatorInsets: false, sectionId: self.section, action: {
                    arguments.updateState { state in
                        return state.withMode(.mtp)
                    }
                })
            case let .modeWeb(_, text, value):
                return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: text, style: .left, checked: value, zeroSeparatorInsets: false, sectionId: self.section, action: {
                    arguments.updateState { state in
                        return state.withMode(.web)
                    }
                })
            case let .modeWebSocketRelay(_, text, value):
                return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: text, style: .left, checked: value, zeroSeparatorInsets: false, sectionId: self.section, action: {
                    arguments.updateState { state in
                        return state.withMode(.webSocketRelay)
                    }
                })
            case let .modeSSH(_, text, value):
                return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: text, style: .left, checked: value, zeroSeparatorInsets: false, sectionId: self.section, action: {
                    arguments.updateState { $0.withMode(.ssh) }
                })
            case let .sshPin(_, label, text):
                return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: text, placeholder: label, type: .regular(capitalization: false, autocorrection: false), sectionId: self.section, textUpdated: { value in
                    arguments.updateState { current in
                        var state = current
                        state.sshPin = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        return state
                    }
                }, action: {})
            case let .sshImport(_, title):
                return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: arguments.importKey)
            case let .sshUnlock(_, title):
                return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: arguments.unlockKey)
            case let .sshFingerprint(_, text):
                return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
            case let .connectionHeader(_, text):
                return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
            case let .connectionServer(_, _, placeholder, text):
                return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: text, placeholder: placeholder, type: .regular(capitalization: false, autocorrection: false), sectionId: self.section, textUpdated: { value in
                    arguments.updateState { current in
                        var state = current
                        state.host = value
                        return state
                    }
                }, action: {})
            case let .connectionPort(_, _, placeholder, text):
                return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: text, placeholder: placeholder, type: .number, sectionId: self.section, textUpdated: { value in
                    arguments.updateState { current in
                        var state = current
                        state.port = value
                        return state
                    }
                }, action: {})
            case let .credentialsHeader(_, text):
                return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
            case let .credentialsUsername(_, _, placeholder, text):
                return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: text, placeholder: placeholder, sectionId: self.section, textUpdated: { value in
                    arguments.updateState { current in
                        var state = current
                        state.username = value
                        return state
                    }
                }, action: {})
            case let .credentialsPassword(_, _, placeholder, text):
                return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: text, placeholder: placeholder, type: .password, sectionId: self.section, textUpdated: { value in
                    arguments.updateState { current in
                        var state = current
                        state.password = value
                        return state
                    }
                }, action: {})
            case let .credentialsSecret(_, _, placeholder, text):
                return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: text, placeholder: placeholder, type: .regular(capitalization: false, autocorrection: false), sectionId: self.section, textUpdated: { value in
                    arguments.updateState { current in
                        var state = current
                        state.secret = value
                        return state
                    }
                }, action: {})
            case let .credentialsPath(_, _, placeholder, text):
                return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: text, placeholder: placeholder, type: .regular(capitalization: false, autocorrection: false), sectionId: self.section, textUpdated: { value in
                    arguments.updateState { current in
                        var state = current
                        state.webSocketPath = value
                        return state
                    }
                }, action: {})
            case let .credentialsToken(_, _, placeholder, text):
                return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: text, placeholder: placeholder, type: .password, sectionId: self.section, textUpdated: { value in
                    arguments.updateState { current in
                        var state = current
                        state.webSocketToken = value
                        return state
                    }
                }, action: {})
            case let .share(_, text, enabled):
                return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: text, kind: enabled ? .generic : .disabled, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                    arguments.share()
                })
        }
    }
}

enum ProxyServerSettingsControllerMode {
    case socks5
    case mtp
    case web
    case webSocketRelay
    case ssh
}

/// A WEB proxy is host + secret only: its port is always 443, so the editor omits the
/// port row and `isComplete` must not demand one.
func proxyServerSettingsControllerMode(for connection: ProxyServerConnection) -> ProxyServerSettingsControllerMode {
    switch connection {
        case .ssh:
            return .ssh
        case .socks5:
            return .socks5
        case .mtp:
            return .mtp
        case .webSocketRelay:
            return .webSocketRelay
        case .web:
            return .web
    }
}

struct ProxyServerSettingsControllerState: Equatable {
    var mode: ProxyServerSettingsControllerMode
    var host: String
    var port: String
    var username: String
    var password: String
    var secret: String
    var sshProfile: SSHProxyProfile?
    var sshPin: String = ""
    var webSocketPath: String = ""
    var webSocketToken: String = ""
    
    /// Switching away from `.web` must drop the base path from the shared server field.
    /// Only a WEB address is `host/base-path`; SOCKS5 and MTProxy take a bare host, and
    /// leaving the path in place saves a server whose host contains a slash and can never
    /// resolve. Trimmed rather than canonicalized, so the user's own casing survives.
    func withMode(_ mode: ProxyServerSettingsControllerMode) -> ProxyServerSettingsControllerState {
        var state = self
        state.mode = mode
        if mode == .ssh && self.mode != .ssh && state.port.isEmpty { state.port = "22" }
        if case .web = mode {
        } else if let separator = state.host.firstIndex(of: "/") {
            state.host = String(state.host[state.host.startIndex ..< separator])
        }
        return state
    }

    var isComplete: Bool {
        if self.host.isEmpty {
            return false
        }
        switch self.mode {
            case .socks5, .mtp, .webSocketRelay, .ssh:
                if self.port.isEmpty || Int(self.port) == nil {
                    return false
                }
            case .web:
                break
        }
        switch self.mode {
            case .ssh:
                guard SSHProxyProfile.canonicalHost(self.host) != nil, UInt16(self.port).map({ $0 > 0 }) == true,
                      !self.username.isEmpty, !self.username.utf8.contains(0), self.username.utf8.count <= 255,
                      self.sshProfile?.publicKeySHA256.count == 32, SSHProxyProfile.digest(self.sshPin) != nil else { return false }
            case .socks5:
                break
            case .mtp:
                let secretIsValid = MTProxySecret.parse(self.secret) != nil
                if !secretIsValid {
                    return false
                }
            case .web:
                // Deliberately not MTProxySecret.parse: that accepts `ee` and domain
                // secret forms the WEB transport cannot carry.
                if canonicalWebProxyAddress(self.host) == nil || parseWebProxySecret(self.secret) == nil {
                    return false
                }
            case .webSocketRelay:
                guard let port = Int32(self.port), ProxyServerWebSocketRelayValidation.isValid(host: self.host, port: port, path: self.webSocketPath, token: self.webSocketToken) else {
                    return false
                }
        }
        return true
    }
}


private extension ProxyServerSettingsControllerState {
    init?(sshLink url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "tg", components.host?.lowercased() == "sshproxy",
              components.user == nil, components.password == nil, components.port == nil,
              components.path.isEmpty, components.fragment == nil, let items = components.queryItems else {
            return nil
        }

        let allowedFields: Set<String> = ["server", "port", "user", "fingerprint"]
        var fields: [String: String] = [:]
        for item in items {
            guard allowedFields.contains(item.name), fields[item.name] == nil, let value = item.value else {
                return nil
            }
            fields[item.name] = value
        }

        let port = fields["port"] ?? "22"
        guard let server = fields["server"], let host = SSHProxyProfile.canonicalHost(server),
              port.utf8.allSatisfy({ (48...57).contains($0) }), let portNumber = UInt16(port), portNumber > 0,
              let user = fields["user"], !user.isEmpty, user.utf8.count <= 255,
              user.rangeOfCharacter(from: .controlCharacters) == nil,
              let fingerprint = fields["fingerprint"], SSHProxyProfile.digest(fingerprint) != nil else {
            return nil
        }

        self.init(mode: .ssh, host: host, port: String(portNumber), username: user, password: "", secret: "", sshPin: fingerprint)
    }
}

private func proxyServerSettingsControllerEntries(presentationData: PresentationData, state: ProxyServerSettingsControllerState, pasteboardSettings: ProxyServerSettings?) -> [ProxySettingsEntry] {
    var entries: [ProxySettingsEntry] = []
    
    if let _ = pasteboardSettings {
        entries.append(.usePasteboardSettings(presentationData.theme, presentationData.strings.SocksProxySetup_PasteFromClipboard))
    }
    
    entries.append(.modeSocks5(presentationData.theme, presentationData.strings.SocksProxySetup_ProxySocks5, state.mode == .socks5))
    entries.append(.modeMtp(presentationData.theme, presentationData.strings.SocksProxySetup_ProxyTelegram, state.mode == .mtp))
    entries.append(.modeWeb(presentationData.theme, presentationData.strings.SocksProxySetup_ProxyWeb, state.mode == .web))
    entries.append(.modeWebSocketRelay(presentationData.theme, presentationData.strings.SocksProxySetup_ProxyHttpsRelay, state.mode == .webSocketRelay))
    
    entries.append(.modeSSH(presentationData.theme, "SSH", state.mode == .ssh))
    entries.append(.connectionHeader(presentationData.theme, presentationData.strings.SocksProxySetup_Connection.uppercased()))
    entries.append(.connectionServer(presentationData.theme, presentationData.strings, presentationData.strings.SocksProxySetup_Hostname, state.host))
    if case .web = state.mode {
        // A WEB relay is always HTTPS on 443; ProxyServerSettings.init pins it.
    } else {
        entries.append(.connectionPort(presentationData.theme, presentationData.strings, presentationData.strings.SocksProxySetup_Port, state.port))
    }
    
    switch state.mode {
        case .socks5:
            entries.append(.credentialsHeader(presentationData.theme, presentationData.strings.SocksProxySetup_Credentials))
            entries.append(.credentialsUsername(presentationData.theme, presentationData.strings, presentationData.strings.SocksProxySetup_Username, state.username))
            entries.append(.credentialsPassword(presentationData.theme, presentationData.strings, presentationData.strings.SocksProxySetup_Password, state.password))
        case .mtp:
            entries.append(.credentialsHeader(presentationData.theme, presentationData.strings.SocksProxySetup_RequiredCredentials))
            entries.append(.credentialsSecret(presentationData.theme, presentationData.strings, presentationData.strings.SocksProxySetup_SecretPlaceholder, state.secret))
        case .web:
            entries.append(.credentialsHeader(presentationData.theme, presentationData.strings.SocksProxySetup_RequiredCredentials))
            entries.append(.credentialsSecret(presentationData.theme, presentationData.strings, presentationData.strings.SocksProxySetup_SecretPlaceholder, state.secret))
        case .ssh:
            let strings = presentationData.strings
            entries.append(.credentialsHeader(presentationData.theme, strings.SocksProxySetup_RequiredCredentials))
            entries.append(.credentialsUsername(presentationData.theme, strings, strings.SocksProxySetup_Username, state.username))
            entries.append(.sshPin(presentationData.theme, strings.SocksProxySetup_SshHostPin, state.sshPin))
            entries.append(.sshImport(presentationData.theme, state.sshProfile == nil ? strings.SocksProxySetup_SshImport : strings.SocksProxySetup_SshReplace))
            if let profile = state.sshProfile {
                entries.append(.sshFingerprint(presentationData.theme, strings.SocksProxySetup_SshClientKey + " " + SSHProxyProfile.fingerprint(profile.publicKeySHA256)))
                if profile.encrypted { entries.append(.sshUnlock(presentationData.theme, strings.SocksProxySetup_SshUnlock)) }
            }
        case .webSocketRelay:
            entries.append(.credentialsHeader(presentationData.theme, presentationData.strings.SocksProxySetup_RequiredCredentials))
            entries.append(.credentialsPath(presentationData.theme, presentationData.strings, presentationData.strings.SocksProxySetup_Path, state.webSocketPath))
            entries.append(.credentialsToken(presentationData.theme, presentationData.strings, presentationData.strings.SocksProxySetup_AccessToken, state.webSocketToken))
    }
    
    if state.mode != .ssh {
        entries.append(.share(presentationData.theme, presentationData.strings.Conversation_ContextMenuShare, state.isComplete))
    }
    
    return entries
}

func proxyServerSettings(with state: ProxyServerSettingsControllerState) -> ProxyServerSettings? {
    guard state.isComplete else {
        return nil
    }
    if case .web = state.mode {
        return makeWebProxySettings(address: state.host, secret: state.secret)
    }
    guard let port = Int32(state.port) else {
        return nil
    }
    switch state.mode {
        case .ssh:
            guard var profile = state.sshProfile, let digest = SSHProxyProfile.digest(state.sshPin), let host = SSHProxyProfile.canonicalHost(state.host) else { return nil }
            profile.username = state.username
            profile.hostKeySHA256 = digest
            return ProxyServerSettings(host: host, port: port, connection: .ssh(profile))
        case .socks5:
            return ProxyServerSettings(host: state.host, port: port, connection: .socks5(username: state.username.isEmpty ? nil : state.username, password: state.password.isEmpty ? nil : state.password))
        case .mtp:
            if let parsedSecret = MTProxySecret.parse(state.secret) {
                return ProxyServerSettings(host: state.host, port: port, connection: .mtp(secret: parsedSecret.serialize()))
            }
            return nil
        case .web:
            return nil
        case .webSocketRelay:
            return ProxyServerSettings(host: state.host, port: port, connection: .webSocketRelay(path: state.webSocketPath, token: state.webSocketToken))
    }
}

public func proxyServerSettingsController(context: AccountContext, currentSettings: ProxyServerSettings? = nil) -> ViewController {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    return proxyServerSettingsController(sharedContext: context.sharedContext, context: context, presentationData: presentationData, updatedPresentationData: context.sharedContext.presentationData, accountManager: context.sharedContext.accountManager, network: context.account.network, currentSettings: currentSettings)
}

public func sshProxySetupController(sharedContext: SharedAccountContext, network: Network, url: URL) -> ViewController? {
    guard let draft = ProxyServerSettingsControllerState(sshLink: url) else {
        return nil
    }
    return proxyServerSettingsController(
        sharedContext: sharedContext,
        presentationData: sharedContext.currentPresentationData.with { $0 },
        updatedPresentationData: sharedContext.presentationData,
        accountManager: sharedContext.accountManager,
        network: network,
        currentSettings: nil,
        sshLinkDraft: draft
    )
}

func proxyServerSettingsController(sharedContext: SharedAccountContext, context: AccountContext? = nil, presentationData: PresentationData, updatedPresentationData: Signal<PresentationData, NoError>, accountManager: AccountManager<TelegramAccountManagerTypes>, network: Network, currentSettings: ProxyServerSettings?, sshLinkDraft: ProxyServerSettingsControllerState? = nil) -> ViewController {
    var currentSSH: SSHProxyProfile?
    var pendingKey: SSHProxyImportedKey?
    var currentMode: ProxyServerSettingsControllerMode = .socks5
    var currentAddress: String?
    var currentUsername: String?
    var currentPassword: String?
    var currentSecret: String?
    var currentWebSocketPath: String?
    var currentWebSocketToken: String?
    var pasteboardSettings: ProxyServerSettings?
    if let currentSettings = currentSettings {
        switch currentSettings.connection {
            case let .ssh(profile):
                currentSSH = profile
                currentUsername = profile.username
                currentMode = .ssh
            case let .socks5(username, password):
                currentUsername = username
                currentPassword = password
                currentMode = .socks5
            case let .mtp(secret):
                currentSecret = hexString(secret)
                currentMode = .mtp
            case let .web(secret, _):
                // The editor's server field holds the whole `host/base-path` address, so the
                // base path survives a round trip through it.
                currentAddress = currentSettings.webProxyAddress
                currentSecret = webProxySecretString(secret)
                currentMode = .web
            case let .webSocketRelay(path, token):
                currentWebSocketPath = path
                currentWebSocketToken = token
                currentMode = .webSocketRelay
        }
    } else if sshLinkDraft == nil {
        pasteboardSettings = parseProxyUrl(sharedContext: sharedContext, url: UIPasteboard.general.string ?? "")
    }

    let initialState = sshLinkDraft ?? ProxyServerSettingsControllerState(
        mode: currentMode, host: currentAddress ?? currentSettings?.host ?? "",
        port: currentSettings.map { String($0.port) } ?? "", username: currentUsername ?? "",
        password: currentPassword ?? "", secret: currentSecret ?? "", sshProfile: currentSSH,
        sshPin: SSHProxyProfile.fingerprint(currentSSH?.hostKeySHA256 ?? Data()),
        webSocketPath: currentWebSocketPath ?? "", webSocketToken: currentWebSocketToken ?? ""
    )
    let stateValue = Atomic(value: initialState)
    let statePromise = ValuePromise(initialState, ignoreRepeated: true)
    let updateState: ((ProxyServerSettingsControllerState) -> ProxyServerSettingsControllerState) -> Void = { f in
        statePromise.set(stateValue.modify { f($0) })
    }
    
    var pushControllerImpl: ((ViewController) -> Void)?
    var dismissImpl: (() -> Void)?
    
    var shareImpl: (() -> Void)?
    var errorImpl: ((String) -> Void)?
    var confirmImpl: ((@escaping () -> Void) -> Void)?
    
    let arguments = ProxyServerSettingsControllerArguments(updateState: { f in
        updateState(f)
    }, share: {
        shareImpl?()
    }, usePasteboardSettings: {
        if let pasteboardSettings = pasteboardSettings {
            updateState { state in
                var state = state
                state.host = pasteboardSettings.host
                state.port = "\(pasteboardSettings.port)"
                switch pasteboardSettings.connection {
                    case .ssh:
                        return state
                    case let .socks5(username, password):
                        state.mode = .socks5
                        state.username = username ?? ""
                        state.password = password ?? ""
                    case let .mtp(secret):
                        state.mode = .mtp
                        state.secret = hexString(secret)
                    case let .web(secret, _):
                        state.mode = .web
                        state.host = pasteboardSettings.webProxyAddress ?? pasteboardSettings.host
                        state.secret = webProxySecretString(secret)
                    case let .webSocketRelay(path, token):
                        state.mode = .webSocketRelay
                        state.webSocketPath = path
                        state.webSocketToken = token
                }
                return state
            }
        }
    })
    
    let signal = combineLatest(updatedPresentationData, statePromise.get())
    |> deliverOnMainQueue
    |> map { presentationData, state -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        let updatedTheme = presentationData.theme.withModalBlocksBackground()
        presentationData = presentationData.withUpdated(theme: updatedTheme)
        
        let leftNavigationButton = ItemListNavigationButton(content: .icon(.close), style: .regular, enabled: true, action: {
            dismissImpl?()
        })
        let rightNavigationButton = ItemListNavigationButton(content: .icon(.done), style: .bold, enabled: state.isComplete, action: {
            if let proxyServerSettings = proxyServerSettings(with: state) {
                let importedKey = proxyServerSettings.isSSH ? pendingKey : nil
                let save = {
                    let stored = Atomic(value: true)
                    let _ = (updateProxySettingsInteractively(accountManager: accountManager, { settings in
                        var settings = settings
                        if let currentSettings, !settings.servers.contains(currentSettings) { return settings }
                        if let importedKey {
                            do { try SSHProxyCredentials.store(importedKey) } catch {
                                _ = stored.swap(false)
                                return settings
                            }
                        }
                        if let currentSettings = currentSettings {
                            if let index = settings.servers.firstIndex(of: currentSettings) {
                                settings.servers[index] = proxyServerSettings
                                if settings.activeServer == currentSettings {
                                    settings.activeServer = proxyServerSettings
                                }
                            }
                        } else {
                            let wasEmpty = settings.servers.isEmpty
                            if !settings.servers.contains(proxyServerSettings) {
                                settings.servers.append(proxyServerSettings)
                            }
                            if wasEmpty && settings.servers.count == 1 {
                                settings.activeServer = proxyServerSettings
                            }
                        }
                        return settings
                    }) |> deliverOnMainQueue).start(completed: {
                        if stored.with({ $0 }) { dismissImpl?() }
                        else { errorImpl?(presentationData.strings.SocksProxySetup_SshKeyUnavailable) }
                    })
                }
                if case let .ssh(profile) = proxyServerSettings.connection,
                   currentSettings?.host != proxyServerSettings.host || currentSettings?.port != proxyServerSettings.port || currentSSH?.hostKeySHA256 != profile.hostKeySHA256 {
                    confirmImpl?(save)
                } else {
                    save()
                }
            }
        })
        
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(presentationData.strings.SocksProxySetup_Title), leftNavigationButton: leftNavigationButton, rightNavigationButton: rightNavigationButton, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back), animateChanges: false)
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: proxyServerSettingsControllerEntries(presentationData: presentationData, state: state, pasteboardSettings: pasteboardSettings), style: .blocks, emptyStateItem: nil, animateChanges: false)
        
        return (controllerState, (listState, arguments))
    }
    
    let controller = ItemListController(presentationData: ItemListPresentationData(presentationData), updatedPresentationData: updatedPresentationData |> map(ItemListPresentationData.init(_:)), state: signal, tabBarItem: nil)
    controller.navigationPresentation = .modal
    let strings = presentationData.strings
    errorImpl = { [weak controller] text in
        let alert = UIAlertController(title: "SSH", message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: strings.Common_OK, style: .default))
        controller?.present(alert, animated: true)
    }
    confirmImpl = { [weak controller] save in
        guard let server = stateValue.with(proxyServerSettings(with:)), case let .ssh(profile) = server.connection else { return }
        let info = "\(server.host):\(server.port)\n\(SSHProxyProfile.fingerprint(profile.hostKeySHA256))"
        let alert = UIAlertController(title: strings.SocksProxySetup_SshVerify, message: strings.SocksProxySetup_SshVerifyInfo + "\n\n" + info, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: strings.Common_Cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: strings.SocksProxySetup_SshTrust, style: .default) { _ in save() })
        controller?.present(alert, animated: true)
    }
    let askPassphrase: (@escaping (String) -> Void) -> Void = { [weak controller] apply in
        let alert = UIAlertController(title: strings.SocksProxySetup_SshUnlock, message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.isSecureTextEntry = true
            field.placeholder = strings.SocksProxySetup_SshPassphrase
        }
        alert.addAction(UIAlertAction(title: strings.Common_Cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: strings.Common_OK, style: .default) { [weak alert] _ in
            if let phrase = alert?.textFields?.first?.text { apply(phrase) }
        })
        controller?.present(alert, animated: true)
    }
    let importKey: (Data, String?) -> Void = { data, phrase in
        DispatchQueue.global(qos: .userInitiated).async {
            let key = try? SSHProxyImportedKey(data: data, passphrase: phrase)
            DispatchQueue.main.async {
                guard let key else { errorImpl?(strings.SocksProxySetup_SshInvalidKey); return }
                pendingKey = key
                updateState { state in
                    var state = state
                    state.sshProfile = SSHProxyProfile(username: state.username, credentialReference: key.reference, publicKeySHA256: key.fingerprint, hostKeySHA256: Data(), encrypted: key.encrypted)
                    return state
                }
            }
        }
    }
    arguments.importKey = { [weak controller] in
        controller?.view.endEditing(true)
        let picker = legacyICloudFilePicker(theme: presentationData.theme, mode: .default, documentTypes: ["public.item"], completion: { urls in
            guard let url = urls.first else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    guard let data = try file.read(upToCount: 65537), data.count <= 65536 else { throw SSHProxyKeyError.invalidKey }
                    if try SSHProxyImportedKey.requiresPassphrase(data) {
                        DispatchQueue.main.async { askPassphrase { importKey(data, $0) } }
                    } else { importKey(data, nil) }
                } catch { DispatchQueue.main.async { errorImpl?(strings.SocksProxySetup_SshInvalidKey) } }
            }
        })
        controller?.present(picker, in: .window(.root))
    }
    arguments.unlockKey = {
        guard let profile = stateValue.with({ $0.sshProfile }), pendingKey == nil else { return }
        askPassphrase { phrase in
            DispatchQueue.global(qos: .userInitiated).async {
                do { try SSHProxyCredentials.unlock(profile, passphrase: phrase) }
                catch { DispatchQueue.main.async { errorImpl?(strings.SocksProxySetup_SshInvalidKey) } }
            }
        }
    }
    pushControllerImpl = { [weak controller] c in
        controller?.push(c)
    }
    dismissImpl = { [weak controller] in
        let _ = controller?.dismiss()
    }
    shareImpl = { [weak controller] in
        let state = stateValue.with { $0 }
        guard let server = proxyServerSettings(with: state) else {
            return
        }
        controller?.view.endEditing(true)
        
        let controller = QrCodeScreen(
            sharedContext: sharedContext,
            updatedPresentationData: (presentationData, updatedPresentationData),
            subject: .proxy(server: server, externalLink: false)
        )
        pushControllerImpl?(controller)
    }
    
    return controller
}
