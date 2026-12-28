import SwiftUI

// Settings > FAQs: the website's FAQ, worded for the app.
struct FAQView: View {
    @State private var open: Int?

    private static let contact = "contact@runofpractice.com"
    private static let items: [(q: String, a: String)] = [
        ("Who is it for?", "Head coaches, assistant coaches, and anyone helping run an organized practice, from a single team to a whole club."),
        ("Does every helper need an account?", "No. Assistant coaches get ongoing access through their own account, while a parent or ad hoc helper can just use a shared link with the information they need for that practice, no account or download required."),
        ("What can a helper see with a shared link?", "A live practice link shows the practice as it runs, with players' first names, last initials, jersey numbers, and groups. If you've written a focus note for a player that fits the current drill, the helper sees that too. Live links stop working within a day, and preview links, which show the plan without any players, after a week."),
        ("Can players see where to go?", "Yes. During a live practice on iPad, open the player board. Players tap their name to see their station, who they're with, and where they go next. You can also show the board on a TV with AirPlay or a cable; players' focus notes never appear on the TV."),
        ("Can I use it for different sports?", "Yes. Run of Practice is built around things every sport's practices share, like drills, groups, stations, locations, timing, and equipment. The setup adjusts to whatever sport and level you coach."),
        ("What do I do if my sport isn't listed?", "Email us at \(contact) and we'll add it."),
        ("What happens if attendance changes?", "Update who's present and your groupings adjust with them. You can shuffle players randomly or make changes yourself, whichever fits the moment."),
        ("Can I adjust the schedule while practice is happening?", "Yes. You can add or reduce time, end an activity early, or skip one entirely, and everyone connected sees the change reflected in real time."),
        ("Will I hear the timer if my phone is in my pocket?", "Yes. Run of Practice warns you before time's up, plays a sound when it is, and alerts you when your phone is locked if notifications are allowed. Choose when the warning comes, the sounds and the voice, or turn any of them off, in Settings > Reminders and sounds."),
        ("What if I lose signal during practice?", "Keep going. The timer, Next, Back and Pause all work on this phone without signal, and other coaches and helpers catch up once you're back online. Groups for the next drill, notes and attendance need a connection, and so does ending the practice."),
        ("How do I set up an organization with multiple teams?", "Organizations are for clubs running more than one team, with a director who can see across all of them and coaches managing their own team day to day. Our team personally sets up every organization, so sports, teams, and coaches all start out configured correctly. Email us at \(contact) and tell us a bit about your club."),
        ("Can I delete my account?", "You can deactivate your account any time from Settings > Account. That signs you out and hides you from your teammates' rosters, but nothing is thrown away: sign in again whenever you're ready and everything picks up where you left off.\n\nTo delete your account and its data for good, go to Settings > Account > Delete account. If you share a team with other coaches, you choose whether to hand it to one of them, who becomes its head coach, or delete it. This can't be undone."),
    ]

    var body: some View {
        List {
            ROPSection {
                ForEach(Self.items.indices, id: \.self) { i in
                    DisclosureGroup(isExpanded: Binding(get: { open == i }, set: { open = $0 ? i : nil })) {
                        Text(linked(Self.items[i].a)).font(.barlow(15)).foregroundStyle(ROP.inkSoft).padding(.vertical, 4)
                    } label: {
                        Text(Self.items[i].q).font(.barlow(16, .semibold)).foregroundStyle(ROP.ink).multilineTextAlignment(.leading)
                    }
                }
            } footer: { Text(linked("Still stuck on something? Reach us at \(Self.contact).")) }
        }
        .ropForm()
        .ropInlineTitle("FAQs")
    }

    /// The email address as a tappable link.
    private func linked(_ text: String) -> AttributedString {
        var s = AttributedString(text)
        if let r = s.range(of: Self.contact) {
            s[r].link = URL(string: "mailto:\(Self.contact)")
            s[r].foregroundColor = ROP.field
        }
        return s
    }
}
