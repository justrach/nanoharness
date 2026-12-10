import Loro

/// Only a terminal host status for this phone's exact Stop can speak for that tap.
/// Pending, missing and unknown statuses say nothing about whether the run stopped.
enum ConfirmedStopOutcome: String, Sendable {
    case applied, rejected, superseded, expired

    static func read(in ledger: [LoroValue], id: String, deviceId: String) -> Self? {
        for value in ledger.reversed() {
            guard let row = value.mapValue, row["id"]?.stringValue == id,
                  row["kind"]?.stringValue == "interrupt", row["issuedBy"]?.stringValue == deviceId else { continue }
            return row["status"]?.stringValue.flatMap(Self.init(rawValue:))
        }
        return nil
    }

    var notice: String? {
        switch self {
        case .applied: nil // The run status, not this notice, shows that the response ended.
        case .rejected: "The host couldn’t stop the response."
        case .superseded: "Stop was skipped: the response ended or a newer Stop took priority."
        case .expired: "Stop expired before it could take effect."
        }
    }
}
