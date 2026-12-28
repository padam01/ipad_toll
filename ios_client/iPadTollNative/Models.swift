import Foundation
import CoreGraphics
import SwiftUI

// MARK: - Transport & Stream Enums

enum ConnectionTransport: String, Codable, Equatable {
    case wifi
    case usb
}

enum QualityPreset: String, CaseIterable, Identifiable, Codable {
    case fast = "fast"
    case balanced = "balanced"
    case sharp = "sharp"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fast: return "Ultra gyors"
        case .balanced: return "Kiegyensúlyozott"
        case .sharp: return "Éles szöveg"
        }
    }
}

enum VideoCodecChoice: String, CaseIterable, Identifiable, Codable {
    case auto = "auto"
    case hevc = "hevc"
    case h264 = "h264"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .hevc: return "HEVC"
        case .h264: return "H.264"
        }
    }
}

struct CropRect: Codable, Equatable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double

    static let full = CropRect(x: 0, y: 0, w: 1, h: 1)

    var isFull: Bool {
        abs(x) < 0.001 && abs(y) < 0.001 && abs(w - 1.0) < 0.001 && abs(h - 1.0) < 0.001
    }

    func clamped() -> CropRect {
        let cx = max(0.0, min(0.9, x))
        let cy = max(0.0, min(0.9, y))
        let cw = max(0.1, min(1.0 - cx, w))
        let ch = max(0.1, min(1.0 - cy, h))
        return CropRect(x: cx, y: cy, w: cw, h: ch)
    }

    func composed(withSubCrop sub: CropRect) -> CropRect {
        let c = clamped()
        let s = sub.clamped()
        return CropRect(
            x: c.x + s.x * c.w,
            y: c.y + s.y * c.h,
            w: s.w * c.w,
            h: s.h * c.h
        ).clamped()
    }

    func toDictionary() -> [String: Double] {
        let c = clamped()
        return ["x": c.x, "y": c.y, "w": c.w, "h": c.h]
    }

    /// Center-crop a PC monitor so the remaining region matches the iPad stage aspect.
    static func ipadFill(monitorWidth: Int, monitorHeight: Int, stageSize: CGSize) -> CropRect {
        let mw = Double(max(1, monitorWidth))
        let mh = Double(max(1, monitorHeight))
        let sw = Double(max(1, stageSize.width))
        let sh = Double(max(1, stageSize.height))
        let monitorAspect = mw / mh
        let stageAspect = sw / sh
        if abs(monitorAspect - stageAspect) < 0.012 {
            return .full
        }
        if monitorAspect > stageAspect {
            let w = max(0.1, min(1.0, stageAspect / monitorAspect))
            return CropRect(x: (1.0 - w) / 2.0, y: 0, w: w, h: 1).clamped()
        }
        let h = max(0.1, min(1.0, monitorAspect / stageAspect))
        return CropRect(x: 0, y: (1.0 - h) / 2.0, w: 1, h: h).clamped()
    }

    static func parseMonitorSize(_ descriptor: String) -> (width: Int, height: Int)? {
        // Wire format: "0:1920x1080@0,0"
        let parts = descriptor.split(separator: ":")
        guard parts.count >= 2 else { return nil }
        let sizePart = parts[1].split(separator: "@").first ?? parts[1]
        let dims = sizePart.split(separator: "x")
        guard dims.count == 2, let w = Int(dims[0]), let h = Int(dims[1]), w > 0, h > 0 else {
            return nil
        }
        return (w, h)
    }

    static func formatMonitorDisplayName(_ descriptor: String, index: Int) -> String {
        if let size = parseMonitorSize(descriptor) {
            return "Monitor \(index + 1) · \(size.width)×\(size.height)"
        }
        return "Monitor \(index + 1)"
    }
}

struct StreamTelemetry: Equatable {
    var latencyMs: Int = 0
    var capToSendMs: Int = 0
    var fps: Int = 0
    var bitrateMbps: Double = 0
    var encoder: String = ""
    var codec: String = ""
    var transport: String = "wifi"

    /// Host encoder name, falling back to the codec when the encoder is still unknown.
    var activePathLabel: String {
        let enc = encoder.trimmingCharacters(in: .whitespacesAndNewlines)
        if !enc.isEmpty && enc != "none" { return enc }
        switch codec.lowercased() {
        case "h264": return "H.264"
        case "hevc": return "HEVC"
        case "jpeg": return "JPEG"
        default: return codec.uppercased()
        }
    }
}

struct DiagnosticNotice: Identifiable, Equatable {
    let id = UUID()
    let code: String
    let message: String
}

// MARK: - QR Pairing & Saved PCs

struct QRPairingPayload: Codable {
    let v: Int?
    let ip: String
    let port: Int
    let pin: String?
    let fp: String?
    let tls: Bool?
}

struct SavedPC: Identifiable, Codable, Equatable {
    var id: String { "\(host):\(port)" }
    var name: String
    var host: String
    var port: Int
    var pin: String
    var fingerprint: String
    var useTLS: Bool
    var token: String
    var lastConnected: Date

    var displayTitle: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == host {
            return "Windows PC"
        }
        return trimmed
    }
}

final class SavedPCStore: ObservableObject {
    private static let pcsKey = "savedPCs_v2"
    private static let deviceIdKey = "ipadTollDeviceId_v2"

    @Published var savedPCs: [SavedPC] = []

