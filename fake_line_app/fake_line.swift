// FakeLINE: a fictional "LINE Desktop" album UI used to demo and integration-test
// scan_line_albums.swift and download_line_albums.swift without any real album.
// All data is synthetic. See fake_line_app/README.md for the AX differences vs real LINE.

import Cocoa

// MARK: - Fictional data

struct Album {
    let title: String
    let chat: String
    let count: Int
    let date: String  // YYYY.MM.DD (album creation date shown in the detail window)
}

let titles = [
    "Demo Trip", "週末聚餐", "Birthday Party", "Hiking Day", "Beach Cleanup", "Book Club",
    "Night Market", "Coffee Walk", "Cat Photos", "Office Lunch", "Spring Picnic", "Road Trip",
    "Board Games", "Movie Night", "Garden Visit", "Ski Weekend", "Museum Day", "Food Festival",
    "Chess Club", "Sunrise Hike", "Lantern Night", "Bike Ride", "Pottery Class", "BBQ Night",
    "Lake Camping", "Art Fair", "Rainy Day", "City Walk", "Year End Party", "烘焙課",
]
let chats = ["Alice", "Weekend Club", "Bob", "Demo Family", "Carol", "Hiking Crew"]

let albums: [Album] = titles.enumerated().map { i, t in
    let month = 1 + (i * 5) % 12, day = 1 + (i * 7) % 28
    return Album(
        title: t,
        chat: i == 1 ? "Weekend Club" : (i == 0 ? "Alice" : chats[i % chats.count]),
        count: 3 + (i * 7) % 8,  // 3...10 photos, keeps demos fast
        date: String(format: "%04d.%02d.%02d", 2023 + i % 3, month, day)
    )
}

// MARK: - Layout constants (match real LINE 9.8.1 as documented in the scanner)

let cardW: CGFloat = 191, cardH: CGFloat = 370
let cols = 3
let gridX: CGFloat = 7          // left margin inside content view
let headerH: CGFloat = 46       // content-view header height ("Albums N")
let viewportH: CGFloat = 528    // visible grid height (window 602 - 28 titlebar - 46 header)
let totalRows = (albums.count + cols - 1) / cols
let totalGridH = CGFloat(totalRows) * cardH
let maxOffset = Int(totalGridH - viewportH)
let thumbH: CGFloat = 257       // thumbnail ends before strip top (0.71 * 370 = 263)

func logEvent(_ s: String) {
    guard let path = ProcessInfo.processInfo.environment["FAKE_LINE_EVENT_LOG"] else { return }
    let line = s + "\n"
    if let h = FileHandle(forWritingAtPath: path) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile()
    } else {
        try? line.write(toFile: path, atomically: true, encoding: .utf8)
    }
}

// MARK: - Synthetic images

