// democtl phones <n> | record <path.mov> | stop | layout <1|2>  — drives `DroidFinder --demo`.
import Foundation
let a = CommandLine.arguments
guard a.count >= 2 else { print("usage: democtl phones N | record PATH | stop | layout 1|2"); exit(1) }
let keys = ["phones": "n", "record": "path", "layout": "mode"]
var info: [String: String] = [:]
if let k = keys[a[1]], a.count >= 3 { info[k] = a[2] }
DistributedNotificationCenter.default().postNotificationName(.init("DroidFinderDemo." + a[1]), object: nil,
                                                             userInfo: info, deliverImmediately: true)
