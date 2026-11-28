import Foundation
import UIKit

/// Tier three of the card reader: a full vision model, over the network.
///
/// Reached only when both on-device tiers have already failed, which in practice
/// means the details are not selectable text at all — a photographed or embossed
/// physical card, a stylised font, a screenshot of a screenshot, or a heavy
/// background the recognizer cannot separate glyphs from. A large vision model is
/// markedly better at those than anything that runs locally.
///
/// This is the only part of the feature that sends anything off the phone, so the
/// pill says so whenever this tier is used rather than doing it silently.
nonisolated enum CloudVisionCardExtractor {
    /// Chosen for optical character recognition quality on difficult images.
    private static let model = "google/gemini-3-flash"

    /// Comfortably inside the gateway's 4.5 MB request ceiling once base64
    /// encoding adds its third and the JSON envelope adds more.
    private static let maximumImageBytes = 2_600_000

    /// Long-edge and quality pairs tried in order until one fits the budget.
    private static let resizeLadder: [(maxEdge: CGFloat, quality: CGFloat)] = [
        (1600, 0.82), (1280, 0.80), (1024, 0.76), (832, 0.72), (640, 0.68),
    ]

    /// A tight ceiling: this tier is already the slow path, and the chain behind
    /// it is spending a background budget that does not renew.
    private static let requestTimeout: TimeInterval = 20

    /// What the model is asked to return, kept rigid so parsing cannot drift.
    private nonisolated struct VisionCardResponse: Decodable {
        let number: String?
        let expiryMonth: String?
        let expiryYear: String?
        let securityCode: String?
    }

    /// Whether this build has an endpoint and key to send anything to.
    ///
    /// Read by the settings screen: with nothing configured, the switch that turns
    /// this tier off controls a tier that could never have run, and offering a live
    /// control for it would be theatre.
    @MainActor
    static var isConfigured: Bool { Settings.current != nil }

    static func extract(imageData: Data) async -> ParsedCardLine? {
        // Read on the main actor and carry the values down. `Config` is generated at
        // build time and picks up the project's default main-actor isolation, so it
        // cannot be touched from this nonisolated network path directly.
        guard let settings = await MainActor.run(body: { Settings.current }) else { return nil }
        let endpoint = settings.endpoint
        let key = settings.key
        guard let payload = encodedImage(from: imageData) else { return nil }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        let instruction = """
        Read the payment card details from this screenshot.

        Reply with a single JSON object and nothing else, in exactly this shape:
        {"number":"","expiryMonth":"","expiryYear":"","securityCode":""}

        Rules:
        - number: the card number, digits only, no spaces or dashes, 13 to 19 digits.
        - expiryMonth: two digits, 01 to 12. expiryYear: two digits, e.g. 28.
        - securityCode: the 3 or 4 digit code, often labelled CVV, CVC or CSC.
        - Use an empty string for anything genuinely not visible.
        - DO NOT guess, infer or invent any value. DO NOT return a phone number, \
        reference number, account number or date as the card number.
        """

        let body: [String: Any] = [
            "model": model,
            "temperature": 0,
            "messages": [
                [
                    "role": "user",
                    "content": [
                        ["type": "text", "text": instruction],
                        [
                            "type": "image_url",
                            "image_url": ["url": "data:image/jpeg;base64,\(payload)"],
                        ],
                    ],
                ]
            ],
        ]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let session = try await NetworkController.authorizedSession()
            let (data, response) = try await session.data(for: request)

            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                // Deliberately not logging the body: it can echo the prompt, and
                // the prompt travels with an image of the user's screen.
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                ScreenCheckLog.warning("Cloud vision tier returned HTTP \(status)")
                return nil
            }
            return assemble(from: data)
        } catch {
            ScreenCheckLog.warning("Cloud vision tier unavailable: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Response

    private static func assemble(from data: Data) -> ParsedCardLine? {
        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = root["choices"] as? [[String: Any]],
            let message = choices.first?["message"] as? [String: Any],
            let content = message["content"] as? String
        else { return nil }

        guard let decoded = decodeJSONObject(in: content) else { return nil }

        let number = (decoded.number ?? "").filter(\.isNumber)
        let month = CardLineParser.twoDigit(decoded.expiryMonth ?? "")
        let year = CardLineParser.twoDigit(decoded.expiryYear ?? "")
        let cvv = (decoded.securityCode ?? "").filter(\.isNumber)

        guard number.count >= 13, number.count <= 19 else { return nil }
        guard cvv.count == 3 || cvv.count == 4 else { return nil }
        guard let monthValue = Int(month), (1...12).contains(monthValue) else { return nil }
        guard year != "00" else { return nil }

        // Reassembled through the app's own parser rather than trusted directly,
        // exactly as the on-device tier does.
        return CardLineParser.card(in: "\(number)|\(month)|\(year)|\(cvv)", requireLuhn: false)
    }

    /// Pulls the JSON object out of a reply that may be wrapped in prose or fences.
    private static func decodeJSONObject(in content: String) -> VisionCardResponse? {
        guard
            let start = content.firstIndex(of: "{"),
            let end = content.lastIndex(of: "}"),
            start < end
        else { return nil }
        let slice = String(content[start...end])
        guard let data = slice.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(VisionCardResponse.self, from: data)
    }

    // MARK: - Image budget

    /// Re-encodes the screenshot down to something the gateway will accept.
    ///
    /// A byte budget rather than one fixed resize: a dense screenshot at 1280px can
    /// still blow the limit, and being rejected at the edge would waste the whole
    /// round trip at the point the chain can least afford it.
    private static func encodedImage(from data: Data) -> String? {
        guard let image = UIImage(data: data) else { return nil }

        if data.count <= maximumImageBytes, let jpeg = image.jpegData(compressionQuality: 0.85),
           jpeg.count <= maximumImageBytes {
            return jpeg.base64EncodedString()
        }

        for step in resizeLadder {
            guard let resized = image.scaled(toLongestEdge: step.maxEdge),
                  let jpeg = resized.jpegData(compressionQuality: step.quality) else { continue }
            if jpeg.count <= maximumImageBytes {
                return jpeg.base64EncodedString()
            }
        }
        return nil
    }

    // MARK: - Configuration

    /// The endpoint and key this tier needs, resolved together.
    ///
    /// Both values come from `Config`, which is main-actor isolated, so they are
    /// gathered in one hop rather than reaching across the boundary twice.
    private nonisolated struct Settings: Sendable {
        let endpoint: URL
        let key: String

        @MainActor
        static var current: Settings? {
            let base = Config.EXPO_PUBLIC_TOOLKIT_URL
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !base.isEmpty else { return nil }
            let normalised = base.hasSuffix("/") ? String(base.dropLast()) : base
            guard let url = URL(string: "\(normalised)/v2/vercel/v1/chat/completions") else {
                return nil
            }

            let key = Config.EXPO_PUBLIC_RORK_TOOLKIT_SECRET_KEY
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return nil }

            return Settings(endpoint: url, key: key)
        }
    }
}

private extension UIImage {
    /// Proportionally scales so the longest edge is at most `edge`.
    ///
    /// `nonisolated` because the resize ladder runs on the networking path, away
    /// from the main actor.
    nonisolated func scaled(toLongestEdge edge: CGFloat) -> UIImage? {
        let longest = max(size.width, size.height)
        guard longest > edge, longest > 0 else { return self }
        let scale = edge / longest
        let target = CGSize(width: size.width * scale, height: size.height * scale)

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
