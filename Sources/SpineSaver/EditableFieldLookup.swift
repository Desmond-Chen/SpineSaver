import AppKit

extension NSView {
    /// Depth-first lookup of an editable field: AppKit offers no lookup by
    /// type, and SwiftUI nests its editable field inside hosting containers.
    func firstEditableTextField() -> NSTextField? {
        if let field = self as? NSTextField, field.isEditable { return field }
        for subview in subviews {
            if let field = subview.firstEditableTextField() { return field }
        }
        return nil
    }
}