    var deviceId: String {
        if let existing = UserDefaults.standard.string(forKey: Self.deviceIdKey), !existing.isEmpty {
            return existing
        }
        let created = UUID().uuidString
        UserDefaults.standard.set(created, forKey: Self.deviceIdKey)
        return created
    }

    init() {
        load()
    }

    func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.pcsKey),
              let decoded = try? JSONDecoder().decode([SavedPC].self, from: data) else {
            savedPCs = []
            return
        }
        savedPCs = decoded.sorted { $0.lastConnected > $1.lastConnected }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(savedPCs) {
            UserDefaults.standard.set(data, forKey: Self.pcsKey)
        }
    }

    func find(host: String, port: Int) -> SavedPC? {
        savedPCs.first { $0.host == host && $0.port == port }
            ?? savedPCs.first { $0.host == host }
    }

    func upsert(
        name: String? = nil,
        host: String,
        port: Int,
        pin: String,
        fingerprint: String,
        useTLS: Bool,
        token: String? = nil
    ) {
        let key = "\(host):\(port)"
        if let idx = savedPCs.firstIndex(where: { $0.id == key }) {
            var item = savedPCs[idx]
            if let name, !name.isEmpty, name != host || item.name.isEmpty || item.name == host {
                item.name = name
            }
            if !pin.isEmpty { item.pin = pin }
            if !fingerprint.isEmpty { item.fingerprint = fingerprint }
            item.useTLS = useTLS
            if let token, !token.isEmpty { item.token = token }
            item.lastConnected = Date()
            savedPCs[idx] = item
        } else {
            let item = SavedPC(
                name: (name?.isEmpty == false) ? name! : host,
                host: host,
                port: port,
                pin: pin,
                fingerprint: fingerprint,
                useTLS: useTLS,
                token: token ?? "",
                lastConnected: Date()
            )
            savedPCs.insert(item, at: 0)
        }
        savedPCs.sort { $0.lastConnected > $1.lastConnected }
        if savedPCs.count > 12 {
            savedPCs = Array(savedPCs.prefix(12))
        }
        persist()
    }

    func rename(host: String, port: Int, newName: String) {
        let key = "\(host):\(port)"
        guard let idx = savedPCs.firstIndex(where: { $0.id == key }) else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        savedPCs[idx].name = trimmed.isEmpty ? savedPCs[idx].host : trimmed
        persist()
    }

    func updateToken(host: String, port: Int, token: String) {
        guard !token.isEmpty, token != "usb" else { return }
        let key = "\(host):\(port)"
        if let idx = savedPCs.firstIndex(where: { $0.id == key }) {
            savedPCs[idx].token = token
            savedPCs[idx].lastConnected = Date()
            persist()
        }
    }

    func clearToken(host: String, port: Int, clearPin: Bool = false) {
        let key = "\(host):\(port)"
        if let idx = savedPCs.firstIndex(where: { $0.id == key }) {
            savedPCs[idx].token = ""
            if clearPin {
                savedPCs[idx].pin = ""
            }
            persist()
        }
    }

    func token(for host: String, port: Int) -> String {
        let key = "\(host):\(port)"
        return savedPCs.first(where: { $0.id == key })?.token ?? ""
    }

    func remove(_ pc: SavedPC) {
        savedPCs.removeAll { $0.id == pc.id }
        persist()
    }
}

// MARK: - Pen, Gesture & Workspace Enums

enum PenToolMode {
    case pen
    case eraser
    case middleMouse
    case rightMouse
}

enum PressureMode: String, CaseIterable, Identifiable {
    case auto = "Automatikus (ajánlott)"
    case off = "Kikapcsolva (Fix 100%)"

    var id: String { rawValue }

    static func migrated(from raw: String) -> PressureMode {
        if raw == "Mindig bekapcsolva" {
            return .auto
        }
        return PressureMode(rawValue: raw) ?? .auto
    }
}

enum FingerGestureMode: String, CaseIterable, Identifiable {
    case blenderViewport = "Blender (1 ujj Orbit, 2 ujj Zoom, 2 ujj Pan)"
    case localLoupe = "Helyi képernyő nagyítás"

    var id: String { rawValue }
}

enum PencilDoubleTapAction: String, CaseIterable, Identifiable {
    case toggleEraser = "Radír váltás"
    case undo = "Visszavonás (Ctrl+Z)"
    case brushSize = "Ecsetméret (F)"
    case brushStrength = "Ecseterő (Shift+F)"
    case toggleOrbit = "Orbit (MMB) váltás"
    case rightClick = "Jobb klikk"
    case pieMenu = "Radiális menü (Pie)"
    case none = "Kikapcsolva"

    var id: String { rawValue }
}

enum PencilSqueezeAction: String, CaseIterable, Identifiable {
    case pieMenu = "Radiális menü (Pie)"
    case toggleOrbit = "Orbit (MMB) váltás"
    case brushSize = "Ecsetméret (F)"
    case brushStrength = "Ecseterő (Shift+F)"
    case undo = "Visszavonás (Ctrl+Z)"
    case toggleEraser = "Radír váltás"
    case toggleQuickKeys = "ExpressKeys elrejtése/mutatása"
    case none = "Kikapcsolva"

    var id: String { rawValue }
}

enum AppProfile: String, CaseIterable, Identifiable, Codable {
    case blender = "Blender"
    case krita = "Krita"
    case photoshop = "Photoshop"
    case zbrush = "ZBrush"
    case cad = "CAD"

    var id: String { rawValue }
}

