import Foundation
import SheetAgent

// The MCP server over stdin and stdout: one JSON-RPC message per line each way. Nothing but messages goes to
// stdout; anything else belongs on stderr. It ends when its input does.
if CommandLine.arguments.contains("--version") {
    print("\(MCPServer.name) \(MCPServer.version)")
    exit(0)
}
// Replies are written straight to the handle, unbuffered, so each one reaches the client as soon as it's made.
// That also keeps Windows' text mode out of it: a line ends in "\n" there too, not "\r\n". Reading goes through
// `readLine`, which takes either ending.
let output = FileHandle.standardOutput
while let line = readLine(strippingNewline: true) {
    guard !line.trimmingCharacters(in: .whitespaces).isEmpty, let reply = MCPServer.handle(line: line) else { continue }
    output.write(Data((reply + "\n").utf8))
}
