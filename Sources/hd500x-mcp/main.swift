import Darwin
import Foundation
import HD500XAgent

// hd500x-mcp: the MCP server an AI agent's app launches (Claude Code, Claude Desktop, …).
// It relays MCP messages (one JSON-RPC message per line on stdin/stdout) to HD500X Editor, which
// owns the USB connection to the pedal, and starts the editor if it isn't running.

let me = Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? CommandLine.arguments[0]
let usage = """
hd500x-mcp — lets AI agents use HD500X Editor (and through it, a POD HD500X) over MCP.

It's meant to be started by an MCP client, not run by hand. To add it:

  Claude Code:     claude mcp add hd500x -- "\(me)"
  Claude Desktop:  in claude_desktop_config.json, under "mcpServers":
                   "hd500x": { "command": "\(me)" }

HD500X Editor must have Pedal › AI Agents › “Let AI agents use the pedal” turned on (it is by default).

"""

if CommandLine.arguments.count > 1 || isatty(0) != 0 {
    FileHandle.standardError.write(Data(usage.utf8))
    exit(CommandLine.arguments.contains { $0 == "-h" || $0 == "--help" } || isatty(0) != 0 ? 0 : 64)
}

signal(SIGPIPE, SIG_IGN)
let socketPath = AgentEndpoint.socketPath

func log(_ text: String) {
    FileHandle.standardError.write(Data("hd500x-mcp: \(text)\n".utf8))
}

/// Opens HD500X Editor in the background: the copy this relay is part of, else the one macOS knows.
func launchEditor() {
    let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() ?? URL(fileURLWithPath: CommandLine.arguments[0])
    let bundle = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = bundle.pathExtension == "app" ? ["-g", bundle.path] : ["-g", "-b", AgentEndpoint.appBundleID]
    open.standardOutput = FileHandle.nullDevice
    open.standardError = FileHandle.nullDevice
    do {
        try open.run()
        open.waitUntilExit()
    } catch {
        log("couldn't start HD500X Editor: \(error)")
    }
}

/// Connects to the editor, starting it and waiting for it if needed.
func connectToEditor() -> Int32? {
    if let fd = try? LocalSocket.connect(to: socketPath) { return fd }
    log("starting HD500X Editor")
    launchEditor()
    let deadline = Date().addingTimeInterval(20)
    while Date() < deadline {
        Thread.sleep(forTimeInterval: 0.25)
        if let fd = try? LocalSocket.connect(to: socketPath) { return fd }
    }
    return nil
}

func reply(_ line: String) {
    LocalSocket.write(1, Data((line + "\n").utf8))
}

func errorReply(id: JSON, _ message: String) -> String {
    let error: JSON = ["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": .string(message)]]
    return error.compactText
}

let unreachable = "HD500X Editor isn't running and couldn't be started, or it isn't letting AI agents in. Open it and check Pedal › AI Agents."

var editor: Int32?
var editorLines: LineReader?
var input = LineReader(fd: 0)

while let line = input.next() {
    guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
    let message = try? JSON(parsing: line)
    // Requests get exactly one reply; notifications and replies to the server get none.
    let id = message?["method"] != nil ? message?["id"] : nil

    // Deliver the message, reconnecting once if the editor was restarted since the last one.
    var delivered = false
    for _ in 0..<2 {
        if editor == nil {
            editor = connectToEditor()
            editorLines = editor.map { LineReader(fd: $0) }
        }
        guard let fd = editor else { break }
        if LocalSocket.write(fd, Data((line + "\n").utf8)) { delivered = true; break }
        close(fd)
        editor = nil
    }
    guard let id else { continue }
    guard delivered, let fd = editor else {
        reply(errorReply(id: id, unreachable))
        continue
    }
    if let answer = editorLines?.next() {
        reply(answer)
    } else {
        // Not retried: the editor may have acted on it before it went away.
        close(fd)
        editor = nil
        reply(errorReply(id: id, "HD500X Editor closed before answering. Check the pedal's state with get_tone before trying again."))
    }
}