struct CustomAppProfile: Identifiable, Codable, Equatable, Hashable {
    var id: String
    var name: String
}

final class ProfileStore: ObservableObject {
    static let customPrefix = "custom:"
    private static let storageKey = "customAppProfiles_v1"
    private static let maxNameLength = 24

    @Published private(set) var profiles: [CustomAppProfile] = []

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([CustomAppProfile].self, from: data) {
            profiles = decoded
        }
    }

    func contains(_ id: String) -> Bool {
        profiles.contains { $0.id == id }
    }

    func isKnown(_ id: String) -> Bool {
        AppProfile(rawValue: id) != nil || contains(id)
    }

    func displayName(for id: String) -> String {
        if let builtIn = AppProfile(rawValue: id) { return builtIn.rawValue }
        return profiles.first { $0.id == id }?.name ?? AppProfile.blender.rawValue
    }

    func create(name: String) -> Result<CustomAppProfile, ProfileNameError> {
        switch validatedName(name, except: nil) {
        case .failure(let error):
            return .failure(error)
        case .success(let trimmed):
            let profile = CustomAppProfile(id: Self.customPrefix + UUID().uuidString, name: trimmed)
            profiles.append(profile)
            persist()
            return .success(profile)
        }
    }

    func rename(id: String, name: String) -> Result<Void, ProfileNameError> {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else {
            return .failure(.missing)
        }
        switch validatedName(name, except: id) {
        case .failure(let error):
            return .failure(error)
        case .success(let trimmed):
            profiles[index].name = trimmed
            persist()
            return .success(())
        }
    }

    func delete(id: String) {
        profiles.removeAll { $0.id == id }
        persist()
    }

    private func validatedName(_ name: String, except id: String?) -> Result<String, ProfileNameError> {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .failure(.empty) }
        if trimmed.count > Self.maxNameLength { return .failure(.tooLong) }
        if nameTaken(trimmed, except: id) { return .failure(.taken) }
        return .success(trimmed)
    }

    private func nameTaken(_ name: String, except id: String?) -> Bool {
        if AppProfile.allCases.contains(where: { $0.rawValue.caseInsensitiveCompare(name) == .orderedSame }) {
            return true
        }
        return profiles.contains {
            $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

enum ProfileNameError: Error {
    case empty
    case tooLong
    case taken
    case missing

    var message: String {
        switch self {
        case .empty: return "Adj meg egy profilnevet."
        case .tooLong: return "A profilnév legfeljebb 24 karakter lehet."
        case .taken: return "Ez a profilnév már foglalt."
        case .missing: return "A profil már nem található."
        }
    }
}

enum BlenderWorkspaceMode: String, CaseIterable, Identifiable, Codable {
    case sculpt = "Sculpt"
    case object = "Object"
    case edit = "Edit"
    case grease = "Grease"

    var id: String { rawValue }
}

enum MenuDockPosition: String, CaseIterable, Identifiable {
    case left = "Bal"
    case right = "Jobb"
    case top = "Fent"
    case bottom = "Lent"

    var id: String { rawValue }

    var next: MenuDockPosition {
        let all = Self.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx + 1) % all.count]
    }
}

// MARK: - Customizable ExpressKeys & App Profiles

struct CustomExpressKey: Identifiable, Codable, Equatable {
    var id: String
    var label: String
    var vks: [Int]
    var isHold: Bool
    var isModal: Bool

    init(id: String? = nil, label: String, vks: [Int], isHold: Bool = false, isModal: Bool = false) {
        self.id = id ?? "\(label)_\(vks.map(String.init).joined(separator: "-"))"
        self.label = label
        self.vks = vks
        self.isHold = isHold
        self.isModal = isModal
    }
}

final class ExpressKeyStore: ObservableObject {
    private static let storageKey = "customExpressKeys_v3"
    private static let legacyStorageKey = "customExpressKeys_v2"

