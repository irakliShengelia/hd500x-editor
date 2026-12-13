import Foundation
import Testing
@testable import HD500XAgent
@testable import HD500XKit

/// Invented model names: tests don't use Line 6's.
private let testCatalog = ModelCatalog(
    source: .builtIn,
    modelNames: [
        0x0007_0001: "Test Clean", 0x0007_0002: "Test Clean Pre", 0x0007_0003: "Test Crunch",
        0x0107_0001: "Test 4x12", 0x0107_0002: "Test 1x12",
        0x0204_0001: "Test Plate", 0x0204_0002: "Test Spring", 0x0202_0001: "Test Echo",
        0x0007_0004: "Test Plate Amp",
    ],
    fxParameters: [
        0x0204_0001: [ParameterInfo(id: 0x3F10_0000, name: "DECAY"), ParameterInfo(id: 0x3F10_0001, name: "MIX"),
                      ParameterInfo(id: 0x3F10_0002, name: "TONE", isMain: false)],
    ],
    ampKnobLabels: [:], preampOnly: [0x0007_0002],
    mics: (1...8).map { (name: "Test Mic \($0)\($0 == 4 ? " Ribbon" : "")", picture: nil) }
)

private func sampleTone() -> PresetBody {
    var b = BodyBuilder(name: "Agent Test")
    b.block(.ampA, model: 0x0007_0003, lane: 7, params: [(0x3F10_0003, 0.6299999952), (0x3F10_0000, 0.5)])
    b.block(.cabA, model: 0x0107_0001, lane: 7)
    b.block(.fx(1), model: 0x0204_0001, lane: 3, on: false, params: [(0x3F10_0001, 0.17), (0x3F10_0000, 0.33), (0x3F10_0002, 0.5)])
    var body = b.body
    body.setCabSetting(.mic, .cabA, value: 3)
    body.setCabSetting(.lowCut, .cabA, value: 0.25)
    return body
}

/// Records the calls it gets.
private final class FakeProvider: MCPToolProvider, @unchecked Sendable {
    var calls: [(String, [String: JSON])] = []
    var tools: [MCPTool] { ToneTools.definitions }
    func call(_ name: String, arguments: [String: JSON]) async -> MCPToolResult {
        calls.append((name, arguments))
        return name == "get_status" ? .json(["connected": true]) : .error("nope")
    }
}

