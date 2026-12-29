import AppKit
import UniformTypeIdentifiers

/// A song pulled out of the app is only ever copied. SwiftUI lets the other side move it, so a folder in the Finder, on the
/// same disk, would take the artist's own file from where it is.
enum DJCopyOnly {
    /// The drag going on now is a song of the library.
    fileprivate(set) static var on = false
    private static var guarded = Set<ObjectIdentifier>()
    private static let installed: Void = {
        guard let begin = class_getInstanceMethod(NSView.self, #selector(NSView.beginDraggingSession(with:event:source:))),
              let ours = class_getInstanceMethod(NSView.self, #selector(NSView.mocaBeginDragging(with:event:source:))) else { return }
        method_exchangeImplementations(begin, ours)
    }()

    static func install() { installed }

    /// What starts the drag answers for it, and it has to stay the one that does: the lists of the app look for it.
    fileprivate static func guardSource(_ source: NSDraggingSource) {
        guard let kind = object_getClass(source), guarded.insert(ObjectIdentifier(kind)).inserted else { return }
        let asks = #selector(NSDraggingSource.draggingSession(_:sourceOperationMaskFor:))
        typealias Answer = @convention(c) (AnyObject, Selector, NSDraggingSession, Int) -> UInt
        let before = class_getInstanceMethod(kind, asks).map { unsafeBitCast(method_getImplementation($0), to: Answer.self) }
        let answer: @convention(block) (AnyObject, NSDraggingSession, Int) -> UInt = { source, session, context in
            if on, context == NSDraggingContext.outsideApplication.rawValue { return NSDragOperation.copy.rawValue }
            return before?(source, asks, session, context) ?? NSDragOperation.copy.rawValue
        }
        class_replaceMethod(kind, asks, imp_implementationWithBlock(answer), "Q@:@q")
    }
}

extension NSView {
    /// In place of `beginDraggingSession`, which is what this name calls once they are exchanged.
    @objc dynamic func mocaBeginDragging(with items: [NSDraggingItem], event: NSEvent, source: NSDraggingSource) -> NSDraggingSession {
        let board = NSPasteboard(name: .drag), mark = NSPasteboard.PasteboardType(DJCarried.type.identifier)
        DJCopyOnly.on = items.contains { ($0.item as? NSPasteboardWriting)?.writableTypes(for: board).contains(mark) == true }
        if DJCopyOnly.on { DJCopyOnly.guardSource(source) }
        return mocaBeginDragging(with: items, event: event, source: source)
    }
}
