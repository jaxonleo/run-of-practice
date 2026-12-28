#!/bin/bash
# Tests the iPhone app's roster reader against the website's cases, on this
# Mac without a simulator. (The no-signal queue has test_live_offline.sh.)
set -e
cd "$(dirname "$0")/.."
dir="$(mktemp -d)"
cat > "$dir/main.swift" <<'S'
import Foundation
let cases = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "src/rosterPasteCases.json"))) as! [[String: Any]]
let baseball = ["P","C","1B","2B","3B","SS","LF","CF","RF","OF","IF","DH"]
var bad = 0
for c in cases {
    let want = (c["out"] as! [[Any]]).map { RosterParser.Entry(first: $0[0] as! String, last: $0[1] as! String, jersey: $0[2] as! String, positions: $0[3] as! [String]) }
    let got = RosterParser.parse(c["text"] as! String, positions: baseball)
    if got != want { bad += 1; print("FAIL  \(c["why"]!): \(got)") }
}
print(bad == 0 ? "All good (\(cases.count) rosters)" : "\(bad) failed")
exit(bad == 0 ? 0 : 1)
S
swiftc -o "$dir/t" ios/App/App/Native/RosterParser.swift "$dir/main.swift"
"$dir/t"