@Suite("AI agents: MCP")
struct MCPTests {
    @Test func jsonRoundTripsAndEscapes() throws {
        let value = try JSON(parsing: #"{"b":[1,2.5,true,null,"x\"y\n"],"a":{}}"#)
        #expect(value["b"]?.arrayValue?.count == 5)
        #expect(value["b"]?.arrayValue?[2] == .bool(true))
        #expect(value.compactText == #"{"a":{},"b":[1,2.5,true,null,"x\"y\n"]}"#)
        #expect(try JSON(parsing: value.prettyText) == value)
    }

    @Test func initializeNegotiatesTheProtocolVersion() async throws {
        let server = MCPServer(info: ToneTools.serverInfo, provider: FakeProvider())
        let known = try #require(await server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#))
        let reply = try JSON(parsing: known)
        #expect(reply["id"] == 1)
        #expect(reply["result"]?["protocolVersion"] == "2025-06-18")
        #expect(reply["result"]?["capabilities"]?["tools"] != nil)
        #expect(reply["result"]?["instructions"]?.stringValue?.contains("save_tone") == true)

        let unknown = try #require(await server.handle(line: #"{"jsonrpc":"2.0","id":"x","method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#))
        #expect(try JSON(parsing: unknown)["result"]?["protocolVersion"] == .string(MCPServer.supportedVersions[0]))
    }

    @Test func notificationsGetNoReplyAndMistakesGetErrors() async throws {
        let server = MCPServer(info: ToneTools.serverInfo, provider: FakeProvider())
        #expect(await server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        let missing = try JSON(parsing: #require(await server.handle(line: #"{"jsonrpc":"2.0","id":2,"method":"sampling/whatever"}"#)))
        #expect(missing["error"]?["code"] == -32601)
        let garbled = try JSON(parsing: #require(await server.handle(line: "{not json")))
        #expect(garbled["error"]?["code"] == -32700)
        #expect(garbled["id"] == .null)
        let noTool = try JSON(parsing: #require(await server.handle(line: #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"make_coffee"}}"#)))
        #expect(noTool["error"]?["code"] == -32602)
    }

    @Test func toolCallsReachTheProviderWithTheirArguments() async throws {
        let provider = FakeProvider()
        let server = MCPServer(info: ToneTools.serverInfo, provider: provider)
        let ok = try JSON(parsing: #require(await server.handle(line: #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_status","arguments":{}}}"#)))
        #expect(ok["result"]?["isError"] == false)
        #expect(ok["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue?.contains("\"connected\": true") == true)
        let failed = try JSON(parsing: #require(await server.handle(line: #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"set_model","arguments":{"block":"FX 1","model":"Test Plate"}}}"#)))
        #expect(failed["result"]?["isError"] == true)
        #expect(provider.calls.last?.1["model"] == "Test Plate")
    }

    @Test func everyToolHasAUsableSchema() async throws {
        let server = MCPServer(info: ToneTools.serverInfo, provider: FakeProvider())
        let list = try JSON(parsing: #require(await server.handle(line: #"{"jsonrpc":"2.0","id":6,"method":"tools/list"}"#)))
        let tools = try #require(list["result"]?["tools"]?.arrayValue)
        #expect(tools.count == ToneTools.definitions.count)
        #expect(Set(tools.compactMap { $0["name"]?.stringValue }).count == tools.count)
        for tool in tools {
            let schema = try #require(tool["inputSchema"])
            #expect(schema["type"] == "object")
            let properties = schema["properties"]?.objectValue ?? [:]
            for required in schema["required"]?.arrayValue ?? [] {
                #expect(properties[required.stringValue ?? ""] != nil, "\(tool["name"]!) requires a property it doesn't define")
            }
            #expect(tool["annotations"]?["readOnlyHint"] != nil)
        }
        let readOnly = Set(tools.filter { $0["annotations"]?["readOnlyHint"] == true }.compactMap { $0["name"]?.stringValue })
        #expect(readOnly == ["get_status", "get_tone", "list_presets", "list_models", "list_backups"])
    }
}

@Suite("AI agents: tone tools")
struct ToneToolTests {
    let describer = ToneDescriber(catalog: testCatalog)

    @Test func blockNamesAreForgiving() {
        #expect(BlockSlot(agentName: "Amp A") == .ampA)
        #expect(BlockSlot(agentName: "ampb") == .ampB)
        #expect(BlockSlot(agentName: "cab_a") == .cabA)
        #expect(BlockSlot(agentName: "fx 8") == .fx(8))
        #expect(BlockSlot(agentName: "FX9") == nil)
        #expect(BlockSlot(agentName: "reverb") == nil)
    }

    @Test func locationsUseThePedalsBankNames() throws {
        let location = try #require(try PresetLocation.parse("1:5D"))
        #expect(location.set == 0 && location.preset == 19)
        #expect(location.agentText == "1:5D")
        #expect(try PresetLocation.parse(nil) == nil)
        #expect(throws: ToolFailure.self) { try PresetLocation.parse("9:1A") }
        #expect(throws: ToolFailure.self) { try PresetLocation.parse("1:45") }
    }

    @Test func valuesAreCheckedAgainstTheParameter() throws {
        let knob = Parameter(id: 0x3F10_0001, rawValue: 0, heel: 0, toe: 0, controller: 0)
        #expect(try ParameterValue.parse(0.35, for: knob, name: "MIX") == .float(0.35))
        do {
            _ = try ParameterValue.parse(35, for: knob, name: "MIX")
            Issue.record("35 should be refused")
        } catch let failure as ToolFailure {
            #expect(failure.description.contains("give 0.35"))
        }
        let key = Parameter(id: 0x3F00_1801, rawValue: 0, heel: 0, toe: 0, controller: 0)
        #expect(try ParameterValue.parse(3, for: key, name: "KEY") == .int(3))
        #expect(throws: ToolFailure.self) { try ParameterValue.parse(2.5, for: key, name: "KEY") }
        #expect(throws: ToolFailure.self) { try ParameterValue.parse(12, for: key, name: "KEY") }
        let sync = Parameter(id: ParameterID.tempoSync, rawValue: 0, heel: 0, toe: 0, controller: 0)
        let notes = ParameterDisplay.choices(Units.choiceList(type: 4, words: [:])!)
        #expect(try ParameterValue.parse("Dotted 1/8", for: sync, name: "TEMPO SYNC", display: notes) == .int(9))
        #expect(try ParameterValue.parse("1/4", for: sync, name: "TEMPO SYNC", display: notes) == .int(7))
        #expect(try ParameterValue.parse("off", for: sync, name: "TEMPO SYNC", display: notes) == .int(0))
        #expect(try ParameterValue.parse(false, for: sync, name: "TEMPO SYNC", display: notes) == .int(0))
        #expect(throws: ToolFailure.self) { try ParameterValue.parse(7, for: sync, name: "TEMPO SYNC", display: notes) }
        #expect(throws: ToolFailure.self) { try ParameterValue.parse("1/3", for: sync, name: "TEMPO SYNC", display: notes) }
    }

    @Test func footswitchesAreNamed() throws {
        #expect(try Footswitch.parse("FS3") == 3)
        #expect(try Footswitch.parse("fs 8") == 8)
        #expect(try Footswitch.parse(5) == 5)
        #expect(try Footswitch.parse("EXP toe switch") == 9)
        #expect(try Footswitch.parse("none") == 0)
        #expect(throws: ToolFailure.self) { try Footswitch.parse("FS9") }
        #expect(throws: ToolFailure.self) { try Footswitch.parse(2.5) }
        #expect(Footswitch.name(9) == "EXP toe" && Footswitch.name(4) == "FS4")
    }

    @Test func pedalSettingsAreChecked() throws {
        let knob = Parameter(id: 0x3F10_0001, rawValue: 0, heel: 0, toe: 0, controller: 0)
        let follow = try PedalSetting.parse(pedal: "EXP 2", heel: 0.1, toe: 0.9, for: knob, name: "MIX")
        #expect(follow == PedalSetting(controller: 2, heel: 0.1, toe: 0.9))
        #expect(try PedalSetting.parse(pedal: "none", heel: nil, toe: nil, for: knob, name: "MIX").controller == 0)
        #expect(try PedalSetting.parse(pedal: nil, heel: nil, toe: nil, for: knob, name: "MIX").isEmpty)
        #expect(throws: ToolFailure.self) { try PedalSetting.parse(pedal: "EXP 3", heel: nil, toe: nil, for: knob, name: "MIX") }
        #expect(throws: ToolFailure.self) { try PedalSetting.parse(pedal: nil, heel: 1.5, toe: nil, for: knob, name: "MIX") }
        let key = Parameter(id: 0x3F00_1801, rawValue: 0, heel: 0, toe: 0, controller: 0)
        #expect(throws: ToolFailure.self) { try PedalSetting.parse(pedal: "EXP 1", heel: nil, toe: nil, for: key, name: "KEY") }
        let unknown = Parameter(id: 0x3F10_0002, rawValue: 0, heel: 0, toe: 1, controller: 3)
        #expect(throws: ToolFailure.self) { try PedalSetting.parse(pedal: nil, heel: 0.2, toe: nil, for: unknown, name: "X") }
    }

    @Test func modelsResolveByNamePartOrId() throws {
        #expect(try describer.resolveModel("test plate", for: .fx(2)) == 0x0204_0001)
        #expect(try describer.resolveModel("Spring", for: .fx(2)) == 0x0204_0002)
        #expect(try describer.resolveModel("Test Clean", for: .ampB) == 0x0007_0001) // exact beats "Test Clean Pre"
        #expect(try describer.resolveModel("0x0107_0002".replacingOccurrences(of: "_", with: ""), for: .cabA) == 0x0107_0002)
        #expect(throws: ToolFailure.self) { try describer.resolveModel("None", for: .fx(5)) }
        #expect(throws: ToolFailure.self) { try describer.resolveModel("0x020DFFFF", for: .fx(5)) }
        #expect(throws: ToolFailure.self) { try describer.resolveModel("0x02FF0001", for: .fx(5)) } // not a model
        do {
            _ = try describer.resolveModel("Test", for: .fx(1))
            Issue.record("an ambiguous name should be refused")
        } catch let failure as ToolFailure {
            #expect(failure.description.contains("several models"))
        }
        do {
            _ = try describer.resolveModel("Test Plate", for: .ampA) // not "Test Plate Amp"
            Issue.record("an effect can't go in an amp block")
        } catch let failure as ToolFailure {
            #expect(failure.description == "Test Plate is a reverb model; Amp A can't hold it.")
        }
    }

    @Test func parametersResolveByNameOrId() throws {
        let fx1 = sampleTone().blocks.first { $0.slot == .fx(1) }!
        #expect(try describer.resolveParameter("decay", in: fx1).id == 0x3F10_0000)
        #expect(try describer.resolveParameter("0x3F100002", in: fx1).id == 0x3F10_0002)
        do {
            _ = try describer.resolveParameter("FEEDBACK", in: fx1)
            Issue.record("FEEDBACK isn't one of its knobs")
        } catch let failure as ToolFailure {
            #expect(failure.description.contains("DECAY, MIX, TONE"))
        }
    }

    @Test func tonesAreDescribedInPedalOrder() throws {
        let tone = describer.describe(sampleTone(), extra: ["source": "playing now"])
        #expect(tone["name"] == "Agent Test")
        #expect(tone["source"] == "playing now")
        let blocks = try #require(tone["blocks"]?.arrayValue)
        #expect(blocks.count == 12)
        let fx1 = try #require(blocks.first { $0["block"] == "FX 1" })
        #expect(fx1["model"] == "Test Plate")
        #expect(fx1["kind"] == "Reverb")
        #expect(fx1["on"] == false)
        #expect(fx1["parameters"]?.arrayValue?.map { $0["name"]!.stringValue! } == ["DECAY", "MIX", "TONE"])
        #expect(fx1["parameters"]?.arrayValue?.last?["secondary"] == true)
        let amp = try #require(blocks.first { $0["block"] == "Amp A" })
        #expect(amp["parameters"]?.arrayValue?.first?["name"] == "DRIVE")
        #expect(amp["parameters"]?.arrayValue?.first?["value"] == 0.63)
        #expect(blocks.first { $0["block"] == "FX 2" }?["empty"] == true)
        let cab = try #require(blocks.first { $0["block"] == "Cab A" }?["parameters"]?.arrayValue)
        #expect(cab.map { $0["name"]!.stringValue! } == ["MIC", "E.R.", "LOW CUT", "RES LEVEL", "THUMP", "DECAY"])
        #expect(cab[0]["value"] == "Test Mic 4 Ribbon")
        #expect(cab[0]["choices"]?.arrayValue?.count == 8)
        #expect(cab[2]["value"] == 0.25)
        #expect(tone["signalChain"]?["pathA"]?.arrayValue?.contains("FX 1 (Test Plate) off") == true)
    }

    @Test func cabSettingsResolveByNameAndMicsByName() throws {
        #expect(try describer.resolveCabSetting("low cut") == .lowCut)
        #expect(try describer.resolveCabSetting("E.R.") == .earlyReflections)
        #expect(try describer.resolveCabSetting("early reflections") == .earlyReflections)
        #expect(try describer.resolveCabSetting("res_level") == .resLevel)
        #expect(throws: ToolFailure.self) { try describer.resolveCabSetting("DRIVE") }
        #expect(try describer.cabValue("ribbon", for: .mic) == 3)
        #expect(try describer.cabValue("Test Mic 7", for: .mic) == 6)
        #expect(try describer.cabValue(5, for: .mic) == 5)
        #expect(throws: ToolFailure.self) { try describer.cabValue("Test Mic", for: .mic) }   // several match
        #expect(throws: ToolFailure.self) { try describer.cabValue(8, for: .mic) }
        #expect(try describer.cabValue(0.3, for: .thump) == 0.3)
        #expect(throws: ToolFailure.self) { try describer.cabValue(30, for: .thump) }
    }

    @Test func modelListsFilterByKindAndName() throws {
        let reverbs = try describer.listModels(kind: "reverb", search: nil, includeParameters: true)
        #expect(reverbs["count"] == 2)
        #expect(reverbs["models"]?.arrayValue?.first?["parameters"]?.arrayValue?.first == "DECAY")
        let preamps = try describer.listModels(kind: "preamp", search: nil, includeParameters: false)
        #expect(preamps["models"]?.arrayValue?.map { $0["name"]!.stringValue! } == ["Test Clean Pre"])
        let echo = try describer.listModels(kind: nil, search: "echo", includeParameters: false)
        #expect(echo["models"]?.arrayValue?.first?["blocks"] == "FX 1–8")
        #expect(throws: ToolFailure.self) { try describer.listModels(kind: "kazoo", search: nil, includeParameters: false) }
    }
}

@Suite("AI agents: local socket")
struct LocalSocketTests {
    @Test func linesGoBackAndForthUntilStopped() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("hd5x-\(UUID().uuidString.prefix(8))")
        let path = directory.appendingPathComponent("a.sock").path
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = LocalSocketServer(path: path) { line in line == "quiet" ? nil : line.uppercased() }
        try server.start()
        #expect(throws: LocalSocketError.alreadyInUse(path)) { try LocalSocketServer(path: path) { _ in nil }.start() }

        let fd = try LocalSocket.connect(to: path)
        defer { close(fd) }
        var lines = LineReader(fd: fd)
        #expect(LocalSocket.write(fd, Data("quiet\nhello\n".utf8)))
        #expect(lines.next() == "HELLO")
        #expect(LocalSocket.write(fd, Data("pedal\n".utf8)))
        #expect(lines.next() == "PEDAL")

        server.stop()
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(throws: LocalSocketError.self) { try LocalSocket.connect(to: path) }
    }
}
