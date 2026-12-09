import Foundation
import SheetAgent
import StoreKit

/// Where the assistant's server is, and whether this copy of the app can use it.
enum AssistantConfig {
    static let production = URL(string: "https://sheets.ayllonlabs.com/api/v1")!

    /// The server's address. For development it can point at the emulators:
    /// `-AssistantAPI http://127.0.0.1:5001/demo-lean-sheets/us-central1/api/api/v1` on the command line (see the README).
    static var base: URL {
        if let text = UserDefaults.standard.string(forKey: "AssistantAPI"), let url = URL(string: text), url.host != nil { return url }
        return production
    }

    /// The emulators run on this Mac and have no App Store to ask, so a made-up install stands in there.
    static var isLocal: Bool { ["127.0.0.1", "localhost"].contains(base.host ?? "") }

    /// The copy from the Mac App Store is sandboxed, and only it has the App Store's record of its download,
    /// which is what questions are counted against.
    static var isFromAppStore: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil || NSHomeDirectory().contains("/Library/Containers/")
    }

    static var isOffered: Bool { isFromAppStore || isLocal }

    /// Whether the person has agreed, once, to cells being sent off this Mac to answer their questions.
    static var hasConsent: Bool {
        get { UserDefaults.standard.bool(forKey: "AssistantConsent") }
        set { UserDefaults.standard.set(newValue, forKey: "AssistantConsent") }
    }
}

/// Requests to the server over HTTPS. Nothing is cached or kept: answers hold a person's cells.
struct WebTransport: AssistantTransport {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        // The server gives up on a step at 60 seconds.
        config.timeoutIntervalForRequest = 65
        return URLSession(configuration: config)
    }()

    func post(_ path: String, body: Data) async throws -> (status: Int, body: Data) {
        var request = URLRequest(url: AssistantConfig.base.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        do {
            let (data, response) = try await WebTransport.session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw AssistantFailure.invalidResponse }
            return (http.statusCode, data)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw AssistantFailure.offline
        }
    }
}

/// The App Store's signed record of this install. There are no accounts: the id inside it is what the server
/// counts questions against.
enum Install {
    static func record(refresh: Bool) async throws -> String {
        if AssistantConfig.isLocal { return "dev:local" }
        do {
            // Refreshing asks the App Store for a newly signed record, and may ask the person to sign in.
            let result = refresh ? try await AppTransaction.refresh() : try await AppTransaction.shared
            // Sent whether or not this Mac could check it: the server checks it against Apple's certificates.
            return result.jwsRepresentation
        } catch {
            throw AssistantFailure.server(code: "unverified", left: nil)
        }
    }
}

extension Notification.Name {
    /// Posted when the number of questions left changed outside a question (a purchase arrived). The object is
    /// the new `QuestionsLeft`.
    static let questionsLeftChanged = Notification.Name("LeanSheetsQuestionsLeftChanged")
}

/// A pack as it's offered: what the server says it's worth, at the App Store's price.
struct PackOffer {
    var pack: QuestionPack
    var price: String
}

enum PurchaseOutcome {
    /// Bought and added. Every window hears of it through `questionsLeftChanged`.
    case added
    case cancelled
    /// Waiting on someone else (Ask to Buy, or the bank). The questions arrive when it's approved.
    case pending
}

/// Where packs of questions are bought. The App Store in the app; a stand-in in tests.
@MainActor
protocol QuestionSelling: AnyObject {
    /// Starts listening for purchases that arrive on their own, and sends any the server hasn't heard of.
    func start()
    /// The packs on sale with their prices, cheapest first. Empty when the store can't be reached.
    func offers(for packs: [QuestionPack]) async -> [PackOffer]
    func buy(_ pack: QuestionPack) async throws -> PurchaseOutcome
}

/// Buying questions. The App Store sells a pack and signs a record of the purchase; the server checks that
/// record and adds the questions. A purchase is only marked finished once the server has it, so one that was
/// paid for and then interrupted is sent again the next time the app looks.
@MainActor
final class QuestionStore: QuestionSelling {
    static let shared = QuestionStore()

    /// A conversation used only to tell the server about purchases.
    private let account = AssistantSession(transport: WebTransport(), record: Install.record)
    private var listening: Task<Void, Never>?
    private var products: [String: Product] = [:]

    func offers(for packs: [QuestionPack]) async -> [PackOffer] {
        guard !packs.isEmpty, let found = try? await Product.products(for: packs.map(\.product)) else { return [] }
        for product in found { products[product.id] = product }
        return packs.compactMap { pack in products[pack.product].map { (pack, $0) } }
            .sorted { $0.1.price < $1.1.price }
            .map { PackOffer(pack: $0.0, price: $0.1.displayPrice) }
    }

    func buy(_ pack: QuestionPack) async throws -> PurchaseOutcome {
        guard let product = products[pack.product] else { return .cancelled }
        switch try await product.purchase() {
        case .success(let result):
            try await deliver(result)
            return .added
        case .pending: return .pending
        case .userCancelled: return .cancelled
        @unknown default: return .cancelled
        }
    }

    func start() {
        guard listening == nil, AssistantConfig.isFromAppStore else { return }
        listening = Task { [weak self] in
            for await result in Transaction.unfinished { try? await self?.deliver(result) }
            for await result in Transaction.updates { try? await self?.deliver(result) }
        }
    }

    private func deliver(_ result: VerificationResult<Transaction>) async throws {
        let left = try await account.credit(transaction: result.jwsRepresentation)
        // The server has added the questions (once, however often it's told), so the App Store can stop offering it back.
        await result.unsafePayloadValue.finish()
        NotificationCenter.default.post(name: .questionsLeftChanged, object: left)
    }
}
