import AppKit
import CoreImage
import Observation
import Security
import MyteamCore
import MyteamDesktop

/// `/desktop`: one paired computer's live screen beside a chat with a local model that operates it.
/// The model runs on the owner's own GPU; Myteam executes every input itself and the owner can take over.
@MainActor @Observable final class RemoteDesktopMode {
    let session: DesktopSession
    private(set) var profile: DesktopProfile?
    private(set) var agent: RemoteOperator?
    private(set) var setupError: String?
    var speak = UserDefaults.standard.bool(forKey: Settings.speak) {
        didSet { UserDefaults.standard.set(speak, forKey: Settings.speak); if !speak { voice.stop() } }
    }
    @ObservationIgnored private let voice = OperatorVoice()
    @ObservationIgnored private var spoken = Set<UUID>()
    /// Benchmarks and checks: replaces the network model and never connects.
    @ObservationIgnored static var stand: (@MainActor () -> any OperatorModel)?

    enum Settings {
        static let endpoint = "myteam.operator.endpoint"
        static let model = "myteam.operator.model"
        static let speak = "myteam.operator.speak"
        static let defaultEndpoint = "http://127.0.0.1:8000/v1"
        static let defaultModel = "holo4-35b-a3b"
        static var endpointValue: String { UserDefaults.standard.string(forKey: endpoint) ?? defaultEndpoint }
        static var modelValue: String { UserDefaults.standard.string(forKey: model) ?? defaultModel }
    }

    init(session: DesktopSession = DesktopSession()) { self.session = session }

    /// `/desktop`, `/desktop 4090`. Nil when the draft is something else.
    static func command(_ draft: String) -> String? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.lowercased() == "/desktop" || text.lowercased().hasPrefix("/desktop ") else { return nil }
        return String(text.dropFirst(8)).trimmingCharacters(in: .whitespaces)
    }

    static var profiles: [DesktopProfile] {
        DesktopPanel.fixture ?? UserDefaults.standard.data(forKey: "myteam.desktop.profiles.v1")
            .flatMap { try? JSONDecoder().decode([DesktopProfile].self, from: $0) } ?? []
    }
    static func paired(_ profile: DesktopProfile) -> Bool {
        DesktopPanel.fixture != nil ? profile.os != nil : DesktopPairingFlow.isPaired(profile)
    }
    /// The one computer a query names, or nil to show the picker.
    static func match(_ query: String, in list: [DesktopProfile]) -> DesktopProfile? {
        let usable = list.filter(paired)
        guard !query.isEmpty else { return usable.count == 1 ? usable.first : nil }
        let hits = usable.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.host == query }
        return hits.count == 1 ? hits.first : nil
    }

    func open(_ chosen: DesktopProfile) {
        close()
        profile = chosen
        setupError = nil
        if Self.stand == nil { session.reconnect(chosen, mode: .automatic, localPointer: false) }
        start()
    }

    /// A fresh operator with the current model settings. Earlier entries stay in the log folder.
    func start() {
        guard let profile else { return }
        let model: any OperatorModel
        if let stand = Self.stand { model = stand() } else {
            do { model = try LocalOperatorModel(base: Settings.endpointValue, model: Settings.modelValue,
                                               token: OperatorToken.load(Settings.endpointValue)) }
            catch { setupError = error.localizedDescription; agent = nil; return }
        }
        setupError = nil
        let session = self.session
        let next = RemoteOperator(model: model, logFolder: Self.stand == nil ? Self.logFolder(profile) : nil,
                                  capture: { await OperatorCapture.frame(session, box: $0) },
                                  send: { Self.stand != nil || session.operatorSend($0) },
                                  blocker: { Self.stand != nil ? nil : session.operatorBlocker })
        agent?.stop()
        agent = next
        session.ownerTouched = { [weak self, weak session] in
            self?.agent?.takeover()
            session?.takeControl()
        }
    }

    func takeOver() {
        agent?.takeover()
        session.takeControl()
    }
    func resume() {
        session.releaseControl()
        agent?.resume()
    }
    func close() {
        agent?.stop()
        agent = nil
        voice.stop()
        session.ownerTouched = nil
        session.disconnect()
        profile = nil
    }

    /// Reads new model remarks aloud with the Mac's own voice when the owner turned it on.
    func speakNew() {
        guard speak, let entries = agent?.entries else { return }
        for entry in entries where !spoken.contains(entry.id) {
            spoken.insert(entry.id)
            if case .say(let text) = entry.kind { voice.say(text) }
        }
    }

    static func logFolder(_ profile: DesktopProfile) -> URL {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let name = String(profile.id.uuidString.prefix(8))
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Myteam/Remote Operator/\(name)/\(stamp)", isDirectory: true)
    }
}

