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
    #else
    static let supabaseURL = URL(string: "https://bepoojcbizxhqadrytjq.supabase.co")!
    static let anonKey = "sb_publishable_z0atQT9uv4_9OZSlGe_awg_d07YcC7v"
    static let environmentName = "Production"
    #endif

    static let websiteURL = URL(string: "https://runofpractice.com")!
}
