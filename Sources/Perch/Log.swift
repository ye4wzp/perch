import os

extension Logger {
    /// `log show --predicate 'subsystem == "dev.local.perch"'`
    static let perch = Logger(subsystem: "dev.local.perch", category: "perch")
}
