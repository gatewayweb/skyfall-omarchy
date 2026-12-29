import Foundation
import LinuxDesktop

// ---------------------------------------------------------------------------
// Roles: what AT-SPI calls a control, in the words the model was trained on
// ---------------------------------------------------------------------------

enum AXRoles {
    static let dropdown: UInt32 = 11, password: UInt32 = 40, menuBar: UInt32 = 34, menuItem: UInt32 = 35

    static let section: UInt32 = 85

    static func isCell(_ role: UInt32) -> Bool { [10, 47, 56, 57, 58].contains(role) }
    /// Something in a cell that is pressed or filled in for itself.
    static func isControl(_ role: UInt32) -> Bool { [7, 11, 12, 43, 44, 62, 79, 88, 129, 130].contains(role) }

    private static let names: [UInt32: String] = [
        2: "AXGroup", 5: "AXGroup", 6: "AXGroup", 7: "AXCheckBox", 8: "AXMenuItem", 9: "AXWindow", 10: "AXButton",
        11: "AXPopUpButton", 12: "AXTextField", 13: "AXButton", 14: "AXWindow", 15: "AXSlider", 16: "AXWindow",
        17: "AXGroup", 18: "AXGroup", 19: "AXWindow", 20: "AXGroup", 22: "AXWindow", 23: "AXWindow",
        25: "AXWebArea", 26: "AXImage", 27: "AXImage", 28: "AXGroup", 29: "AXStaticText", 30: "AXGroup",
        31: "AXList", 32: "AXRow", 33: "AXMenu", 34: "AXMenuBar", 35: "AXMenuItem", 36: "AXGroup",
        37: "AXRadioButton", 38: "AXTabGroup", 39: "AXGroup", 40: "AXTextField", 41: "AXMenu",
        42: "AXProgressIndicator", 43: "AXButton", 44: "AXRadioButton", 45: "AXMenuItem", 46: "AXGroup",
        47: "AXCell", 48: "AXScrollBar", 49: "AXScrollArea", 50: "AXSplitter", 51: "AXSlider", 52: "AXTextField",
        53: "AXSplitGroup", 54: "AXGroup", 55: "AXTable", 56: "AXCell", 57: "AXButton", 58: "AXCell",
        59: "AXMenuItem", 60: "AXTextArea", 61: "AXTextArea", 62: "AXCheckBox", 63: "AXToolbar", 64: "AXHelpTag",
        65: "AXOutline", 66: "AXOutline", 67: "AXUnknown", 68: "AXScrollArea", 69: "AXWindow", 71: "AXGroup",
        72: "AXGroup", 73: "AXStaticText", 75: "AXApplication", 76: "AXComboBox", 78: "AXGroup", 79: "AXTextField",
        81: "AXStaticText", 82: "AXWebArea", 83: "AXHeading", 84: "AXGroup", 85: "AXGroup", 87: "AXGroup",
        88: "AXLink", 90: "AXRow", 91: "AXRow", 92: "AXWebArea", 93: "AXWebArea", 94: "AXWebArea", 95: "AXWebArea",
        96: "AXWebArea", 97: "AXGroup", 98: "AXList", 99: "AXGroup", 101: "AXGroup", 104: "AXToolbar",
        109: "AXGroup", 110: "AXGroup", 116: "AXStaticText", 129: "AXMenuButton", 130: "AXCheckBox",
    ]

    /// Documents in general; one is a page when a browser shows it.
    static func isPage(_ role: UInt32) -> Bool { [25, 82, 92, 93, 94, 95, 96].contains(role) }
    static func isText(_ role: UInt32) -> Bool { [29, 73, 81, 116].contains(role) }
    static func isRow(_ role: UInt32) -> Bool { [32, 90, 91].contains(role) }

    /// 61 is any text; only what can be edited is a field.
    static func isField(_ node: A11yNode) -> Bool {
        [12, 40, 52, 76, 79].contains(node.role) || (node.role == 61 && node.states.contains(.editable))
            || (node.role == 11 && node.states.contains(.editable))
    }

    static func isSwitch(_ node: A11yNode) -> Bool {
        [7, 8, 44, 45, 130].contains(node.role) || (node.role == 62 && !node.name.isEmpty)
    }

    static func role(_ node: A11yNode, isWindow: Bool, inPage: Bool) -> String {
        if isWindow { return "AXWindow" }
        switch node.role {
        // A web page's text field can be long; both platforms call that an area.
        case 79, 61:
            guard isField(node) else { return "AXStaticText" }
            return node.states.contains(.multiLine) ? "AXTextArea" : "AXTextField"
        case 11: return node.states.contains(.editable) ? "AXComboBox" : "AXPopUpButton"
        // The menus of a menu bar, and not those that hang from it.
        case 33 where !node.states.contains(.selected) && node.frame.map({ $0.height < 60 }) == true: return "AXMenuBarItem"
        default: return names[node.role] ?? "AXUnknown"
        }
    }

    static func subrole(_ node: A11yNode) -> String? {
        switch node.role {
        case 40: return "AXSecureTextField"
        case 2, 16, 19, 9, 22: return "AXDialog"
        case 37: return "AXTabButton"
        case 130: return "AXSwitch"
        default:
            if node.states.contains(.modal) { return "AXDialog" }
            guard isField(node) else { return nil }
            let name = (node.name + " " + (node.placeholder ?? "")).lowercased()
            return name.hasPrefix("search") ? "AXSearchField" : nil
        }
    }

    /// "button", "check box": for saying what a control is.
    static func words(_ node: A11yNode) -> String {
        let role = role(node, isWindow: false, inPage: false)
        if node.role == 37 { return "tab" }
        var words = ""
        for character in role.dropFirst(2) {
            if character.isUppercase, !words.isEmpty { words.append(" ") }
            words.append(character.lowercased())
        }
        return words
    }

    /// Chromium says of every text and box that something can be done to it.
    /// Only what takes the focus, or is a control by its role, is pressed.
    static func canPress(_ node: A11yNode) -> Bool {
        guard node.hasAction else { return false }
        let role = names[node.role] ?? ""
        // An option of a dropdown takes the press and leaves the list open;
        // a row can take it and do nothing. What can be seen is clicked.
        if ["AXMenuItem", "AXRow", "AXCell"].contains(role), node.states.contains(.showing) { return false }
        if ["AXStaticText", "AXImage", "AXGroup", "AXUnknown", "AXWebArea", "AXHeading"].contains(role) {
            return node.states.rawValue & (1 << 11 | 1 << 22) != 0
        }
        return !isField(node)
    }
}
