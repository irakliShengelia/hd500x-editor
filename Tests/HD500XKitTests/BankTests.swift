import Testing
@testable import HD500XKit

@Suite("Banks")
struct BankTests {
    func at(_ text: String) -> PresetLocation { PresetLocation(parsing: text)! }

    @Test("A bank holds presets A–D of its setlist")
    func presets() {
        let bank = Bank(at("3:5C"))
        #expect(bank.set == 2 && bank.number == 5)
        #expect((0..<4).map { bank.location($0) } == [at("3:5A"), at("3:5B"), at("3:5C"), at("3:5D")])
        #expect(bank.location(4) == nil)
    }

    @Test("Bank up and down wrap within the setlist, as on the pedal")
    func stepping() {
        #expect(Bank(at("1:16D")).stepped(1) == Bank(at("1:1A")))
        #expect(Bank(at("8:1A")).stepped(-1) == Bank(at("8:16A")))
        #expect(Bank(at("2:7B")).stepped(-3).number == 4)
        #expect(Bank(at("2:7B")).stepped(16) == Bank(at("2:7B")))
    }
}
