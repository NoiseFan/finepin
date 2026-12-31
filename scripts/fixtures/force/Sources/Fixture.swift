struct Forced {
    var implicit: String!
    func read(_ value: String?, _ any: Any) throws {
        _ = value!
        _ = any as! String
        _ = try! load()
        _ = "value: \(value!)"
    }
}
