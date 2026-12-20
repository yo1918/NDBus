import Foundation
import Network

/// IPv4 network interface entry read from `getifaddrs`.
public struct NetworkInterfaceAddress: Sendable, Hashable {
    public var name: String
    public var address: String
    public var netmask: String
    public var broadcast: String?
    public var isUp: Bool

    public init(name: String, address: String, netmask: String, broadcast: String?, isUp: Bool) {
        self.name = name
        self.address = address
        self.netmask = netmask
        self.broadcast = broadcast
        self.isUp = isUp
    }
}

public enum NetworkInterfaces {
    /// Reads all IPv4 addresses via `getifaddrs`.
    public static func ipv4() -> [NetworkInterfaceAddress] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var result: [NetworkInterfaceAddress] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let addr = entry.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            func string(_ sockaddrPointer: UnsafeMutablePointer<sockaddr>?) -> String? {
                guard let sockaddrPointer else { return nil }
                return sockaddrPointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UDPSocket.hostString($0.pointee) }
            }
            let flags = Int32(entry.ifa_flags)
            result.append(NetworkInterfaceAddress(
                name: String(cString: entry.ifa_name),
                address: string(addr) ?? "",
                netmask: string(entry.ifa_netmask) ?? "",
                broadcast: flags & IFF_BROADCAST != 0 ? string(entry.ifa_dstaddr) : nil,
                isUp: flags & IFF_UP != 0 && flags & IFF_RUNNING != 0))
        }
        return result
    }
}

/// Detected Thunderbolt Bridge IPv4 configuration.
public struct ThunderboltBridgeInfo: Sendable, Hashable {
    public var interfaceName: String
    public var localAddress: String
    public var netmask: String
    public var broadcastAddress: String?
    /// Optional inferred peer IP (used for the `10.10.10.1` ↔ `10.10.10.2` static convention).
    public var candidatePeerAddress: String?
    /// Optional inferred role from static bridge IP convention.
    public var inferredRole: NodeRole?

    public init(interfaceName: String, localAddress: String, netmask: String = "255.255.255.0",
                broadcastAddress: String?, candidatePeerAddress: String?, inferredRole: NodeRole?) {
        self.interfaceName = interfaceName
        self.localAddress = localAddress
        self.netmask = netmask
        self.broadcastAddress = broadcastAddress
        self.candidatePeerAddress = candidatePeerAddress
        self.inferredRole = inferredRole
    }

    /// Broadcast address reported by the OS or computed from `localAddress` and `netmask`.
    public var effectiveBroadcastAddress: String? {
        if let broadcastAddress, !broadcastAddress.isEmpty { return broadcastAddress }
        return IPv4Subnet.broadcast(address: localAddress, netmask: netmask)
    }

    /// True if macOS assigned an automatic RFC 3927 link-local address (`169.254.x.x`).
    public var isLinkLocal: Bool {
        localAddress.hasPrefix(NDBusNetwork.linkLocalPrefix)
    }

    /// Returns whether `host` belongs to this bridge's IPv4 subnet.
    public func contains(host: String) -> Bool {
        if host == localAddress { return true }
        if IPv4Subnet.sameSubnet(localAddress, host, netmask: netmask) { return true }
        // Fallback when netmask is missing in synthetic tests: match /16 for link-local or /24 for legacy 10.10.10.x.
        if netmask.isEmpty {
            if isLinkLocal { return host.hasPrefix(NDBusNetwork.linkLocalPrefix) }
            if localAddress.hasPrefix(NDBusNetwork.legacyBridgeSubnetPrefix) {
                return host.hasPrefix(NDBusNetwork.legacyBridgeSubnetPrefix)
            }
        }
        return false
    }
}

