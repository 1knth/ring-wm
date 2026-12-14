import Darwin

/// Where the time of one action goes, from the event that caused it to the end of the commit that carried it
/// out. Off unless `RING_TRACE` is set; then every traced action writes one line to standard error:
///
///     trace key: tap 0.21  binding 0.02  command 0.08  render 0.11  spaces 0.35  frames 0.02 ... = 1.31 ms
///
/// Each number is the time since the stage before it, the first one since the event was made. Main thread only.
public enum Trace {
    public static var isOn = getenv("RING_TRACE") != nil

    private static var name = ""
    private static var origin: UInt64 = 0
    private static var last: UInt64 = 0
    private static var stages: [(StaticString, UInt64)] = []
    private static var isOpen = false

    public static var now: UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    /// Starts a trace. `eventTime` is when the event was made, on the uptime clock in nanoseconds (a CGEvent's
    /// timestamp); without one the trace starts now.
    public static func begin(_ what: String, eventTime: UInt64? = nil) {
        guard isOn else { return }
        name = what
        origin = eventTime ?? now
        last = origin
        stages.removeAll(keepingCapacity: true)
        isOpen = true
    }

    public static func mark(_ stage: StaticString) {
        guard isOpen else { return }
        let time = now
        stages.append((stage, time &- last))
        last = time
    }

    public static func end() {
        guard isOpen else { return }
        isOpen = false
        var line = "trace \(name):"
        for (stage, nanos) in stages { line += " \(stage) \(milliseconds(nanos))" }
        line += " = \(milliseconds(last &- origin)) ms\n"
        fputs(line, stderr)
    }

    private static func milliseconds(_ nanos: UInt64) -> String {
        let hundredths = (nanos + 5_000) / 10_000
        let fraction = hundredths % 100
        return "\(hundredths / 100).\(fraction < 10 ? "0" : "")\(fraction)"
    }
}
