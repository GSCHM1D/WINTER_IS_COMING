#!/usr/bin/env python3
"""Exercise children's snowball physics, recovery, Santa attention and same-window gift opening."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "WinterIsComing.swift").read_text().split("let app = NSApplication.shared")[0]
checks = r'''
MainActor.assumeIsolated {
Cfg.targetFlakes = 0
let oldSetting = UserDefaults.standard.object(forKey: "childrenPlaying")
defer {
    if let oldSetting = oldSetting { UserDefaults.standard.set(oldSetting, forKey: "childrenPlaying") }
    else { UserDefaults.standard.removeObject(forKey: "childrenPlaying") }
}
let scene = SnowScene(size: CGSize(width: 1100, height: 800))
scene.tex = SKTexture(); scene.ballTex = SKTexture(); scene.speckTex = SKTexture()
scene.resetGround()
scene.setChildren(true)
scene.nextChildAt = .greatestFiniteMagnitude
let high = Pile(minX: 100, topY: 400, width: 350, maxH: 16, parent: scene.world)
let low = Pile(minX: 550, topY: 260, width: 400, maxH: 16, parent: scene.world)
scene.piles = [1: high, 2: low]
scene.order = [(1, CGRect(x: 100, y: 200, width: 350, height: 200)),
               (2, CGRect(x: 550, y: 100, width: 400, height: 160))]
assert(scene.spawnChild() == nil) // only snowy windows can host children
for pile in [high, low] { for c in 0..<pile.count { pile.h[c] = min(8, pile.caps[c]) } }
let spawned = scene.spawnChild()!
assert(spawned.y > 0 && !spawned.node.isHidden)
scene.clearChildren()
@MainActor func makeChild(id: Int, x: CGFloat) -> PlayingChild {
    let pile = scene.piles[id]!
    let child = PlayingChild(windowID: id, fraction: (x - pile.minX) / pile.width, color: HolidayArt.red, skin: .systemBrown)
    child.x = x; child.y = pile.surface(pile.col(at: x)!)
    child.nextActionAt = .greatestFiniteMagnitude
    scene.world.addChild(child.node)
    scene.playingChildren.append(child)
    return child
}
let a = makeChild(id: 1, x: 200)
let b = makeChild(id: 2, x: 700)
let beforeScoop = high.total
assert(scene.scoopSnow(for: a))
assert(abs(beforeScoop - high.total - CGFloat.pi * a.packedRadius * a.packedRadius * 0.7 / Cfg.colW) < 0.001)
a.target = b
assert(scene.opponent(for: a) === b) // the only opponent is on the other window
// A parabola reaches its target and has constant downward acceleration.
scene.throwSnowball(from: a, hitDraw: 0.1)
let hit = scene.childSnowballs[0]
let endpoint = hit.position(at: hit.flightTime)
assert(hypot(endpoint.x - b.headPoint.x, endpoint.y - b.headPoint.y) < 0.001)
let midpoint = hit.position(at: hit.flightTime / 2)
assert(midpoint.y > min(hit.start.y, endpoint.y))
let delta: CGFloat = 0.01
let p0 = hit.position(at: 0.2), p1 = hit.position(at: 0.2 + delta), p2 = hit.position(at: 0.2 + 2 * delta)
assert(abs((p2.y - 2 * p1.y + p0.y) / (delta * delta) + ChildSnowball.gravity) < 0.001)
for _ in 0..<400 { scene.stepChildSnowballs(0.01) }
assert(scene.childSnowballs.isEmpty && b.action == .knockedOver && b.snowOnFace == 1)
for _ in 0..<360 { scene.t += 0.01; scene.stepChildren(0.01) }
assert(b.action == .idle && b.snowOnFace == 0 && b.rig.zRotation == 0)
b.nextActionAt = .greatestFiniteMagnitude
// The planned hit rate is exactly 20% for uniform draws; misses splat near the target's feet.
var plannedHits = 0
for index in 0..<100 {
    a.target = b
    scene.throwSnowball(from: a, hitDraw: (CGFloat(index) + 0.5) / 100)
    let shot = scene.childSnowballs.removeLast()
    if shot.intendedHit { plannedHits += 1 }
    shot.ball.node.removeFromParent()
}
assert(plannedHits == 20)
let lowSnow = low.total
a.target = b
scene.throwSnowball(from: a, hitDraw: 0.9)
for _ in 0..<400 { scene.stepChildSnowballs(0.01) }
assert(scene.childSnowballs.isEmpty && b.action == .idle && low.total > lowSnow)
// Santa pauses actions and throws; children turn and look at the visible flight.
a.begin(.packing); a.elapsed = 0.2
let santa = SantaFlight(size: scene.size, time: scene.t)
scene.world.addChild(santa.node)
scene.flight = santa
scene.t += santa.duration / 2
santa.animate(time: scene.t)
let elapsedBeforeSanta = a.elapsed
scene.stepChildren(0.1)
assert(a.watchingSanta && b.watchingSanta && a.elapsed == elapsedBeforeSanta)
assert(scene.childSnowballs.isEmpty)
scene.flight = nil; santa.node.removeFromParent()
scene.stepChildren(0.1)
assert(!a.watchingSanta && a.elapsed > elapsedBeforeSanta)
a.begin(.idle); a.nextActionAt = .greatestFiniteMagnitude
// Gifts are claimed by the nearest eligible child on exactly the same window.
let near = makeChild(id: 1, x: 330)
let gift = SantaPresent(at: CGPoint(x: 300, y: 450), velocity: .zero, size: CGSize(width: 22, height: 22), color: .systemGreen)
gift.land(on: high, time: scene.t)
scene.presents = [gift]
scene.world.addChild(gift.crop)
scene.considerGiftForChildren(gift, draw: 0.49)
assert(gift.claimedBy === near && near.action == .running && a.gift == nil)
let originalFraction = near.fraction
for _ in 0..<330 { scene.t += 0.01; scene.stepChildren(0.01) }
assert(gift.opened && gift.lid.zRotation > 0.5 && near.fraction != originalFraction)
assert(abs(near.x - gift.x) < 19)
let declined = SantaPresent(at: CGPoint(x: 220, y: 450), velocity: .zero, size: CGSize(width: 22, height: 22), color: .systemRed)
declined.land(on: high, time: scene.t)
scene.considerGiftForChildren(declined, draw: 0.5)
scene.considerGiftForChildren(declined, draw: 0)
assert(declined.claimedBy == nil && declined.checkedForChildren)
let noChildren = Pile(minX: 0, topY: 650, width: 900, maxH: 16, parent: scene.world)
let lonely = SantaPresent(at: CGPoint(x: 300, y: 700), velocity: .zero, size: CGSize(width: 22, height: 22), color: .systemBlue)
lonely.land(on: noChildren, time: scene.t)
scene.considerGiftForChildren(lonely, draw: 0)
assert(lonely.claimedBy == nil)
// Removed windows remove their children; turning the menu switch off clears children and their balls.
scene.piles.removeValue(forKey: 2)
scene.stepChildren(0.01)
assert(!scene.playingChildren.contains { $0 === b })
scene.setChildren(false)
assert(scene.playingChildren.isEmpty && scene.childSnowballs.isEmpty)
// Run the full playing loop with Santa and real splat flakes for two simulated minutes.
let busy = SnowScene(size: CGSize(width: 1100, height: 800))
busy.tex = SKTexture(); busy.ballTex = SKTexture(); busy.speckTex = SKTexture()
busy.resetGround()
busy.childrenOn = true; busy.santaOn = true; busy.nextSantaAt = 5
busy.order = scene.order
let busyHigh = Pile(minX: 100, topY: 400, width: 350, maxH: 16, parent: busy.world)
let busyLow = Pile(minX: 550, topY: 260, width: 400, maxH: 16, parent: busy.world)
busy.piles = [1: busyHigh, 2: busyLow]
for pile in [busyHigh, busyLow] { for c in 0..<pile.count { pile.h[c] = min(10, pile.caps[c]) } }
var seen = Set<ObjectIdentifier>()
var observedShots: [ChildSnowball] = []
var sawWatching = false
var peakChildren = 0
for frame in 0..<6000 {
    busy.t += 0.02
    if frame % 20 == 0 {
        for pile in busy.piles.values { pile.add(at: Int.random(in: 0..<pile.count), amount: 1) }
    }
    busy.stepSanta(0.02)
    let watching = busy.santaForChildren() != nil
    busy.stepChildren(0.02)
    busy.stepFlakes(0.02)
    peakChildren = max(peakChildren, busy.playingChildren.count)
    for shot in busy.childSnowballs {
        let id = ObjectIdentifier(shot)
        if !seen.contains(id) { assert(!watching); seen.insert(id); observedShots.append(shot) }
        assert(shot.ball.x.isFinite && shot.ball.y.isFinite)
    }
    if watching && !busy.playingChildren.isEmpty {
        assert(busy.playingChildren.allSatisfy { $0.watchingSanta })
        sawWatching = true
    }
    assert(busy.playingChildren.count <= 10 && busy.childSnowballs.count < 30)
}
assert(peakChildren >= 2 && !seen.isEmpty && sawWatching)
busy.clearAll()
assert(busy.playingChildren.isEmpty && busy.childSnowballs.isEmpty)
print("120-second simulation passed: \(peakChildren) children, \(seen.count) observed snowball instances, Santa attention and bounded cleanup")
print("Children checks passed: snowy spawn, real snow scooping, cross-window target, ballistic gravity, 20% hit planning, hit/fall/recovery/wipe, missed snow heap, Santa pause/resume, nearest same-window 50% gift decision, lid opening, staying at gift, window/off cleanup")
}
'''
with tempfile.TemporaryDirectory(prefix="winter-children-checks-") as directory:
    work = Path(directory)
    swift = work / "ChildrenChecks.swift"
    binary = work / "ChildrenChecks"
    swift.write_text(source + checks)
    subprocess.run(["swiftc", "-module-cache-path", str(work / "cache"), str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
