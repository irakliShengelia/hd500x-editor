import Foundation

// A Model Context Protocol server: JSON-RPC 2.0, one message per line (the stdio transport's
// framing). Only tools are offered; no resources, prompts or server-to-client requests.

public struct MCPTool: Sendable {
    public let name: String
    public let title: String
    public let description: String
    public let inputSchema: JSON
    /// MCP tool annotations (readOnlyHint, destructiveHint, idempotentHint, openWorldHint).
    public let annotations: JSON

    public init(name: String, title: String, description: String, inputSchema: JSON, annotations: JSON) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.annotations = annotations
    }

    var listing: JSON {
        var annotations = self.annotations.objectValue ?? [:]
        annotations["title"] = .string(title)
        return ["name": .string(name), "title": .string(title), "description": .string(description),
                "inputSchema": inputSchema, "annotations": .object(annotations)]
    }
}

public struct MCPToolResult: Equatable, Sendable {
    public var text: String
    public var isError: Bool

    public init(text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }

    public static func json(_ value: JSON) -> MCPToolResult { MCPToolResult(text: value.prettyText) }
    public static func error(_ message: String) -> MCPToolResult { MCPToolResult(text: message, isError: true) }

    var json: JSON {
        ["content": [["type": "text", "text": .string(text)]], "isError": .bool(isError)]
    }
}

public protocol MCPToolProvider: Sendable {
    var tools: [MCPTool] { get }
    /// Runs a tool. Problems with the arguments or the pedal come back as `isError` results, so the
    /// agent can read them and try again.
    func call(_ name: String, arguments: [String: JSON]) async -> MCPToolResult
}

public struct MCPServerInfo: Sendable {
    public let name: String
    public let title: String
    public let version: String
    /// Told to the agent when it connects: what the server is for and how to use it well.
    public let instructions: String

    public init(name: String, title: String, version: String, instructions: String) {
        self.name = name
        self.title = title
        self.version = version
        self.instructions = instructions
    }
}

public final class MCPServer: Sendable {
    /// Newest first. A client asking for one of these gets it; otherwise it gets the newest.
    public static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    let info: MCPServerInfo
    let provider: MCPToolProvider

    public init(info: MCPServerInfo, provider: MCPToolProvider) {
        self.info = info
        self.provider = provider
    }

    /// Handles one line from the client. Returns the reply line, or nil for notifications.
    public func handle(line: String) async -> String? {
        let message: JSON
        do {
            message = try JSON(parsing: line)
        } catch {
            return Self.error(id: .null, code: -32700, message: "Parse error: \(error.localizedDescription)").compactText
        }
        return await handle(message)?.compactText
    }

    public func handle(_ message: JSON) async -> JSON? {
        guard case .object(let object) = message, let method = object["method"]?.stringValue else {
            if message.arrayValue != nil {
                return Self.error(id: .null, code: -32600, message: "Batches aren't supported")
            }
            // A response to something we never asked: nothing to say.
            return message["id"] == nil ? Self.error(id: .null, code: -32600, message: "Invalid request") : nil
        }
        guard let id = object["id"] else { return nil } // notification (initialized, cancelled, …)
        let params = object["params"]?.objectValue ?? [:]

        switch method {
        case "initialize":
            let asked = params["protocolVersion"]?.stringValue ?? ""
            let version = Self.supportedVersions.contains(asked) ? asked : Self.supportedVersions[0]
            return Self.result(id: id, [
                "protocolVersion": .string(version),
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": .string(info.name), "title": .string(info.title), "version": .string(info.version)],
                "instructions": .string(info.instructions),
            ])
        case "ping":
            return Self.result(id: id, [:])
        case "tools/list":
            return Self.result(id: id, ["tools": .array(provider.tools.map(\.listing))])
        case "tools/call":
            guard let name = params["name"]?.stringValue else {
                return Self.error(id: id, code: -32602, message: "tools/call needs a tool name")
            }
            guard provider.tools.contains(where: { $0.name == name }) else {
                return Self.error(id: id, code: -32602, message: "Unknown tool: \(name)")
            }
            let arguments = params["arguments"]?.objectValue ?? [:]
            return Self.result(id: id, await provider.call(name, arguments: arguments).json)
        case "resources/list":
            return Self.result(id: id, ["resources": []])
        case "prompts/list":
            return Self.result(id: id, ["prompts": []])
        default:
            return Self.error(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    static func result(id: JSON, _ result: JSON) -> JSON {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func error(id: JSON, code: Int, message: String) -> JSON {
        ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)]]
    }
}