func renderBitmap(seed: Int, w: Int, h: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    let hue = CGFloat((seed * 37) % 100) / 100
    let c1 = NSColor(hue: hue, saturation: 0.55, brightness: 0.95, alpha: 1)
    let c2 = NSColor(hue: fmod(hue + 0.25, 1), saturation: 0.7, brightness: 0.55, alpha: 1)
    NSGradient(starting: c1, ending: c2)!.draw(in: NSRect(x: 0, y: 0, width: w, height: h), angle: CGFloat(30 + seed * 11 % 90))
    NSColor(white: 1, alpha: 0.35).setFill()
    let d = CGFloat(min(w, h))
    NSBezierPath(ovalIn: NSRect(x: CGFloat(w) * 0.15 + CGFloat(seed % 5) * 8, y: CGFloat(h) * 0.25, width: d * 0.4, height: d * 0.4)).fill()
    NSColor(white: 0, alpha: 0.25).setFill()
    NSBezierPath(rect: NSRect(x: CGFloat(w) * 0.5, y: CGFloat(h) * 0.15, width: d * 0.35, height: d * 0.5)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

var thumbCache: [Int: NSImage] = [:]
func thumbnail(_ idx: Int) -> NSImage {
    if let t = thumbCache[idx] { return t }
    let rep = renderBitmap(seed: idx + 1, w: 360, h: 480)
    let img = NSImage(size: NSSize(width: 180, height: 240))
    img.addRepresentation(rep)
    thumbCache[idx] = img
    return img
}

// MARK: - Accessibility node (Qt-like roles built from NSAccessibilityElement)

final class AXNode: NSAccessibilityElement {
    var role: NSAccessibility.Role
    var frameProvider: () -> NSRect = { .zero }
    var kids: () -> [Any] = { [] }
    var valueGet: (() -> Any?)?
    var valueSet: ((Any?) -> Void)?
    init(role: NSAccessibility.Role) { self.role = role; super.init() }
    override func accessibilityRole() -> NSAccessibility.Role? { role }
    override func accessibilityFrame() -> NSRect { frameProvider() }
    override func accessibilityChildren() -> [Any]? { kids() }
    override func accessibilityValue() -> Any? { valueGet?() }
    override func setAccessibilityValue(_ value: Any?) { valueSet?(value) }
    override func isAccessibilityElement() -> Bool { true }
}

// MARK: - Main "All albums" content view

final class AlbumsView: NSView {
    var offset = 0 { didSet { offset = max(0, min(maxOffset, offset)); needsDisplay = true } }
    var onOpen: ((Int) -> Void)?
    lazy var listNode: AXNode = {
        let n = AXNode(role: .list)
        n.frameProvider = { [unowned self] in self.screenRect(NSRect(x: gridX, y: headerH, width: cardW * 3, height: viewportH)) }
        n.kids = { [unowned self] in [self.columnNode] }
        n.setAccessibilityParent(self)
        return n
    }()
    lazy var columnNode: AXNode = {
        let n = AXNode(role: .column)
        n.frameProvider = { [unowned self] in
            self.screenRect(NSRect(x: gridX, y: headerH - CGFloat(self.offset), width: cardW * 3, height: totalGridH))
        }
        n.setAccessibilityParent(listNode)
        return n
    }()
    lazy var scrollNode: AXNode = {
        let n = AXNode(role: .scrollBar)
        n.frameProvider = { [unowned self] in self.screenRect(NSRect(x: gridX + cardW * 3 + 4, y: headerH, width: 12, height: viewportH)) }
        n.valueGet = { [unowned self] in NSNumber(value: self.offset) }
        n.valueSet = { [unowned self] v in
            if let n = v as? NSNumber { self.offset = n.intValue }
            else if let d = v as? Double { self.offset = Int(d) }
        }
        n.setAccessibilityParent(self)
        return n
    }()

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [listNode, scrollNode] }

    func screenRect(_ r: NSRect) -> NSRect {
        guard let w = window else { return .zero }
        return w.convertToScreen(convert(r, to: nil))
    }

    override func scrollWheel(with event: NSEvent) { offset -= Int(event.scrollingDeltaY * 4) }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard p.x >= gridX, p.x < gridX + cardW * 3, p.y >= headerH, p.y < headerH + viewportH else { return }
        let gy = p.y - headerH + CGFloat(offset)
        let col = Int((p.x - gridX) / cardW), row = Int(gy / cardH)
        let idx = row * cols + col
        let localY = gy - CGFloat(row) * cardH
        if idx < albums.count && localY < 0.71 * cardH { onOpen?(idx) }
    }

    func text(_ s: String, at p: NSPoint, size: CGFloat, bold: Bool = false, color: NSColor = .black) {
        let font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
        (s as NSString).draw(at: p, withAttributes: [.font: font, .foregroundColor: color])
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill(); bounds.fill()
        text("Albums \(albums.count)", at: NSPoint(x: 16, y: 10), size: 22, bold: true)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: gridX, y: headerH, width: cardW * 3, height: viewportH)).addClip()
        for (i, a) in albums.enumerated() {
            let row = i / cols, col = i % cols
            let x = gridX + CGFloat(col) * cardW
            let y = headerH + CGFloat(row) * cardH - CGFloat(offset)
            if y > bounds.height || y + cardH < 0 { continue }
            NSColor(white: 0.96, alpha: 1).setFill()
            NSBezierPath(roundedRect: NSRect(x: x + 4, y: y + 4, width: cardW - 8, height: cardH - 8), xRadius: 8, yRadius: 8).fill()
            let tr = NSRect(x: x + 8, y: y + 8, width: cardW - 16, height: thumbH)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: tr, xRadius: 6, yRadius: 6).addClip()
            thumbnail(i).draw(in: tr, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            // Bottom strip: title ~0.75, count ~0.80, chat ~0.865 of card height (ink top).
            text(a.title, at: NSPoint(x: x + 14, y: y + 0.75 * cardH - 3), size: 14, bold: true)
            text("\(a.count)", at: NSPoint(x: x + 14, y: y + 0.80 * cardH - 3), size: 14)
            text(a.chat, at: NSPoint(x: x + 14, y: y + 0.865 * cardH - 3), size: 14, color: NSColor(white: 0.35, alpha: 1))
        }
        NSGraphicsContext.restoreGraphicsState()
        // Visible scrollbar
        NSColor(white: 0.9, alpha: 1).setFill()
        NSRect(x: gridX + cardW * 3 + 4, y: headerH, width: 12, height: viewportH).fill()
        let thumbLen = viewportH * viewportH / totalGridH
        let ty = headerH + (viewportH - thumbLen) * CGFloat(offset) / CGFloat(max(1, maxOffset))
        NSColor(white: 0.55, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: gridX + cardW * 3 + 5, y: ty, width: 10, height: thumbLen), xRadius: 5, yRadius: 5).fill()
    }
}

// MARK: - Custom button (NSButton titles did not render in window captures, so draw our own)

