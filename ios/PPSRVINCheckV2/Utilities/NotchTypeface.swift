import CoreText
import SwiftUI
import UIKit

/// The three bundled display faces the notch styles are set in.
///
/// Registered at runtime with Core Text rather than declared in `UIAppFonts`.
/// The app and the widget extension are separate bundles, each carrying its own
/// copy of the files, and runtime registration is the one mechanism that behaves
/// identically in both: a font declared in a widget extension's Info.plist is easy
/// to get silently wrong and impossible to notice until a pill renders in the
/// system face on a real device, long after it looked right in a preview.
///
/// Each face is subset to the characters these pills actually draw, frozen to a
/// single weight so no variable axis has to be resolved at draw time, and renamed.
/// The rename is not cosmetic. The OFL forbids shipping a modified face under its
/// original name, and an app-private name also means a face of the same name
/// already registered on the device cannot quietly win the lookup and leave the
/// pills set in something that is not ours.
nonisolated enum NotchTypeface {
    /// One bundled face: its file, its resolved name, and its measured metrics.
    struct Face: Sendable {
        /// Resource base name, without extension.
        let resource: String
        /// PostScript name to ask the font system for.
        let postScriptName: String
        /// Advance of one figure, as a fraction of the point size.
        ///
        /// Every bundled face draws figures at a single advance — the board face
        /// was made tabular for exactly this reason — so a card number's width is
        /// this number times its length, not an estimate.
        let digitAdvance: CGFloat
        /// Advance of the widest character these pills draw.
        let widestAdvance: CGFloat
        /// Cap height, as a fraction of the point size. What "as tall as it fits"
        /// actually means for lettering that is drawn in figures and capitals.
        let capHeight: CGFloat
        /// Distance from the top of the ascent to the bottom of the descent.
        /// The height one line of this face occupies before any extra leading.
        let lineHeight: CGFloat

        /// How much ink one character of this face puts on the strip, per point.
        ///
        /// The honest way to compare two faces. Point size is not comparable
        /// across faces — a 16-point VT320 capital is visibly smaller than a
        /// 16-point board capital, because the cap fills a different share of the
        /// em. This is the number that answers "which style draws the card
        /// largest", and it is deliberately the ratio the size rule is judged on
        /// rather than the point size it happens to reach.
        var inkPerWidth: CGFloat { capHeight / digitAdvance }
    }

    /// VT320 console lettering. Square, narrow, entirely monospaced.
    static let terminal = Face(
        resource: "PPSRTerminal",
        postScriptName: "PPSRTerminal-Regular",
        digitAdvance: 0.4,
        widestAdvance: 0.4,
        capHeight: 0.56,
        lineHeight: 1.0
    )

    /// Dot-matrix lettering. Monospaced, and the widest of the three.
    static let dotMatrix = Face(
        resource: "PPSRDotMatrix",
        postScriptName: "PPSRDotMatrix-Black",
        digitAdvance: 0.6,
        widestAdvance: 0.6,
        capHeight: 0.7,
        lineHeight: 1.2
    )

    /// Split-flap board lettering. Tall and narrow, with tabular figures.
    ///
    /// Its capitals are wider than its figures — unlike the two monospaced faces —
    /// which is why `widestAdvance` is tracked separately. Card numbers measure
    /// against the figure advance; lines that can contain letters measure against
    /// the wider one.
    /// Its line box is retuned rather than inherited. Oswald ships an
    /// ascent-to-descent of 1.482 em against a 0.81 cap — right for headlines,
    /// pathological in a 33-point sliver, where it made the face with the
    /// narrowest figures come out *smallest* in every stacked look. The pills draw
    /// capitals, figures and a few marks, none of which reach that far, so the box
    /// was tightened in the font file to fit what is actually drawn.
    static let board = Face(
        resource: "PPSRBoard",
        postScriptName: "PPSRBoard-SemiBold",
        digitAdvance: 0.543,
        widestAdvance: 1.047,
        capHeight: 0.81,
        lineHeight: 1.10
    )

    /// The system face, described in the same terms so callers can measure any
    /// style through one type. Figures in San Francisco are tabular by design.
    static let system = Face(
        resource: "",
        postScriptName: "",
        digitAdvance: 0.6,
        widestAdvance: 0.72,
        capHeight: 0.72,
        lineHeight: 1.2
    )

    static let all: [Face] = [terminal, dotMatrix, board]

    /// Runs once per process, the first time any face is asked for.
    private static let didRegister: Bool = {
        all.map { register($0.resource) }.allSatisfy { $0 }
    }()

    /// A bundled face at a fixed size.
    ///
    /// Fixed rather than scaled: these layouts are tight enough that Dynamic Type
    /// would push lettering out of the island, and the system already refuses to
    /// scale a Live Activity beyond its fixed height.
    static func font(_ face: Face, _ size: CGFloat) -> Font {
        _ = didRegister
        return .custom(face.postScriptName, fixedSize: size)
    }

    /// The VT320 terminal face at a fixed size.
    static func terminal(_ size: CGFloat) -> Font { font(terminal, size) }

    /// The dot-matrix face at a fixed size.
    static func dotMatrix(_ size: CGFloat) -> Font { font(dotMatrix, size) }

    /// The split-flap board face at a fixed size.
    static func board(_ size: CGFloat) -> Font { font(board, size) }

    /// True once every bundled face is available to this process.
    ///
    /// Exposed so the picker can say so plainly instead of leaving a silent
    /// fallback to the system face looking like a design choice.
    ///
    /// Asked of the font system rather than of the registration call: registering a
    /// face that is already registered is reported as a failure, so trusting that
    /// return value raised a "display faces did not load" warning about faces that
    /// had loaded perfectly well. What matters is whether the name resolves now.
    static var isAvailable: Bool {
        missingFaces.isEmpty
    }

    /// The names of any bundled faces this process could not resolve.
    ///
    /// Named rather than counted so a failure says which face is missing. The
    /// faces were absent from the bundle entirely for a long time and a boolean
    /// was not enough to notice.
    static var missingFaces: [String] {
        _ = didRegister
        return all
            .filter { UIFont(name: $0.postScriptName, size: 12) == nil }
            .map(\.postScriptName)
    }

    /// What the font itself reports for a face, for checking the measured
    /// constants above against reality rather than trusting them.
    ///
    /// Returns `nil` when the face is not registered, which is itself the answer.
    static func measured(_ face: Face) -> Face? {
        _ = didRegister
        guard let font = UIFont(name: face.postScriptName, size: 100) else { return nil }
        let digit = ("0" as NSString).size(withAttributes: [.font: font]).width / 100
        let widest = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 /-.:".reduce(CGFloat.zero) {
            max($0, (String($1) as NSString).size(withAttributes: [.font: font]).width / 100)
        }
        return Face(
            resource: face.resource,
            postScriptName: face.postScriptName,
            digitAdvance: digit,
            widestAdvance: widest,
            capHeight: font.capHeight / 100,
            lineHeight: (font.ascender - font.descender) / 100
        )
    }

    /// Whether one particular face resolved.
    ///
    /// Separate from `missingFaces` so a caller can ask about the single style it
    /// is drawing rather than about all of them at once.
    static func isAvailable(_ face: Face) -> Bool {
        _ = didRegister
        return UIFont(name: face.postScriptName, size: 12) != nil
    }

    private static func register(_ resource: String) -> Bool {
        guard let url = fontURL(resource) else { return false }
        var error: Unmanaged<CFError>?
        let didSucceed = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
        // Already-registered is reported as a failure on a warm relaunch of the
        // extension, which is not a problem worth propagating.
        error?.release()
        return didSucceed
    }

    /// Looks for the file at the bundle root first, then in a `Fonts` subdirectory.
    ///
    /// Synchronized folders normally flatten resources into the bundle root, but the
    /// subdirectory lookup costs nothing and saves the styles from failing silently
    /// if that ever changes.
    private static func fontURL(_ resource: String) -> URL? {
        if let url = Bundle.main.url(forResource: resource, withExtension: "ttf") {
            return url
        }
        return Bundle.main.url(forResource: resource, withExtension: "ttf", subdirectory: "Fonts")
    }
}

extension NotchStyle {
    /// This style's lettering at a fixed size.
    ///
    /// One place that answers "what is this style set in", so a new surface cannot
    /// be drawn in the system face by accident — which is exactly how the home
    /// screen tile stayed teal-and-black through three styles.
    ///
    /// Fixed rather than scaled, like the pills: these layouts are tight enough
    /// that Dynamic Type would push lettering out of them.
    func font(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        guard let face = bundledFace else {
            return .system(size: size, weight: weight, design: .rounded)
        }
        return NotchTypeface.font(face, size)
    }
}
