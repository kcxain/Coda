//
//  Created by Dimitrios Chatzieleftheriou on 18/09/2020.
//  Copyright © 2020 decimal. All rights reserved.
//

import Foundation
import Network

enum NetConnectionType: Equatable {
    case cellular(connected: Bool)
    case wifi(connected: Bool)
    case other(connected: Bool)
    case undetermined

    var isConnected: Bool {
        switch self {
        case let .cellular(connected),
             let .wifi(connected),
             let .other(connected):
            return connected
        default:
            return false
        }
    }
}

protocol NetStatusProvider {
    var isConnected: Bool { get }
    var connectionType: NetConnectionType { get }

    func start(connectionChange: @escaping (NetConnectionType) -> Void)
    func stop()
    func addObserver(_ connectionChange: @escaping (NetConnectionType) -> Void) -> UUID
    func removeObserver(_ id: UUID)
}

final class NetStatusService: NetStatusProvider {
    /// Process-wide path monitor shared across all streaming sources so track
    /// changes do not spin up a fresh `NWPathMonitor` and dispatch queue per song.
    static let shared = NetStatusService(network: NWPathMonitor())

    var isConnected: Bool {
        network.currentPath.status == .satisfied
    }

    var connectionType: NetConnectionType {
        network.currentPath.toNetConnectionType()
    }

    private let network: NWPathMonitor
    private let monitorQueue: DispatchQueue
    private let lock = UnfairLock()
    private var observers: [UUID: (NetConnectionType) -> Void] = [:]
    private var legacyObserverID: UUID?
    private var started = false

    init(network: NWPathMonitor) {
        self.network = network
        monitorQueue = DispatchQueue(label: "net.path.queue", qos: .utility)
    }

    deinit {
        network.cancel()
    }

    func addObserver(_ connectionChange: @escaping (NetConnectionType) -> Void) -> UUID {
        let id = UUID()
        let shouldStart: Bool = lock.withLock {
            observers[id] = connectionChange
            guard !started else { return false }
            started = true
            return true
        }
        if shouldStart {
            startMonitor()
        }
        return id
    }

    func removeObserver(_ id: UUID) {
        lock.withLock {
            observers.removeValue(forKey: id)
        }
    }

    /// Starts monitoring connection changes for a single standalone caller.
    func start(connectionChange: @escaping (NetConnectionType) -> Void) {
        let previousID = lock.withLock { legacyObserverID }
        if let previousID { removeObserver(previousID) }
        let id = addObserver(connectionChange)
        lock.withLock { legacyObserverID = id }
    }

    func stop() {
        // Never tear down the shared process-wide monitor; standalone instances
        // (such as tests) still cancel their private monitor.
        guard self !== Self.shared else {
            if let id = lock.withLock(body: { () -> UUID? in
                let old = legacyObserverID
                legacyObserverID = nil
                return old
            }) {
                removeObserver(id)
            }
            return
        }
        lock.withLock {
            observers.removeAll()
            legacyObserverID = nil
        }
        network.cancel()
    }

    private func startMonitor() {
        network.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let connectionType = path.toNetConnectionType()
            let callbacks = self.lock.withLock { Array(self.observers.values) }
            for callback in callbacks {
                callback(connectionType)
            }
        }
        guard network.queue == nil else { return }
        network.start(queue: monitorQueue)
    }
}

extension NWPath {
    func toNetConnectionType() -> NetConnectionType {
        let isCellular = usesInterfaceType(.cellular)
        let isWifi = usesInterfaceType(.wifi)
        let isOther = usesInterfaceType(.loopback)
            || usesInterfaceType(.other)
            || usesInterfaceType(.wiredEthernet)
        let isConnected = status == .satisfied

        if isCellular {
            return .cellular(connected: isConnected)
        } else if isWifi {
            return .wifi(connected: isConnected)
        } else if isOther {
            return .other(connected: isConnected)
        }

        return .undetermined
    }
}
