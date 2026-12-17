import Foundation

public struct ResolvedTarget: Sendable, Codable, Equatable {
    public let group: ServiceGroup
    public let trees: [ProcessTree]
    public let serviceDefinition: ServiceDefinition?
    public let targetLabel: String

    public init(
        group: ServiceGroup,
        trees: [ProcessTree],
        serviceDefinition: ServiceDefinition?,
        targetLabel: String
    ) {
        self.group = group
        self.trees = trees
        self.serviceDefinition = serviceDefinition
        self.targetLabel = targetLabel
    }
}

public enum TargetResolver {
    public static func resolve(
        target: String,
        snapshot: ScanSnapshot,
        services: [ServiceDefinition],
        destructive: Bool
    ) throws -> [ResolvedTarget] {
        if target.hasPrefix("id:") {
            let serviceId = String(target.dropFirst(3))
            return [try resolveByServiceId(serviceId, snapshot: snapshot, services: services)]
        }
        if target.hasPrefix("port:") {
            guard let port = parsePort(String(target.dropFirst(5))) else {
                throw LoftError(code: .invalidArgs, message: "Invalid port target '\(target)'.")
            }
            return try resolveByPort(port, snapshot: snapshot, destructive: destructive)
        }
        if target.hasPrefix("pid:") {
            guard let pid = Int32(target.dropFirst(4)), pid > 0 else {
                throw LoftError(code: .invalidArgs, message: "Invalid pid target '\(target)'.")
            }
            return [try resolveByPID(pid, snapshot: snapshot)]
        }
        return try resolveUnprefixed(target, snapshot: snapshot, services: services, destructive: destructive)
    }

    private static func resolveByServiceId(
        _ id: String,
        snapshot: ScanSnapshot,
        services: [ServiceDefinition]
    ) throws -> ResolvedTarget {
        if let group = snapshot.groups.first(where: { $0.serviceDefinition?.id == id }) {
            return ResolvedTarget(
                group: group,
                trees: group.trees,
                serviceDefinition: group.serviceDefinition,
                targetLabel: "id:\(id)"
            )
        }
        if let svc = services.first(where: { $0.id == id }) {
            let emptyGroup = ServiceGroup(
                projectKey: "svc:\(id)",
                section: .services,
                title: svc.name,
                isOwnProject: true,
                serviceDefinition: svc,
                serviceState: .stopped
            )
            return ResolvedTarget(group: emptyGroup, trees: [], serviceDefinition: svc, targetLabel: "id:\(id)")
        }
        throw LoftError(code: .notFound, message: "Service '\(id)' not found.")
    }

    private static func resolveByPort(
        _ port: Int,
        snapshot: ScanSnapshot,
        destructive: Bool
    ) throws -> [ResolvedTarget] {
        let hits = portTreeMatches(port: port, groups: snapshot.groups)
        if hits.isEmpty {
            throw LoftError(code: .notFound, message: "No listening process found on port \(port).")
        }
        if hits.count >= 2 && destructive {
            let owners = hits.map { "\($0.tree.root.name)(pid \($0.tree.root.pid))" }.joined(separator: ", ")
            throw LoftError(
                code: .ambiguousTarget,
                message: "Port \(port) is held by \(hits.count) separate trees (\(owners)); use pid:<n>."
            )
        }
        return hits.map {
            ResolvedTarget(
                group: $0.group,
                trees: [$0.tree],
                serviceDefinition: $0.group.serviceDefinition,
                targetLabel: "port:\(port)"
            )
        }
    }

    private static func resolveByPID(_ pid: Int32, snapshot: ScanSnapshot) throws -> ResolvedTarget {
        for group in snapshot.groups {
            for tree in group.trees where tree.allNodes.contains(where: { $0.pid == pid }) {
                return ResolvedTarget(
                    group: group,
                    trees: [tree],
                    serviceDefinition: group.serviceDefinition,
                    targetLabel: "pid:\(pid)"
                )
            }
        }
        throw LoftError(code: .notFound, message: "PID \(pid) not found in active scan snapshot.")
    }

    private static func resolveUnprefixed(
        _ raw: String,
        snapshot: ScanSnapshot,
        services: [ServiceDefinition],
        destructive: Bool
    ) throws -> [ResolvedTarget] {
        if let exactSvc = try? resolveByServiceId(raw, snapshot: snapshot, services: services) {
            return [exactSvc]
        }
        if let num = Int(raw), (1...65535).contains(num) {
            let portHits = portTreeMatches(port: num, groups: snapshot.groups)
            let pidHit = try? resolveByPID(Int32(num), snapshot: snapshot)
            if !portHits.isEmpty, let pidHit {
                let portPIDs = Set(portHits.map { $0.tree.root.pid })
                if portPIDs != Set(pidHit.trees.map(\.root.pid)) && destructive {
                    throw LoftError(
                        code: .ambiguousTarget,
                        message: "'\(raw)' matches both port \(num) and pid \(num); specify port:\(num) or pid:\(num)."
                    )
                }
            }
            if !portHits.isEmpty {
                return try resolveByPort(num, snapshot: snapshot, destructive: destructive)
            }
            if let pidHit {
                return [pidHit]
            }
            throw LoftError(code: .notFound, message: "No process or port matched '\(raw)'.")
        }
        return try resolveByNameSubstring(raw, snapshot: snapshot)
    }

    private static func resolveByNameSubstring(_ query: String, snapshot: ScanSnapshot) throws -> [ResolvedTarget] {
        let lower = query.lowercased()
        let matches = snapshot.groups.filter { group in
            group.title.lowercased().contains(lower)
                || group.projectKey.lowercased().contains(lower)
                || (group.serviceDefinition?.id.lowercased().contains(lower) ?? false)
        }
        if matches.isEmpty {
            throw LoftError(code: .notFound, message: "Target '\(query)' not found.")
        }
        if matches.count > 1 {
            let names = matches.map(\.title).joined(separator: ", ")
            throw LoftError(
                code: .ambiguousTarget,
                message: "Multiple targets match '\(query)': \(names). Use id:<id>, port:<p>, or pid:<n>."
            )
        }
        let group = matches[0]
        return [ResolvedTarget(
            group: group,
            trees: group.trees,
            serviceDefinition: group.serviceDefinition,
            targetLabel: query
        )]
    }

    private static func portTreeMatches(
        port: Int,
        groups: [ServiceGroup]
    ) -> [(group: ServiceGroup, tree: ProcessTree)] {
        var hits: [(ServiceGroup, ProcessTree)] = []
        var seenTreeIDs = Set<String>()
        for group in groups {
            for tree in group.trees where tree.listeningSockets.contains(where: { $0.port == port }) {
                if seenTreeIDs.insert(tree.id).inserted {
                    hits.append((group, tree))
                }
            }
        }
        return hits
    }

    private static func parsePort(_ raw: String) -> Int? {
        guard let port = Int(raw), (1...65535).contains(port) else { return nil }
        return port
    }
}
