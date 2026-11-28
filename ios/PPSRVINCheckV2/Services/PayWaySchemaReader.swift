import Foundation

/// One field the biller's form definition declares.
nonisolated struct PayWaySchemaField: Sendable, Equatable, Identifiable {
    let name: String
    /// The declared control type, lowercased — `text`, `select`, `recaptcha`.
    let type: String?
    /// True when the definition marks this field required.
    ///
    /// This governs the biller's *own* form validation and nothing else. It is
    /// emphatically not a statement about what their server enforces when the
    /// money is asked for, and reading it as one is how a robot check the
    /// biller marks optional came to be reported as harmless.
    let isRequiredByForm: Bool
    /// The values of other fields this one is shown for, read from the
    /// definition's own `dynamicDependants`. Empty means it always applies.
    let shownFor: [String: [String]]

    var id: String { name }

    /// The spellings of a robot check, matched against the declared type first.
    static let securityCheckTypes = ["recaptcha", "captcha", "hcaptcha", "turnstile"]

    /// True when this field *is* a robot check.
    ///
    /// Keyed on what the field is, not on what it is called. The live
    /// confirmation step declares `"type": "recaptcha"` on a field it names
    /// `verification`, which a name-only test misses completely — and did,
    /// reporting "robot check fields listed: none" directly above a live site
    /// key.
    var isSecurityCheck: Bool {
        if let type, Self.securityCheckTypes.contains(where: { type.contains($0) }) {
            return true
        }
        let lowered = name.lowercased()
        return Self.securityCheckTypes.contains { lowered.contains($0) }
    }

    /// Whether this field applies when the form is filled in the given way.
    ///
    /// A gate naming a field nobody asked about is left alone: an unrecognised
    /// dependency must never be the reason a genuinely required field is
    /// quietly filtered out of the comparison.
    func applies(when context: [String: String]) -> Bool {
        for (field, values) in shownFor {
            guard let chosen = context[field] else { continue }
            guard values.contains(where: { $0.caseInsensitiveCompare(chosen) == .orderedSame }) else {
                return false
            }
        }
        return true
    }

    /// What this field is shown for, as one export line.
    var gateLine: String? {
        guard !shownFor.isEmpty else { return nil }
        return shownFor
            .sorted { $0.key < $1.key }
            .map { "\($0.key) = \($0.value.joined(separator: "/"))" }
            .joined(separator: ", ")
    }
}

/// What the biller's own form definition says it wants.
nonisolated struct PayWaySchemaShape: Sendable, Equatable {
    /// Every real field the definition declares, by name.
    let fields: [PayWaySchemaField]
    /// The fieldsets and forms the definition groups its fields into.
    ///
    /// Kept apart from the fields and counted separately. Folding these in is
    /// what made the payment form report eighteen fields when it has eleven:
    /// `creditCardFieldset` and `PaymentDetailsForm` are not things anybody
    /// types into.
    let containerNames: [String]
    /// True when the definition mentions a robot check anywhere at all.
    let mentionsSecurityCheck: Bool
    /// The size of the definition, which is worth knowing when it is empty.
    let characterCount: Int

    var fieldNames: [String] { fields.map(\.name) }
    var isEmpty: Bool { fields.isEmpty }

    /// How this app fills the form, for judging which fields apply to it.
    static let creditCardContext = ["paymentOption": "CREDIT_CARD"]

    /// The fields that apply when the form is filled in the given way.
    func fields(filledAs context: [String: String]) -> [PayWaySchemaField] {
        fields.filter { $0.applies(when: context) }
    }

    /// The fields marked required that actually apply to how the app pays.
    func requiredNames(filledAs context: [String: String]) -> [String] {
        fields(filledAs: context).filter(\.isRequiredByForm).map(\.name)
    }

    var requiredNames: [String] { fields.filter(\.isRequiredByForm).map(\.name) }

    /// Field names that are themselves a robot check.
    var securityCheckFields: [String] { fields.filter(\.isSecurityCheck).map(\.name) }

    /// Robot-check fields the definition says are *required*.
    ///
    /// A required one would refuse the payment inside the biller's own form,
    /// before a call was even built. That is a different and louder problem
    /// from one the biller marks optional — but see
    /// `optionalSecurityCheckFields`: optional is not the same as harmless.
    var requiredSecurityCheckFields: [String] {
        fields.filter { $0.isSecurityCheck && $0.isRequiredByForm }.map(\.name)
    }

    /// Robot checks the definition lists without marking them required.
    ///
    /// The most important list in this type. `required: false` describes the
    /// biller's own form validation; it says nothing whatever about whether
    /// their server will accept a transaction call carrying no verification
    /// token. A payment that fails after every check passes is exactly what an
    /// enforced-but-"optional" robot check looks like from in here.
    var optionalSecurityCheckFields: [String] {
        fields.filter { $0.isSecurityCheck && !$0.isRequiredByForm }.map(\.name)
    }

    /// True when the text mentions a robot check that no field accounts for.
    ///
    /// The reader is walking somebody else's private shape, so it has to be
    /// able to say "there is one in here and I could not pin it to a field"
    /// rather than printing "none" and sounding certain.
    var hasUnaccountedSecurityCheck: Bool {
        mentionsSecurityCheck && securityCheckFields.isEmpty
    }
}

