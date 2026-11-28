import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// The machine-readable half of a troubleshooting report, as a real file.
///
/// Shared as a file rather than as pasted text on purpose. A repair-grade
/// report runs to hundreds of kilobytes of request and response bodies: pasted
/// into a message it is unreadable, and most things that receive it will
/// silently cut it off at exactly the interesting part. A `.json` attachment
/// arrives whole, keeps its type, and can be opened by a tool directly.
///
/// It carries what was actually sent, card values included, because a report
/// that hides the field the biller refused cannot explain the refusal. The one
/// thing folded out is the live session token, which would otherwise let anyone
/// holding the file resume an open payment session.
nonisolated struct PayWayReportFile: Transferable {
    /// The filename, without its extension.
    let name: String
    /// The report itself.
    let json: String

    var fileName: String { "\(name).json" }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { file in
            // Written when a share actually happens rather than when the screen
            // draws. The report is large and most runs are never shared at all,
            // so building the file eagerly would cost every run for the benefit
            // of the few.
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(file.fileName)
            try file.json.write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
        .suggestedFileName { $0.fileName }
    }
}
