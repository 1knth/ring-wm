import RingModel
import Foundation

/// The text of title bars and tabs.
public enum Titles {
    /// What i3 substitutes for `%class` and `%instance` in the `title_format` of a container that holds no
    /// window.
    public static let frameClass = "i3-frame"

    /// The title to draw for a container: i3's `con_parse_title_format` and the fallbacks around it.
    ///
    /// A window shows its title, a split container i3's tree representation. A `title_format` on the
    /// container replaces `%title` with that text, `%class` with the app's name, `%instance` with its
    /// bundle identifier and `%machine` with nothing.
    public static func text(for con: Con) -> String {
        guard let window = con.window else {
            let representation = representation(of: con)
            guard let format = con.titleFormat else { return representation }
            return expand(format, title: representation, windowClass: frameClass, instance: frameClass)
        }
        guard let format = con.titleFormat else { return window.title }
        return expand(format, title: window.title, windowClass: window.appName, instance: window.bundleID)
    }

    /// i3's `con_get_tree_representation`: the layout's letter and the children in brackets, such as
    /// `H[Safari V[Terminal Notes]]`. A window is named by its app.
    public static func representation(of con: Con) -> String {
        if con.nodes.isEmpty {
            guard let window = con.window else { return "nowin" }
            return window.appName.isEmpty ? "noinstance" : window.appName
        }
        let letter = switch arrangement(of: con) {
        case .splith, .output: "H"
        case .splitv: "V"
        case .tabbed: "T"
        case .stacked: "S"
        }
        return letter + "[" + con.nodes.map(representation(of:)).joined(separator: " ") + "]"
    }

    /// i3's `format_placeholders` for a title format: one pass from left to right, so text that a
    /// placeholder brings in is never expanded again, and a `%` that starts no placeholder stays as it is.
    public static func expand(_ format: String, title: String, windowClass: String, instance: String,
                              machine: String = "") -> String {
        let placeholders = [("%title", title), ("%class", windowClass), ("%instance", instance), ("%machine", machine)]
        var result = ""
        var rest = Substring(format)
        while let character = rest.first {
            if character == "%", let (name, value) = placeholders.first(where: { rest.hasPrefix($0.0) }) {
                result += value
                rest = rest.dropFirst(name.count)
            } else {
                result.append(character)
                rest = rest.dropFirst()
            }
        }
        return result
    }

    /// The marks i3 draws in a title bar: all of them except those starting with an underscore.
    public static func visibleMarks(of con: Con) -> [String] {
        con.marks.filter { !$0.hasPrefix("_") }
    }
}
