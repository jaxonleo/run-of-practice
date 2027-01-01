#!/bin/bash
# Tests how the app moves players between groups and stations during a
# practice (ios/App/Shared/LiveGrouping.swift), on this Mac, no simulator.
set -e
cd "$(dirname "$0")/.."
dir="$(mktemp -d)"
cat > "$dir/main.swift" <<'S'
func chk(_ n:String,_ a:[LiveGroup],_ b:[[String]]) { let g=a.map(\.playerIds); print(g==b ? "ok  \(n)" : "BAD \(n): \(g)") ; if g != b { bad = true } }
nonisolated(unsafe) var bad=false
func G(_ a:[[String]])->[LiveGroup]{ a.enumerated().map{LiveGroup(groupNumber:$0.offset+1,playerIds:$0.element)} }
let base=G([["a","b"],["c","d"],["e"]])
chk("move",LiveGrouping.apply([.move("a",to:3)],to:base),[["b"],["c","d"],["e","a"]])
chk("move to same is nothing",LiveGrouping.apply([.move("a",to:1)],to:base),[["a","b"],["c","d"],["e"]])
chk("new group",LiveGrouping.apply([.move("a",to:4)],to:base),[["b"],["c","d"],["e"],["a"]])
chk("swap",LiveGrouping.apply([.swap("a","d")],to:base),[["d","b"],["c","a"],["e"]])
chk("late",LiveGrouping.apply([.placeSmallest("z",stations:false)],to:base),[["a","b"],["c","d"],["e","z"]])
chk("late, already in",LiveGrouping.apply([.placeSmallest("a",stations:false)],to:base),[["a","b"],["c","d"],["e"]])
chk("late skips an emptied pair",LiveGrouping.apply([.placeSmallest("z",stations:false)],to:base,isHere:{$0 != "e"}),[["a","b","z"],["c","d"],["e"]])
chk("station with nobody",LiveGrouping.apply([.placeSmallest("y",stations:true),.placeSmallest("z",stations:true)],to:G([["a"],[]])),[["a","z"],["y"]])
chk("sit out",LiveGrouping.apply([.takeOut("e")],to:base),[["a","b"],["c","d"],[]])
chk("odd one makes a three",LiveGrouping.partners(["a","b","c","d","e"]),[["a","b"],["c","d","e"]])
chk("deal",LiveGrouping.deal(["a","b","c"],into:2),[["a","c"],["b"]])
chk("two coaches",LiveGrouping.apply([.move("a",to:2)],to:LiveGrouping.apply([.move("c",to:3)],to:base)),[["b"],["d","a"],["e","c"]])
import Foundation
exit(bad ? 1 : 0)
S
swiftc -o "$dir/t" ios/App/Shared/LiveGrouping.swift "$dir/main.swift"
"$dir/t"