public enum ThunderboltBridgeLocator {
    /// Locates an active Thunderbolt Bridge IPv4 interface.
    ///
    /// Priority:
    /// 1. `bridge0` (standard macOS Thunderbolt Bridge, whether automatic `169.254.x.x` or manual IP)
    /// 2. Any other active `bridge*` interface (e.g., `bridge1`)
    /// 3. Legacy fallback: any active interface on `10.10.10.x`
    public static func locate(in interfaces: [NetworkInterfaceAddress] = NetworkInterfaces.ipv4()) -> ThunderboltBridgeInfo? {
        let candidates = interfaces.filter { $0.isUp && !$0.address.isEmpty && !$0.address.hasPrefix("127.") }
        let match = candidates.first(where: { $0.name == NDBusNetwork.bridgeInterfaceName })
            ?? candidates.first(where: { $0.name.hasPrefix(NDBusNetwork.bridgeInterfacePrefix) })
            ?? candidates.first(where: { $0.address.hasPrefix(NDBusNetwork.legacyBridgeSubnetPrefix) })
        guard let match else { return nil }

        let role: NodeRole?
        let peer: String?
        switch match.address {
        case NDBusNetwork.legacyControllerBridgeAddress:
            role = .controller
            peer = NDBusNetwork.legacyAgentBridgeAddress
        case NDBusNetwork.legacyAgentBridgeAddress:
            role = .agent
            peer = NDBusNetwork.legacyControllerBridgeAddress
        default:
            role = nil
            peer = nil
        }

        let effectiveNetmask = match.netmask.isEmpty
            ? (match.address.hasPrefix(NDBusNetwork.linkLocalPrefix) ? "255.255.0.0" : "255.255.255.0")
            : match.netmask
        let broadcast = match.broadcast ?? IPv4Subnet.broadcast(address: match.address, netmask: effectiveNetmask)
        return ThunderboltBridgeInfo(interfaceName: match.name, localAddress: match.address, netmask: effectiveNetmask,
                                     broadcastAddress: broadcast, candidatePeerAddress: peer, inferredRole: role)
    }
}

public enum NodeRoleResolver {
    /// Resolves role in order: explicit override > static bridge IP convention > hostname hint ("mini") > controller.
    public static func resolve(override: NodeRole?, bridge: ThunderboltBridgeInfo?,
                               hostName: String = Host.current().localizedName ?? "") -> NodeRole {
        if let override { return override }
        if let role = bridge?.inferredRole { return role }
        let lowered = hostName.lowercased()
        if lowered.contains("mini") { return .agent }
        return .controller
    }
}

/// Discovery beacon sent every 500 ms over UDP broadcast/unicast on the Thunderbolt Bridge.
public struct DiscoveryBeacon: Codable, Sendable, Hashable {
    public var service: String
    public var protocolVersion: Int
    public var nodeID: UUID
    public var role: NodeRole
    public var hostName: String
    public var controlPort: UInt16

    public init(nodeID: UUID, role: NodeRole, hostName: String, controlPort: UInt16 = NDBusNetwork.controlPort) {
        service = "ndbus"
        protocolVersion = NDBusNetwork.protocolVersion
        self.nodeID = nodeID
        self.role = role
        self.hostName = hostName
        self.controlPort = controlPort
    }
}

public struct DiscoveredPeer: Sendable, Hashable {
    public enum Source: String, Sendable { case beacon, bonjour }
    public var nodeID: UUID
    public var role: NodeRole
    public var hostName: String
    public var address: String
    public var controlPort: UInt16
    public var source: Source
    public var lastSeenMs: UInt64
}

/// Discovers NDBus peers across Thunderbolt Bridge via subnet/limited UDP beacons and Bonjour `_ndbus._udp`.
public final class PeerDiscovery: @unchecked Sendable {
    public struct Target: Sendable, Hashable {
        public var host: String
        public var port: UInt16
        public init(host: String, port: UInt16) {
            self.host = host
            self.port = port
        }
    }

    public var onPeersChanged: (@Sendable ([DiscoveredPeer]) -> Void)?

    public let localBeacon: DiscoveryBeacon
    private let listenPort: UInt16
    private let extraTargets: [Target]
    private let enableBonjour: Bool
    private let bridgeProvider: @Sendable () -> ThunderboltBridgeInfo?
    private let acceptsAddress: @Sendable (String, ThunderboltBridgeInfo?) -> Bool
    private let callbackQueue: DispatchQueue
    private let queue = DispatchQueue(label: "NDBus.PeerDiscovery")
    private var socket: UDPSocket?
    private var timer: DispatchSourceTimer?
    private let worker = WorkerThread()
    private var beaconPeers: [UUID: DiscoveredPeer] = [:]
    private var bonjourPeers: [UUID: DiscoveredPeer] = [:]
    private var lastPublished: [DiscoveredPeer] = []
    private var advertiser: NWListener?
    private var browser: NWBrowser?
    private var bridge: ThunderboltBridgeInfo?

