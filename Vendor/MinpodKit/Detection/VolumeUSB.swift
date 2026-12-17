import Foundation
import IOKit

/// Resolve the USB device upstream of this specific mounted disk.
public enum VolumeUSB {
    public static func productID(for mountPoint:URL) -> UInt16? { info(for:mountPoint)?.product }

    static func info(for mountPoint: URL) -> (product:UInt16,guid:String?)? {
        guard mountPoint.isFileURL else { return nil }
        let path = mountPoint.standardizedFileURL.path
        var info = statfs()
        guard path != "/", statfs(path, &info) == 0 else { return nil }
        let root = withUnsafeBytes(of: info.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let source = withUnsafeBytes(of: info.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        #if PODDROP_LEGACY
        let port = kIOMasterPortDefault
        #else
        let port = kIOMainPortDefault
        #endif
        guard path == root, source.hasPrefix("/dev/disk"),
              let match = IOBSDNameMatching(port, 0, String(source.dropFirst("/dev/".count)))
        else { return nil }
        var entry = IOServiceGetMatchingService(port, match)
        guard entry != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(entry) }
        guard IOObjectConformsTo(entry, "IOMedia") != 0 else { return nil }
        while IOObjectConformsTo(entry, "IOUSBHostDevice") == 0 && IOObjectConformsTo(entry, "IOUSBDevice") == 0 {
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
            IOObjectRelease(entry)
            entry = parent
        }
        // Only inspect the nearest USB device, never its upstream hub.
        guard number("idVendor", on: entry) == 0x05AC else { return nil }
        guard let product = number("idProduct",on:entry) else { return nil }
        let serial = IORegistryEntryCreateCFProperty(entry,"USB Serial Number" as CFString,kCFAllocatorDefault,0)?
            .takeRetainedValue() as? String
        let guid = serial.flatMap { value -> String? in
            guard value.utf8.count == 16, value.allSatisfy(\.isHexDigit) else { return nil }
            return value.uppercased()
        }
        return (product,guid)
    }

    private static func number(_ key: String, on entry: io_registry_entry_t) -> UInt16? {
        guard let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber else { return nil }
        return UInt16(exactly: value.intValue)
    }
}
