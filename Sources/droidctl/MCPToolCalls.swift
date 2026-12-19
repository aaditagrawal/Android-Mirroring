import AgentProtocol
import Foundation

/// Keep stdin responsive to cancellation while the app processes phone actions in order.
final class MCPToolCalls {
    private final class Call {
        let id: Data
        var cancelled = false
        var connection: AgentClient?

        init(_ id: Data) { self.id = id }
    }

    private let lock = NSLock()
    private var pending: [Call] = []
    private let worker = DispatchQueue(label: "droidctl.mcp.tools")
    private let work = DispatchGroup()
    private var idle: AgentClient? // Accessed only on the worker.

    func submit(_ id: Data, _ name: String, _ args: [String: Any], reply: @escaping (Result<Data, Error>) -> Void) {
        let call = Call(id)
        let accepted = lock.withLock {
            guard pending.count < 16 else { return false }
            pending.append(call)
            return true
        }
        guard accepted else { return reply(.failure(AgentError.message("Too many pending tool calls"))) }
        worker.async(group: work) { [self] in
            autoreleasepool {
                let result = Result { try execute(call, name, args) }
                let cancelled = lock.withLock {
                    pending.removeFirst()
                    return call.cancelled
                }
                guard !cancelled else { return }
                if case .success = result { idle = call.connection }
                reply(result)
            }
        }
    }

    func cancel(_ id: Data) {
        lock.withLock {
            guard let call = pending.first(where: { !$0.cancelled && $0.id == id }) else { return }
            call.cancelled = true
            call.connection?.interrupt()
        }
    }

    func finish() {
        // Drain piped requests, but a hung app must not keep the subprocess alive after EOF.
        _ = work.wait(timeout: .now() + 2)
    }

    private func execute(_ call: Call, _ name: String, _ args: [String: Any]) throws -> Data {
        func cancelled() -> Bool { lock.withLock { call.cancelled } }
        func send(_ client: AgentClient) throws -> Data {
            try lock.withLock {
                guard !call.cancelled else { throw CancellationError() }
                call.connection = client
            }
            return try client.callMCP(name, args)
        }

        if cancelled() { throw CancellationError() }
        if let client = idle {
            idle = nil
            do { return try send(client) } catch AgentError.writeFailed {
                // Only an incomplete write is safe to retry. A lost reply may follow a successful tap.
                if cancelled() { throw CancellationError() }
            }
        }
        return try send(connectClient(cancelled: cancelled))
    }
}