    /// Keyed by profile scope: e.g. `"Blender:Sculpt"`, `"Krita"`, `"Photoshop"`, `"ZBrush"`, `"CAD"`.
    @Published var overrides: [String: [CustomExpressKey]] = [:]

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([String: [CustomExpressKey]].self, from: data) {
            overrides = decoded
        } else if let legacyData = UserDefaults.standard.data(forKey: Self.legacyStorageKey),
                  let legacyDecoded = try? JSONDecoder().decode([String: [CustomExpressKey]].self, from: legacyData) {
            // Migrate v2 overrides and append Undo/Redo if missing
            var migrated: [String: [CustomExpressKey]] = [:]
            for (scope, list) in legacyDecoded {
                var next = list
                if !next.contains(where: { $0.vks == [0x11, 0x5A] }) {
                    next.append(CustomExpressKey(label: "Undo", vks: [0x11, 0x5A]))
                }
                if !next.contains(where: { $0.vks == [0x11, 0x10, 0x5A] }) {
                    next.append(CustomExpressKey(label: "Redo", vks: [0x11, 0x10, 0x5A]))
                }
                migrated[scope] = next
            }
            overrides = migrated
            persist()
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(overrides) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    static func scopeKey(profileId: String, blenderMode: BlenderWorkspaceMode) -> String {
        if profileId == AppProfile.blender.rawValue {
            return "\(profileId):\(blenderMode.rawValue)"
        }
        return profileId
    }

    func keys(forProfileId profileId: String, blenderMode: BlenderWorkspaceMode) -> [CustomExpressKey] {
        let scope = Self.scopeKey(profileId: profileId, blenderMode: blenderMode)
        if let custom = overrides[scope] {
            return custom
        }
        if let builtIn = AppProfile(rawValue: profileId) {
            return Self.defaultKeys(for: builtIn, blenderMode: blenderMode)
        }
        return [
            CustomExpressKey(label: "Undo", vks: [0x11, 0x5A]),
            CustomExpressKey(label: "Redo", vks: [0x11, 0x10, 0x5A])
        ]
    }

    func setKeys(_ keys: [CustomExpressKey], forProfileId profileId: String, blenderMode: BlenderWorkspaceMode) {
        let scope = Self.scopeKey(profileId: profileId, blenderMode: blenderMode)
        overrides[scope] = keys
        persist()
    }

    func resetToDefaults(forProfileId profileId: String, blenderMode: BlenderWorkspaceMode) {
        let scope = Self.scopeKey(profileId: profileId, blenderMode: blenderMode)
        overrides.removeValue(forKey: scope)
        persist()
    }

    func removeKeys(forProfileId profileId: String) {
        let prefix = profileId
        overrides = overrides.filter { key, _ in
            key != prefix && !key.hasPrefix(prefix + ":")
        }
        persist()
    }

    static func describeCombo(_ vks: [Int]) -> String {
        vks.map { MacroKeyCatalog.label(for: $0) }.joined(separator: "+")
    }

    static func defaultKeys(for profile: AppProfile, blenderMode: BlenderWorkspaceMode) -> [CustomExpressKey] {
        let undo = CustomExpressKey(label: "Undo", vks: [0x11, 0x5A])
        let redo = CustomExpressKey(label: "Redo", vks: [0x11, 0x10, 0x5A])

        switch profile {
        case .blender:
            switch blenderMode {
            case .sculpt:
                return [
                    CustomExpressKey(label: "Méret", vks: [0x46], isModal: true),
                    CustomExpressKey(label: "Erő", vks: [0x10, 0x46], isModal: true),
                    CustomExpressKey(label: "Grab", vks: [0x47]),
                    CustomExpressKey(label: "Smooth", vks: [0x53]),
                    CustomExpressKey(label: "Clay", vks: [0x43]),
                    CustomExpressKey(label: "Mask", vks: [0x4D]),
                    CustomExpressKey(label: "Dynto", vks: [0x11, 0x44]),
                    undo, redo
                ]
            case .object:
                return [
                    CustomExpressKey(label: "Grab", vks: [0x47]),
                    CustomExpressKey(label: "Rot", vks: [0x52]),
                    CustomExpressKey(label: "Scale", vks: [0x53]),
                    CustomExpressKey(label: "Add", vks: [0x10, 0x41]),
                    CustomExpressKey(label: "Dup", vks: [0x10, 0x44]),
                    CustomExpressKey(label: "Del", vks: [0x58]),
                    CustomExpressKey(label: "Tab", vks: [0x09]),
                    undo, redo
                ]
            case .edit:
                return [
                    CustomExpressKey(label: "Extr", vks: [0x45]),
                    CustomExpressKey(label: "Inset", vks: [0x49]),
                    CustomExpressKey(label: "Bevel", vks: [0x11, 0x42]),
                    CustomExpressKey(label: "Loop", vks: [0x11, 0x52]),
                    CustomExpressKey(label: "Grab", vks: [0x47]),
                    CustomExpressKey(label: "All", vks: [0x41]),
                    CustomExpressKey(label: "Tab", vks: [0x09]),
                    undo, redo
                ]
            case .grease:
                return [
                    CustomExpressKey(label: "Méret", vks: [0x46], isModal: true),
                    CustomExpressKey(label: "Erő", vks: [0x10, 0x46], isModal: true),
                    CustomExpressKey(label: "Grab", vks: [0x47]),
                    CustomExpressKey(label: "Play", vks: [0x20]),
                    CustomExpressKey(label: "Előző", vks: [0x25]),
                    CustomExpressKey(label: "Köv", vks: [0x27]),
                    CustomExpressKey(label: "Tab", vks: [0x09]),
                    undo, redo
                ]
            }
        case .krita:
            return [
                CustomExpressKey(label: "Ecset", vks: [0x42]),
                CustomExpressKey(label: "Radír", vks: [0x45]),
                CustomExpressKey(label: "Kisebb", vks: [0xDB]),
                CustomExpressKey(label: "Nagyobb", vks: [0xDD]),
                CustomExpressKey(label: "Tükör", vks: [0x4D]),
                CustomExpressKey(label: "Töröl", vks: [0x2E]),
                CustomExpressKey(label: "Pan", vks: [0x20], isHold: true),
                undo, redo
            ]
        case .photoshop:
            return [
                CustomExpressKey(label: "Ecset", vks: [0x42]),
                CustomExpressKey(label: "Radír", vks: [0x45]),
                CustomExpressKey(label: "Kisebb", vks: [0xDB]),
                CustomExpressKey(label: "Nagyobb", vks: [0xDD]),
                CustomExpressKey(label: "Lasszó", vks: [0x4C]),
                CustomExpressKey(label: "Szín", vks: [0x58]),
                CustomExpressKey(label: "Kéz", vks: [0x20], isHold: true),
                undo, redo
            ]
        case .zbrush:
            return [
                CustomExpressKey(label: "Méret", vks: [0x53]),
                CustomExpressKey(label: "Ecset", vks: [0x42]),
                CustomExpressKey(label: "Frame", vks: [0x46]),
                CustomExpressKey(label: "Sym", vks: [0x58]),
                CustomExpressKey(label: "PolyF", vks: [0x10, 0x46]),
                CustomExpressKey(label: "Solo", vks: [0x10, 0x53]),
                CustomExpressKey(label: "Alt", vks: [0x12], isHold: true),
                undo, redo
            ]
        case .cad:
            return [
                CustomExpressKey(label: "Esc", vks: [0x1B]),
                CustomExpressKey(label: "Line", vks: [0x4C]),
                CustomExpressKey(label: "Move", vks: [0x4D]),
                CustomExpressKey(label: "Rot", vks: [0x52]),
                CustomExpressKey(label: "Trim", vks: [0x54]),
                CustomExpressKey(label: "Del", vks: [0x2E]),
                CustomExpressKey(label: "Enter", vks: [0x0D]),
                undo, redo
            ]
        }
    }
}

// MARK: - Customizable 8-Slice Radial Pie Menu

enum PieBuiltInAction: String, CaseIterable, Identifiable, Codable, Equatable {
    case undo
    case redo
    case toggleNumpad
    case toggleZen
    case toggleFingerLock
    case toggleEraser
    case toggleOrbit
    case toggleQuickKeys
    case openCrop

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .undo: return "Visszavonás (Ctrl+Z)"
        case .redo: return "Újra (Ctrl+Shift+Z)"
        case .toggleNumpad: return "Numpad / Billentyűzet"
        case .toggleZen: return "Zen mód"
        case .toggleFingerLock: return "Ujj-zár (Csak Pencil)"
        case .toggleEraser: return "Radír váltás"
        case .toggleOrbit: return "MMB / Orbit váltás"
        case .toggleQuickKeys: return "ExpressKeys mutatása/rejtése"
        case .openCrop: return "Csak vászon kivágás"
        }
    }
}

