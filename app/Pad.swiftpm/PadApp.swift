import SwiftUI

@main
struct PadApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .tint(Color(red: 0.42, green: 0.30, blue: 0.20))
        }
    }
}

enum Theme {
    static let paper = Color(red: 0.937, green: 0.914, blue: 0.871)
    static let sidebar = Color(red: 0.93, green: 0.90, blue: 0.85)
    static let ink = Color(red: 0.14, green: 0.12, blue: 0.10)
    static let mute = Color(red: 0.48, green: 0.44, blue: 0.38)
    static let red = Color(red: 0.71, green: 0.25, blue: 0.17)
    static let green = Color(red: 0.25, green: 0.42, blue: 0.32)
    static let amber = Color(red: 0.76, green: 0.53, blue: 0.19)
}
