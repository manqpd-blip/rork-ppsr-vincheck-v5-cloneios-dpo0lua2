//
//  Where a freshly imported batch lands, and in what order inside itself.
//
//  Two separate promises, and they have to agree: the batch sits at the top of
//  the lists, and row one of the spreadsheet is row one on screen. The array
//  insert settles the first. These stamps settle the second, because every
//  date-ordered list sorts on `addedAt` and cards built in one loop otherwise
//  share a timestamp to the microsecond.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

struct ImportOrderStampTests {
    @Test func anEmptyImportProducesNoStamps() {
        #expect(ImportOrderStamp.dates(count: 0).isEmpty)
    }

    @Test func oneRowGetsTheMomentItself() {
        let moment = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(ImportOrderStamp.dates(count: 1, from: moment) == [moment])
    }

    /// Row one of the file is the newest, so a descending sort puts it on top —
    /// which is where the array insert puts it too. The two must not disagree.
    @Test func theFirstRowIsTheNewest() {
        let stamps = ImportOrderStamp.dates(count: 5, from: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(stamps == stamps.sorted(by: >))
        #expect(stamps.first == stamps.max())
    }

    /// No two rows may share a stamp, or the sort is free to shuffle them.
    @Test func everyRowGetsItsOwnStamp() {
        let stamps = ImportOrderStamp.dates(count: 500)
        #expect(stamps.count == 500)
        #expect(Set(stamps).count == 500)
    }

    /// Stamped backwards on purpose: an import must never look newer than the
    /// clock, or the expiry and history screens have to reason about cards
    /// added after now.
    @Test func nothingIsStampedIntoTheFuture() {
        let moment = Date(timeIntervalSince1970: 1_700_000_000)
        let stamps = ImportOrderStamp.dates(count: 50, from: moment)
        #expect(stamps.allSatisfy { $0 <= moment })
    }

    /// The whole batch still reads as "just imported" on any screen showing a
    /// date, even at the size of spreadsheet this app is actually given.
    @Test func aLargeImportStillSpansOnlySeconds() {
        let moment = Date(timeIntervalSince1970: 1_700_000_000)
        let stamps = ImportOrderStamp.dates(count: 5_000, from: moment)
        let oldest = stamps.last ?? moment
        #expect(moment.timeIntervalSince(oldest) < 10)
    }
}

// MARK: - The queue's default order

struct QueueDefaultOrderTests {
    /// An install that has never picked an order gets newest-first, so a fresh
    /// import is the thing waiting at the top rather than buried under months
    /// of older cards.
    @Test func anInstallWithNoStoredChoiceGetsNewestFirst() {
        let key = "queue_sort_v1"
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: key)
        defer {
            if let saved {
                defaults.set(saved, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }

        defaults.removeObject(forKey: key)
        #expect(QueueOrderStore.loadSort() == .newestFirst)

        // A choice that was actually made is kept, whatever the default becomes.
        QueueOrderStore.saveSort(.oldestFirst)
        #expect(QueueOrderStore.loadSort() == .oldestFirst)
    }
}