enum PieSliceAction: Codable, Equatable {
    case builtIn(PieBuiltInAction)
    case keyCombo(vks: [Int])
    case modalAdjust(vks: [Int])

    var shortDescription: String {
        switch self {
        case .builtIn(let action):
            return action.displayName
        case .keyCombo(let vks):
            return "Kombináció: \(ExpressKeyStore.describeCombo(vks))"
        case .modalAdjust(let vks):
            return "Modális húzás: \(ExpressKeyStore.describeCombo(vks))"
        }
    }
}

enum PieTintPreset: String, CaseIterable, Identifiable {
    case cyan, orange, green, purple, pink, yellow, red

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .cyan: return "Cián"
        case .orange: return "Narancs"
        case .green: return "Zöld"
        case .purple: return "Lila"
        case .pink: return "Rózsaszín"
        case .yellow: return "Sárga"
        case .red: return "Piros"
        }
    }

    var color: Color {
        switch self {
        case .cyan: return .cyan
        case .orange: return .orange
        case .green: return .green
        case .purple: return .purple
        case .pink: return .pink
        case .yellow: return .yellow
        case .red: return .red
        }
    }
}

enum PieIconCatalog {
    static let symbols: [(name: String, label: String)] = [
        ("arrow.uturn.backward", "Undo"),
        ("arrow.uturn.forward", "Redo"),
        ("circle.dashed", "Méret"),
        ("dial.medium", "Erő"),
        ("paintbrush.pointed", "Ecset"),
        ("eraser.fill", "Radír"),
        ("hand.draw", "Grab / Kéz"),
        ("wand.and.stars", "Smooth"),
        ("arrow.triangle.2.circlepath", "Forgatás"),
        ("arrow.up.left.and.arrow.down.right", "Skála"),
        ("square.on.square", "Réteg / Dup"),
        ("plus.circle", "Hozzáadás"),
        ("scissors", "Vágás / Trim"),
        ("crop", "Kivágás"),
        ("number.square", "Numpad"),
        ("eye.slash", "Zen"),
        ("hand.raised.slash.fill", "Ujj-zár"),
        ("rotate.3d", "MMB / Orbit"),
        ("sidebar.left", "ExpressKeys"),
        ("command", "Parancs")
    ]
}

struct CustomPieSlice: Identifiable, Codable, Equatable {
    var id: String
    var title: String
    var icon: String
    var tintName: String
    var action: PieSliceAction

    var color: Color {
        (PieTintPreset(rawValue: tintName) ?? .cyan).color
    }
}

final class PieMenuStore: ObservableObject {
    private static let storageKey = "customPieMenus_v1"

