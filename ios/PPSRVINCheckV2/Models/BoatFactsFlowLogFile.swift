import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// The exportable text of a whole BoatFacts flow — the record, the page trace,
/// and the run log — shared as a real file.
///
/// A report that is meant to be read for refinement needs everything in one
/// place, in order: what was recorded, every page action as it happened, and
/// what the app said at the time. Pasted text gets truncated by everything it
/// is pasted into; a `.txt` attachment arrives whole and reads top to bottom.
///
/// It carries no card values beyond the masked number the app shows
/// everywhere, so it can be shared without handling care.
nonisolated struct BoatFactsFlowLogFile: Transferable {
    /// The filename, without its extension.
    let name: String
    /// The report itself.
    let text: String

    var fileName: String { "\(name).txt" }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { file in
            // Written when a share actually happens rather than when the
            // sheet draws — the same lazy shape the PayWay report keeps.
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(file.fileName)
            try file.text.write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
        .suggestedFileName { $0.fileName }
    }
}
