import Foundation

// Which Supabase project the app talks to. Debug builds (Xcode installs,
// development) use staging; Release builds (TestFlight, App Store) use
// production. Both keys are the public anon/publishable keys the website
// ships in its own bundle.
enum AppConfig {
    #if DEBUG
    static let supabaseURL = URL(string: "https://vgryzeokdxgthpjezqns.supabase.co")!
    static let anonKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InZncnl6ZW9rZHhndGhwamV6cW5zIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODc3MTMyMDksImV4cCI6MjEwMzI4OTIwOX0.KDu5UKClcduKHjMTQX4KrA45CEFQRw4yP0lXqVGqctU"
    static let environmentName = "Staging"
    static let signInLinkURL = URL(string: "https://staging.runofpractice.com/app/signin")!
    #else
    static let supabaseURL = URL(string: "https://bepoojcbizxhqadrytjq.supabase.co")!
    static let anonKey = "sb_publishable_z0atQT9uv4_9OZSlGe_awg_d07YcC7v"
    static let environmentName = "Production"
    static let signInLinkURL = URL(string: "https://www.runofpractice.com/app/signin")!
    #endif

    // signInLinkURL: the redirect the app sends with each sign-in request.
    // The email templates show a one-tap sign-in button only for this URL
    // (it must also be on the project's Auth redirect allow list), and iOS
    // opens it in the app via Associated Domains (App.entitlements).

    /// Apple's reviewer can't open our email, so this one address signs in
    /// with a password (set on the account in the Supabase dashboard, given
    /// to Apple in App Store Connect, never kept here).
    static let reviewEmail = "appreview@runofpractice.com"

    static let websiteURL = URL(string: "https://runofpractice.com")!
}
