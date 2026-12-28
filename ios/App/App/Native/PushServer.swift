import Foundation

/// Which of Apple's two push servers this copy of the app gets its addresses
/// from. That follows how the copy was signed, not Debug or Release: a Release
/// build installed from Xcode still gets sandbox addresses, and calling them
/// "production" makes Apple reject them and our server switch the device off.
enum PushServer {
    static let environment: String = {
        #if targetEnvironment(simulator)
        return "sandbox"
        #else
        // Only development, ad hoc and enterprise copies carry a profile.
        // The App Store and TestFlight strip it, and both use production.
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return "production" }
        return environment(profile: data)
        #endif
    }()

    /// The profile is a signed wrapper around a plain property list.
    static func environment(profile data: Data) -> String {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let aps = entitlements["aps-environment"] as? String else { return "production" }
        return aps == "development" ? "sandbox" : "production"
    }
}
