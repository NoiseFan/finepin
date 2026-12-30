import Foundation

struct Fixture {
    let title = String(localized: "fixture.title")
}

// value!, try! load(), value as! Int and var value: Int!
let example = #"value! try! load() as! Int"#
let bang = "!"
func present(_ value: Int?, hidden: Bool) -> Bool {
    !hidden && value != nil
}
