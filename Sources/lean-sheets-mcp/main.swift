import Foundation
import SheetAgent

// The MCP server over stdin and stdout: one JSON-RPC message per line each way. Nothing but messages goes to
// stdout; anything else belongs on stderr. It ends when its input does.
if CommandLine.arguments.contains("--version") {
    print("\(MCPServer.name) \(MCPServer.version)")
    exit(0)
}
setvbuf(stdout, nil, _IOLBF, 0)
while let line = readLine(strippingNewline: true) {
    guard !line.trimmingCharacters(in: .whitespaces).isEmpty, let reply = MCPServer.handle(line: line) else { continue }
    print(reply)
    fflush(stdout)
}
