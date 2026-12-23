/// One audio input of the Mac.
public struct AudioInput: Sendable, Equatable {
    public enum Connection: Int, Sendable {
        case builtIn
        /// The microphone of a connected camera.
        case camera
        /// Can be a socket with nothing in it, for example of a dock.
        case wired
        /// Virtual devices and the iPhone.
        case other
        case bluetooth
    }

    public let id: String
    public let name: String
    public let connection: Connection

    public init(id: String, name: String, connection: Connection) {
        self.id = id
        self.name = name
        self.connection = connection
    }
}

/// The input to record when the person chose none: the input of the system.
/// A Bluetooth headset plays all sound in call quality while its microphone
/// is open, so another input replaces it when there is one.
public func automaticInput(system: AudioInput?, inputs: [AudioInput]) -> AudioInput? {
    if let system, system.connection != .bluetooth { return system }
    let best = inputs.min { $0.connection.rawValue < $1.connection.rawValue }
    guard let best, best.connection != .bluetooth else { return system ?? best }
    return best
}