/// Reads the biller's form definitions.
///
/// Written defensively rather than against a fixed shape. This is somebody
/// else's private API: the whole reason the field comparison exists is that its
/// shape moves, so a reader that only understands today's nesting would fail
/// exactly when it was needed most. It therefore walks the whole document and
/// collects anything that looks like a field, from any depth — while keeping
/// three distinctions the previous version collapsed:
///
/// * a field versus the fieldset or form that contains it,
/// * a robot check by declared type versus by name,
/// * a field that applies to how this app pays versus one belonging to a
///   payment method it never selects.
nonisolated enum PayWaySchemaReader {

    /// Keys whose value is a collection *of* fields, so its keys are names.
    private static let fieldCollectionKeys: Set<String> = [
        "fields", "fieldsets", "properties", "elements", "inputs", "controls",
    ]

    /// Keys whose string value is itself a field name, in priority order.
    ///
    /// Order matters and used not to be honoured: the previous reader walked
    /// the object's own keys, whose order is arbitrary, so whether a node was
    /// filed under its `name` or its `id` varied between runs of the same
    /// build on the same document.
    private static let nameKeys: [String] = ["name", "fieldname", "id", "key"]

    /// Declared types that mean "this holds fields" rather than "type this in".
    private static let containerTypes: Set<String> = [
        "fieldset", "form", "group", "section", "panel", "page", "step", "container",
    ]

    /// Name endings that mean the same thing, for definitions that do not
    /// declare a type on their containers.
    private static let containerNameSuffixes: [String] = ["fieldset", "fieldsets", "form"]

    /// How deep to walk. A definition nested deeper than this is not a form.
    private static let maximumDepth = 12

    /// Reads a definition out of raw JSON text.
    static func shape(ofJSON text: String) -> PayWaySchemaShape {
        let lowered = text.lowercased()
        let mentions = PayWaySchemaField.securityCheckTypes.contains { lowered.contains($0) }

        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) else {
            return PayWaySchemaShape(
                fields: [],
                containerNames: [],
                mentionsSecurityCheck: mentions,
                characterCount: text.count
            )
        }

        var found: [String: PayWaySchemaField] = [:]
        var containers: Set<String> = []
        var required: Set<String> = []
        collect(root, depth: 0, into: &found, containers: &containers, required: &required)

        // A name that turned out anywhere to be a fieldset or a form is not a
        // field, however it was first seen.
        for name in containers {
            found.removeValue(forKey: name)
        }

        let fields = found.values
            .map { field -> PayWaySchemaField in
                guard required.contains(field.name), !field.isRequiredByForm else { return field }
                return PayWaySchemaField(
                    name: field.name,
                    type: field.type,
                    isRequiredByForm: true,
                    shownFor: field.shownFor
                )
            }
            .sorted { $0.name < $1.name }

        return PayWaySchemaShape(
            fields: fields,
            containerNames: containers.sorted(),
            mentionsSecurityCheck: mentions,
            characterCount: text.count
        )
    }

    private static func collect(
        _ value: Any,
        depth: Int,
        into found: inout [String: PayWaySchemaField],
        containers: inout Set<String>,
        required: inout Set<String>
    ) {
        guard depth <= maximumDepth else { return }

        if let list = value as? [Any] {
            for item in list {
                collect(item, depth: depth + 1, into: &found, containers: &containers, required: &required)
            }
            return
        }

        guard let object = value as? [String: Any] else { return }

        // A node that names itself is either a field or the thing holding them.
        if let name = ownName(of: object) {
            file(name: name, definition: object, into: &found, containers: &containers)
        }

        for (key, child) in object {
            let lowered = key.lowercased()
            // A collection's keys are names in their own right — the
            // JSON-Schema style, where the field name is the key rather than a
            // `name` property.
            if fieldCollectionKeys.contains(lowered), let map = child as? [String: Any] {
                for (candidate, definition) in map where isPlausibleFieldName(candidate) {
                    file(
                        name: candidate,
                        definition: definition as? [String: Any] ?? [:],
                        into: &found,
                        containers: &containers
                    )
                }
            }
            // A list of required names, which is how JSON Schema says it.
            if lowered == "required", let list = child as? [String] {
                for candidate in list where isPlausibleFieldName(candidate) {
                    required.insert(candidate)
                }
            }
            collect(child, depth: depth + 1, into: &found, containers: &containers, required: &required)
        }
    }

    /// Files one named node as either a container or a field.
    private static func file(
        name: String,
        definition: [String: Any],
        into found: inout [String: PayWaySchemaField],
        containers: inout Set<String>
    ) {
        guard !isContainer(definition, name: name) else {
            containers.insert(name)
            return
        }
        let field = PayWaySchemaField(
            name: name,
            type: declaredType(of: definition),
            isRequiredByForm: isRequired(definition),
            shownFor: dependants(of: definition)
        )
        found[name] = merge(found[name], field)
    }

    /// The name a node gives itself, preferring `name` over `id`.
    private static func ownName(of object: [String: Any]) -> String? {
        for preferred in nameKeys {
            guard let key = object.keys.first(where: { $0.lowercased() == preferred }),
                  let text = object[key] as? String else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isPlausibleFieldName(trimmed) else { continue }
            return trimmed
        }
        return nil
    }

    private static func declaredType(of object: [String: Any]) -> String? {
        guard let key = object.keys.first(where: { $0.lowercased() == "type" }),
              let text = object[key] as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Whether a named node groups fields rather than being one.
    private static func isContainer(_ object: [String: Any], name: String) -> Bool {
        if let type = declaredType(of: object), containerTypes.contains(type) { return true }
        let lowered = name.lowercased()
        if containerNameSuffixes.contains(where: { lowered.hasSuffix($0) }) { return true }
        // A node holding a collection of fields is the thing holding them.
        for (key, child) in object where fieldCollectionKeys.contains(key.lowercased()) {
            if let map = child as? [String: Any], !map.isEmpty { return true }
            if let list = child as? [Any], !list.isEmpty { return true }
        }
        return false
    }

    /// The conditions under which the biller shows this field.
    private static func dependants(of object: [String: Any]) -> [String: [String]] {
        guard let key = object.keys.first(where: { $0.lowercased() == "dynamicdependants" }) else {
            return [:]
        }
        return readDependants(object[key])
    }

    private static func readDependants(_ value: Any?) -> [String: [String]] {
        var gates: [String: [String]] = [:]
        switch value {
        case let map as [String: Any]:
            for (field, raw) in map {
                let values = stringList(raw)
                guard !values.isEmpty else { continue }
                gates[field, default: []].append(contentsOf: values)
            }
        case let list as [[String: Any]]:
            // The other shape it arrives in: a list of name-and-values pairs.
            for entry in list {
                guard let name = ownName(of: entry) else { continue }
                let valuesKey = entry.keys.first {
                    ["values", "value", "options"].contains($0.lowercased())
                }
                let values = valuesKey.map { stringList(entry[$0]) } ?? []
                guard !values.isEmpty else { continue }
                gates[name, default: []].append(contentsOf: values)
            }
        default:
            break
        }
        return gates
    }

    private static func stringList(_ value: Any?) -> [String] {
        switch value {
        case let text as String: text.isEmpty ? [] : [text]
        case let list as [String]: list.filter { !$0.isEmpty }
        case let list as [Any]: list.compactMap { $0 as? String }.filter { !$0.isEmpty }
        default: []
        }
    }

    /// Keeps whichever reading of a field knows more about it.
    private static func merge(
        _ existing: PayWaySchemaField?,
        _ incoming: PayWaySchemaField
    ) -> PayWaySchemaField {
        guard let existing else { return incoming }
        return PayWaySchemaField(
            name: incoming.name,
            type: incoming.type ?? existing.type,
            isRequiredByForm: existing.isRequiredByForm || incoming.isRequiredByForm,
            shownFor: existing.shownFor.isEmpty ? incoming.shownFor : existing.shownFor
        )
    }

    private static func isRequired(_ object: [String: Any]) -> Bool {
        for (key, value) in object where key.lowercased() == "required" {
            if let flag = value as? Bool { return flag }
            if let number = value as? NSNumber { return number.boolValue }
        }
        return false
    }

    /// Keeps identifiers and rejects prose, so a `name` holding a label such as
    /// `"Card number"` does not become a field called `Card number`.
    private static func isPlausibleFieldName(_ text: String) -> Bool {
        guard (1...64).contains(text.count), !text.contains(" ") else { return false }
        guard let first = text.unicodeScalars.first,
              CharacterSet.letters.contains(first) || first == "_" else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-."))
        return text.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}