    @Published var overrides: [String: [CustomPieSlice]] = [:]

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([String: [CustomPieSlice]].self, from: data) {
            overrides = decoded
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(overrides) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    func slices(forProfileId profileId: String, blenderMode: BlenderWorkspaceMode) -> [CustomPieSlice] {
        let scope = ExpressKeyStore.scopeKey(profileId: profileId, blenderMode: blenderMode)
        if let custom = overrides[scope], custom.count == 8 {
            return custom
        }
        return Self.defaultSlices(forProfileId: profileId, blenderMode: blenderMode)
    }

    func setSlices(_ slices: [CustomPieSlice], forProfileId profileId: String, blenderMode: BlenderWorkspaceMode) {
        let scope = ExpressKeyStore.scopeKey(profileId: profileId, blenderMode: blenderMode)
        overrides[scope] = Array(slices.prefix(8))
        persist()
    }

    func resetToDefaults(forProfileId profileId: String, blenderMode: BlenderWorkspaceMode) {
        let scope = ExpressKeyStore.scopeKey(profileId: profileId, blenderMode: blenderMode)
        overrides.removeValue(forKey: scope)
        persist()
    }

    func removeSlices(forProfileId profileId: String) {
        let prefix = profileId
        overrides = overrides.filter { key, _ in
            key != prefix && !key.hasPrefix(prefix + ":")
        }
        persist()
    }

    static func defaultSlices(forProfileId profileId: String, blenderMode: BlenderWorkspaceMode) -> [CustomPieSlice] {
        let undo = CustomPieSlice(id: "s0", title: "Undo", icon: "arrow.uturn.backward", tintName: "cyan", action: .builtIn(.undo))
        let redo = CustomPieSlice(id: "s1", title: "Redo", icon: "arrow.uturn.forward", tintName: "cyan", action: .builtIn(.redo))
        let numpad = CustomPieSlice(id: "s6", title: "Numpad", icon: "number.square", tintName: "purple", action: .builtIn(.toggleNumpad))
        let zen = CustomPieSlice(id: "s7", title: "Zen", icon: "eye.slash", tintName: "pink", action: .builtIn(.toggleZen))

        guard let profile = AppProfile(rawValue: profileId) else {
            return [
                undo,
                redo,
                CustomPieSlice(id: "s2", title: "Radír", icon: "eraser.fill", tintName: "pink", action: .builtIn(.toggleEraser)),
                CustomPieSlice(id: "s3", title: "Ujj-zár", icon: "hand.raised.slash.fill", tintName: "orange", action: .builtIn(.toggleFingerLock)),
                CustomPieSlice(id: "s4", title: "Kivágás", icon: "crop", tintName: "green", action: .builtIn(.openCrop)),
                CustomPieSlice(id: "s5", title: "Gombok", icon: "sidebar.left", tintName: "yellow", action: .builtIn(.toggleQuickKeys)),
                numpad,
                zen
            ]
        }

        switch profile {
        case .blender:
            switch blenderMode {
            case .sculpt:
                return [
                    undo, redo,
                    CustomPieSlice(id: "s2", title: "Méret", icon: "circle.dashed", tintName: "orange", action: .modalAdjust(vks: [0x46])),
                    CustomPieSlice(id: "s3", title: "Erő", icon: "dial.medium", tintName: "orange", action: .modalAdjust(vks: [0x10, 0x46])),
                    CustomPieSlice(id: "s4", title: "Grab", icon: "hand.draw", tintName: "green", action: .keyCombo(vks: [0x47])),
                    CustomPieSlice(id: "s5", title: "Smooth", icon: "wand.and.stars", tintName: "green", action: .keyCombo(vks: [0x53])),
                    numpad, zen
                ]
            case .object:
                return [
                    undo, redo,
                    CustomPieSlice(id: "s2", title: "Grab", icon: "hand.draw", tintName: "orange", action: .keyCombo(vks: [0x47])),
                    CustomPieSlice(id: "s3", title: "Rot", icon: "arrow.triangle.2.circlepath", tintName: "orange", action: .keyCombo(vks: [0x52])),
                    CustomPieSlice(id: "s4", title: "Scale", icon: "arrow.up.left.and.arrow.down.right", tintName: "green", action: .keyCombo(vks: [0x53])),
                    CustomPieSlice(id: "s5", title: "Add", icon: "plus.circle", tintName: "green", action: .keyCombo(vks: [0x10, 0x41])),
                    numpad, zen
                ]
            case .edit:
                return [
                    undo, redo,
                    CustomPieSlice(id: "s2", title: "Extr", icon: "square.on.square", tintName: "orange", action: .keyCombo(vks: [0x45])),
                    CustomPieSlice(id: "s3", title: "Inset", icon: "crop", tintName: "orange", action: .keyCombo(vks: [0x49])),
                    CustomPieSlice(id: "s4", title: "Bevel", icon: "wand.and.stars", tintName: "green", action: .keyCombo(vks: [0x11, 0x42])),
                    CustomPieSlice(id: "s5", title: "Loop", icon: "scissors", tintName: "green", action: .keyCombo(vks: [0x11, 0x52])),
                    numpad, zen
                ]
            case .grease:
                return [
                    undo, redo,
                    CustomPieSlice(id: "s2", title: "Méret", icon: "circle.dashed", tintName: "orange", action: .modalAdjust(vks: [0x46])),
                    CustomPieSlice(id: "s3", title: "Erő", icon: "dial.medium", tintName: "orange", action: .modalAdjust(vks: [0x10, 0x46])),
                    CustomPieSlice(id: "s4", title: "Grab", icon: "hand.draw", tintName: "green", action: .keyCombo(vks: [0x47])),
                    CustomPieSlice(id: "s5", title: "Play", icon: "command", tintName: "green", action: .keyCombo(vks: [0x20])),
                    numpad, zen
                ]
            }
        case .krita:
            return [
                undo, redo,
                CustomPieSlice(id: "s2", title: "Ecset", icon: "paintbrush.pointed", tintName: "orange", action: .keyCombo(vks: [0x42])),
                CustomPieSlice(id: "s3", title: "Radír", icon: "eraser.fill", tintName: "pink", action: .keyCombo(vks: [0x45])),
                CustomPieSlice(id: "s4", title: "Kisebb", icon: "circle.dashed", tintName: "green", action: .keyCombo(vks: [0xDB])),
                CustomPieSlice(id: "s5", title: "Nagyobb", icon: "circle.dashed", tintName: "green", action: .keyCombo(vks: [0xDD])),
                CustomPieSlice(id: "s6", title: "Tükör", icon: "arrow.triangle.2.circlepath", tintName: "purple", action: .keyCombo(vks: [0x4D])),
                zen
            ]
        case .photoshop:
            return [
                undo, redo,
                CustomPieSlice(id: "s2", title: "Ecset", icon: "paintbrush.pointed", tintName: "orange", action: .keyCombo(vks: [0x42])),
                CustomPieSlice(id: "s3", title: "Radír", icon: "eraser.fill", tintName: "pink", action: .keyCombo(vks: [0x45])),
                CustomPieSlice(id: "s4", title: "Kisebb", icon: "circle.dashed", tintName: "green", action: .keyCombo(vks: [0xDB])),
                CustomPieSlice(id: "s5", title: "Nagyobb", icon: "circle.dashed", tintName: "green", action: .keyCombo(vks: [0xDD])),
                CustomPieSlice(id: "s6", title: "Lasszó", icon: "scissors", tintName: "purple", action: .keyCombo(vks: [0x4C])),
                zen
            ]
        case .zbrush:
            return [
                undo, redo,
                CustomPieSlice(id: "s2", title: "Méret", icon: "circle.dashed", tintName: "orange", action: .keyCombo(vks: [0x53])),
                CustomPieSlice(id: "s3", title: "Ecset", icon: "paintbrush.pointed", tintName: "orange", action: .keyCombo(vks: [0x42])),
                CustomPieSlice(id: "s4", title: "Frame", icon: "crop", tintName: "green", action: .keyCombo(vks: [0x46])),
                CustomPieSlice(id: "s5", title: "Sym", icon: "arrow.triangle.2.circlepath", tintName: "green", action: .keyCombo(vks: [0x58])),
                CustomPieSlice(id: "s6", title: "PolyF", icon: "square.on.square", tintName: "purple", action: .keyCombo(vks: [0x10, 0x46])),
                zen
            ]
        case .cad:
            return [
                undo, redo,
                CustomPieSlice(id: "s2", title: "Line", icon: "command", tintName: "orange", action: .keyCombo(vks: [0x4C])),
                CustomPieSlice(id: "s3", title: "Move", icon: "hand.draw", tintName: "orange", action: .keyCombo(vks: [0x4D])),
                CustomPieSlice(id: "s4", title: "Rot", icon: "arrow.triangle.2.circlepath", tintName: "green", action: .keyCombo(vks: [0x52])),
                CustomPieSlice(id: "s5", title: "Trim", icon: "scissors", tintName: "green", action: .keyCombo(vks: [0x54])),
                numpad,
                zen
            ]
        }
    }
}

enum MacroKeyCatalog {
    static let modifiers: [(name: String, vk: Int)] = [
        ("Ctrl", 0x11),
        ("Shift", 0x10),
        ("Alt", 0x12),
        ("Win", 0x5B)
    ]