    /// - Parameters:
    ///   - listenPort: UDP port for beacons (`0` for ephemeral test port).
    ///   - extraTargets: Additional unicast/broadcast destinations (e.g., manual peer IP or loopback test target).
    public init(localBeacon: DiscoveryBeacon, listenPort: UInt16 = NDBusNetwork.discoveryPort,
                extraTargets: [Target] = [], enableBonjour: Bool = true,
                bridgeProvider: @escaping @Sendable () -> ThunderboltBridgeInfo? = { ThunderboltBridgeLocator.locate() },
                acceptsAddress: @escaping @Sendable (String, ThunderboltBridgeInfo?) -> Bool = { host, bridge in
                    NDBusNetwork.isTrustedPeerAddress(host, bridge: bridge)
                },
                callbackQueue: DispatchQueue = .main) {
        self.localBeacon = localBeacon
        self.acceptsAddress = acceptsAddress
        self.listenPort = listenPort
        self.extraTargets = extraTargets
        self.enableBonjour = enableBonjour
        self.bridgeProvider = bridgeProvider
        self.callbackQueue = callbackQueue
    }

    deinit { stop() }

    public var peers: [DiscoveredPeer] { queue.sync { merged() } }
    public var boundPort: UInt16? { queue.sync { socket?.localPort } }
    public var currentBridge: ThunderboltBridgeInfo? { queue.sync { bridge } }