/// Speech for the operator's short remarks. Local voice, no network.
/// Created on first use: loading the speech engine costs hundreds of milliseconds.
final class OperatorVoice {
    private var synth: NSSpeechSynthesizer?
    func say(_ text: String) {
        let voice = synth ?? NSSpeechSynthesizer()
        synth = voice
        if voice.isSpeaking { voice.stopSpeaking() }
        voice.startSpeaking(text)
    }
    func stop() { synth?.stopSpeaking() }
}

enum OperatorCapture {
    static let longEdge: CGFloat = 1920
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// The newest frame as a JPEG no larger than 1920 px on the long edge: at 1280 a 4K screen's terminal text is unreadable.
    /// With a box, a crop of it scaled up to 1920 px (at most 4x) so small text is legible.
    @MainActor static func frame(_ session: DesktopSession, box: OperatorBox? = nil) async -> OperatorFrame? {
        if let stand = standFrame { return stand }
        let image: CIImage
        let width: Int, height: Int
        if let surface = session.latestVideo {
            image = CIImage(cvPixelBuffer: surface.buffer)
            width = surface.width
            height = surface.height
        } else if case .bitmap(let bitmap)? = session.frame {
            guard let provider = CGDataProvider(data: bitmap.pixels as CFData),
                  let cg = CGImage(width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                   bytesPerRow: bitmap.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
            image = CIImage(cgImage: cg)
            width = bitmap.width
            height = bitmap.height
        } else { return nil }
        let jpeg = await Task.detached(priority: .userInitiated) { box.map { encode(crop(image, $0), upTo: 4) } ?? encode(image) }.value
        return jpeg.map { OperatorFrame(jpeg: $0, width: width, height: height, box: box) }
    }

    /// The box (0...1000, origin top left) cut out of the image, moved to the origin. Core Image's origin is bottom left.
    nonisolated static func crop(_ image: CIImage, _ box: OperatorBox) -> CIImage {
        let w = image.extent.width, h = image.extent.height
        let rect = CGRect(x: image.extent.minX + CGFloat(box.x) / 1000 * w, y: image.extent.minY + (1 - CGFloat(box.toY) / 1000) * h,
                          width: CGFloat(box.toX - box.x) / 1000 * w, height: CGFloat(box.toY - box.y) / 1000 * h).integral
        let cut = image.cropped(to: rect)
        return cut.transformed(by: CGAffineTransform(translationX: -cut.extent.minX, y: -cut.extent.minY))
    }

    nonisolated static func encode(_ image: CIImage, upTo limit: CGFloat = 1) -> Data? {
        let scale = min(limit, longEdge / max(image.extent.width, image.extent.height))
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return context.jpegRepresentation(of: scaled, colorSpace: CGColorSpaceCreateDeviceRGB(),
                                          options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.7])
    }
    /// Checks only: a synthetic frame instead of the remote screen.
    @MainActor static var standFrame: OperatorFrame?
}

/// Optional access token for the owner's own model server (for example vLLM `--api-key`).
/// Entered by the owner in Myteam and kept in the login Keychain; never a paid service key.
enum OperatorToken {
    private static let service = "Myteam Remote Operator"
    private static func account(_ endpoint: String) -> String { URL(string: endpoint)?.host ?? endpoint }

    static func load(_ endpoint: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account(endpoint), kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func save(_ token: String, for endpoint: String) throws {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account(endpoint)]
        SecItemDelete(base as CFDictionary)
        guard !token.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(token.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw ClientError("无法保存到钥匙串（\(status)）。") }
    }
}
