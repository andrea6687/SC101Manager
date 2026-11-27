import Foundation
import SystemConfiguration
#if canImport(Darwin)
import Darwin
#endif

extension SC101Client {
    /// LAN interfaces that can carry the SC101 broadcast: IPv4, up, running, broadcast-capable,
    /// not loopback/VPN/AirDrop. The Mac's primary interface (the one with the default route) comes first.
    public static func lanInterfaces() -> [String] {
        var names: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        let skip = ["utun", "awdl", "llw", "bridge", "anpi", "ap", "gif", "stf", "ipsec", "ppp"]
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = p.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = Int32(ifa.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_BROADCAST != 0,
                  flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: ifa.ifa_name)
            if skip.contains(where: { name.hasPrefix($0) }) || names.contains(name) { continue }
            names.append(name)
        }
        if let primary = primaryInterface(), let i = names.firstIndex(of: primary) {
            names.insert(names.remove(at: i), at: 0)
        }
        return names
    }

    /// The interface macOS uses for its default IPv4 route (e.g. "en0" or "en1").
    public static func primaryInterface() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "SC101Kit" as CFString, nil, nil),
              let dict = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        else { return nil }
        return dict["PrimaryInterface"] as? String
    }

    /// Tries discovery on each LAN interface and returns the first one an SC101 answers on, with its roots.
    public static func detect(timeout: TimeInterval = 1.5) -> (client: SC101Client, roots: [RootDevice])? {
        for name in lanInterfaces() {
            let c = SC101Client(interfaceName: name)
            if let roots = try? c.discover(timeout: timeout), !roots.isEmpty { return (c, roots) }
        }
        return nil
    }

    /// Resolves a CLI/env interface argument: nil or "auto" picks the interface an SC101 answers on,
    /// falling back to the primary interface.
    public static func interface(for argument: String?) -> String {
        if let a = argument, a != "auto" { return a }
        return detect()?.client.interfaceName ?? primaryInterface() ?? "en0"
    }
}
