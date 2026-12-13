import AppKit
import SwiftUI

/// Pedal › AI Agents…: turn agent access on or off, and copy the settings an MCP client needs.
struct AgentSetupSheet: View {
    @Environment(AgentService.self) private var agents
    @Environment(\.dismiss) private var dismiss

    private var claudeCodeCommand: String { "claude mcp add hd500x -- \"\(agents.bridgePath)\"" }

    private var desktopConfig: String {
        let path = agents.bridgePath.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return """
        "hd500x": {
          "command": "\(path)"
        }
        """
    }

    var body: some View {
        @Bindable var agents = agents
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.title2)
                    .foregroundStyle(.purple)
                Text("AI Agents").font(.title2.weight(.semibold))
            }
            Text("Let an AI assistant such as Claude build and adjust tones for you. It works through this app over MCP (Model Context Protocol), so you see every change here as it happens.")
                .fixedSize(horizontal: false, vertical: true)

            Toggle("Let AI agents use the pedal", isOn: $agents.isEnabled)
                .toggleStyle(.switch)
            statusLine

            Divider()

            setting(title: "Claude Code", detail: "Run this once in Terminal:", text: claudeCodeCommand)
            setting(title: "Claude Desktop and other MCP apps",
                    detail: "Add this under \"mcpServers\" in the app's MCP settings (in Claude Desktop: Settings › Developer › Edit Config), then restart the app:",
                    text: desktopConfig)

            if !agents.bridgeExists {
                Label("This copy wasn't built as an app bundle, so the hd500x-mcp relay isn't next to it. Build with scripts/make-app.sh.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .font(.callout)
            }

            Text("Agents change the sound playing now, like the controls here. Nothing is stored until a save, and a save keeps the preset it replaces in Documents › HD500X Editor › Replaced. If this app isn't open, the agent starts it.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
    }

    @ViewBuilder private var statusLine: some View {
        if let problem = agents.problem {
            Label(problem, systemImage: "xmark.octagon").foregroundStyle(.red).font(.callout)
        } else if agents.isListening {
            Label(agents.clientCount == 0 ? "Ready. No agent is connected."
                  : agents.clientCount == 1 ? "An agent is connected." : "\(agents.clientCount) agents are connected.",
                  systemImage: "checkmark.circle")
                .foregroundStyle(.green)
                .font(.callout)
        } else {
            Label("Off. Agents can't reach the pedal.", systemImage: "pause.circle")
                .foregroundStyle(.secondary)
                .font(.callout)
        }
    }

    private func setting(title: String, detail: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 8) {
                Text(text)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.6)))
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .help("Copy")
                .accessibilityLabel("Copy \(title) setting")
            }
        }
    }
}
