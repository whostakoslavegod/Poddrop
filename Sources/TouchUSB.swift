import Foundation
import IOKit

/// A touch in normal USB mode can appear in Finder without mounting a volume.
/// Match the device node (never its interfaces), without pairing or opening it.
enum TouchUSB {
    // The registry ID lasts only for this connection. Replacing a player with
    // another of the same model must not keep the previous music list.
    struct Connection: Equatable {
        let product: UInt16
        let registryID: UInt64
    }

    // Generations 1, 2, 3, 4 and 5–7. Excludes recovery, DFU and other Apple devices.
    static let products: Set<UInt16> = [0x1291, 0x1293, 0x1296, 0x1299, 0x129E, 0x12AA]

    fileprivate static var matching: CFDictionary {
        [kIOProviderClassKey: "IOUSBHostDevice", kIOPropertyMatchKey: ["idVendor": 0x05AC]] as CFDictionary
    }

    static func connected() -> [Connection] {
        var iterator: io_iterator_t = 0
        #if PODDROP_LEGACY
        let port = kIOMasterPortDefault
        #else
        let port = kIOMainPortDefault
        #endif
        guard IOServiceGetMatchingServices(port, matching, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result = [Connection]()
        drain(iterator) { device in
            var entry: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(device, &entry) == KERN_SUCCESS,
                  let property = IORegistryEntryCreateCFProperty(device, "idProduct" as CFString, kCFAllocatorDefault, 0),
                  let value = property.takeRetainedValue() as? NSNumber,
                  let id = UInt16(exactly: value.intValue), products.contains(id) else { return }
            result.append(Connection(product: id, registryID: entry))
        }
        // Preserve multiple players sharing a PID, regardless of enumeration order.
        return result.sorted { $0.registryID < $1.registryID }
    }

    fileprivate static func drain(_ iterator: io_iterator_t, visit: (io_service_t) -> Void = { _ in }) {
        while true {
            let device = IOIteratorNext(iterator)
            guard device != IO_OBJECT_NULL else { return }
            visit(device)
            IOObjectRelease(device)
        }
    }
}

#if !PODDROP_LEGACY
private let touchUSBChanged = Notification.Name("Poddrop.TouchUSBChanged")

/// The port delivers callbacks on the main queue. A selector avoids retaining
/// an unsafe pointer to an observer while IOKit notifications are in flight.
@MainActor
final class TouchObserver: NSObject {
    private var port: IONotificationPortRef?
    private var iterators = [io_iterator_t]()
    private var onChange: (@MainActor ([TouchUSB.Connection]) -> Void)?

    func start(_ onChange: @escaping @MainActor ([TouchUSB.Connection]) -> Void) {
        self.onChange = onChange
        if port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) {
            self.port = port
            NotificationCenter.default.addObserver(self, selector: #selector(changed(_:)), name: touchUSBChanged, object: nil)
            IONotificationPortSetDispatchQueue(port, .main)
            for event in [kIOFirstMatchNotification, kIOTerminatedNotification] {
                var iterator: io_iterator_t = 0
                let status = IOServiceAddMatchingNotification(port, event, TouchUSB.matching, { _, events in
                    // Exhaust each iterator to arm it again, including on removal.
                    TouchUSB.drain(events)
                    NotificationCenter.default.post(name: touchUSBChanged, object: nil)
                }, nil, &iterator)
                guard status == KERN_SUCCESS else { continue }
                iterators.append(iterator)
                TouchUSB.drain(iterator)
            }
        }
        refresh()
    }

    func refresh() {
        onChange?(TouchUSB.connected())
    }

    @objc private func changed(_ note: Notification) {
        refresh()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        for iterator in iterators { IOObjectRelease(iterator) }
        if let port { IONotificationPortDestroy(port) }
    }
}
#endif
