import RingIPC
import RingModel
import RingRender
import RingTrace
import Foundation

// The i3 IPC socket. RingIPC speaks the wire protocol; this answers the requests from the window manager's
// state and sends out its events.

/// What the socket asks of the rest of ring.
protocol IPCResponder: AnyObject {
    /// Runs a command string and replies with one result per command, as i3's RUN_COMMAND reply: before it
    /// returns, or later for a command that has to wait for something.
    func runCommand(_ text: String, client: UInt64, reply: @escaping ([[String: Any]]) -> Void)
    var tree: Tree { get }
    func barConfig(id: String) -> [String: Any]?
    var barIDs: [String] { get }
    var version: [String: Any] { get }
    var bindingModes: [String] { get }
    var bindingMode: String { get }
    /// The reply to GET_CONFIG.
    var configReply: [String: Any] { get }
    /// Pushes every pending change to the screen, for SYNC.
    func flush()
    func flushIfNeeded()
}

final class IPCService {
    let path: String
    private var server: IPCServer?
    private weak var responder: IPCResponder?

    init(path: String) {
        self.path = path
    }

    /// Opens the socket. Throws when the path is taken by another running ring or cannot be created.
    func start(responder: IPCResponder) throws {
        self.responder = responder
        let server = try IPCServer(path: path)
        server.start(queue: .main, onDisconnect: { [weak self] client in
            guard let responder = self?.responder,
                  responder.tree.clientReserved.removeValue(forKey: client) != nil else { return }
            responder.flush()
        }) { [weak self] type, payload, client, reply in
            guard let self, let responder = self.responder, IPCMessageType(rawValue: type) == .runCommand else {
                return reply(self?.answer(type, payload) ?? Data("{\"success\":false}".utf8))
            }
            Trace.begin("ipc")
            responder.runCommand(String(decoding: payload, as: UTF8.self), client: client) { reply(self.json($0)) }
            Trace.mark("command")
            responder.flushIfNeeded()
        }
        self.server = server
    }

    func stop() {
        server?.stop()
        server = nil
    }

    var clientCount: Int { server?.clientCount ?? 0 }

    // MARK: Events

    func send(_ event: IPCEventType, _ payload: [String: Any]) {
        guard let server, server.subscriberCount(for: event) > 0, let data = try? I3JSON.data(payload) else { return }
        server.broadcast(event: event, payload: data)
    }

    func send(_ event: IPCEventType, data: Data) {
        guard let server, server.subscriberCount(for: event) > 0 else { return }
        server.broadcast(event: event, payload: data)
    }

    /// Whether anyone listens for an event, so that payloads nobody wants are not built.
    func hasSubscribers(for event: IPCEventType) -> Bool {
        (server?.subscriberCount(for: event) ?? 0) > 0
    }

    // MARK: Requests

    private func json(_ value: Any) -> Data {
        (try? I3JSON.data(value)) ?? Data("{\"success\":false}".utf8)
    }

    private func answer(_ type: UInt32, _ payload: Data) -> Data {
        guard let responder else { return json(["success": false]) }
        let text = String(decoding: payload, as: UTF8.self)
        switch IPCMessageType(rawValue: type) {
        case .getWorkspaces:
            return I3JSON.workspacesData(responder.tree)
        case .getOutputs:
            return I3JSON.outputsData(responder.tree)
        case .getTree:
            return I3JSON.treeData(responder.tree)
        case .getMarks:
            return I3JSON.marksData(responder.tree)
        case .getBarConfig:
            if text.isEmpty { return json(responder.barIDs) }
            return json(responder.barConfig(id: text) ?? ["id": NSNull()])
        case .getVersion:
            return json(responder.version)
        case .getBindingModes:
            return json(responder.bindingModes)
        case .getConfig:
            return json(responder.configReply)
        case .sendTick:
            server?.broadcastTick(payload: text)
            return json(["success": true])
        case .sync:
            // i3 answers once its X requests are through. Here that means: everything is on its way to the screen.
            responder.flush()
            return json(["success": true])
        case .getBindingState:
            return json(["name": responder.bindingMode])
        case .runCommand, .subscribe, nil:
            // RUN_COMMAND is answered in `start` and SUBSCRIBE by the server; an unknown type gets what i3
            // sends for one.
            return json(["success": false, "error": "Unknown message type \(type)"])
        }
    }
}
