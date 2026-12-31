import ApplicationServices
import Darwin
import Foundation

enum NativeButtonAccessibility {
    struct Frame: Sendable, Equatable, Codable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        init(_ rect: CGRect) {
            x = rect.minX; y = rect.minY; width = rect.width; height = rect.height
        }

        var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
        var valid: Bool { [x, y, width, height].allSatisfy(\.isFinite) && width > 0 && height > 0 }
        var known: Bool { [x, y, width, height].allSatisfy(\.isFinite) && width >= 0 && height >= 0 }
        var values: [Double] { [x, y, width, height] }
        var evidence: [Any] { values.map { $0.isFinite ? $0 as Any : String(describing: $0) } }

        func matches(_ other: Frame) -> Bool {
            valid && other.valid && zip(values, other.values).allSatisfy { abs($0.0 - $0.1) <= 0.5 }
        }
    }

    struct Request: Sendable, Equatable, Codable {
        let pid: pid_t
        let windowNumber: Int
        let windowFrame: Frame
        let contentFrame: Frame

        init(pid: pid_t, windowNumber: Int, windowFrame: Frame, contentFrame: Frame? = nil) {
            self.pid = pid; self.windowNumber = windowNumber; self.windowFrame = windowFrame
            self.contentFrame = contentFrame ?? windowFrame
        }
    }

    struct Node: Sendable, Equatable, Codable {
        let parent: Int?
        let pid: pid_t
        let role: String?
        let title: String?
        let label: String?
        let enabled: Bool?
        let frame: Frame?
        let statuses: [String: Int32]
        let childTypes: [UInt]
        var scopeExclusion: String?
        var chromeMatches: [String]?
        /// The AXValue of a static text, kept only when it is a string; its read status stays in `statuses`.
        var value: String? = nil

        var evidence: [String: Any] {
            ["parent": parent as Any? ?? NSNull(), "pid": pid, "role": role as Any? ?? NSNull(),
             "title": title as Any? ?? NSNull(), "label": label as Any? ?? NSNull(),
             "enabled": enabled as Any? ?? NSNull(), "publicScreenFrame": frame?.evidence as Any? ?? NSNull(),
             "statuses": statuses, "rawChildTypes": childTypes,
             "scopeExclusion": scopeExclusion as Any? ?? NSNull(),
             "chromeMatches": chromeMatches as Any? ?? NSNull(), "value": value as Any? ?? NSNull()]
        }
    }

    struct CGWindow: Sendable, Equatable, Codable {
        let pid: pid_t?
        let number: Int?
        let frame: Frame?
        let onscreen: Bool?

        var evidence: [String: Any] {
            ["pid": pid as Any? ?? NSNull(), "number": number as Any? ?? NSNull(),
             "frame": frame?.evidence as Any? ?? NSNull(), "onscreen": onscreen as Any? ?? NSNull()]
        }
    }

    struct Snapshot: Sendable, Codable {
        let request: Request
        var nodes: [Node] = []
        var windows: [Node] = []
        var cgWindows: [CGWindow] = []
        var reportedWindowCount = 0
        var applicationStatuses: [String: Int32] = [:]
        var windowCandidates: Int = 0
        var complete = false
        var failure: String?
        var started = ProcessInfo.processInfo.systemUptime
        var finished = ProcessInfo.processInfo.systemUptime
        var readOnMainThread = Thread.isMainThread
        var contentRoots: [Node] = []
        var contentCandidates = 0
        var rootRivals: [Node] = []
        var reportedRootCount = 0
        var rootInventoryComplete = false
        var chromeExclusions: [String: Node] = [:]
        var readerEvidence: NativeAXPeer.Evidence?
        var windowAttributes: [String] = []
        var windowAttributeStatuses: [String: Int32] = [:]

        var evidence: [String: Any] {
            ["plane": "public-AX", "pid": request.pid, "window": request.windowNumber,
             "expectedWindowFrame": request.windowFrame.evidence, "windowCandidates": windowCandidates,
             "visited": nodes.count, "truncated": !complete, "failure": failure as Any? ?? NSNull(),
             "startedUptime": started, "finishedUptime": finished, "readOnMainThread": readOnMainThread,
             "coordinateSystem": "global top-left points", "nodes": nodes.map(\.evidence),
             "applicationStatuses": applicationStatuses, "windows": windows.map(\.evidence),
             "reportedWindows": reportedWindowCount, "CGWindows": cgWindows.map(\.evidence),
             "scope": "whole-content-root", "contentFrame": request.contentFrame.evidence,
             "contentCandidates": contentCandidates, "contentRoots": contentRoots.map(\.evidence),
             "reportedRootCount": reportedRootCount, "rootInventoryComplete": rootInventoryComplete,
             "rootRivals": rootRivals.map(\.evidence), "chromeExclusions": chromeExclusions.mapValues(\.evidence),
             "windowAttributes": windowAttributes, "windowAttributeStatuses": windowAttributeStatuses,
             "reader": readerEvidence?.evidence as Any? ?? NSNull()]
        }
    }

    private static let chromeAttributes = [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute,
        kAXZoomButtonAttribute, kAXFullScreenButtonAttribute, kAXToolbarButtonAttribute,
        kAXGrowAreaAttribute, kAXTitleUIElementAttribute]

    static func validatedWindowAttributes(_ value: Any) -> [String]? {
        guard let names = value as? [String], !names.isEmpty, names.count <= 256,
              Set(names).count == names.count,
              names.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 256 }) else { return nil }
        return names
    }

    static func supportedChromeAttributes(_ names: [String]) -> [String] {
        let available = Set(names)
        return chromeAttributes.filter { available.contains($0) }
    }

    private static let zoomButtonAliases = [kAXZoomButtonAttribute, kAXFullScreenButtonAttribute]

    static func chromeExclusion(for matches: [String]) -> String? {
        if matches == zoomButtonAliases { return kAXZoomButtonAttribute }
        guard matches.count == 1, let slot = matches.first, chromeAttributes.contains(slot) else { return nil }
        return slot
    }

    private static func knownWindowAttributes(_ snapshot: Snapshot) -> Bool {
        guard validatedWindowAttributes(snapshot.windowAttributes) != nil,
              snapshot.windowAttributeStatuses["AXAttributeNames"] == AXError.success.rawValue,
              snapshot.windowAttributeStatuses["timeout:AXAttributeNames"] == AXError.success.rawValue,
              Set([kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute])
                .isSubset(of: Set(snapshot.windowAttributes)) else { return false }
        let supported = Set(supportedChromeAttributes(snapshot.windowAttributes))
        let queried = Set(snapshot.windowAttributeStatuses.keys.filter { !$0.hasPrefix("timeout:") && $0 != "AXAttributeNames" })
        let allowed = Set(["AXAttributeNames", "timeout:AXAttributeNames"] + supported.flatMap { [$0, "timeout:" + $0] })
        return Set(snapshot.windowAttributeStatuses.keys).isSubset(of: allowed)
            && Set(snapshot.chromeExclusions.keys).isSubset(of: queried)
            && supported.allSatisfy { attribute in
                let status = snapshot.windowAttributeStatuses[attribute]
                let timeout = snapshot.windowAttributeStatuses["timeout:" + attribute]
                if status == nil && timeout == nil { return snapshot.chromeExclusions[attribute] == nil }
                guard timeout == AXError.success.rawValue else { return false }
                if status == AXError.success.rawValue {
                    return snapshot.chromeExclusions[attribute].map { knownChrome($0, slot: attribute, request: snapshot.request) } == true
                }
                return [AXError.attributeUnsupported.rawValue, AXError.noValue.rawValue]
                    .contains(status ?? AXError.failure.rawValue) && snapshot.chromeExclusions[attribute] == nil
            }
    }

    static func read(_ request: Request, using session: NativeAXPeer.Session? = nil,
                     nodeLimit: Int = 2048, seconds: Double = 2) async -> Snapshot {
        if Task.isCancelled {
            var result = Snapshot(request: request)
            result.failure = "cancelled"
            return result
        }
        guard request.pid == getpid(), request.windowNumber > 0, request.windowFrame.valid,
              request.contentFrame.valid, (1...2048).contains(nodeLimit), seconds.isFinite,
              seconds > 0, seconds <= 2 else {
            var result = Snapshot(request: request); result.failure = "invalid-owned-window-request"; return result
        }
        guard let session else {
            var result = Snapshot(request: request); result.failure = "reader-session-required"; return result
        }
        return await session.read(request, nodeLimit: nodeLimit, seconds: seconds)
    }

    /// A complete read of exactly the requested window and its one content root; nothing in it is unreadable.
    static func qualified(_ snapshot: Snapshot) -> Bool {
        guard snapshot.complete, snapshot.failure == nil, snapshot.windowCandidates == 1,
              snapshot.request.pid == getpid(), snapshot.request.windowNumber > 0,
              snapshot.request.windowFrame.valid,
              snapshot.request.contentFrame.valid, knownWindowAttributes(snapshot), snapshot.contentCandidates == 1,
              snapshot.contentRoots.count == 1,
              knownContent(snapshot.contentRoots[0], request: snapshot.request),
              snapshot.rootRivals.filter({ knownContent($0, request: snapshot.request) }) == snapshot.contentRoots,
              snapshot.rootInventoryComplete, snapshot.reportedRootCount == snapshot.rootRivals.count,
              !snapshot.rootRivals.isEmpty,
              snapshot.rootRivals.allSatisfy({ node in
                  node.pid == snapshot.request.pid && node.role != nil && node.frame?.known == true
                      && ["pid", kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute]
                          .allSatisfy({ node.statuses[$0] == AXError.success.rawValue })
              }),
              snapshot.rootRivals.allSatisfy({ node in
                  if knownContent(node, request: snapshot.request) { return true }
                  guard let frame = node.frame else { return false }
                  if !frame.rect.intersects(snapshot.request.contentFrame.rect) { return true }
                  guard let matches = node.chromeMatches, let slot = chromeExclusion(for: matches),
                        node.scopeExclusion == slot else { return false }
                  return matches.allSatisfy { attribute in
                      guard let declared = snapshot.chromeExclusions[attribute] else { return false }
                      return declared.pid == node.pid && declared.role == node.role && declared.frame == node.frame
                          && knownChrome(declared, slot: attribute, request: snapshot.request)
                  }
              }),
              uniqueCGWindow(snapshot.cgWindows, request: snapshot.request),
              snapshot.reportedWindowCount == snapshot.windows.count,
              snapshot.windows.allSatisfy({ knownWindowEntry($0, pid: snapshot.request.pid) }),
              snapshot.windows.filter({ $0.role == kAXWindowRole && $0.frame?.matches(snapshot.request.windowFrame) == true })
                .count == 1,
              snapshot.nodes.allSatisfy({ knownDiscoveryNode($0, pid: snapshot.request.pid) }) else { return false }
        return true
    }

    static func buttons(_ snapshot: Snapshot, title: String, inside probe: Frame) -> [Node] {
        guard qualified(snapshot), probe.valid, !title.isEmpty else { return [] }
        return snapshot.nodes.filter { node in
            guard node.pid == snapshot.request.pid, node.role == kAXButtonRole, node.enabled == true,
                  [node.title, node.label].contains(title), let frame = node.frame, frame.valid,
                  ["pid", kAXRoleAttribute, kAXEnabledAttribute, kAXPositionAttribute, kAXSizeAttribute]
                    .allSatisfy({ node.statuses[$0] == AXError.success.rawValue }) else { return false }
            return snapshot.request.windowFrame.rect.contains(frame.rect)
                && probe.rect.insetBy(dx: -1, dy: -1).contains(frame.rect)
                && probe.rect.contains(CGPoint(x: frame.rect.midX, y: frame.rect.midY))
        }
    }

    /// Static texts and headings, the roles whose AXValue the reader keeps.
    static let textRoles: Set<String> = [kAXStaticTextRole, kAXHeadingRole]

    /// Whether every static text or heading of the read has a readable value and name.
    static func staticTextsReadable(_ snapshot: Snapshot) -> Bool {
        snapshot.nodes.allSatisfy { !textRoles.contains($0.role ?? "") || knownStaticText($0, pid: snapshot.request.pid) }
    }

    /// Static texts and headings of the qualified window whose shown text (value, else title, else description) equals
    /// `text`, ignoring case; a match inside a matching heading is that heading. An unreadable text disqualifies the read.
    static func staticTexts(_ snapshot: Snapshot, text: String) -> [Node] {
        guard qualified(snapshot), !text.isEmpty, staticTextsReadable(snapshot) else { return [] }
        let matches = Set(snapshot.nodes.indices.filter { index in
            let node = snapshot.nodes[index]
            guard node.pid == snapshot.request.pid, textRoles.contains(node.role ?? ""),
                  let shown = node.value ?? node.title ?? node.label else { return false }
            return shown.caseInsensitiveCompare(text) == .orderedSame
        })
        return matches.sorted().filter { index in
            guard let parent = snapshot.nodes[index].parent, parent != index else { return true }
            return !(matches.contains(parent) && snapshot.nodes[parent].role == kAXHeadingRole)
        }.map { snapshot.nodes[$0] }
    }

    private static func knownStaticText(_ node: Node, pid: pid_t) -> Bool {
        let absent = [AXError.attributeUnsupported.rawValue, AXError.noValue.rawValue]
        guard node.pid == pid, node.statuses["pid"] == AXError.success.rawValue,
              node.statuses[kAXRoleAttribute] == AXError.success.rawValue else { return false }
        // A successful non-string AXValue is known not to be text; only a failed read is unknown.
        let valueStatus = node.statuses[kAXValueAttribute] ?? AXError.failure.rawValue
        guard valueStatus == AXError.success.rawValue || (node.value == nil && absent.contains(valueStatus)) else { return false }
        return [(kAXTitleAttribute, node.title), (kAXDescriptionAttribute, node.label)].allSatisfy { pair in
            let (attribute, value) = pair
            if node.statuses[attribute] == AXError.success.rawValue { return value != nil }
            return value == nil && absent.contains(node.statuses[attribute] ?? AXError.failure.rawValue)
        }
    }

    static func uniqueCGWindow(_ windows: [CGWindow], request: Request) -> Bool {
        guard !windows.isEmpty, windows.allSatisfy({
            $0.pid == request.pid && ($0.number ?? 0) > 0 && $0.onscreen == true && $0.frame?.known == true
        }) else { return false }
        let matches = windows.filter { $0.frame?.matches(request.windowFrame) == true }
        return matches.count == 1 && matches.first?.number == request.windowNumber
    }

    static func ownCGWindows(_ entries: [[String: Any]], pid: pid_t) -> [CGWindow] {
        entries.compactMap { entry in
            guard let owner = entry[kCGWindowOwnerPID as String] as? pid_t else {
                return CGWindow(pid: nil, number: nil, frame: nil, onscreen: nil)
            }
            guard owner == pid else { return nil }
            var frame: Frame?
            if let bounds = entry[kCGWindowBounds as String] as? [String: Double],
               let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"] {
                frame = Frame(CGRect(x: x, y: y, width: width, height: height))
            }
            return CGWindow(pid: owner, number: entry[kCGWindowNumber as String] as? Int,
                frame: frame, onscreen: entry[kCGWindowIsOnscreen as String] as? Bool)
        }
    }

    private static func knownWindow(_ node: Node, pid: pid_t) -> Bool {
        node.role == kAXWindowRole && readableWindowEntry(node, pid: pid)
    }

    // A hovered control's own tooltip is listed as an app window; it is never a target window.
    private static func knownWindowEntry(_ node: Node, pid: pid_t) -> Bool {
        knownWindow(node, pid: pid) || (node.role == "AXHelpTag" && readableWindowEntry(node, pid: pid))
    }

    private static func readableWindowEntry(_ node: Node, pid: pid_t) -> Bool {
        node.pid == pid && node.frame?.known == true
            && ["pid", kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute]
                .allSatisfy { node.statuses[$0] == AXError.success.rawValue }
    }

    private static func knownDiscoveryNode(_ node: Node, pid: pid_t) -> Bool {
        guard node.pid == pid, node.role != nil, node.statuses["pid"] == AXError.success.rawValue,
              node.statuses[kAXRoleAttribute] == AXError.success.rawValue else { return false }
        guard node.role == kAXButtonRole else { return true }
        let absent = [AXError.attributeUnsupported.rawValue, AXError.noValue.rawValue]
        let namesKnown = [(kAXTitleAttribute, node.title), (kAXDescriptionAttribute, node.label)].allSatisfy { pair in
            let (attribute, value) = pair
            if node.statuses[attribute] == AXError.success.rawValue { return value != nil }
            return value == nil && absent.contains(node.statuses[attribute] ?? AXError.failure.rawValue)
        }
        guard namesKnown, let frame = node.frame, frame.known,
              [kAXPositionAttribute, kAXSizeAttribute]
                .allSatisfy({ node.statuses[$0] == AXError.success.rawValue }) else { return false }
        if node.enabled != nil && node.statuses[kAXEnabledAttribute] == AXError.success.rawValue { return true }
        // Unnamed or zero-area scroller buttons cannot match a named, visible target.
        let unnamed = [node.title, node.label].allSatisfy { $0 == nil || $0 == "" }
        return (frame.width == 0 || frame.height == 0 || unnamed) && node.enabled == nil
            && absent.contains(node.statuses[kAXEnabledAttribute] ?? AXError.failure.rawValue)
    }

    private final class Reader {
        let deadline: Double
        let cancelled: () -> Bool
        var failure: String?

        init(deadline: Double, cancelled: @escaping () -> Bool) {
            self.deadline = deadline; self.cancelled = cancelled
        }

        func available() -> Bool {
            if Task.isCancelled || cancelled() { failure = "cancelled"; return false }
            if ProcessInfo.processInfo.systemUptime >= deadline { failure = "query-deadline"; return false }
            return failure == nil
        }

        func prepare(_ element: AXUIElement, attribute: String, statuses: inout [String: Int32]) -> Bool {
            guard available() else { return false }
            let timeout = Float(min(0.15, deadline - ProcessInfo.processInfo.systemUptime))
            guard timeout > 0 else { failure = "query-deadline"; return false }
            let status = AXUIElementSetMessagingTimeout(element, timeout)
            statuses["timeout:" + attribute] = status.rawValue
            guard status == .success else { failure = "AX-timeout-configuration"; return false }
            return available()
        }

        func value(_ element: AXUIElement, _ attribute: String, statuses: inout [String: Int32]) -> CFTypeRef? {
            guard prepare(element, attribute: attribute, statuses: &statuses) else { return nil }
            var result: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &result)
            statuses[attribute] = status.rawValue
            if status != .success && status != .attributeUnsupported && status != .noValue {
                failure = "AX-read-" + attribute + ":" + String(status.rawValue)
            }
            guard available() else { return nil }
            if status == .success && result == nil { failure = "AX-missing-value-" + attribute }
            return status == .success ? result : nil
        }

        func values(_ element: AXUIElement, _ attributes: [String], tolerating optional: Set<String> = [],
                    statuses: inout [String: Int32]) -> [String: CFTypeRef] {
            guard prepare(element, attribute: "AXAttributes", statuses: &statuses) else { return [:] }
            var raw: CFArray?
            let status = AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray,
                AXCopyMultipleAttributeOptions(rawValue: 0), &raw)
            guard available() else { return [:] }
            guard status == .success, let raw, CFArrayGetCount(raw) == attributes.count else {
                for attribute in attributes { statuses[attribute] = status == .success ? AXError.failure.rawValue : status.rawValue }
                failure = "AX-batch-read:" + String(status.rawValue)
                return [:]
            }
            let decoded = NativeButtonAccessibility.decodeAttributes(raw as [AnyObject], attributes: attributes, tolerating: optional)
            statuses.merge(decoded.statuses) { _, current in current }
            if let error = decoded.failure { failure = error }
            return available() ? decoded.values : [:]
        }

        func windowAttributes(_ element: AXUIElement, statuses: inout [String: Int32]) -> [String]? {
            guard prepare(element, attribute: "AXAttributeNames", statuses: &statuses) else { return nil }
            var raw: CFArray?
            let status = AXUIElementCopyAttributeNames(element, &raw)
            statuses["AXAttributeNames"] = status.rawValue
            guard available() else { return nil }
            guard status == .success else { failure = "AX-window-attributes:" + String(status.rawValue); return nil }
            guard let raw, CFGetTypeID(raw) == CFArrayGetTypeID(),
                  let names = validatedWindowAttributes(raw) else {
                failure = "AX-invalid-window-attributes"; return nil
            }
            return names
        }

        func string(_ element: AXUIElement, _ attribute: String, statuses: inout [String: Int32]) -> String? {
            guard let raw = value(element, attribute, statuses: &statuses) else { return nil }
            return string(raw, attribute: attribute)
        }

        func string(_ raw: CFTypeRef?, attribute: String) -> String? {
            guard let raw else { return nil }
            guard let string = raw as? String else { failure = "AX-invalid-string-" + attribute; return nil }
            return string
        }

        func frame(_ element: AXUIElement, statuses: inout [String: Int32]) -> Frame? {
            guard let position = value(element, kAXPositionAttribute, statuses: &statuses),
                  let size = value(element, kAXSizeAttribute, statuses: &statuses) else { return nil }
            return frame(position: position, size: size)
        }

        func frame(position: CFTypeRef?, size: CFTypeRef?) -> Frame? {
            guard let position, let size else { return nil }
            guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else {
                failure = "AX-invalid-frame-type"; return nil
            }
            var point = CGPoint.zero, dimensions = CGSize.zero
            guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
                  AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { failure = "AX-invalid-frame-value"; return nil }
            return Frame(CGRect(origin: point, size: dimensions))
        }

        func pid(_ element: AXUIElement, statuses: inout [String: Int32]) -> pid_t? {
            guard prepare(element, attribute: "pid", statuses: &statuses) else { return nil }
            var pid: pid_t = 0
            let status = AXUIElementGetPid(element, &pid)
            statuses["pid"] = status.rawValue
            if status != .success { failure = "AX-unreadable-pid" }
            guard available() else { return nil }
            return status == .success ? pid : nil
        }
    }

    /// Roles that may answer "no value" for their children. A table column lists none: its cells belong to the rows.
    private static let leafRoles: Set<String> = [kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole,
        kAXStaticTextRole, kAXHeadingRole, kAXTextFieldRole, kAXTextAreaRole, kAXImageRole,
        kAXSliderRole, kAXProgressIndicatorRole, kAXValueIndicatorRole,
        kAXScrollBarRole, kAXPopUpButtonRole, kAXSplitterRole, kAXColumnRole, kAXCellRole, kAXDisclosureTriangleRole]

    /// Whether an element without a children value certainly has none. An element that does not support the attribute
    /// cannot hold any; a container that supports it but gives no value stays unknown.
    static func childless(role: String?, status: Int32?) -> Bool {
        guard let role else { return false }
        return status == AXError.attributeUnsupported.rawValue
            || (status == AXError.noValue.rawValue && leafRoles.contains(role))
    }

    /// AppKit fails the description of an unnamed text area; every other role must answer for its name.
    static func descriptionFailure(role: String?, status: Int32?) -> String? {
        guard let status, role != kAXTextAreaRole,
              ![AXError.success, .attributeUnsupported, .noValue].map(\.rawValue).contains(status) else { return nil }
        return "AX-read-" + kAXDescriptionAttribute + ":" + String(status)
    }

    /// An attribute in `optional` keeps its failed status but does not fail the read; its value is then absent.
    static func decodeAttributes(_ raw: [AnyObject], attributes: [String], tolerating optional: Set<String> = [])
        -> (values: [String: CFTypeRef], statuses: [String: Int32], failure: String?) {
        guard !attributes.isEmpty, raw.count == attributes.count, Set(attributes).count == attributes.count else {
            return ([:], [:], "AX-invalid-batch-inventory")
        }
        var values: [String: CFTypeRef] = [:], statuses: [String: Int32] = [:]
        var failure: String?
        for (attribute, value) in zip(attributes, raw) {
            var error = AXError.success
            if CFGetTypeID(value) == CFNullGetTypeID() {
                error = .noValue
            } else if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError {
                guard AXValueGetValue(value as! AXValue, .axError, &error), error != .success else {
                    statuses[attribute] = AXError.failure.rawValue
                    failure = "AX-invalid-attribute-error-" + attribute
                    return ([:], statuses, failure)
                }
            }
            statuses[attribute] = error.rawValue
            if error == .success { values[attribute] = value }
            else if error != .attributeUnsupported && error != .noValue && !optional.contains(attribute) {
                failure = "AX-read-" + attribute + ":" + String(error.rawValue)
            }
        }
        return (failure == nil ? values : [:], statuses, failure)
    }

    static func captureForParent(_ request: Request, nodeLimit: Int, deadline: Double,
                                 cancelled: @escaping () -> Bool) -> Snapshot {
        var result = inspect(request, nodeLimit: nodeLimit, deadline: deadline, cancelled: cancelled)
        result.finished = ProcessInfo.processInfo.systemUptime
        return result
    }

    private static func knownContent(_ node: Node, request: Request) -> Bool {
        node.pid == request.pid && [kAXGroupRole, kAXSplitGroupRole, kAXScrollAreaRole].contains(node.role ?? "")
            && node.frame?.matches(request.contentFrame) == true
            && ["pid", kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute]
                .allSatisfy { node.statuses[$0] == AXError.success.rawValue }
    }

    private static func chromeRole(_ slot: String) -> String? {
        let roles = [kAXCloseButtonAttribute: kAXButtonRole, kAXMinimizeButtonAttribute: kAXButtonRole,
            kAXZoomButtonAttribute: kAXButtonRole, kAXFullScreenButtonAttribute: kAXButtonRole,
            kAXToolbarButtonAttribute: kAXButtonRole, kAXGrowAreaAttribute: kAXGrowAreaRole,
            kAXTitleUIElementAttribute: kAXStaticTextRole]
        return roles[slot]
    }

    private static func knownChrome(_ node: Node, slot: String, request: Request) -> Bool {
        guard let expected = chromeRole(slot), node.pid == request.pid, node.role == expected,
              let frame = node.frame, frame.known, request.windowFrame.rect.contains(frame.rect) else { return false }
        return [slot, "pid", kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute]
            .allSatisfy { node.statuses[$0] == AXError.success.rawValue }
    }

    // A window entry that is gone from a fresh AXWindows read closed mid-read, such as a tooltip.
    private static func vanished(_ entry: AXUIElement, pid: pid_t, deadline: Double, cancelled: @escaping () -> Bool) -> Bool {
        let reader = Reader(deadline: deadline, cancelled: cancelled)
        var statuses: [String: Int32] = [:]
        guard let raw = reader.value(AXUIElementCreateApplication(pid), kAXWindowsAttribute, statuses: &statuses),
              reader.available(), let entries = raw as? [AXUIElement], entries.count <= 128 else { return false }
        return !entries.contains { CFEqual($0, entry) }
    }

    private static func inspect(_ request: Request, nodeLimit: Int, deadline: Double,
                                cancelled: @escaping () -> Bool, attempts: Int = 3) -> Snapshot {
        var result = Snapshot(request: request)
        let remaining = deadline - result.started
        guard CommandLine.arguments.dropFirst().first == NativeAXPeer.flag, request.pid == getppid(),
              request.pid > 1, (1...Int(CGWindowID.max)).contains(request.windowNumber),
              request.windowFrame.valid, request.contentFrame.valid,
              request.windowFrame.rect.insetBy(dx: -0.5, dy: -0.5).contains(request.contentFrame.rect),
              (1...2048).contains(nodeLimit), deadline.isFinite, remaining > 0, remaining <= 2 else {
            result.failure = "invalid-owned-window-request"
            return result
        }
        let reader = Reader(deadline: deadline, cancelled: cancelled)
        guard reader.available() else {
            result.failure = reader.failure
            return result
        }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID) as? [[String: Any]]
        guard reader.available() else { result.failure = reader.failure; return result }
        guard let windows, windows.count <= 4096 else {
            result.failure = "CG-window-inventory-unavailable"
            return result
        }
        result.cgWindows = ownCGWindows(windows, pid: request.pid)
        guard uniqueCGWindow(result.cgWindows, request: request) else {
            result.failure = "owned-CG-window-mismatch"
            return result
        }
        let app = AXUIElementCreateApplication(request.pid)
        var applicationStatuses: [String: Int32] = [:]
        let raw = reader.value(app, kAXWindowsAttribute, statuses: &applicationStatuses)
        result.applicationStatuses = applicationStatuses
        guard let raw,
              let entries = raw as? [AXUIElement], entries.count <= 128 else {
            result.failure = reader.failure ?? "AX-windows-unavailable"
            return result
        }
        result.reportedWindowCount = entries.count
        var candidates: [AXUIElement] = []
        for entry in entries {
            guard reader.available() else { break }
            var statuses: [String: Int32] = [:]
            let pid = reader.pid(entry, statuses: &statuses)
            let role = reader.string(entry, kAXRoleAttribute, statuses: &statuses)
            let frame = reader.frame(entry, statuses: &statuses)
            result.windows.append(Node(parent: nil, pid: pid ?? 0, role: role, title: nil, label: nil,
                enabled: nil, frame: frame, statuses: statuses, childTypes: []))
            guard let observed = result.windows.last, knownWindowEntry(observed, pid: request.pid), reader.available() else {
                if attempts > 1, vanished(entry, pid: request.pid, deadline: deadline, cancelled: cancelled) {
                    return inspect(request, nodeLimit: nodeLimit, deadline: deadline, cancelled: cancelled, attempts: attempts - 1)
                }
                result.failure = reader.failure ?? "unreadable-AX-window"
                return result
            }
            if pid == request.pid, role == kAXWindowRole, let frame, frame.matches(request.windowFrame) {
                candidates.append(entry)
                result.windowCandidates = candidates.count
            }
        }
        result.windowCandidates = candidates.count
        guard reader.failure == nil, candidates.count == 1, let root = candidates.first else {
            result.failure = reader.failure ?? "non-unique-AX-window"
            return result
        }
        var rootStatuses: [String: Int32] = [:]
        guard let rawChildren = reader.value(root, kAXChildrenAttribute, statuses: &rootStatuses),
              CFGetTypeID(rawChildren) == CFArrayGetTypeID(), let childValues = rawChildren as? [AnyObject],
              !childValues.isEmpty, childValues.count <= 256,
              childValues.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() }) else {
            result.failure = reader.failure ?? "content-root-inventory-unavailable"
            return result
        }
        let children = childValues.map { $0 as! AXUIElement }
        guard let attributes = reader.windowAttributes(root, statuses: &result.windowAttributeStatuses) else {
            result.failure = reader.failure ?? "window-attributes-unavailable"; return result
        }
        result.windowAttributes = attributes
        guard Set([kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute])
            .isSubset(of: Set(attributes)) else {
            result.failure = "incomplete-window-attribute-inventory"; return result
        }
        var roots: [AXUIElement] = [], seenRoots: [AXUIElement] = []
        result.reportedRootCount = children.count
        for element in children {
            guard !seenRoots.contains(where: { CFEqual($0, element) }) else {
                result.failure = "duplicate-content-root-reference"; return result
            }
            seenRoots.append(element)
            var statuses: [String: Int32] = [:]
            let pid = reader.pid(element, statuses: &statuses)
            let role = reader.string(element, kAXRoleAttribute, statuses: &statuses)
            let frame = reader.frame(element, statuses: &statuses)
            let observed = Node(parent: nil, pid: pid ?? 0, role: role, title: nil, label: nil,
                enabled: nil, frame: frame, statuses: statuses, childTypes: [])
            result.rootRivals.append(observed)
            guard reader.available(), pid == request.pid, role != nil, frame?.known == true else {
                result.failure = reader.failure ?? "unreadable-content-root-rival"; return result
            }
            if knownContent(observed, request: request) {
                roots.append(element); result.contentRoots.append(observed)
            }
        }
        var chrome: [String: AXUIElement] = [:]
        for index in result.rootRivals.indices {
            let observed = result.rootRivals[index]
            guard !knownContent(observed, request: request),
                  observed.frame?.rect.intersects(request.contentFrame.rect) == true else { continue }
            let element = children[index]
            for slot in supportedChromeAttributes(attributes) where chromeRole(slot) == observed.role {
                if result.windowAttributeStatuses[slot] == nil {
                    var statuses: [String: Int32] = [:]
                    let value = reader.value(root, slot, statuses: &statuses)
                    result.windowAttributeStatuses[slot] = statuses[slot]
                    result.windowAttributeStatuses["timeout:" + slot] = statuses["timeout:" + slot]
                    guard reader.available() else { result.failure = reader.failure; return result }
                    if let value {
                        guard CFGetTypeID(value) == AXUIElementGetTypeID() else {
                            result.failure = "invalid-window-chrome-type"; return result
                        }
                        let candidate = value as! AXUIElement
                        let pid = reader.pid(candidate, statuses: &statuses)
                        let role = reader.string(candidate, kAXRoleAttribute, statuses: &statuses)
                        let frame = reader.frame(candidate, statuses: &statuses)
                        let declared = Node(parent: nil, pid: pid ?? 0, role: role, title: nil,
                            label: nil, enabled: nil, frame: frame, statuses: statuses, childTypes: [])
                        guard reader.available(), knownChrome(declared, slot: slot, request: request) else {
                            result.failure = reader.failure ?? "unknown-window-chrome-identity"; return result
                        }
                        chrome[slot] = candidate
                        result.chromeExclusions[slot] = declared
                    } else if ![AXError.attributeUnsupported.rawValue, AXError.noValue.rawValue]
                        .contains(statuses[slot] ?? AXError.failure.rawValue) {
                        result.failure = "unknown-window-chrome"; return result
                    }
                }
            }
            let matches = chromeAttributes.filter { slot in chrome[slot].map { CFEqual($0, element) } == true }
            result.rootRivals[index].chromeMatches = matches
            guard let slot = chromeExclusion(for: matches), matches.allSatisfy({ slot in
                result.chromeExclusions[slot]?.pid == observed.pid
                    && result.chromeExclusions[slot]?.role == observed.role
                    && result.chromeExclusions[slot]?.frame == observed.frame
            }) else {
                result.failure = "intersecting-unclassified-content-root-rival"; return result
            }
            result.rootRivals[index].scopeExclusion = slot
        }
        result.contentCandidates = roots.count
        result.rootInventoryComplete = true
        guard roots.count == 1, let content = roots.first else {
            result.failure = "non-unique-content-root"; return result
        }
        var pending: [(AXUIElement, Int?)] = [(content, nil)], visited: [AXUIElement] = []
        while !pending.isEmpty {
            guard reader.available(), visited.count < nodeLimit else {
                result.failure = reader.failure ?? "AX-node-budget"
                return result
            }
            let (element, parent) = pending.removeLast()
            if visited.contains(where: { CFEqual($0, element) }) { continue }
            visited.append(element)
            var statuses: [String: Int32] = [:]
            let pid = reader.pid(element, statuses: &statuses) ?? 0
            let values = reader.values(element, [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                kAXEnabledAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute],
                tolerating: [kAXDescriptionAttribute], statuses: &statuses)
            let role = reader.string(values[kAXRoleAttribute], attribute: kAXRoleAttribute)
            if let failed = descriptionFailure(role: role, status: statuses[kAXDescriptionAttribute]) {
                reader.failure = reader.failure ?? failed
            }
            let title = reader.string(values[kAXTitleAttribute], attribute: kAXTitleAttribute)
            let label = reader.string(values[kAXDescriptionAttribute], attribute: kAXDescriptionAttribute)
            let rawEnabled = values[kAXEnabledAttribute]
            let enabled = rawEnabled.flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? $0 as? Bool : nil }
            if rawEnabled != nil && enabled == nil { reader.failure = "AX-invalid-enabled-value" }
            let frame = reader.frame(position: values[kAXPositionAttribute], size: values[kAXSizeAttribute])
            // Only a static text or heading reads its value, and only a string value; another type never fails the read.
            let rawValue = textRoles.contains(role ?? "")
                ? reader.values(element, [kAXValueAttribute], tolerating: [kAXValueAttribute], statuses: &statuses)[kAXValueAttribute]
                : nil
            let value = rawValue.flatMap { CFGetTypeID($0) == CFStringGetTypeID() ? $0 as? String : nil }
            let children = values[kAXChildrenAttribute]
            var types: [UInt] = [], descendants: [AXUIElement] = []
            if let children {
                if let values = children as? [AnyObject], values.count <= 2048 {
                    for value in values {
                        let type = CFGetTypeID(value)
                        types.append(type)
                        if type == AXUIElementGetTypeID() { descendants.append(value as! AXUIElement) }
                        else { reader.failure = "unsupported-AX-child" }
                    }
                } else { reader.failure = "invalid-AX-children" }
            } else if !childless(role: role, status: statuses[kAXChildrenAttribute]) {
                reader.failure = reader.failure ?? "incomplete-AX-children:\(role ?? "no role"):\(statuses[kAXChildrenAttribute] ?? AXError.failure.rawValue)"
            }
            let index = result.nodes.count
            result.nodes.append(Node(parent: parent, pid: pid, role: role, title: title, label: label,
                enabled: enabled, frame: frame, statuses: statuses, childTypes: types, value: value))
            guard reader.available(), let observed = result.nodes.last, knownDiscoveryNode(observed, pid: request.pid) else {
                result.failure = reader.failure ?? "unreadable-potential-button"
                return result
            }
            guard pending.count + descendants.count <= 4096 else {
                result.failure = "AX-pending-budget"
                return result
            }
            pending += descendants.map { ($0, index) }
        }
        _ = reader.available()
        result.failure = reader.failure
        result.complete = result.failure == nil
        return result
    }
}
