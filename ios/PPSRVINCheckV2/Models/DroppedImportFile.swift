import Foundation
import UniformTypeIdentifiers
import CoreTransferable

/// A file dragged onto the app from Files, Mail or a split-screen neighbour.
///
/// The dropped file is copied into the shared import folder the moment it
/// arrives, before this value is handed back to the UI. That is not tidiness: a
/// dropped file is a loan from the sending app that is revoked as soon as the
/// drop closure returns, so anything that reads it later would find nothing
/// there. Copying first means the import wizard opens on a file that is ours.
nonisolated struct DroppedImportFile: Transferable, Identifiable, Sendable, Equatable {
    let file: SharedImportFile

    var id: String { file.id }

    /// Excel's own type. System-declared on iOS; `.data` only guards a nil.
    private static let spreadsheetML: UTType =
        UTType("org.openxmlformats.spreadsheetml.sheet") ?? .data

    /// Legacy Excel, which plenty of exported card lists still arrive as.
    private static let legacyExcel: UTType =
        UTType("com.microsoft.excel.xls") ?? .data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: spreadsheetML) { try adopt($0) }
        FileRepresentation(importedContentType: legacyExcel) { try adopt($0) }
        FileRepresentation(importedContentType: .spreadsheet) { try adopt($0) }
        FileRepresentation(importedContentType: .commaSeparatedText) { try adopt($0) }
        FileRepresentation(importedContentType: .tabSeparatedText) { try adopt($0) }
        FileRepresentation(importedContentType: .plainText) { try adopt($0) }
    }

    private static func adopt(_ received: ReceivedTransferredFile) throws -> DroppedImportFile {
        let stored = try SharedImportInbox.store(
            fileAt: received.file,
            originalName: received.file.lastPathComponent
        )
        return DroppedImportFile(file: stored)
    }
}
