#if os(Linux)
import Foundation
import LinuxDesktop
import SkyfallCore

/// The simulated screen as a picture: drawn as SVG, turned into PNG by
/// ImageMagick, which every Omarchy has.
func drawSimScreen(_ nodes: [(role: String, text: String, frame: CGRect)], size: CGSize, to url: URL) throws {
    func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
    var svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="\(Int(size.width))" height="\(Int(size.height))">
        <rect width="100%" height="100%" fill="white"/>

        """
    for (index, node) in nodes.enumerated() {
        let frame = node.frame
        let place = "x=\"\(frame.minX)\" y=\"\(frame.minY)\" width=\"\(max(0, frame.width))\" height=\"\(max(0, frame.height))\""
        if node.role != "AXStaticText" {
            svg += "<rect \(place) fill=\"\(node.role == "AXButton" ? "#dbdbdb" : "#f5f5f5")\" stroke=\"#b3b3b3\"/>\n"
        }
        svg += "<clipPath id=\"c\(index)\"><rect \(place)/></clipPath>\n"
        for (line, text) in node.text.split(separator: "\n").enumerated() {
            svg += "<text x=\"\(frame.minX + 6)\" y=\"\(frame.minY + 17 + Double(line) * 17)\" font-family=\"sans-serif\" "
                + "font-size=\"14\" clip-path=\"url(#c\(index))\">\(escaped(String(text)))</text>\n"
        }
    }
    svg += "</svg>\n"
    guard let png = HostCommand.data(["magick", "svg:-", "png:-"], input: Data(svg.utf8)) else {
        throw SkyfallError("could not draw the simulated screen; is ImageMagick installed?")
    }
    try png.write(to: url)
}
#endif
