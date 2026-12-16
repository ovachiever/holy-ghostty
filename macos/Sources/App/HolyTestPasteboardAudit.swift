#if DEBUG
import AppKit
import ObjectiveC

/// Observe public pasteboard mutation APIs only in an explicitly audited XCTest
/// host. Arguments and clipboard contents are never recorded. Original methods
/// still execute, so the instrumentation cannot turn a write into a quiet pass.
enum HolyTestPasteboardAudit {
    private static let lock = NSLock()
    private static var sinks: [NSPasteboard.Name: FileHandle] = [:]
    private static var installed = false

    static func start(path: String, pasteboard: NSPasteboard = .general) throws {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil else {
            throw CocoaError(.featureUnsupported)
        }
        // The runner (or a private-board test) must create this mode-0600 file.
        let descriptor = open(path, O_WRONLY | O_APPEND | O_NOFOLLOW)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        lock.lock()
        defer { lock.unlock() }
        if !installed {
            let selectors = [
                ("clearContents", "holyAudit_clearContents"),
                ("prepareForNewContentsWithOptions:", "holyAudit_prepareForNewContentsWithOptions:"),
                ("writeObjects:", "holyAudit_writeObjects:"),
                ("declareTypes:owner:", "holyAudit_declareTypes:owner:"),
                ("addTypes:owner:", "holyAudit_addTypes:owner:"),
                ("setData:forType:", "holyAudit_setData:forType:"),
                ("setString:forType:", "holyAudit_setString:forType:"),
                ("setPropertyList:forType:", "holyAudit_setPropertyList:forType:"),
                ("releaseGlobally", "holyAudit_releaseGlobally"),
            ]
            // Resolve every method before changing any implementation.
            let methods = try selectors.map { original, replacement -> (Method, Method) in
                guard let first = class_getInstanceMethod(NSPasteboard.self, NSSelectorFromString(original)),
                      let second = class_getInstanceMethod(NSPasteboard.self, NSSelectorFromString(replacement)) else {
                    throw CocoaError(.featureUnsupported)
                }
                return (first, second)
            }
            for (original, replacement) in methods { method_exchangeImplementations(original, replacement) }
            installed = true
        }
        sinks[pasteboard.name] = handle
        try write([
            "event": "audit_ready", "timestamp_unix": Date().timeIntervalSince1970,
            "pid": ProcessInfo.processInfo.processIdentifier, "pasteboard": pasteboard.name.rawValue,
            "class": NSStringFromClass(type(of: pasteboard)), "change_count": pasteboard.changeCount,
        ], to: handle)
    }

    static func stop(pasteboard: NSPasteboard) {
        lock.lock()
        defer { lock.unlock() }
        try? sinks.removeValue(forKey: pasteboard.name)?.close()
    }

    fileprivate static func record(_ method: String, phase: String, pasteboard: NSPasteboard) {
        lock.lock()
        defer { lock.unlock() }
        guard let handle = sinks[pasteboard.name] else { return }
        do {
            try write([
                "event": "write_api", "timestamp_unix": Date().timeIntervalSince1970,
                "pid": ProcessInfo.processInfo.processIdentifier, "pasteboard": pasteboard.name.rawValue,
                "method": method, "phase": phase, "change_count": pasteboard.changeCount,
                "stack": Thread.callStackSymbols,
            ], to: handle)
        } catch {
            FileHandle.standardError.write(Data("HOLY_PASTEBOARD_AUDIT_ERROR\n".utf8))
        }
    }

    private static func write(_ row: [String: Any], to handle: FileHandle) throws {
        let data = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
        try handle.write(contentsOf: data + Data([10]))
    }
}

private extension NSPasteboard {
    @objc dynamic func holyAudit_clearContents() -> Int {
        HolyTestPasteboardAudit.record("clearContents", phase: "before", pasteboard: self)
        defer { HolyTestPasteboardAudit.record("clearContents", phase: "after", pasteboard: self) }
        return holyAudit_clearContents()
    }

    @objc(holyAudit_prepareForNewContentsWithOptions:)
    dynamic func holyAudit_prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int {
        HolyTestPasteboardAudit.record("prepareForNewContents", phase: "before", pasteboard: self)
        defer { HolyTestPasteboardAudit.record("prepareForNewContents", phase: "after", pasteboard: self) }
        return holyAudit_prepareForNewContents(with: options)
    }

    @objc dynamic func holyAudit_writeObjects(_ objects: [NSPasteboardWriting]) -> Bool {
        HolyTestPasteboardAudit.record("writeObjects", phase: "before", pasteboard: self)
        defer { HolyTestPasteboardAudit.record("writeObjects", phase: "after", pasteboard: self) }
        return holyAudit_writeObjects(objects)
    }

    @objc(holyAudit_declareTypes:owner:)
    dynamic func holyAudit_declareTypes(_ types: [NSPasteboard.PasteboardType], owner: Any?) -> Int {
        HolyTestPasteboardAudit.record("declareTypes", phase: "before", pasteboard: self)
        defer { HolyTestPasteboardAudit.record("declareTypes", phase: "after", pasteboard: self) }
        return holyAudit_declareTypes(types, owner: owner)
    }

    @objc(holyAudit_addTypes:owner:)
    dynamic func holyAudit_addTypes(_ types: [NSPasteboard.PasteboardType], owner: Any?) -> Int {
        HolyTestPasteboardAudit.record("addTypes", phase: "before", pasteboard: self)
        defer { HolyTestPasteboardAudit.record("addTypes", phase: "after", pasteboard: self) }
        return holyAudit_addTypes(types, owner: owner)
    }

    @objc(holyAudit_setData:forType:)
    dynamic func holyAudit_setData(_ data: Data?, forType type: NSPasteboard.PasteboardType) -> Bool {
        HolyTestPasteboardAudit.record("setData", phase: "before", pasteboard: self)
        defer { HolyTestPasteboardAudit.record("setData", phase: "after", pasteboard: self) }
        return holyAudit_setData(data, forType: type)
    }

    @objc(holyAudit_setString:forType:)
    dynamic func holyAudit_setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
        HolyTestPasteboardAudit.record("setString", phase: "before", pasteboard: self)
        defer { HolyTestPasteboardAudit.record("setString", phase: "after", pasteboard: self) }
        return holyAudit_setString(string, forType: type)
    }

    @objc(holyAudit_setPropertyList:forType:)
    dynamic func holyAudit_setPropertyList(_ list: Any, forType type: NSPasteboard.PasteboardType) -> Bool {
        HolyTestPasteboardAudit.record("setPropertyList", phase: "before", pasteboard: self)
        defer { HolyTestPasteboardAudit.record("setPropertyList", phase: "after", pasteboard: self) }
        return holyAudit_setPropertyList(list, forType: type)
    }

    @objc dynamic func holyAudit_releaseGlobally() {
        HolyTestPasteboardAudit.record("releaseGlobally", phase: "before", pasteboard: self)
        defer { HolyTestPasteboardAudit.record("releaseGlobally", phase: "after", pasteboard: self) }
        holyAudit_releaseGlobally()
    }
}
#endif
