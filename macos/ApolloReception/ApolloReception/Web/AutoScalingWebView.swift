import WebKit

/// Scales the portal with the window: the portal is laid out for ~1600 CSS px, so on a wide
/// screen (27" iMac ≈ 2560 pt) it would sit in a narrow column with small text. The zoom keeps
/// the CSS viewport near 1600 px and grows text, tables and the ticket preview proportionally.
final class AutoScalingWebView: WKWebView {
    static let designWidth: CGFloat = 1600
    static let maximumZoom: CGFloat = 1.6

    static func zoom(forWidth width: CGFloat) -> CGFloat {
        guard width > designWidth else { return 1 }
        return min(maximumZoom, (width / designWidth * 100).rounded() / 100)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let zoom = Self.zoom(forWidth: newSize.width)
        if abs(pageZoom - zoom) > 0.001 { pageZoom = zoom }
    }
}
