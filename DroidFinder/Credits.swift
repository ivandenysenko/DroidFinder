import AppKit
import SwiftUI

/// Author link shown in About and the Help menu.
enum Credits {
    static let author = "Ivan Denysenko"
    static let website = URL(string: "https://own.page/ivandenysenko")!
    static let repository = URL(string: "https://github.com/ivandenysenko/DroidFinder")!

    @MainActor static func showAbout() {
        let small = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let center = NSMutableParagraphStyle(); center.alignment = .center
        let base: [NSAttributedString.Key: Any] = [.font: small, .foregroundColor: NSColor.labelColor, .paragraphStyle: center]
        let s = NSMutableAttributedString(string: "Made by \(author)\n", attributes: base)
        s.append(NSAttributedString(string: "own.page/ivandenysenko", attributes: base.merging([.link: website]) { $1 }))
        s.append(NSAttributedString(string: "\n\nMTP support: libmtp and libusb (LGPL 2.1).\nThe Android robot is reproduced or modified from work created and shared by Google and used according to the Creative Commons 3.0 Attribution License.", attributes:
            base.merging([.foregroundColor: NSColor.secondaryLabelColor]) { $1 }))
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: s])
    }
}

/// About with credits, and a Help menu link to the author.
struct CreditsCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About DroidFinder") { Credits.showAbout() }
        }
        CommandGroup(replacing: .help) {
            Button("DroidFinder on GitHub") { NSWorkspace.shared.open(Credits.repository) }
            Button("Report a Problem…") { NSWorkspace.shared.open(Credits.repository.appendingPathComponent("issues")) }
            Divider()
            Button("\(Credits.author)’s Page") { NSWorkspace.shared.open(Credits.website) }
        }
    }
}
