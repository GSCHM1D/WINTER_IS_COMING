#!/usr/bin/env python3
"""Check independently controlled, wet-based window icicles and thawing ice fragments."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "WinterIsComing.swift").read_text().split("let app = NSApplication.shared")[0]
checks = r'''
MainActor.assumeIsolated {
let original = UserDefaults.standard.object(forKey: "icicleAmount")
defer {
    if let original = original { UserDefaults.standard.set(original, forKey: "icicleAmount") }
    else { UserDefaults.standard.removeObject(forKey: "icicleAmount") }
}
Cfg.targetFlakes = 0
let scene = SnowScene(size: CGSize(width: 1000, height: 800))
scene.tex = SKTexture()
scene.wetIceTexture = SKTexture()
scene.resetGround()
let rect = CGRect(x: 200, y: 300, width: 500, height: 300)
scene.order = [(id: 1, rect: rect)]
let pile = Pile(minX: rect.minX, topY: rect.maxY, width: rect.width, maxH: 16,
                cornerRadius: Cfg.windowCornerRadius, parent: scene.world)
scene.piles = [1: pile]
for c in 0..<4 { pile.h[c] = 5 }
let cornerSnow = pile.total
assert(pile.surface(0) < rect.maxY + pile.h[0])
// Off suppresses creation, independently of snowfall.
scene.setIcicleAmount(0)
scene.t = 100
scene.stepIce(1)
assert(scene.icicles.isEmpty)
let intervals: [(CGFloat, CGFloat)] = [(0, 0), (6, 12), (2.5, 5), (0.8, 2)]
for level in 1...3 {
    scene.setIcicleAmount(0)
    scene.setIcicleAmount(level)
    assert(UserDefaults.standard.integer(forKey: "icicleAmount") == level)
    scene.nextIceAt = scene.t
    scene.stepIce(0)
    assert((2...4).contains(scene.icicles.count))
    let positions = scene.icicles.map { $0.node.position.x }.sorted()
    for index in 1..<positions.count {
        let distance = positions[index] - positions[index - 1]
        assert(distance >= 7.9 && distance <= 10.1)
    }
    assert(scene.nextIceAt >= scene.t + intervals[level].0 && scene.nextIceAt <= scene.t + intervals[level].1)
}
let ice = scene.icicles[0]
// Isolate one member after verifying the cluster, to check individual clicking and physics.
for other in scene.icicles where other !== ice { other.node.removeFromParent() }
scene.icicles = [ice]
assert(ice.length == 0 && ice.body.alpha == 0)
scene.nextIceAt = .greatestFiniteMagnitude
scene.stepIce(1)
assert(ice.length == 0 && ice.wet.alpha > 0 && ice.film.alpha > 0)
for _ in 0..<20 { scene.t += 0.2; scene.stepIce(0.2) }
assert(ice.length > 3 && ice.length < ice.target)
assert(ice.body.fillColor.alphaComponent < 0.6)
assert(ice.node.position.y == rect.maxY - 1)
assert(ice.node.zPosition < pile.body.zPosition)
assert(ice.node.position.x > rect.minX + 12 && ice.node.position.x < rect.maxX - 12)
assert(pile.total == cornerSnow) // rounded corner snow remains settled, without runoff
let point = CGPoint(x: ice.node.position.x, y: ice.node.position.y - ice.length / 2)
assert(scene.icicleAt(point) === ice)
// The attachment tracks the resized/moved frame, with no click capture through foreground windows.
let moved = CGRect(x: 270, y: 310, width: 600, height: 300)
scene.order = [(id: 1, rect: moved)]
scene.stepIce(0)
assert(abs(ice.node.position.x - (moved.minX + moved.width * ice.fraction)) < 0.001)
let blocker = CGRect(x: ice.node.position.x - 20, y: 530, width: 100, height: 150)
scene.order = [(id: 2, rect: blocker), (id: 1, rect: moved)]
scene.stepIce(0)
assert(ice.node.isHidden)
assert(scene.icicleAt(CGPoint(x: ice.node.position.x, y: moved.maxY - 3)) == nil)
scene.order = [(id: 1, rect: moved)]
scene.stepIce(0)
let lower = Pile(minX: 0, topY: 160, width: 1000, maxH: 16, parent: scene.world)
scene.piles[3] = lower
scene.order.append((id: 3, rect: CGRect(x: 0, y: 60, width: 1000, height: 100)))
scene.shatterIcicle(ice)
assert(scene.icicles.isEmpty && scene.iceShards.count >= 3)
let shards = scene.iceShards
for _ in 0..<100 { scene.stepIce(0.02) }
let rim = scene.iceRims[1]!
assert(shards.allSatisfy { $0.landed && $0.pile === rim })
assert(rim.topY == moved.minY + 2)
assert(scene.iceLandingSurface(x: 500, from: 300, to: 0) === lower)
let snowBefore = lower.total
for _ in 0..<1200 { scene.stepIce(0.02); scene.stepFlakes(0.02) }
assert(scene.iceShards.isEmpty && lower.total > snowBefore)
assert(scene.iceRims.isEmpty)
// Moving/removing a supporting window releases fragments, which then reach the ground.
let released = IceShard(at: CGPoint(x: 500, y: 161), velocity: .zero, mass: 3)
released.landed = true
released.pile = lower
scene.iceShards = [released]
scene.release(lower, vel: .zero, id: 3)
assert(!released.landed && released.pile == nil)
scene.piles.removeValue(forKey: 3)
for _ in 0..<100 { scene.stepIce(0.02) }
assert(released.landed && released.pile === scene.ground)
scene.iceShards.removeAll()
released.node.removeFromParent()
// Closing a window releases its ice, and switching Off removes attached ice without spawning it elsewhere.
let hanging = WindowIcicle(windowID: 1, fraction: 0.5, texture: SKTexture())
hanging.grow(8, amount: 3, time: scene.t)
scene.icicles = [hanging]
scene.order = []
scene.stepIce(0)
assert(scene.icicles.isEmpty && !scene.iceShards.isEmpty)
scene.icicles = [WindowIcicle(windowID: 1, fraction: 0.5, texture: SKTexture())]
scene.setIcicleAmount(0)
assert(scene.icicles.isEmpty)
scene.clearAll()
assert(scene.icicles.isEmpty && scene.iceShards.isEmpty)
print("Ice checks passed: Off/Light/Medium/Heavy, wet transition, gradual growth, clustered attachment, retained rounded snow, movement/occlusion, click/shatter, upper-edge attachment, lower-rim collection, support release, ground fallback, thawing snow falling to the next window, cleanup")
}
'''
with tempfile.TemporaryDirectory(prefix="winter-ice-checks-") as directory:
    work = Path(directory)
    swift = work / "IceChecks.swift"
    binary = work / "IceChecks"
    swift.write_text(source + checks)
    subprocess.run(["swiftc", "-module-cache-path", str(work / "cache"), str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
