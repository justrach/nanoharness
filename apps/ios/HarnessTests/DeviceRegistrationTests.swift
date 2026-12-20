// The phone registers its own device row so it appears in every device list
// (desktop Settings › Devices, the web console's registry projection) while
// `platform: "ios"` keeps it out of execution-target pickers.

import XCTest
@testable import Harness

final class DeviceRegistrationFieldsTests: XCTestCase {
    func testFieldsNameThePhoneAndStampPlatformAndTimes() {
        let fields = DeviceRegistration.fields(
            deviceId: "ios-synthetic", detectedName: "  Synthetic iPhone \n",
            existingName: nil, version: "0.2.283", createdAt: nil, now: 1_000)
        XCTAssertEqual(fields["id"], .string("ios-synthetic"))
        XCTAssertEqual(fields["name"], .string("Synthetic iPhone"))
        XCTAssertEqual(fields["platform"], .string("ios"))
        XCTAssertEqual(fields["version"], .string("0.2.283"))
        XCTAssertEqual(fields["lastSeenAt"], .int(1_000))
        XCTAssertEqual(fields["createdAt"], .int(1_000))
        XCTAssertEqual(fields["capabilities"], .array([]))
    }

    func testFieldsKeepANameRenamedOnAnotherDeviceAndTheOriginalAddedTime() {
        let fields = DeviceRegistration.fields(
            deviceId: "ios-synthetic", detectedName: "iPhone",
            existingName: "  Rach's phone  ", version: nil, createdAt: 400, now: 1_000)
        XCTAssertEqual(fields["name"], .string("Rach's phone"))
        XCTAssertEqual(fields["createdAt"], .int(400))
        XCTAssertEqual(fields["lastSeenAt"], .int(1_000))
        XCTAssertNil(fields["version"], "a missing app version is omitted, never a placeholder")
    }

    func testFieldsFallBackToIPhoneWhenTheDeviceNameIsBlank() {
        let fields = DeviceRegistration.fields(
            deviceId: "ios-synthetic", detectedName: "  \t\n", existingName: " ",
            version: "", createdAt: nil, now: 50)
        XCTAssertEqual(fields["name"], .string("iPhone"))
        XCTAssertNil(fields["version"])
    }
}

@MainActor
final class DeviceRegistrationTests: XCTestCase {
    private let config = AppConfig(edgeURL: URL(string: "http://localhost:1")!, mode: .dev,
                                   userId: "device-tests", orgId: "tests",
                                   deviceId: "ios-synthetic", deviceName: "Synthetic iPhone")
    private let phoneId = "ios-synthetic"

    func testAFreshPhoneRegistersItsOwnDeviceRow() {
        let doc = RegistryDoc(deviceId: phoneId)
        doc.applyState(seq: 1, full: true, gcFloor: 0, rows: [
            RegistryRow(kind: "devices", id: "host-mac", seq: 1, deleted: false, delHlc: nil,
                        fields: ["id": .string("host-mac"), "name": .string("Studio"),
                                 "platform": .string("macos"), "createdAt": .int(1)],
                        clocks: [:]),
        ])
        let store = WorkspaceStore(config: config, doc: doc)
        store.registerDevice()

        let row = doc.overlayRow(kind: "devices", id: phoneId)
        XCTAssertEqual(row?.fields["name"], .string("Synthetic iPhone"))
        XCTAssertEqual(row?.fields["platform"], .string("ios"))
        XCTAssertEqual(row?.fields["capabilities"], .array([]))
        XCTAssertGreaterThan(row?.fields["lastSeenAt"]?.int64Value ?? 0, 0)
        XCTAssertEqual(row?.fields["createdAt"]?.int64Value,
                       row?.fields["lastSeenAt"]?.int64Value)
        if let version = DeviceRegistration.appVersion {
            XCTAssertEqual(row?.fields["version"], .string(version))
        }
        // The list the rest of the app reads now names this phone.
        let listed = store.devices.first { $0.id == phoneId }
        XCTAssertEqual(listed?.name, "Synthetic iPhone")
        XCTAssertEqual(listed?.platform, "ios")
        // The write is queued as this device's own upsert.
        let op = doc.pending.last?.ops.last
        XCTAssertEqual(op?.kind, "devices")
        XCTAssertEqual(op?.id, phoneId)
        XCTAssertEqual(op?.op, .upsert)
    }

    func testRegistrationKeepsADesktopRenameAndTheAddedTime() {
        let doc = RegistryDoc(deviceId: phoneId)
        doc.applyState(seq: 1, full: true, gcFloor: 0, rows: [
            RegistryRow(kind: "devices", id: phoneId, seq: 1, deleted: false, delHlc: nil,
                        fields: ["id": .string(phoneId), "name": .string("Rach's phone"),
                                 "platform": .string("ios"), "createdAt": .int(1_700_000_000_000)],
                        clocks: ["name": encodeHlc(ms: 2_000, counter: 0, device: "host-mac")]),
        ])
        let store = WorkspaceStore(config: config, doc: doc)
        store.registerDevice()

        let row = doc.overlayRow(kind: "devices", id: phoneId)
        XCTAssertEqual(row?.fields["name"], .string("Rach's phone"))
        XCTAssertEqual(row?.fields["createdAt"], .int(1_700_000_000_000))
        XCTAssertEqual(store.devices.first { $0.id == phoneId }?.name, "Rach's phone")
    }

    func testARemovedPhoneComesBackWhenItLaunchesAgain() {
        let doc = RegistryDoc(deviceId: phoneId)
        doc.applyState(seq: 1, full: true, gcFloor: 0, rows: [
            RegistryRow(kind: "devices", id: phoneId, seq: 1, deleted: true,
                        delHlc: encodeHlc(ms: 1, counter: 0, device: "host-mac"),
                        fields: [:], clocks: [:]),
        ])
        let store = WorkspaceStore(config: config, doc: doc)
        XCTAssertNil(store.devices.first { $0.id == phoneId })
        store.registerDevice()
        XCTAssertEqual(store.devices.first { $0.id == phoneId }?.platform, "ios")
    }
}
