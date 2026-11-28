import Foundation

/// The short list of identities strong enough to carry a payment.
///
/// The full catalogue exists to give a run variety. This list exists for the
/// opposite reason: when real card details are about to be typed into a
/// payment page, variety is worth nothing and correlation is worth everything.
///
/// A payment page is the most heavily fingerprinted page the app ever visits.
/// It does not just read the header — it reads the engine's own behaviour and
/// checks it against everything the header claimed. So the bar here is not
/// "believable", it is **true**: only identities where every signal a page can
/// read is not merely consistent but actually correct for the engine doing the
/// rendering.
///
/// That rules out most of the catalogue, and deliberately so. A Chrome-on-
/// Windows identity has every readable signal in agreement, which is enough to
/// browse as, but the engine underneath is still WebKit — and a payment
/// processor is exactly the sort of visitor that looks. An iPhone identity
/// rendered by an iPhone has nothing to catch.
nonisolated enum BrowserFingerprintShortlist {

    /// Why one identity is strong enough for a payment.
    ///
    /// Returned rather than a bare Bool so a rejection can say what was wrong,
    /// and so the rule is exercised in tests case by case.
    struct Judgement: Equatable, Sendable {
        let isStrong: Bool
        let reasons: [String]
    }

    /// Judges one catalogue entry.
    ///
    /// Four gates, in order of how badly failing each one gives the session
    /// away.
    static func judge(_ device: BrowserDevice) -> Judgement {
        var reasons: [String] = []

        // 1. The catalogue's own honesty check. Anything it flags is a
        // combination that exists nowhere in the world, which is a fingerprint
        // rather than a crowd.
        let contradictions = BrowserDeviceCatalogue.inconsistencies(in: device)
        reasons.append(contentsOf: contradictions)

        // 2. The engine has to really be the one named. This is the gate that
        // removes every non-Apple identity, and it is the whole point of the
        // list: the app draws with WebKit, so only a WebKit claim is true all
        // the way down.
        if device.engineTruth != .native {
            reasons.append("the engine underneath is WebKit, not the one the header names")
        }

        // 3. Nothing may be left unstated. A signal a page reads as undefined
        // where the claimed device would answer is a gap, and gaps correlate
        // with automation far more strongly than any single wrong value.
        if device.browserVersion.isEmpty {
            reasons.append("the browser version is unstated")
        }
        if device.vendorString.isEmpty {
            reasons.append("navigator.vendor is unstated")
        }
        if device.form.isTouch, device.maxTouchPoints < 5 {
            reasons.append("a touch device that reports fewer than five touch points")
        }

        // 4. The values a page reads have to be ones real hardware returns,
        // not merely ones inside a plausible range. WebKit answers the core
        // count with 4 or 8 and nothing else; memory is reported in a fixed
        // set of steps.
        if device.cores != 4, device.cores != 8, device.cores != 10,
           device.cores != 12, device.cores != 14, device.cores != 16 {
            reasons.append("a processor count no browser reports")
        }
        if ![0.25, 0.5, 1, 2, 4, 8].contains(device.memoryGB) {
            reasons.append("a memory figure outside the steps browsers report")
        }

        return Judgement(isStrong: reasons.isEmpty, reasons: reasons)
    }

    /// Every identity strong enough to carry a payment, in catalogue order.
    ///
    /// Catalogue order is already crowd order — the entries most likely to be
    /// indistinguishable from a stranger come first — so the head of this list
    /// is both the truest and the most ordinary, which is the pair of
    /// properties a payment wants.
    static let strongest: [BrowserDevice] = BrowserDeviceCatalogue.all.filter { judge($0).isStrong }

    /// The identity a payment should use when nothing else is specified.
    ///
    /// Falls back to the catalogue's own fallback only if the shortlist is
    /// somehow empty, which a test prevents.
    static var preferred: BrowserDevice { strongest.first ?? BrowserDeviceCatalogue.fallback }

    /// A payment identity for one attempt.
    ///
    /// Walks the shortlist rather than picking at random, so two attempts in a
    /// row are never the same identity and the sequence is reproducible from
    /// the attempt number alone.
    static func identity(forAttempt attempt: Int) -> BrowserIdentityAssignment {
        guard !strongest.isEmpty else {
            return BrowserIdentityAssignment(device: BrowserDeviceCatalogue.fallback)
        }
        let index = ((attempt % strongest.count) + strongest.count) % strongest.count
        return BrowserIdentityAssignment(device: strongest[index])
    }

    /// True when this identity is one a payment may be sent under.
    ///
    /// `thisDevice` and a pasted custom header both answer false: neither can
    /// be checked for agreement, and an unverifiable identity is exactly the
    /// thing this list exists to keep away from a card.
    static func isPaymentGrade(_ assignment: BrowserIdentityAssignment) -> Bool {
        guard let device = assignment.device else { return false }
        return judge(device).isStrong
    }
}
