import AppKit

let arguments = CommandLine.arguments

if arguments.count > 1 {
    switch arguments[1] {
    case "hook":
        Hook.run()
    case "install-hooks":
        exit(Installer.install())
    case "uninstall-hooks":
        exit(Installer.uninstall())
    case "snapshot":
        // Dev aid: renders the widget's states to PNGs in the given directory.
        MainActor.assumeIsolated { Snapshot.render(to: arguments.count > 2 ? arguments[2] : ".") }
        exit(0)
    default:
        print("""
        usage: Perch                 run the widget
               Perch hook            handle a Claude Code hook event (JSON on stdin)
               Perch install-hooks   add hooks to ~/.claude/settings.json
               Perch uninstall-hooks remove them
        """)
        exit(1)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
