import AppKit
import MyPasteUI

@main
struct SnapshotApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let arguments = CommandLine.arguments
        // `--icon <目录>`：只生成应用图标图标集（交给 iconutil 打包成 .icns）
        if arguments.count > 2, arguments[1] == "--icon" {
            let directory = URL(fileURLWithPath: arguments[2])
            do {
                let urls = try DebugSnapshots.renderAppIconSet(to: directory)
                print("Wrote \(urls.count) icon images to \(directory.path)")
            } catch {
                fputs("Icon error: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
            return
        }
        let outputPath = arguments.count > 1 ? arguments[1] : "docs/snapshots"
        let directory = URL(fileURLWithPath: outputPath)
        do {
            let urls = try DebugSnapshots.renderStudio(to: directory)
            print("Wrote \(urls.count) snapshots to \(directory.path)")
        } catch {
            fputs("Snapshot error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
