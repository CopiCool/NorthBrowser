import AppKit

@main
enum MinimalBrowserApplication {
    static func main() {
        setbuf(stdout, nil)
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        application.run()
    }
}
