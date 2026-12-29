import Foundation
import StackbarProtocol

/// Driving adapter that feeds newline-delimited JSON-RPC messages between
/// `FileHandle` streams (typically stdin/stdout) and an `MCPServer`.
public enum MCPStdioTransport {
    public static func serve(
        _ server: MCPServer,
        input: FileHandle = .standardInput,
        output: FileHandle = .standardOutput
    ) async {
        let lines = AsyncStream<Data> { continuation in
            Thread {
                var buffer = LineBuffer()
                while withAutoreleasePool({ () -> Bool in
                    let chunk = input.availableData
                    if chunk.isEmpty { return false }
                    for line in buffer.append(chunk) { continuation.yield(line) }
                    return true
                }) {}
                continuation.finish()
            }.start()
        }
        for await line in lines {
            if let reply = await server.handle(line: line) { output.write(reply) }
        }
    }
}

public extension MCPServer {
    /// Serves stdin/stdout until stdin closes.
    func serveStdio() async {
        await MCPStdioTransport.serve(self)
    }
}
