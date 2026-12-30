import AppKit
import CryptoKit
import FreefallClient
import FreefallCore

/// A manually repeated toolbar action may reuse a validated structural path.
enum ToolbarRoute {
    typealias Route = MemoryStore.InterfaceRoute

    struct Target: Sendable {
        let evidence: NamedClickEvidence
        let point: CGPoint
        let route: Route?
        let searched: Int
        let reused: Bool
    }

    static func controlKey(_ label: String) -> String { digest([SpokenTask.labelKey(label)]) }

    static func resolve(window: AXNode, label: String, application: String, version: String,
                        route: Route?) -> Target? {
        let toolbars = window.children.filter { $0.role == "AXToolbar" }
        let key = controlKey(label)
        if toolbars.count == 1, let toolbar = toolbars.first {
            if let route, route.application == application, route.version == version, route.control == key,
               !route.steps.isEmpty, route.steps.count <= 12,
               let node = replay(route.steps, from: toolbar),
               let target = target(for: node, window: window, label: label, route: route, searched: 0, reused: true) {
                return target
            }
            if let found = search(from: toolbar, window: window, label: label) {
                let steps = found.path.count <= 12 ? makeSteps(found.path, from: toolbar, target: found.node) : nil
                let learned = steps.map { Route(application: application, version: version, control: key, steps: $0) }
                return target(for: found.node, window: window, label: label, route: learned, searched: found.searched, reused: false)
            }
        }
        guard let found = search(from: window, window: window, label: label) else { return nil }
        return target(for: found.node, window: window, label: label, route: nil, searched: found.searched, reused: false)
    }

    private static func search(from root: AXNode, window: AXNode, label: String) -> (node: AXNode, path: [Int], searched: Int)? {
        var pending: [(AXNode, [Int])] = [(root, [])]
        var visited = Set<AXUIElement>()
        var match: (AXNode, [Int])?
        let deadline = ProcessInfo.processInfo.systemUptime + 0.7
        while visited.count < 1_200, ProcessInfo.processInfo.systemUptime < deadline,
              let (node, path) = pending.popLast() {
            guard visited.insert(node.element).inserted else { continue }
            if node.role == "AXButton", matches(node, label: label) {
                guard match == nil else { return nil }
                match = (node, path)
            }
            if node.role != "AXWebArea" {
                pending.append(contentsOf: node.children.enumerated().reversed().map { ($0.element, path + [$0.offset]) })
            }
        }
        guard pending.isEmpty, let match else { return nil }
        return (match.0, match.1, visited.count)
    }

    private static func replay(_ steps: [Route.Step], from root: AXNode) -> AXNode? {
        var node = root
        for step in steps {
            let children = node.children
            guard children.indices.contains(step.index), signature(children, at: step.index) == step.signature else { return nil }
            node = children[step.index]
            guard node.role != "AXWebArea" else { return nil }
        }
        return node
    }

    private static func makeSteps(_ path: [Int], from root: AXNode, target: AXNode) -> [Route.Step]? {
        var node = root
        var result: [Route.Step] = []
        for index in path {
            let children = node.children
            guard children.indices.contains(index) else { return nil }
            result.append(.init(index: index, signature: signature(children, at: index)))
            node = children[index]
        }
        return CFEqual(node.element, target.element) ? result : nil
    }

    private static func signature(_ children: [AXNode], at index: Int) -> String {
        let nearby = [index - 1, index, index + 1].filter { children.indices.contains($0) }
        return digest([String(children.count)] + nearby.flatMap {
            let node = children[$0]
            return [node.role, node.identifier, node.title, node.label]
        })
    }

    private static func matches(_ node: AXNode, label: String) -> Bool {
        NamedClickEvidence.names(of: node, role: "AXButton").contains {
            SpokenTask.labelKey($0) == SpokenTask.labelKey(label)
        }
    }

    private static func target(for node: AXNode, window: AXNode, label: String,
                               route: Route?, searched: Int, reused: Bool) -> Target? {
        guard node.role == "AXButton", node.enabled, matches(node, label: label),
              let frame = node.frame, !frame.isEmpty, let bounds = window.frame else { return nil }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        guard bounds.contains(point) else { return nil }
        let evidence = NamedClickEvidence(node: node, role: "AXButton", label: label, frame: frame)
        return Target(evidence: evidence, point: point, route: route, searched: searched, reused: reused)
    }

    private static func digest(_ parts: [String]) -> String {
        let encoded = Data(parts.map { "\($0.utf8.count):\($0)" }.joined().utf8)
        return SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
    }
}
