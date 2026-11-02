import Foundation

// Finds the original file of the media shown by a Telegram gallery item node,
// for "Copy everything". The gallery types are internal Swift classes, so the
// node is walked with Mirror: its media (TelegramMediaImage/TelegramMediaFile)
// gives the resource ids, its AccountContext the MediaBox folder, where the
// completed file is named after the resource id
// ("telegram-cloud-document-<dc>-<fileId>", "telegram-cloud-photo-size-<dc>-<photoId>-<size>").
@objc(FGMediaLocator)
public final class FGMediaLocator: NSObject {
    /// ["path": file, "mime": type, "name": suggested file name], or ["error": reason].
    @objc public static func locateMedia(inGalleryNode node: AnyObject) -> [String: String] {
        var seen = Set<ObjectIdentifier>()
        var media: AnyObject?
        for label in ["contextAndMedia", "item", "message"] {
            if let start = child(node, label), let found = findMedia(start, depth: 7, seen: &seen) {
                media = found
                break
            }
        }
        guard let media else {
            return ["error": "No media found"]
        }
        guard let basePath = mediaBoxPath(node) else {
            return ["error": "Media storage not found"]
        }
        let ids = resourceIds(media)
        guard !ids.isEmpty, let path = largestCompleteFile(in: basePath, ids: ids) else {
            return ["error": "The media is not downloaded yet"]
        }
        let isImage = String(describing: type(of: media)) == "TelegramMediaImage"
        let mime = isImage ? "image/jpeg" : (child(media, "mimeType") as? String ?? "application/octet-stream")
        var result = ["path": path, "mime": mime]
        if let name = fileName(media) {
            result["name"] = name
        }
        return result
    }
}

private func unwrap(_ value: Any) -> Any? {
    let mirror = Mirror(reflecting: value)
    guard mirror.displayStyle == .optional else {
        return value
    }
    guard let wrapped = mirror.children.first?.value else {
        return nil
    }
    return unwrap(wrapped)
}

// Stored property `label` of a class (including superclasses) or struct.
private func child(_ value: Any?, _ label: String) -> Any? {
    guard let value, let object = unwrap(value) else {
        return nil
    }
    var mirror: Mirror? = Mirror(reflecting: object)
    while let current = mirror {
        for item in current.children where item.label == label {
            return unwrap(item.value)
        }
        mirror = current.superclassMirror
    }
    return nil
}

// Classes with big object graphs that never contain the shown media.
private let skippedTypes = ["Context", "Account", "Postbox", "Presentation", "Theme", "Strings", "Signal",
                            "Promise", "Disposable", "Node", "Queue", "Controller", "Bag", "Atomic", "View",
                            "Layer", "Engine", "Network", "Peer"]

private func findMedia(_ value: Any, depth: Int, seen: inout Set<ObjectIdentifier>) -> AnyObject? {
    guard depth >= 0, let object = unwrap(value) else {
        return nil
    }
    let name = String(describing: type(of: object))
    if name == "TelegramMediaFile" || name == "TelegramMediaImage" {
        return object as AnyObject
    }
    var mirror: Mirror? = Mirror(reflecting: object)
    if mirror?.displayStyle == .class {
        // Only classes are skipped by name: the (AccountContext, AnyMediaReference)
        // tuple must still be entered.
        if skippedTypes.contains(where: { name.contains($0) }) {
            return nil
        }
        let id = ObjectIdentifier(object as AnyObject)
        if seen.contains(id) {
            return nil
        }
        seen.insert(id)
    }
    while let current = mirror {
        for item in current.children {
            if let found = findMedia(item.value, depth: depth - 1, seen: &seen) {
                return found
            }
        }
        mirror = current.superclassMirror
    }
    return nil
}

// context.account.postbox.mediaBox.basePath
private func mediaBoxPath(_ node: AnyObject) -> String? {
    var value: Any? = child(node, "context")
    if value == nil, let pair = child(node, "contextAndMedia") {
        value = Mirror(reflecting: pair).children.first.map { $0.value }
    }
    for label in ["account", "postbox", "mediaBox", "basePath"] {
        value = child(value, label)
    }
    return value as? String
}

// fileId / photoId of the media's resources (a photo has one per size).
private func resourceIds(_ media: AnyObject) -> Set<Int64> {
    var ids = Set<Int64>()
    func collect(_ value: Any, depth: Int) {
        guard depth >= 0, let object = unwrap(value) else {
            return
        }
        for item in Mirror(reflecting: object).children {
            if let label = item.label, label == "fileId" || label == "photoId", let id = unwrap(item.value) as? Int64 {
                ids.insert(id)
            } else {
                collect(item.value, depth: depth - 1)
            }
        }
    }
    for label in ["resource", "representations"] {
        if let value = child(media, label) {
            collect(value, depth: 4)
        }
    }
    return ids
}

private func largestCompleteFile(in folder: String, ids: Set<Int64>) -> String? {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else {
        return nil
    }
    var best: (path: String, size: UInt64)?
    for name in names where !name.hasSuffix("_partial") && !name.contains(":") {
        guard ids.contains(where: { name.hasSuffix("-\($0)") || name.contains("-\($0)-") }) else {
            continue
        }
        let path = folder + "/" + name
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? UInt64) ?? 0
        if size > 0, size > (best?.size ?? 0) {
            best = (path, size)
        }
    }
    return best?.path
}

// TelegramMediaFileAttribute.FileName(fileName:)
private func fileName(_ media: AnyObject) -> String? {
    guard let attributes = child(media, "attributes") else {
        return nil
    }
    for attribute in Mirror(reflecting: attributes).children {
        for item in Mirror(reflecting: attribute.value).children where item.label == "FileName" {
            if let name = item.value as? String {
                return name
            }
            if let name = Mirror(reflecting: item.value).children.first?.value as? String {
                return name
            }
        }
    }
    return nil
}
