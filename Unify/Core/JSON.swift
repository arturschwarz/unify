import Foundation

typealias JSONObject = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func object(_ key: String) -> JSONObject? { self[key] as? JSONObject }
    func array(_ key: String) -> [Any]? { self[key] as? [Any] }
    func objects(_ key: String) -> [JSONObject] { (self[key] as? [Any])?.compactMap { $0 as? JSONObject } ?? [] }
    /// A non-empty string value; JSON `null`, numbers and empty strings read as nil.
    func string(_ key: String) -> String? {
        guard let value = self[key] as? String, !value.isEmpty else { return nil }
        return value
    }
    func int(_ key: String) -> Int? {
        if let number = self[key] as? NSNumber { return number.intValue }
        if let text = self[key] as? String { return Int(text) }
        return nil
    }
    func int64(_ key: String) -> Int64? {
        if let number = self[key] as? NSNumber { return number.int64Value }
        if let text = self[key] as? String { return Int64(text) }
        return nil
    }
    func bool(_ key: String) -> Bool? { (self[key] as? NSNumber)?.boolValue }
}

func parseJSONObject(_ data: Data) throws -> JSONObject {
    guard let object = try JSONSerialization.jsonObject(with: data) as? JSONObject else {
        throw HTTPFailure("The answer is not a JSON object.")
    }
    return object
}

func jsonData(_ object: JSONObject) -> Data {
    (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
}

/// Visits every object of a JSON tree, depth first.
func walkJSON(_ node: Any?, _ visit: (JSONObject) -> Void) {
    if let object = node as? JSONObject {
        visit(object)
        for value in object.values { walkJSON(value, visit) }
    } else if let array = node as? [Any] {
        for value in array { walkJSON(value, visit) }
    }
}

/// The first value [find] returns while walking the tree.
func firstInJSON<T>(_ node: Any?, _ find: (JSONObject) -> T?) -> T? {
    var found: T?
    walkJSON(node) { object in
        if found == nil { found = find(object) }
    }
    return found
}

/// The text of a `runs` or `simpleText` value.
func runsText(_ object: JSONObject?) -> String? {
    guard let object else { return nil }
    if let simple = object.string("simpleText") { return simple }
    let text = object.objects("runs").compactMap { $0["text"] as? String }.joined()
    return text.isEmpty ? nil : text
}