    static let keys: [(name: String, vk: Int)] = {
        var items: [(String, Int)] = []
        for scalar in UnicodeScalar("A").value...UnicodeScalar("Z").value {
            items.append((String(UnicodeScalar(scalar)!), Int(scalar)))
        }
        for digit in 0...9 {
            items.append((String(digit), 0x30 + digit))
        }
        for fn in 1...12 {
            items.append(("F\(fn)", 0x6F + fn))
        }
        items.append(contentsOf: [
            ("Space", 0x20), ("Tab", 0x09), ("Esc", 0x1B), ("Enter", 0x0D),
            ("Backspace", 0x08), ("Delete", 0x2E),
            ("Bal", 0x25), ("Fel", 0x26), ("Jobb", 0x27), ("Le", 0x28),
            ("[", 0xDB), ("]", 0xDD), ("\\", 0xDC), (";", 0xBA),
            ("'", 0xDE), (",", 0xBC), (".", 0xBE), ("/", 0xBF),
            ("-", 0xBD), ("=", 0xBB), ("`", 0xC0)
        ])
        return items
    }()

    static func vk(forCharacter raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let match = keys.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return match.vk
        }
        guard let ch = trimmed.uppercased().first else { return nil }
        if let ascii = ch.asciiValue {
            if ascii >= 65 && ascii <= 90 { return Int(ascii) }
            if ascii >= 48 && ascii <= 57 { return Int(ascii) }
        }
        switch ch {
        case "[": return 0xDB
        case "]": return 0xDD
        case "\\": return 0xDC
        case ";": return 0xBA
        case "'": return 0xDE
        case ",": return 0xBC
        case ".": return 0xBE
        case "/": return 0xBF
        case "-": return 0xBD
        case "=": return 0xBB
        case "`": return 0xC0
        default: return nil
        }
    }

    static func label(for vk: Int) -> String {
        if let match = modifiers.first(where: { $0.vk == vk }) { return match.name }
        if let match = keys.first(where: { $0.vk == vk }) { return match.name }
        return String(format: "0x%02X", vk)
    }

    static func combo(ctrl: Bool, shift: Bool, alt: Bool, win: Bool, keyVk: Int) -> [Int] {
        var vks: [Int] = []
        if ctrl { vks.append(0x11) }
        if shift { vks.append(0x10) }
        if alt { vks.append(0x12) }
        if win { vks.append(0x5B) }
        vks.append(keyVk)
        return vks
    }

