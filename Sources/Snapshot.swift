import AppKit
import SwiftUI

/// `Perch snapshot <dir>` — renders sample states to PNG (used to check the design).
@MainActor
enum Snapshot {
    static func render(to dir: String) {
        Indicators.renderStatically = true
        let now = Date().timeIntervalSince1970
        func rec(_ id: String, _ status: SessionStatus, _ cwd: String, _ detail: String,
                 since: Double, prompt: String = "", duration: Double? = nil, seen: Bool = false) -> SessionRecord {
            var r = SessionRecord.fresh(id: id, cwd: cwd, now: now)
            r.status = status
            r.detail = detail
            r.prompt = prompt
            r.statusSince = now - since
            r.workStartedAt = status == .working ? now - since : nil
            r.lastDuration = duration
            r.seen = seen
            return r
        }

        let all = [
            rec("a", .needsInput, "/x/web-app", "Permission needed · Clean build folder", since: 754),
            rec("b", .working, "/x/api-server", "Editing routes.ts", since: 154),
            rec("c", .done, "/x/docs-site", "All tests pass. I fixed the race in the session cache and added a regression test.", since: 40, duration: 312),
            rec("d", .idle, "/x/scraper", "Interrupted", since: 400),
        ]

        let cases: [(String, [SessionRecord], Bool, DockEdge)] = [
            ("1-working", [all[1]], false, .none),
            ("2-needs-input", [all[0], all[1], all[2], all[3]], false, .none),
            ("3-done", [all[2]], false, .none),
            ("4-idle", [all[3]], false, .none),
            ("5-expanded", all, true, .none),
            ("6-dock-left", [all[1]], false, .left),
            ("7-dock-right-multi", all, false, .right),
            ("8-dock-left-expanded", all, true, .left),
        ]

        for (name, sessions, expanded, dock) in cases {
            let model = PerchModel()
            model.sessions = sessions
            model.isExpanded = expanded
            model.dock = dock
            let size = model.contentSize
            // A docked tab sits flush against the screen edge, so leave no margin on that side.
            let pad = EdgeInsets(top: 24, leading: dock == .left ? 0 : 24,
                                 bottom: 24, trailing: dock == .right ? 0 : 24)
            let view = PerchRootView(model: model)
                .frame(width: size.width, height: size.height)
                .padding(pad)
                .background(Color(white: 0.93))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let tiff = renderer.nsImage?.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { continue }
            let url = URL(fileURLWithPath: dir).appendingPathComponent("perch-\(name).png")
            try? png.write(to: url)
            print(url.path)
        }
    }
}
