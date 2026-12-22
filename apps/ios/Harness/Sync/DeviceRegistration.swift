// Publishing this phone as a device.
//
// Every device list — desktop Settings › Devices, the project and tab-strip
// pickers, the web console — is projected from the registry's `devices` rows;
// presence beats alone never create one. A person signed in on their iPhone is
// a device too, so the phone upserts its own row when the workspace starts.
// `platform: "ios"` keeps it out of execution-target pickers: it is a
// viewport, not a computer that runs sessions.

import Foundation

enum DeviceRegistration {
    static let platform = "ios"

    /// The app's version, when the bundle has one (never a placeholder).
    static var appVersion: String? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Fields for this phone's device row. `existingName` keeps a name a
    /// person set on another device (desktop `device_name_on_boot`).
    static func fields(deviceId: String, detectedName: String, existingName: String?,
                       version: String?, createdAt: Int64?, now: Int64) -> [String: JSONValue] {
        let kept = existingName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let detected = detectedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = kept.isEmpty ? (detected.isEmpty ? "iPhone" : detected) : kept
        var fields: [String: JSONValue] = [
            "id": .string(deviceId),
            "name": .string(name),
            "platform": .string(platform),
            "lastSeenAt": .int(now),
            "createdAt": .int(createdAt ?? now),
            "capabilities": .array([]),
        ]
        if let version, !version.isEmpty { fields["version"] = .string(version) }
        return fields
    }
}