    static func splitCombo(_ vks: [Int]) -> (ctrl: Bool, shift: Bool, alt: Bool, win: Bool, keyVk: Int) {
        let ctrl = vks.contains(0x11)
        let shift = vks.contains(0x10)
        let alt = vks.contains(0x12)
        let win = vks.contains(0x5B)
        let modSet: Set<Int> = [0x11, 0x10, 0x12, 0x5B]
        let nonMod = vks.last(where: { !modSet.contains($0) }) ?? vks.last ?? 0x46
        return (ctrl, shift, alt, win, nonMod)
    }
}

// MARK: - 3-Point Pressure Curve Config

struct PressureCurveConfig: Codable, Equatable {
    /// Three control points in normalized `[0..1] x [0..1]` space (ordered by x).
    var p1x: Double = 0.25
    var p1y: Double = 0.25
    var p2x: Double = 0.50
    var p2y: Double = 0.50
    var p3x: Double = 0.75
    var p3y: Double = 0.75

    static let linear = PressureCurveConfig()
    static let soft = PressureCurveConfig(p1x: 0.20, p1y: 0.42, p2x: 0.50, p2y: 0.74, p3x: 0.80, p3y: 0.92)
    static let firm = PressureCurveConfig(p1x: 0.25, p1y: 0.10, p2x: 0.55, p2y: 0.30, p3x: 0.80, p3y: 0.65)

    private static let storageKey = "pressureCurve_v2"

    static func load() -> PressureCurveConfig {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(PressureCurveConfig.self, from: data) else {
            return .linear
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    var controlPoints: [CGPoint] {
        [
            CGPoint(x: 0, y: 0),
            CGPoint(x: p1x, y: p1y),
            CGPoint(x: p2x, y: p2y),
            CGPoint(x: p3x, y: p3y),
            CGPoint(x: 1, y: 1)
        ]
    }

    /// Evaluates a smooth monotonic Hermite interpolation through `(0,0), p1, p2, p3, (1,1)`.
    func evaluate(_ rawInput: CGFloat) -> CGFloat {
        let x = max(0.0, min(1.0, Double(rawInput)))
        let pts: [(Double, Double)] = [
            (0.0, 0.0),
            (max(0.05, min(0.45, p1x)), max(0.0, min(1.0, p1y))),
            (max(0.25, min(0.75, p2x)), max(0.0, min(1.0, p2y))),
            (max(0.55, min(0.95, p3x)), max(0.0, min(1.0, p3y))),
            (1.0, 1.0)
        ].sorted { $0.0 < $1.0 }

        var seg = 0
        for i in 0..<(pts.count - 1) {
            if x >= pts[i].0 && x <= pts[i + 1].0 {
                seg = i
                break
            }
        }

        let x0 = pts[seg].0
        let y0 = pts[seg].1
        let x1 = pts[seg + 1].0
        let y1 = pts[seg + 1].1
        let dx = max(1e-6, x1 - x0)
        let t = (x - x0) / dx

        let m0: Double = seg == 0
            ? (y1 - y0) / dx
            : 0.5 * ((y1 - y0) / dx + (y0 - pts[seg - 1].1) / max(1e-6, x0 - pts[seg - 1].0))
        let m1: Double = seg + 2 >= pts.count
            ? (y1 - y0) / dx
            : 0.5 * ((y1 - y0) / dx + (pts[seg + 2].1 - y1) / max(1e-6, pts[seg + 2].0 - x1))

        let t2 = t * t
        let t3 = t2 * t
        let h00 = 2 * t3 - 3 * t2 + 1
        let h10 = t3 - 2 * t2 + t
        let h01 = -2 * t3 + 3 * t2
        let h11 = t3 - t2

        let y = h00 * y0 + h10 * dx * m0 + h01 * y1 + h11 * dx * m1
        return CGFloat(max(0.001, min(1.0, y)))
    }
}

// MARK: - v2.0 Binary Pen Frame Encoder (0x10, 24 bytes/sample)

struct BinaryPenSample {
    /// 0=hover, 1=down, 2=move, 3=up, 4=leave
    let state: UInt8
    /// bit0=eraser, bit1=barrelBtn, bit2=isFinger
    let flags: UInt8
    let monitor: UInt8
    let nx: Float32
    let ny: Float32
    let pressure: Float32
    /// degrees * 100 (-9000...9000)
    let tiltX: Int16
    /// degrees * 100 (-9000...9000)
    let tiltY: Int16
    /// degrees * 10 (0...3599)
    let twist: UInt16
    let deltaMs: UInt16

    static func encodeBatch(_ samples: [BinaryPenSample]) -> Data {
        let count = min(32, samples.count)
        var data = Data(capacity: 2 + count * 24)
        data.append(0x10)
        data.append(UInt8(count))

        for i in 0..<count {
            let s = samples[i]
            data.append(s.state)
            data.append(s.flags)
            data.append(s.monitor)
            data.append(0) // reserved

            var nxBits = s.nx.bitPattern.littleEndian
            var nyBits = s.ny.bitPattern.littleEndian
            var pBits = s.pressure.bitPattern.littleEndian
            var tx = s.tiltX.littleEndian
            var ty = s.tiltY.littleEndian
            var tw = s.twist.littleEndian
            var dm = s.deltaMs.littleEndian

            withUnsafeBytes(of: &nxBits) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &nyBits) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &pBits) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &tx) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &ty) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &tw) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &dm) { data.append(contentsOf: $0) }
        }
        return data
    }
}
