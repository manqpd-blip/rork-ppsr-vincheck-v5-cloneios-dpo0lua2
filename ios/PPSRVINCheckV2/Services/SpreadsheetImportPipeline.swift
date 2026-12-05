import Foundation

/// Turns parsed spreadsheet rows into reviewable cards.
///
/// One pipeline serves every source — Excel, CSV, TSV and pasted text — because
/// they all arrive as the same row/cell shape. Nothing here writes to storage or
/// touches the automation; it produces a preview for the user to confirm.
nonisolated enum SpreadsheetImportPipeline {
    /// Rows scanned when looking for the header.
    private static let headerSearchDepth = 12
    /// Cells sampled per column when sniffing its contents.
    private static let sampleSize = 60
    /// Shortest run of digits that could be a card number.
    private static let minimumCardDigits = CardNumberRules.minimumDigits
    private static let maximumCardDigits = CardNumberRules.maximumDigits

    // MARK: - Entry point

    /// Builds a full preview from raw rows.
    /// - Parameter onProgress: Called with rows read and rows total as the read
    ///   proceeds, so a long file can report where it has got to instead of showing
    ///   a spinner with nothing behind it.
    /// - Parameter failedNumbers: Numbers the permanent ledger has already seen
    ///   fail. Those rows are left out and counted rather than staged, so a card
    ///   that has already been paid for and refused is not bought a second time.
    ///   Empty when the review screen's switch says to bring them in anyway.
    static func buildPreview(
        rows: [[SpreadsheetCell]],
        sourceName: String,
        sheetName: String,
        existingNumbers: Set<String>,
        failedNumbers: Set<String> = [],
        overrides: [Int: ColumnRole] = [:],
        keptRows: Set<Int>? = nil,
        exclusions: ImportExclusions = .default,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) -> ImportPreview {
        let headerRowIndex = detectHeaderRow(in: rows)
        let headers = headerRowIndex.map { rows[$0] } ?? []
        let dataRows = dataRows(from: rows, headerRowIndex: headerRowIndex)

        var columns = assignRoles(headers: headers, dataRows: dataRows)
        for (index, role) in overrides {
            guard let position = columns.firstIndex(where: { $0.index == index }) else { continue }
            columns[position].role = role
            columns[position].isManual = true
            columns[position].confidence = .certain
            columns[position].reason = "Set by you"
        }

        let matchedLayout = matchesKnownLayout(headers: headers)
        let reading = readRows(
            dataRows: dataRows,
            columns: columns,
            headerRowIndex: headerRowIndex,
            existingNumbers: existingNumbers,
            failedNumbers: failedNumbers,
            keptRows: keptRows,
            exclusions: exclusions,
            onProgress: onProgress
        )

        return ImportPreview(
            sourceName: sourceName,
            sheetName: sheetName,
            columns: columns,
            headerRowIndex: headerRowIndex,
            cards: reading.cards,
            matchedKnownLayout: matchedLayout,
            unreadableRows: reading.unreadable,
            wasCancelled: reading.wasCancelled,
            excludedCount: reading.excludedCount,
            previouslyFailedCount: reading.previouslyFailedCount,
            excludedNonCardCount: reading.excludedNonCardCount
        )
    }

    // MARK: - The size gate

    /// Counts the cards in a file without doing the expensive read.
    ///
    /// Runs the same header detection and column assignment the real read does,
    /// then looks at one cell per row instead of twenty. That matters: the gate's
    /// numbers are what the user makes a decision on, so they have to be produced
    /// by the same rules that will produce the cards, not by a second guess that
    /// drifts from it.
    ///
    /// Duplicates within the file resolve to the copy nearest `keepingEnd`,
    /// because the whole gate is built around "the latest N" and keeping the
    /// stale copy of a re-exported row would be the opposite of that. Which copy
    /// is stale depends entirely on which way up the file is, which is why the
    /// end is an argument here rather than an assumption.
    /// - Parameter excludesFailed: Whether numbers the ledger has seen fail are
    ///   kept out of the eligible pool. They are counted either way, so the
    ///   breakdown can say how many there are even when they are being let in.
    /// - Parameter keepingEnd: Which end of the file holds the newest rows.
    static func scanSize(
        rows: [[SpreadsheetCell]],
        existingNumbers: Set<String>,
        failedNumbers: Set<String>,
        excludesFailed: Bool = true,
        exclusions: ImportExclusions = .default,
        keepingEnd: ImportFileEnd = .bottom
    ) -> ImportSizeScan {
        let headerRowIndex = detectHeaderRow(in: rows)
        let headers = headerRowIndex.map { rows[$0] } ?? []
        let data = dataRows(from: rows, headerRowIndex: headerRowIndex)
        let columns = assignRoles(headers: headers, dataRows: data)

        var indexByRole: [ColumnRole: Int] = [:]
        for column in columns where column.role == .cardNumber || column.role == .combined {
            if indexByRole[column.role] == nil { indexByRole[column.role] = column.index }
        }

        var scan = ImportSizeScan()
        scan.fileEnd = keepingEnd
        scan.headerRowIndex = headerRowIndex
        scan.dataRowCount = data.count
        // Position of the copy of each number that survives, so the others can be
        // demoted. Which one that is follows the end being kept: on a file that
        // appends it is the last, on a newest-first file it is the first.
        var keptCopyAt: [String: Int] = [:]
        var numberByRow: [Int: String] = [:]

        for (offset, row) in data.enumerated() {
            if Task.isCancelled { return scan }
            guard row.contains(where: { !$0.isEmpty }) else { continue }
            scan.populatedRows += 1

            guard let number = quickNumber(in: row, indexByRole: indexByRole) else { continue }
            scan.cardRows += 1
            scan.allCardRows.append(offset)
            numberByRow[offset] = number
            scan.previews[offset] = rowPreview(
                number: number,
                row: row,
                indexByRole: indexByRole,
                sourceRow: scan.sourceRow(for: offset)
            )

            if keptCopyAt[number] != nil {
                scan.repeatedInFile += 1
                // Reading top-down, the first copy seen is the one nearest the
                // top, so a later copy only displaces it when the bottom is what
                // counts as newest.
                if keepingEnd == .bottom { keptCopyAt[number] = offset }
            } else {
                keptCopyAt[number] = offset
            }
        }

        scan.datedEnd = datedEnd(in: data, headers: headers, cardRows: scan.allCardRows)

        for offset in scan.allCardRows {
            guard let number = numberByRow[offset] else { continue }
            let isSaved = existingNumbers.contains(number)
            let isFailed = failedNumbers.contains(number)
            if isSaved { scan.alreadySaved += 1 }
            if isFailed { scan.alreadyFailed += 1 }
            let isStaleCopy = keptCopyAt[number] != offset
            guard !isSaved, !(isFailed && excludesFailed), !isStaleCopy else { continue }

            // The Settings rules apply to every row, whatever else it is. A row
            // that is also a duplicate is counted there first — one row, one
            // reason — so the breakdown's numbers never overlap.
            if let (month, year) = quickExpiry(in: data[offset], indexByRole: indexByRole),
               ImportExclusions.expiryWarning(month: month, year: year, referenceDate: Date()) != nil {
                scan.expired += 1
                continue
            }
            let brand = CardBrand.detect(number)
            if exclusions.excludesBrand(brand) {
                if brand == .jcb { scan.excludedJCB += 1 }
                if brand == .discover { scan.excludedDiscover += 1 }
                continue
            }
            scan.eligibleRows.append(offset)
        }

        return scan
    }

    /// A landmark for one card row: the number and its expiry.
    private static func rowPreview(
        number: String,
        row: [SpreadsheetCell],
        indexByRole: [ColumnRole: Int],
        sourceRow: Int
    ) -> ImportRowPreview {
        let expiry = quickExpiry(in: row, indexByRole: indexByRole)
            .map { "\($0.0)/\($0.1)" } ?? ""
        return ImportRowPreview(
            sourceRow: sourceRow,
            number: CardDigits.plain(number),
            expiry: expiry
        )
    }

    // MARK: - Which way up the file is

    /// Header names that mean "when this row was made", across both languages the
    /// importer already speaks.
    ///
    /// Deliberately its own list rather than a `ColumnRole`: these columns are
    /// discarded by the importer and always have been, so they carry no role to
    /// read. They are still the single best evidence of which way up a file is.
    private static let dateHeaderKeys = [
        "date", "dateadded", "added", "addedon", "created", "createdat", "createtime",
        "createdtime", "createddate", "imported", "importdate", "updated", "timestamp",
        "datetime", "time", "purchased", "purchasedate", "orderdate", "solddate",
        "创建时间", "添加时间", "生成时间", "时间", "日期", "购买时间",
    ]

    /// How many rows at each end are sampled when reading the file's direction.
    private static let dateSampleSize = 25

    /// Which end of the file the dates say is newest, when it can be told at all.
    ///
    /// Compares the newest date found near the top against the newest found near
    /// the bottom, rather than a single row from each: one stray blank or badly
    /// typed cell at the very first row should not decide how five thousand rows
    /// are read. Returns nil when there is no date column, when nothing parses,
    /// or when the two ends genuinely agree — all of which mean the file has
    /// nothing to say and the remembered choice should stand.
    static func datedEnd(
        in data: [[SpreadsheetCell]],
        headers: [SpreadsheetCell],
        cardRows: [Int]
    ) -> ImportFileEnd? {
        guard cardRows.count >= 2 else { return nil }
        guard let column = dateColumn(in: data, headers: headers, cardRows: cardRows) else { return nil }

        func newestDate(in offsets: [Int]) -> Date? {
            var newest: Date?
            for offset in offsets {
                guard offset < data.count, column < data[offset].count else { continue }
                guard let date = ImportDateReader.date(from: data[offset][column]) else { continue }
                if let current = newest {
                    if date > current { newest = date }
                } else {
                    newest = date
                }
            }
            return newest
        }

        let sample = min(dateSampleSize, cardRows.count / 2)
        guard sample > 0 else { return nil }
        guard let topDate = newestDate(in: Array(cardRows.prefix(sample))),
              let bottomDate = newestDate(in: Array(cardRows.suffix(sample))) else { return nil }

        // A day's tolerance: an export written in one sitting has near-identical
        // stamps at both ends, and calling that "newest at the top" by a matter of
        // seconds would be a guess dressed up as evidence.
        let difference = topDate.timeIntervalSince(bottomDate)
        guard abs(difference) > 86_400 else { return nil }
        return difference > 0 ? .top : .bottom
    }

    /// The column most likely to hold a row's date.
    ///
    /// A matching header wins; failing that, a column whose cells Excel itself
    /// marked as dates. Expiry columns are excluded by name and by shape, since
    /// an expiry says when a card dies rather than when the row was written.
    private static func dateColumn(
        in data: [[SpreadsheetCell]],
        headers: [SpreadsheetCell],
        cardRows: [Int]
    ) -> Int? {
        for (index, cell) in headers.enumerated() {
            let key = headerKey(cell.text)
            guard !key.isEmpty else { continue }
            guard !key.contains("exp"), !key.contains("valid"), !key.contains("有效") else { continue }
            if dateHeaderKeys.contains(where: { key == $0 || key.contains($0) }) { return index }
        }

        // No usable header. Fall back to a column Excel has already typed as a
        // date, which is far stronger evidence than anything a string sniff gives.
        let sampled = Array(cardRows.prefix(dateSampleSize))
        guard !sampled.isEmpty else { return nil }
        let width = sampled.compactMap { $0 < data.count ? data[$0].count : nil }.max() ?? 0
        for column in 0..<width {
            let key = column < headers.count ? headerKey(headers[column].text) : ""
            guard !key.contains("exp"), !key.contains("valid"), !key.contains("有效") else { continue }
            var dated = 0
            var seen = 0
            for offset in sampled {
                guard offset < data.count, column < data[offset].count else { continue }
                let cell = data[offset][column]
                guard !cell.isEmpty else { continue }
                seen += 1
                // A full date carries a year; an `MM/YY` expiry does not, and
                // Excel marks both as date-formatted.
                if cell.isDateFormatted, let serial = cell.numericValue, serial > 3_000 { dated += 1 }
            }
            if seen > 0, dated * 2 > seen { return column }
        }
        return nil
    }

    /// The expiry columns of a row, read the cheap way for the size gate.
    private static func quickExpiry(in row: [SpreadsheetCell], indexByRole: [ColumnRole: Int]) -> (String, String)? {
        if let index = indexByRole[.expiry], index < row.count,
           let parsed = ExpiryParser.parse(row[index]) {
            return (parsed.month, parsed.year)
        }
        let monthIndex = indexByRole[.expiryMonth]
        let yearIndex = indexByRole[.expiryYear]
        let month = monthIndex.flatMap { $0 < row.count ? row[$0].text : "" } ?? ""
        let year = yearIndex.flatMap { $0 < row.count ? row[$0].text : "" } ?? ""
        guard !month.isEmpty || !year.isEmpty else { return nil }
        guard let parsed = ExpiryParser.parse(monthText: month, yearText: year) else { return nil }
        return (parsed.month, parsed.year)
    }

    /// The card number in a row, read the cheap way.
    ///
    /// Falls back to reading the whole row as a pasted line exactly as the real
    /// reader does, so a sheet whose number lives in an unlabelled column is
    /// counted here rather than being announced as missing and then imported.
    private static func quickNumber(in row: [SpreadsheetCell], indexByRole: [ColumnRole: Int]) -> String? {
        func cellText(_ role: ColumnRole) -> String {
            guard let index = indexByRole[role], index < row.count else { return "" }
            return row[index].text
        }

        let directRaw = cellText(.cardNumber)
        if !directRaw.isEmpty, !CardLineParser.isNonCardMetadataText(directRaw) {
            let direct = NumericText.digitsPreservingLength(from: directRaw)
            if direct.count >= minimumCardDigits, direct.count <= maximumCardDigits {
                switch Luhn.repairExcelTruncation(direct) {
                case .notNeeded:
                    return direct
                case .repaired(let repaired, _):
                    return repaired
                case .checksumFailed, .unrecoverable:
                    break
                }
            }
        }

        let combined = cellText(.combined)
        if !combined.isEmpty, let parsed = CardLineParser.card(in: combined) { return parsed.number }

        guard let salvaged = CardLineParser.card(in: rowText(row)) else { return nil }
        return salvaged.number
    }

    /// Data rows, excluding the header and anything above it.
    private static func dataRows(from rows: [[SpreadsheetCell]], headerRowIndex: Int?) -> [[SpreadsheetCell]] {
        guard let headerRowIndex else { return rows }
        guard headerRowIndex + 1 < rows.count else { return [] }
        return Array(rows[(headerRowIndex + 1)...])
    }

    // MARK: - Header detection

    /// Normalises a header for matching, deliberately preserving Chinese characters.
    ///
    /// The general text cleaner strips Han characters, which would erase 创建时间
    /// before it could ever be recognised, so header keys use their own rule.
    static func headerKey(_ text: String) -> String {
        text.lowercased()
            .unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
    }

    /// Finds the header row, tolerating title rows above it.
    ///
    /// Returns nil when no row looks like a header, which is normal for pasted
    /// card lists that start straight into data.
    static func detectHeaderRow(in rows: [[SpreadsheetCell]]) -> Int? {
        var bestIndex: Int?
        var bestScore = 0

        for index in 0..<min(headerSearchDepth, rows.count) {
            let row = rows[index]
            let populated = row.filter { !$0.isEmpty }
            // A title row typically holds a single merged cell, not a row of labels.
            guard populated.count >= 2 else { continue }

            var score = 0
            for cell in populated {
                let key = headerKey(cell.text)
                guard !key.isEmpty else { continue }
                if exactRole(forHeaderKey: key) != nil { score += 2 }
                else if fuzzyRole(forHeaderKey: key) != nil { score += 1 }
            }

            // A row of card numbers is data, however label-like it reads.
            let looksLikeData = populated.contains { cell in
                let digits = NumericText.digitsPreservingLength(from: cell.text)
                return digits.count >= minimumCardDigits && Luhn.isValid(digits)
            }
            if looksLikeData { continue }

            if score > bestScore {
                bestScore = score
                bestIndex = index
            }
        }

        // Two solid matches is enough to trust; one could be coincidence.
        return bestScore >= 3 ? bestIndex : nil
    }

    // MARK: - Header vocabulary

    /// Header names in English and Chinese, mapped to roles.
    ///
    /// Discarded columns are listed first so a specific name such as
    /// "Email Password" can never be captured by a broader one like "Email".
    private static let vocabulary: [(keys: [String], role: ColumnRole)] = [
        (["orderid", "order", "orderno", "ordernumber", "orderref", "订单号", "订单编号", "订单"], .ignore),
        (["emailpassword", "emailpass", "mailpassword", "passwordemail", "password", "pass",
          "邮箱密码", "密码"], .ignore),
        (["ipaddress", "ip", "ipaddr", "ip地址", "地址ip"], .ignore),
        (["status", "orderstatus", "state状态", "状态"], .ignore),
        (["countrycode", "countryiso", "isocode", "国家代码", "国家码"], .ignore),
        (["创建时间", "createtime", "createdtime", "createdat", "created", "生成时间", "添加时间", "时间"], .ignore),

        // Kept rather than discarded, and listed up here with the specific names so
        // a broader term further down cannot swallow it.
        (["payprice", "price", "paidprice", "payment", "amount", "cost", "total",
          "支付金额", "价格", "金额"], .payPrice),

        (["bin", "binnumber", "bin6", "卡头", "卡bin"], .binCrossCheck),
        (["type", "cardtype", "brand", "scheme", "network", "卡类型", "类型"], .brandCrossCheck),

        (["cardnum", "cardnumber", "ccnum", "ccnumber", "creditcard", "creditcardnumber",
          "pan", "cardno", "cc", "card", "number", "卡号", "银行卡号"], .cardNumber),
        (["expdate", "exp", "expiry", "expiration", "expires", "expirydate", "expirationdate",
          "validthru", "validuntil", "expdt", "有效期", "到期日", "到期"], .expiry),
        (["expmonth", "expirymonth", "expmm", "month", "mm", "月", "月份"], .expiryMonth),
        (["expyear", "expiryyear", "expyy", "year", "yy", "yyyy", "年", "年份"], .expiryYear),
        (["cvv", "cvc", "cvv2", "cvc2", "cid", "csc", "securitycode", "seccode", "cvvcode",
          "安全码", "验证码"], .cvv),
        (["name", "cardholder", "cardholdername", "fullname", "holder", "holdername",
          "accountname", "姓名", "持卡人", "户名"], .cardholderName),
        (["email", "emailaddress", "mail", "mailaddress", "邮箱", "电子邮件", "邮件"], .email),
        (["phone", "phonenumber", "mobile", "mobilenumber", "tel", "telephone", "cell",
          "contact", "电话", "手机", "手机号"], .phone),
        (["zip", "zipcode", "postcode", "postalcode", "postal", "zip4", "邮编", "邮政编码"], .postcode),
        (["city", "town", "suburb", "locality", "城市", "市"], .city),
        (["state", "province", "region", "county", "territory", "州", "省", "省份"], .stateSource),
        (["fulladdress", "address", "addressline1", "address1", "addr", "street",
          "streetaddress", "addressline", "地址", "详细地址", "街道"], .addressLine1),
        (["bank", "bankname", "issuer", "issuingbank", "银行", "发卡行"], .bank),
        (["country", "nation", "countryname", "国家"], .country),
        (["base", "batch", "basename", "source", "batchname", "库", "批次"], .base),
        (["combined", "carddata", "cardline", "fullcard", "pipe"], .combined),
    ]

    /// Exact vocabulary match.
    private static func exactRole(forHeaderKey key: String) -> ColumnRole? {
        for entry in vocabulary where entry.keys.contains(key) {
            return entry.role
        }
        return nil
    }

    /// Substring match, preferring the most specific vocabulary term.
    private static func fuzzyRole(forHeaderKey key: String) -> ColumnRole? {
        var bestRole: ColumnRole?
        var bestLength = 0
        for entry in vocabulary {
            for candidate in entry.keys where candidate.count > bestLength && key.contains(candidate) {
                // Very short keys such as "cc" or "ip" match far too eagerly to be
                // trusted as substrings.
                guard candidate.count >= 3 else { continue }
                bestRole = entry.role
                bestLength = candidate.count
            }
        }
        return bestRole
    }

    /// The header row of the known export, used for the fast path.
    private static let knownLayoutKeys: [String] = [
        "orderid", "type", "cardnum", "bin", "expdate", "cvv", "name", "email",
        "emailpassword", "phone", "zip", "state", "city", "fulladdress", "ipaddress",
        "status", "payprice", "base", "bank", "country", "countrycode", "创建时间",
    ]

    /// True when the header row is recognisably the known 22-column export.
    static func matchesKnownLayout(headers: [SpreadsheetCell]) -> Bool {
        guard !headers.isEmpty else { return false }
        let present = Set(headers.map { headerKey($0.text) }.filter { !$0.isEmpty })
        let matched = knownLayoutKeys.filter { present.contains($0) }.count
        // A renamed column or two should still count as the known layout.
        return matched >= 16
    }

    // MARK: - Role assignment

    /// Assigns a role to every column from its header and its contents.
    static func assignRoles(headers: [SpreadsheetCell], dataRows: [[SpreadsheetCell]]) -> [ColumnAssignment] {
        let columnCount = max(
            headers.count,
            dataRows.reduce(0) { max($0, $1.count) }
        )
        guard columnCount > 0 else { return [] }

        var assignments: [ColumnAssignment] = []
        var claimedRoles: Set<ColumnRole> = []

        for index in 0..<columnCount {
            let header = index < headers.count ? headers[index].text : ""
            let samples = sampleValues(at: index, in: dataRows)

            let key = headerKey(header)
            var headerRole: ColumnRole?
            var headerConfidence = DetectionConfidence.uncertain
            if !key.isEmpty {
                if let role = exactRole(forHeaderKey: key) {
                    headerRole = role
                    headerConfidence = .certain
                } else if let role = fuzzyRole(forHeaderKey: key) {
                    headerRole = role
                    headerConfidence = .likely
                }
            }

            let sniffed = sniffRole(from: samples)
            var role = ColumnRole.ignore
            var confidence = DetectionConfidence.uncertain
            var reason = "No header match and no recognisable pattern"

            switch (headerRole, sniffed) {
            case let (.some(fromHeader), .some(fromData)) where fromHeader == fromData.role:
                role = fromHeader
                confidence = .certain
                reason = "Header and contents agree"

            case let (.some(fromHeader), .some(fromData)):
                // Contents override the header only when they are conclusive, which
                // in practice means a column of checksum-valid card numbers.
                if fromData.confidence == .certain {
                    role = fromData.role
                    confidence = .certain
                    reason = "Contents say \(fromData.role.displayName.lowercased()), overriding the header"
                } else {
                    role = fromHeader
                    confidence = headerConfidence
                    reason = "Matched on the header \u{201C}\(header)\u{201D}"
                }

            case let (.some(fromHeader), .none):
                role = fromHeader
                confidence = headerConfidence
                reason = "Matched on the header \u{201C}\(header)\u{201D}"

            case let (.none, .some(fromData)):
                role = fromData.role
                confidence = fromData.confidence
                reason = fromData.reason

            case (.none, .none):
                break
            }

            // Only one column can own a single-value role; a second is left out
            // rather than silently overwriting the first.
            if role != .ignore, !allowsDuplicates(role), claimedRoles.contains(role) {
                reason = "\(role.displayName) was already found in an earlier column"
                role = .ignore
                confidence = .uncertain
            } else if role != .ignore {
                claimedRoles.insert(role)
            }

            assignments.append(
                ColumnAssignment(
                    index: index,
                    header: header,
                    role: role,
                    confidence: confidence,
                    reason: reason,
                    samples: samples.prefix(3).map(\.text)
                )
            )
        }

        if headers.isEmpty {
            applyPositionalFallback(to: &assignments)
        }
        return assignments
    }

    /// Recovers the classic `number, month, year, code` ordering.
    ///
    /// Content sniffing cannot resolve a headerless list, because a two-digit
    /// expiry year is indistinguishable from a month and a three-digit security
    /// code looks like anything. Position is the reliable signal for this format,
    /// which is what pasted card lists almost always use.
    /// The nineteen fields of a seller's pipe record, in the order they arrive.
    ///
    /// `number|MM/YY|code|brand|name|email|password|phone|postcode|city|state|
    /// address|spare|note|pay price|base|bank|country|order reference` — the format
    /// pasted with `|` separators and records split on colons or newlines. Fields
    /// the app never stores (password, the spare and note columns, the order
    /// reference) are ignored rather than guessed at.
    private static let pipeRecordLayout: [ColumnRole] = [
        .cardNumber, .expiry, .cvv, .brandCrossCheck, .cardholderName, .email,
        .ignore, .phone, .postcode, .city, .stateSource, .addressLine1,
        .ignore, .ignore, .payPrice, .base, .bank, .country, .ignore,
    ]

    private static func applyPositionalFallback(to assignments: inout [ColumnAssignment]) {
        guard assignments.count >= 3, assignments[0].role == .cardNumber else { return }

        // A wide headerless record whose second field reads like MM/YY is the
        // nineteen-field pipe layout; every column gets its position's role.
        // The expiry check keeps a coincidentally wide CSV from being swept up:
        // that format always writes the expiry with its slash.
        let expiryLooksLikeExpiry = assignments[1].samples.contains { $0.contains("/") }
        if assignments.count >= pipeRecordLayout.count - 4, expiryLooksLikeExpiry {
            for (index, role) in pipeRecordLayout.enumerated() {
                guard assignments.indices.contains(index) else { break }
                if assignments[index].role == role || index == 0 { continue }
                assignments[index].role = role
                assignments[index].confidence = .likely
                assignments[index].reason = "Position \(index + 1) of a headerless 19-field pipe record"
            }
            return
        }

        // `number|12/30|123` keeps the expiry in one cell; `number|12|30|123` splits it.
        let expiryIsCombined = assignments[1].samples.contains {
            $0.contains("/") || $0.contains("-")
        }
        if expiryIsCombined {
            assign(1, .expiry, to: &assignments)
            assign(2, .cvv, to: &assignments)
        } else {
            assign(1, .expiryMonth, to: &assignments)
            assign(2, .expiryYear, to: &assignments)
            assign(3, .cvv, to: &assignments)
        }
    }

    /// Pins one column to one role by position, the way the nineteen-field
    /// pipe layout above is pinned. A no-op past the record's end.
    private static func assign(_ index: Int, _ role: ColumnRole, to assignments: inout [ColumnAssignment]) {
        guard assignments.indices.contains(index) else { return }
        assignments[index].role = role
        assignments[index].confidence = .likely
        assignments[index].reason = "Position \(index + 1) of a headerless short pipe record"
    }

    /// Roles that may legitimately appear in more than one column.
    private static func allowsDuplicates(_ role: ColumnRole) -> Bool {
        role == .ignore
    }

    /// Non-empty sample values from one column.
    private static func sampleValues(at index: Int, in rows: [[SpreadsheetCell]]) -> [SpreadsheetCell] {
        var samples: [SpreadsheetCell] = []
        for row in rows {
            guard index < row.count else { continue }
            let cell = row[index]
            guard !cell.isEmpty else { continue }
            samples.append(cell)
            if samples.count >= sampleSize { break }
        }
        return samples
    }

    /// What a column's contents look like, independent of its header.
    private static func sniffRole(
        from samples: [SpreadsheetCell]
    ) -> (role: ColumnRole, confidence: DetectionConfidence, reason: String)? {
        guard samples.count >= 2 else { return nil }
        let total = Double(samples.count)

        var luhnValid = 0
        var cardShaped = 0
        var emails = 0
        var expiries = 0
        var cvvs = 0
        var postcodes = 0
        var phones = 0
        var states = 0
        var years = 0
        var months = 0

        for cell in samples {
            let text = cell.text
            let digits = NumericText.digitsPreservingLength(from: text)

            if digits.count >= minimumCardDigits && digits.count <= maximumCardDigits {
                cardShaped += 1
                if Luhn.isValid(digits) { luhnValid += 1 }
            }
            if text.contains("@") && text.contains(".") { emails += 1 }

            // A bare three-digit security code parses as an expiry, so counting it
            // as one would hijack every CVV column that has no header. Only a
            // separator, a date-formatted cell or a four-digit MMYY qualifies.
            let hasDateSeparator = text.contains("/") || text.contains("-") || text.contains(".")
            if cell.isDateFormatted || hasDateSeparator || digits.count == 4,
               !digits.isEmpty, digits.count <= 8, ExpiryParser.parse(cell) != nil {
                expiries += 1
            }

            let isAllDigits = !digits.isEmpty && digits.count == text.filter({ !$0.isWhitespace }).count
            if isAllDigits {
                let value = Int(digits)
                // Four digits could be either, so both tallies claim it and the
                // tie-break below decides which column it really is.
                if digits.count == 3 || digits.count == 4 { cvvs += 1 }
                if digits.count == 4 || digits.count == 5 { postcodes += 1 }
                if digits.count == 4, let value, (2000...2100).contains(value) { years += 1 }
                if digits.count <= 2, let value, (1...12).contains(value) { months += 1 }
            }

            let phoneDigits = text.filter(\.isNumber).count
            if phoneDigits >= 7, phoneDigits <= 15,
               text.allSatisfy({ $0.isNumber || " +-()".contains($0) }) {
                phones += 1
            }
            if PostcodeState.looksLikeUSState(text) || PostcodeState.looksLikeAustralianState(text) {
                states += 1
            }
        }

        var candidates: [(role: ColumnRole, score: Double, confidence: DetectionConfidence, reason: String)] = []

        let luhnFraction = Double(luhnValid) / total
        if luhnFraction >= 0.6 {
            candidates.append((.cardNumber, 100 + luhnFraction, .certain, "Values pass the card checksum"))
        } else if Double(cardShaped) / total >= 0.8 {
            candidates.append((.cardNumber, 60, .likely, "Values are card-number length"))
        }

        let emailFraction = Double(emails) / total
        if emailFraction >= 0.7 {
            candidates.append((
                .email,
                90 + emailFraction,
                emailFraction >= 0.95 ? .certain : .likely,
                "Values look like email addresses"
            ))
        }

        let stateFraction = Double(states) / total
        if stateFraction >= 0.7 {
            candidates.append((.stateSource, 80, .likely, "Values are state names or abbreviations"))
        }

        let expiryFraction = Double(expiries) / total
        if expiryFraction >= 0.7 {
            candidates.append((.expiry, 70, .likely, "Values parse as expiry dates"))
        }

        let postcodeFraction = Double(postcodes) / total
        let cvvFraction = Double(cvvs) / total
        if postcodeFraction >= 0.8 && postcodeFraction >= cvvFraction {
            candidates.append((.postcode, 55, .likely, "Values are 4 to 5 digit codes"))
        }
        if cvvFraction >= 0.8 && cvvFraction > postcodeFraction {
            candidates.append((.cvv, 55, .likely, "Values are 3 to 4 digit codes"))
        }

        let yearFraction = Double(years) / total
        if yearFraction >= 0.8 {
            candidates.append((.expiryYear, 50, .likely, "Values are four-digit years"))
        }
        let monthFraction = Double(months) / total
        if monthFraction >= 0.9 {
            candidates.append((.expiryMonth, 45, .likely, "Values are all 1 to 12"))
        }

        let phoneFraction = Double(phones) / total
        if phoneFraction >= 0.7 {
            candidates.append((.phone, 40, .likely, "Values look like phone numbers"))
        }

        guard let best = candidates.max(by: { $0.score < $1.score }) else { return nil }
        return (best.role, best.confidence, best.reason)
    }
}
