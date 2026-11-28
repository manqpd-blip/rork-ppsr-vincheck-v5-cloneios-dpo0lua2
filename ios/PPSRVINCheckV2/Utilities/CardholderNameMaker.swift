import Foundation

/// Makes up a plausible cardholder name for a card that has none on file.
///
/// Deterministic: the same card gets the same name every time, so a card that
/// is paid twice does not appear to keep changing hands, and the payment
/// records read as one person rather than a crowd. The hash is FNV-1a rather
/// than `Hasher`, which is seeded afresh every launch and would hand the same
/// card a different name each day.
nonisolated enum CardholderNameMaker {

    private static let givenNames: [String] = [
        "James", "Oliver", "William", "Jack", "Noah", "Thomas", "Lucas", "Henry",
        "Ethan", "Liam", "Charlie", "Alexander", "Daniel", "Samuel", "Benjamin", "Matthew",
        "Joshua", "Ryan", "Nathan", "Michael", "Andrew", "David", "Christopher", "Patrick",
        "Charlotte", "Olivia", "Amelia", "Isla", "Mia", "Ava", "Grace", "Chloe",
        "Sophie", "Emily", "Ella", "Zoe", "Lily", "Hannah", "Ruby", "Georgia",
        "Sarah", "Jessica", "Emma", "Rebecca", "Laura", "Rachel", "Megan", "Claire",
    ]

    private static let familyNames: [String] = [
        "Smith", "Jones", "Williams", "Brown", "Wilson", "Taylor", "Johnson", "White",
        "Martin", "Anderson", "Thompson", "Nguyen", "Thomas", "Walker", "Harris", "Lee",
        "Ryan", "Robinson", "Kelly", "King", "Davis", "Wright", "Evans", "Roberts",
        "Green", "Hall", "Wood", "Jackson", "Clarke", "Patel", "Khan", "Lewis",
        "James", "Phillips", "Mason", "Mitchell", "Rose", "Davies", "Rodriguez", "Cox",
        "Alexander", "Garden", "Campbell", "Johnston", "Moore", "Smyth", "Edwards", "Stewart",
    ]

    /// A given name and a family name, chosen by the seed and nothing else.
    static func name(seed: String) -> String {
        let hash = stableHash(seed)
        let given = givenNames[Int(hash % UInt64(givenNames.count))]
        // A different slice of the same hash, so the two picks do not move in
        // lockstep and produce the same handful of pairings.
        let family = familyNames[Int((hash >> 20) % UInt64(familyNames.count))]
        return "\(given) \(family)"
    }

    /// FNV-1a over the UTF-8 bytes. Stable across launches and devices.
    static func stableHash(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}