    public func start() throws {
        try queue.sync {
            guard socket == nil else { return }
            bridge = bridgeProvider()
            // Bind UDP socket to the bridge interface (IP_BOUND_IF) when available so Wi-Fi/LAN traffic is ignored.
            let boundInterface = bridge.flatMap { $0.interfaceName.hasPrefix("lo") ? nil : $0.interfaceName }
            let socket = try UDPSocket(port: listenPort, reusePort: true, broadcast: true, boundInterface: boundInterface)
            socket.setReceiveTimeout(0.2)
            self.socket = socket
            worker.start(name: "NDBus.Discovery", qos: .utility) { [self] keepRunning in
                receiveLoop(socket, keepRunning)
            }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: NDBusNetwork.heartbeatInterval, leeway: .milliseconds(20))
            timer.setEventHandler { [weak self] in self?.tick() }
            self.timer = timer
            timer.resume()
            if enableBonjour { startBonjour() }
        }
    }

    public func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            advertiser?.cancel()
            advertiser = nil
            browser?.cancel()
            browser = nil
        }
        worker.stop()
        queue.sync {
            socket = nil
            beaconPeers.removeAll()
            bonjourPeers.removeAll()
            lastPublished = []
        }
    }

    /// Re-reads the bridge interface and restarts sockets and Bonjour after wake or network changes.
    public func restart() throws {
        stop()
        try start()
    }

    // MARK: Internal

    private func targets() -> [Target] {
        var result = extraTargets
        var seen = Set(extraTargets)
        func appendUnique(_ host: String, port: UInt16) {
            let target = Target(host: host, port: port)
            if seen.insert(target).inserted { result.append(target) }
        }
        if let bridge {
            let port = listenPort == 0 ? NDBusNetwork.discoveryPort : listenPort
            if let peer = bridge.candidatePeerAddress { appendUnique(peer, port: port) }
            if let broadcast = bridge.effectiveBroadcastAddress { appendUnique(broadcast, port: port) }
            // Also send limited broadcast when bound to a non-loopback bridge interface (helps link-local 169.254.x.x).
            if !bridge.interfaceName.hasPrefix("lo") {
                appendUnique("255.255.255.255", port: port)
            }
        }
        return result
    }

    private func tick() {
        guard let socket, let data = try? JSONEncoder().encode(localBeacon) else { return }
        for target in targets() {
            guard let address = UDPSocket.makeAddress(host: target.host, port: target.port) else { continue }
            _ = data.withUnsafeBytes { socket.send($0.baseAddress!, count: data.count, to: address) }
        }
        let now = monotonicMilliseconds()
        let timeout = UInt64(NDBusNetwork.heartbeatTimeout * 1000)
        beaconPeers = beaconPeers.filter { now &- $0.value.lastSeenMs <= timeout }
        publishIfChanged()
    }

    private func receiveLoop(_ socket: UDPSocket, _ keepRunning: @Sendable () -> Bool) {
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 8)
        defer { buffer.deallocate() }
        var source = sockaddr_in()
        while keepRunning() {
            let length = socket.receive(into: buffer, capacity: 4096, from: &source)
            guard length > 0 else { continue }
            let data = Data(bytes: buffer, count: length)
            guard let beacon = try? JSONDecoder().decode(DiscoveryBeacon.self, from: data),
                  beacon.service == "ndbus", beacon.protocolVersion == NDBusNetwork.protocolVersion,
                  beacon.nodeID != localBeacon.nodeID else { continue }
            let address = UDPSocket.hostString(source)
            queue.async { [self] in
                guard self.acceptsAddress(address, self.bridge) else { return }
                self.beaconPeers[beacon.nodeID] = DiscoveredPeer(
                    nodeID: beacon.nodeID, role: beacon.role, hostName: beacon.hostName, address: address,
                    controlPort: beacon.controlPort, source: .beacon, lastSeenMs: monotonicMilliseconds())
                self.publishIfChanged()
            }
        }
    }

    private func merged() -> [DiscoveredPeer] {
        var all = bonjourPeers
        for (id, peer) in beaconPeers { all[id] = peer } // Beacons carry the actual verified sender IP.
        return all.values.sorted { $0.nodeID.uuidString < $1.nodeID.uuidString }
    }

    private func publishIfChanged() {
        let current = merged()
        let key = { (peers: [DiscoveredPeer]) in peers.map { "\($0.nodeID)|\($0.address)|\($0.role)|\($0.controlPort)" } }
        guard key(current) != key(lastPublished) else {
            lastPublished = current
            return
        }
        lastPublished = current
        if let onPeersChanged { callbackQueue.async { onPeersChanged(current) } }
    }

    private func startBonjour() {
        var txt = NWTXTRecord()
        txt["id"] = localBeacon.nodeID.uuidString
        txt["role"] = localBeacon.role.rawValue
        txt["cport"] = String(localBeacon.controlPort)
        txt["ver"] = String(NDBusNetwork.protocolVersion)
        if let address = bridge?.localAddress { txt["addr"] = address }
        do {
            let listener = try NWListener(using: .udp, on: .any)
            listener.service = NWListener.Service(name: "\(localBeacon.hostName)-\(localBeacon.nodeID.uuidString.prefix(8))",
                                                  type: NDBusNetwork.bonjourServiceType, txtRecord: txt)
            listener.newConnectionHandler = { $0.cancel() } // Advertisement only
            listener.start(queue: queue)
            advertiser = listener
        } catch {
            advertiser = nil
        }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: NDBusNetwork.bonjourServiceType, domain: nil),
                                using: .udp)
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            guard let self, let browser, browser === self.browser else { return }
            var found: [UUID: DiscoveredPeer] = [:]
            for result in results {
                guard case .bonjour(let record) = result.metadata,
                      let idString = record["id"], let id = UUID(uuidString: idString), id != self.localBeacon.nodeID,
                      record["ver"] == String(NDBusNetwork.protocolVersion),
                      let roleString = record["role"], let role = NodeRole(rawValue: roleString),
                      let address = record["addr"], self.acceptsAddress(address, self.bridge) else { continue }
                var name = ""
                if case .service(let serviceName, _, _, _) = result.endpoint { name = serviceName }
                found[id] = DiscoveredPeer(nodeID: id, role: role, hostName: name, address: address,
                                           controlPort: UInt16(record["cport"] ?? "") ?? NDBusNetwork.controlPort,
                                           source: .bonjour, lastSeenMs: monotonicMilliseconds())
            }
            self.bonjourPeers = found
            self.publishIfChanged()
        }
        self.browser = browser
        browser.start(queue: queue)
    }
}
