import Foundation

// The C interface LeanSheetsCore.dll offers, for the Windows app's P/Invoke. Thin on purpose: each function
// turns C values into Swift ones and calls `Bridge`, which checks everything. Strings go both ways as UTF-8 and
// end in a zero byte. Every string or buffer returned here belongs to the caller, who hands it back to
// `ls_free`. A handle of 0 is never a document.

private func string(_ p: UnsafePointer<CChar>?) -> String { p.map { String(cString: $0) } ?? "" }

private func copied(_ s: String) -> UnsafeMutablePointer<CChar>? {
    let bytes = Array(s.utf8CString)
    let out = UnsafeMutablePointer<CChar>.allocate(capacity: bytes.count)
    out.initialize(from: bytes, count: bytes.count)
    return out
}

private func data(_ p: UnsafePointer<UInt8>?, _ count: Int64) -> Data {
    guard let p, count > 0 else { return Data() }
    return Data(bytes: p, count: Int(count))
}

/// Opens a file's bytes. Returns JSON: `{"handle": n, ...}` or `{"error": ...}`.
@_cdecl("ls_open")
public func ls_open(_ bytes: UnsafePointer<UInt8>?, _ count: Int64, _ kind: UnsafePointer<CChar>?, _ name: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    copied(Bridge.open(data(bytes, count), kind: string(kind), name: string(name)).line)
}

/// A new, empty document. Returns JSON like `ls_open`.
@_cdecl("ls_new")
public func ls_new(_ name: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    copied(Bridge.blank(name: string(name)).line)
}

/// One request on a document; see `Bridge.call`. Returns JSON.
@_cdecl("ls_call")
public func ls_call(_ handle: Int64, _ request: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    copied(Bridge.call(Int(handle), string(request)))
}

/// The file's bytes in `kind` ("csv", "tsv" or "xlsx"), with their length in `count`. Null on failure, with the
/// reason in `error` (a string to free) when it's given.
@_cdecl("ls_save")
public func ls_save(_ handle: Int64, _ kind: UnsafePointer<CChar>?, _ count: UnsafeMutablePointer<Int64>?,
                    _ error: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> UnsafeMutablePointer<UInt8>? {
    count?.pointee = 0
    error?.pointee = nil
    switch Bridge.save(Int(handle), kind: string(kind)) {
    case .success(let bytes):
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: Swift.max(1, bytes.count))
        bytes.copyBytes(to: out, count: bytes.count)
        count?.pointee = Int64(bytes.count)
        return out
    case .failure(let refusal):
        error?.pointee = copied(refusal.message)
        return nil
    }
}

/// The file read again: after Save As in another format (`saved` 1), or after another program changed it
/// (`saved` 0, and the answer lists the cells in view that changed). Returns JSON.
@_cdecl("ls_reload")
public func ls_reload(_ handle: Int64, _ bytes: UnsafePointer<UInt8>?, _ count: Int64, _ kind: UnsafePointer<CChar>?,
                      _ name: UnsafePointer<CChar>?, _ saved: Int32) -> UnsafeMutablePointer<CChar>? {
    copied(Bridge.reload(Int(handle), data: data(bytes, count), kind: string(kind), name: string(name), saved: saved != 0).line)
}

/// Saved in the same kind: the document is no longer edited. Returns JSON.
@_cdecl("ls_saved")
public func ls_saved(_ handle: Int64, _ kind: UnsafePointer<CChar>?, _ name: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    copied(Bridge.saved(Int(handle), kind: string(kind), name: string(name)).line)
}

@_cdecl("ls_close")
public func ls_close(_ handle: Int64) { Bridge.close(Int(handle)) }

/// A new conversation with the assistant.
@_cdecl("ls_assistant_new")
public func ls_assistant_new() -> Int64 { Int64(Bridge.newAssistant()) }

/// One move of a conversation; see `Bridge.assistant`. Returns JSON.
@_cdecl("ls_assistant")
public func ls_assistant(_ handle: Int64, _ request: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    copied(Bridge.assistant(Int(handle), string(request)))
}

@_cdecl("ls_assistant_close")
public func ls_assistant_close(_ handle: Int64) { Bridge.closeAssistant(Int(handle)) }

/// Frees a string or buffer returned by any of these functions.
@_cdecl("ls_free")
public func ls_free(_ pointer: UnsafeMutableRawPointer?) { pointer?.deallocate() }

/// The engine's version, for the About box.
@_cdecl("ls_version")
public func ls_version() -> UnsafeMutablePointer<CChar>? { copied(Bridge.version) }
