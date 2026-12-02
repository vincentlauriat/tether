// window-id.swift PID TITLE: prints the CGWindowID of PID's on-screen window named TITLE (Scripts/e2e-mac-cockpit.sh).
import CoreGraphics
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 3, let pid = Int(arguments[1]) else { exit(2) }
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for window in windows where (window[kCGWindowOwnerPID as String] as? Int) == pid {
    if (window[kCGWindowName as String] as? String) == arguments[2] || window[kCGWindowName as String] == nil,
       (window[kCGWindowLayer as String] as? Int) == 0, let id = window[kCGWindowNumber as String] as? Int {
        print(id)
        exit(0)
    }
}
exit(1)
