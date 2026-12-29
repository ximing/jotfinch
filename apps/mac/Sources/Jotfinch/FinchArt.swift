import AppKit

// Use the same artwork as apps/web even when running the SwiftPM executable
// outside a .app bundle. Only fixed paths are decoded, once per symbol size.
@MainActor
enum FinchArt {
    static let logo: NSImage = {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" fill="none">
         <rect width="1024" height="1024" rx="220" fill="#fff8e6"/>
         <g transform="translate(120 95) scale(16.666667)">
         <path fill="#f7be42" d="M4 34c7-2 11-8 14-17 3-11 16-12 20-2l6 3-6 2c-1 14-13 21-25 17z"/>
         <path fill="#fff3cb" d="M18 37c7-3 12-11 14-17l6 1c-2 11-8 18-20 16"/>
         <g fill="none" stroke="#352711" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round">
         <path d="M3 34c8-2 12-9 15-17 4-12 17-11 20-2l6 3-6 3c-1 15-16 20-27 14l-6 3"/>
         <path d="m12 26 8 5 9-12M23 38l-1 4m7-6-1 5"/>
         </g>
         <circle cx="32" cy="15" r="1.8" fill="#352711"/>
        </g>
        </svg>
        """
        return NSImage(data: Data(svg.utf8)) ?? NSApp.applicationIconImage
    }()

    private static let paths = [
        "sidebar.left": "M3 5H21M3 12H12M3 19H21M17 10L20 12L17 14Z",
        "doc.text": "M6 2H18Q20 2 20 4V20Q20 22 18 22H6Q4 22 4 20V4Q4 2 6 2ZM8 7H16M8 12H16M8 17H13",
        "folder": "M2 6Q2 4 4 4H9L12 8H20Q22 8 22 10V18Q22 20 20 20H4Q2 20 2 18ZM10 5H17Q20 5 20 8",
        "folder.badge.plus": "M3 6q0-1.7 2-1.7h4l2.4 2.5H19q2 0 2 2v9q0 1.8-2 1.8H5q-2 0-2-2ZM12 10v6m-3-3h6",
        "trash": "M3 6H21M9 6V5A3 3 0 0 1 15 5V6M5 8L6 20Q6 22 8 22H16Q18 22 18 20L19 8M10 10V18M14 10V18",
        "pin": "M7 3H17M8 3L7 12L4 15V16H20V15L17 12L16 3M12 16V22",
        "checklist": "M2 12A10 10 0 1 1 22 12A10 10 0 1 1 2 12ZM7 12L11 16L17 9",
        "photo": "M5 3H19Q22 3 22 6V18Q22 21 19 21H5Q2 21 2 18V6Q2 3 5 3ZM2 18L8 12L13 17L17 13L22 18M16 7A1.5 1.5 0 1 0 16.1 7Z",
        "list.bullet": "M8 5H21M8 12H21M8 19H21M3 5H4M3 12H4M3 19H4",
        "list.number": "M10 6H21M10 17H21M3 5L5 3V9M3 15C4 12 10 14 6 17L3 20H7",
        "arrow.uturn.backward.circle": "M9 3L3 9L9 15M4 9H14A6 6 0 0 1 14 21H11",
        "arrow.uturn.forward.circle": "M15 3L21 9L15 15M20 9H10A6 6 0 0 0 10 21H13",
        "square.grid.2x2": "M6 6H6.1M18 6H18.1M6 18H6.1M18 18H18.1",
        "chevron.left": "M15 4L7 12L15 20",
        "circle.lefthalf.filled": "M12 3.5a8.5 8.5 0 1 1 0 17 8.5 8.5 0 1 1 0-17ZM12 3.5v17m0-12.5h7.2M12 12h8.2M12 16h7.2",
        "moon": "M20 13.5a8.5 8.5 0 1 1-9.5-9.5 7 7 0 0 0 9.5 9.5Z",
        "sun.max": "M12 8a4 4 0 1 1 0 8 4 4 0 1 1 0-8ZM12 3v2m0 14v2M3 12h2m14 0h2M5.6 5.6 7 7m10 10 1.4 1.4M18.4 5.6 17 7M7 17l-1.4 1.4",
    ]
    private static var images: [String: NSImage] = [:]

    static func symbol(_ name: String, size: CGFloat) -> NSImage? {
        let filled = name == "pin.fill"
        guard let path = paths[filled ? "pin" : name] else { return nil }
        let key = "\(name)-\(size)"
        if let image = images[key] { return image }
        let stroke = name == "square.grid.2x2" ? "3.5" : "1.8"
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="\(size)" height="\(size)" viewBox="0 0 24 24">
          <path d="\(path)" fill="\(filled ? "black" : "none")" stroke="black" stroke-width="\(stroke)"
                stroke-linecap="round" stroke-linejoin="round"/>
        </svg>
        """
        guard let image = NSImage(data: Data(svg.utf8)) else { return nil }
        image.isTemplate = true
        images[key] = image
        return image
    }
}
