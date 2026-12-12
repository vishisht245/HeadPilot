import AppKit
import IOBluetooth

enum MotionProtocol: Equatable, Hashable, Sendable {
    case coreMotion
    case androidHeadTracker
}

enum HeadsetVisualModel: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case wfXM5
    case whXM5
    case whClassic
    case twsBuds

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .wfXM5: "WF-XM5"
        case .whXM5: "WH-XM5"
        case .whClassic: "WH-XM4"
        case .twsBuds: "Earbuds"
        }
    }

    var displayName: String {
        switch self {
        case .wfXM5: "Sony WF-1000XM5"
        case .whXM5: "Sony WH-1000XM5"
        case .whClassic: "Sony WH-1000XM4 / ULT"
        case .twsBuds: "TWS Earbuds"
        }
    }
}

/// Shared headphone model recognition across Bluetooth discovery and CoreAudio routing.
enum HeadphoneCatalog {
    static let coreMotionExactNames = ["airpods pro", "airpods max", "fit pro", "beats studio pro"]
    static let androidHIDNames = [
        "wf-1000xm5", "wh-1000xm5",
        "wf-1000xm6", "wh-1000xm6",
        "ult wear", "wh-ult900n",
        "linkbuds", "pixel buds pro",
    ]
    static let generalNames = [
        "wf-1000", "wh-1000",
        "wh-ult", "ult wear",
        "pixel buds", "linkbuds",
        "earbuds", "sony",
        "airpods", "beats",
    ]

    static func motionProtocol(forName name: String) -> MotionProtocol? {
        let n = name.lowercased()
        if coreMotionExactNames.contains(where: n.contains) { return .coreMotion }
        if n.contains("airpods") && !n.contains("2nd") && !n.contains("1st") { return .coreMotion }
        if androidHIDNames.contains(where: n.contains) { return .androidHeadTracker }
        return nil
    }

    static func isSupportedHeadphoneName(_ name: String) -> Bool {
        let n = name.lowercased()
        return generalNames.contains(where: n.contains)
    }
}

struct HeadphoneDevice: Identifiable, Equatable, Hashable, Sendable {
    /// Bluetooth address, e.g. "a1-b2-c3-d4-e5-f6".
    let id: String
    let name: String
    let isConnected: Bool
    let isPaired: Bool

    var motionProtocol: MotionProtocol? {
        HeadphoneCatalog.motionProtocol(forName: name)
    }

    var likelySupportsMotion: Bool { motionProtocol != nil }

    var protocolLabel: String {
        switch motionProtocol {
        case .coreMotion: "macOS Spatial Motion"
        case .androidHeadTracker: "Android Head Tracker HID"
        case nil: "No head tracking"
        }
    }

    var isOverEar: Bool {
        let n = name.lowercased()
        if n.contains("wf-") || n.contains("pixel buds") || n.contains("linkbuds") || n.contains("earbuds") || n.contains("fit pro") {
            return false
        }
        return n.contains("wh-") || n.contains("ult") || n.contains("max") || n.contains("studio")
    }

    var visualModel: HeadsetVisualModel {
        let n = name.lowercased()
        if n.contains("wh-1000xm5") || n.contains("wh-1000xm6") || n.contains("max") {
            return .whXM5
        }
        if n.contains("wh-1000xm4") || n.contains("wh-1000xm3") || n.contains("ult") || n.contains("wh-ult") || n.contains("studio") {
            return .whClassic
        }
        if isOverEar { return .whXM5 }
        if n.contains("wf-1000xm5") || n.contains("wf-1000xm6") || n.contains("wf-1000") || n.contains("sony") {
            return .wfXM5
        }
        return .twsBuds
    }

    var symbol: String {
        let n = name.lowercased()
        if isOverEar { return "headphones" }
        if n.contains("wf-") || n.contains("buds") || n.contains("earbuds") || n.contains("linkbuds") || n.contains("fit") {
            return "earbuds"
        }
        return "headphones"
    }
}

enum BluetoothDeviceFilter {
    static let audioMajorClass: UInt32 = 0x04

    static func isHeadphoneLike(_ device: IOBluetoothDevice) -> Bool {
        if HeadphoneCatalog.isSupportedHeadphoneName(device.name ?? "") { return true }
        return device.deviceClassMajor == audioMajorClass
    }

    static func model(_ device: IOBluetoothDevice) -> HeadphoneDevice {
        HeadphoneDevice(
            id: device.addressString ?? UUID().uuidString,
            name: device.name ?? "Unknown device",
            isConnected: device.isConnected(),
            isPaired: device.isPaired()
        )
    }
}

/// Lists and connects already-paired headphones.
final class BluetoothService: Sendable {
    func pairedHeadphones() -> [HeadphoneDevice] {
        guard let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return [] }
        return devices
            .filter(BluetoothDeviceFilter.isHeadphoneLike)
            .map(BluetoothDeviceFilter.model)
            .sorted { lhs, rhs in
                if lhs.isConnected != rhs.isConnected { return lhs.isConnected }
                if lhs.likelySupportsMotion != rhs.likelySupportsMotion { return lhs.likelySupportsMotion }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    /// Opens a baseband connection. Blocking in IOBluetooth, so run off the main thread.
    func connect(address: String) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            guard let device = IOBluetoothDevice(addressString: address) else { return false }
            if device.isConnected() { return true }
            return device.openConnection() == kIOReturnSuccess
        }.value
    }

    func disconnect(address: String) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            guard let device = IOBluetoothDevice(addressString: address) else { return false }
            guard device.isConnected() else { return true }
            return device.closeConnection() == kIOReturnSuccess
        }.value
    }

    static func openSystemBluetoothSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
            NSWorkspace.shared.open(url)
        }
    }
}