final class FakeButton: NSView {
    let label: String
    var action: () -> Void
    init(title: String, frame: NSRect, action: @escaping () -> Void) {
        label = title; self.action = action
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { action() }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityTitle() -> String? { label }
    override func accessibilityLabel() -> String? { label }
    override func accessibilityPerformPress() -> Bool { action(); return true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.93, alpha: 1).setFill()
        let r = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        path.fill()
        NSColor(white: 0.6, alpha: 1).setStroke(); path.stroke()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black]
        let sz = (label as NSString).size(withAttributes: attrs)
        (label as NSString).draw(at: NSPoint(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2), withAttributes: attrs)
    }
}

// MARK: - Detail window

final class DetailView: NSView {
    let album: Album, idx: Int
    var onSaveAll: (() -> Void)?
    init(album: Album, idx: Int) {
        self.album = album; self.idx = idx
        super.init(frame: NSRect(x: 0, y: 0, width: 602, height: 762))
        // Positions mimic real LINE: "Save all" at (x~0.84, y~45pt), delete button below it.
        addSubview(FakeButton(title: "Save all", frame: NSRect(x: 455, y: 30, width: 100, height: 30)) { [unowned self] in
            logEvent("save_all_clicked \(self.album.title)"); self.onSaveAll?()
        })
        // Intentionally does nothing except log; lets tests prove the tools never press it.
        addSubview(FakeButton(title: "Delete album", frame: NSRect(x: 455, y: 100, width: 110, height: 30)) { [unowned self] in
            logEvent("DELETE_CLICKED \(self.album.title)")
        })
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill(); bounds.fill()
        let t = album.title as NSString
        let tAttr: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 15), .foregroundColor: NSColor.black]
        let ts = t.size(withAttributes: tAttr)
        t.draw(at: NSPoint(x: (bounds.width - ts.width) / 2, y: 3), withAttributes: tAttr)
        ("\(album.count) photos \(album.date)" as NSString).draw(
            at: NSPoint(x: 36, y: 80), withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.black])
        for i in 0..<album.count {
            let r = NSRect(x: 12 + CGFloat(i % 3) * 195, y: 150 + CGFloat(i / 3) * 150, width: 187, height: 140)
            thumbnail(idx * 13 + i).draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    var mainWin: NSWindow!
    var details: [NSWindow] = []
    let view = AlbumsView(frame: NSRect(x: 0, y: 0, width: 602, height: 574))

    func applicationDidFinishLaunching(_ n: Notification) {
        let scr = NSScreen.main!.visibleFrame
        mainWin = NSWindow(contentRect: NSRect(x: scr.minX + 40, y: scr.maxY - 642, width: 602, height: 574),
                           styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        mainWin.title = "All albums"
        mainWin.isReleasedWhenClosed = false
        mainWin.contentView = view
        mainWin.setFrame(NSRect(x: scr.minX + 40, y: scr.maxY - 642, width: 602, height: 602), display: true)
        view.onOpen = { [unowned self] i in self.openDetail(i) }
        mainWin.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        logEvent("launched albums=\(albums.count)")
        if let o = ProcessInfo.processInfo.environment["FAKE_LINE_OPEN_DETAIL"], let i = Int(o), i < albums.count { openDetail(i) }
    }

    func openDetail(_ idx: Int) {
        let a = albums[idx]
        let scr = NSScreen.main!.visibleFrame
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 602, height: 762),
                         styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = ""
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        let dv = DetailView(album: a, idx: idx)
        w.contentView = dv
        // Overlaps the main window on purpose: keeps the detail window clear of top-right notification banners.
        let x = min(mainWin.frame.minX + 260, scr.maxX - 602)
        w.setFrame(NSRect(x: max(scr.minX, x), y: max(scr.minY, scr.maxY - 780), width: 602, height: 762), display: true)
        dv.onSaveAll = { [unowned self, unowned w] in self.saveAll(a, in: w) }
        details.append(w)
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        logEvent("detail_opened \(a.title)")
    }

    func saveAll(_ a: Album, in win: NSWindow) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Open"
        // Default folder is a hidden app folder, so a blind "Open" lands in the wrong place (like real LINE).
        let fallback = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".fakeline-default")
        try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        p.directoryURL = fallback
        p.beginSheetModal(for: win) { resp in
            guard resp == .OK, let dir = p.url else { logEvent("panel_cancelled"); return }
            DispatchQueue.global().async {
                let f = DateFormatter(); f.dateFormat = "yyMMdd"
                let day = f.string(from: Date())
                let safe = a.title.replacingOccurrences(of: "/", with: "_")
                for i in 1...a.count {
                    let rep = renderBitmap(seed: i + a.title.count * 7, w: 640, h: 480)
                    let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8])!
                    let tmp = dir.appendingPathComponent("LINE_ALBUM_\(safe)_\(day)_\(i).jpg.download")
                    let dst = dir.appendingPathComponent("LINE_ALBUM_\(safe)_\(day)_\(i).jpg")
                    try? data.write(to: tmp)
                    try? FileManager.default.moveItem(at: tmp, to: dst)
                    usleep(80_000)
                }
                logEvent("files_written \(a.count) \(dir.path)")
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
