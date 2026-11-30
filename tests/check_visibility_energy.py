#!/usr/bin/env python3
"""Check reversible window occlusion, independent snowfall Off and static scene caches."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "WinterIsComing.swift").read_text().split("let app = NSApplication.shared")[0]
checks = r'''
MainActor.assumeIsolated {
let oldSnow = UserDefaults.standard.object(forKey: "snowAmount")
let oldCount = Cfg.targetFlakes
defer {
    Cfg.targetFlakes = oldCount
    if let oldSnow = oldSnow { UserDefaults.standard.set(oldSnow, forKey: "snowAmount") }
    else { UserDefaults.standard.removeObject(forKey: "snowAmount") }
}
let scene = SnowScene(size: CGSize(width: 1100, height: 800))
scene.tex = SKTexture(); scene.ballTex = SKTexture(); scene.speckTex = SKTexture()
scene.resetGround()
scene.santaOn = false; scene.childrenOn = true; scene.nextChildAt = .greatestFiniteMagnitude
scene.icicleAmount = 1; scene.nextIceAt = .greatestFiniteMagnitude
let back = (id: 1, rect: CGRect(x: 100, y: 160, width: 400, height: 240))
let front = (id: 2, rect: CGRect(x: 80, y: 0, width: 500, height: 620))
scene.applyWindowSnapshot([back], dt: 0.1)
let pile = scene.piles[1]!
let ground = scene.ground!
for c in 0..<pile.count { pile.h[c] = min(5, pile.caps[c]) }
for c in 0..<ground.count { ground.h[c] = min(4, ground.caps[c]) }
pile.dirty = true; ground.dirty = true
for _ in 0..<50 { scene.redrawPiles() }
let savedSnow = pile.h, savedGround = ground.h
let bottom = Snowball(body: scene.ballTex!, specks: scene.speckTex!)
bottom.r = 12; bottom.x = 220; bottom.pile = pile
let middle = Snowball(body: scene.ballTex!, specks: scene.speckTex!)
middle.r = 9; middle.below = bottom
let top = Snowball(body: scene.ballTex!, specks: scene.speckTex!)
top.r = 6; top.below = middle
scene.balls = [bottom, middle, top]
scene.makeSnowman(scene.balls)
scene.stepBalls(0)
let decor = top.decor
let tree = ChristmasTree(texture: scene.tex!)
tree.x = 340; tree.y = pile.topY; tree.pile = pile
scene.trees = [tree]
let gift = SantaPresent(at: CGPoint(x: 400, y: 450), velocity: .zero, size: CGSize(width: 22, height: 22), color: .systemGreen)
gift.land(on: pile, time: scene.t)
scene.presents = [gift]
let kid = PlayingChild(windowID: 1, fraction: 0.5, color: .systemRed, skin: .systemBrown)
kid.x = 300; kid.y = 405; kid.begin(.packing); kid.elapsed = 0.2
scene.playingChildren = [kid]
let ice = WindowIcicle(windowID: 1, fraction: 0.5, texture: scene.tex!)
ice.grow(8, amount: 1, time: 8)
scene.icicles = [ice]
// Covering a window retains its snow, stack links, decorations, tree, gift and child state.
scene.applyWindowSnapshot([front, back], dt: 0.1)
scene.redrawPiles()
scene.stepBalls(0); scene.stepTrees(0); scene.stepSanta(0); scene.stepChildren(0.2); scene.stepIce(0)
assert(scene.piles[1] === pile && pile.h == savedSnow && ground.h == savedGround)
assert(bottom.node.isHidden && middle.node.isHidden && top.node.isHidden)
assert(middle.below === bottom && top.below === middle && top.decor === decor)
assert(tree.crop.isHidden && gift.crop.isHidden && kid.node.isHidden && ice.node.isHidden)
assert(kid.elapsed == 0.2 && kid.action == .packing)
assert(!bottom.falling && scene.balls.count == 3)
assert(pile.occ.allSatisfy { $0 })
assert(pile.body.path?.contains(CGPoint(x: 220, y: 402)) == false)
pile.add(at: pile.col(at: 220)!, amount: 100)
assert(pile.h == savedSnow) // a hidden surface cannot gain snow
// Bringing the rear window forward restores its previous snow and objects.
scene.applyWindowSnapshot([back, front], dt: 0.1)
scene.redrawPiles()
scene.stepBalls(0); scene.stepTrees(0); scene.stepSanta(0); scene.stepChildren(0); scene.stepIce(0)
assert(!bottom.node.isHidden && !middle.node.isHidden && !top.node.isHidden)
assert(!tree.crop.isHidden && !gift.crop.isHidden && !kid.node.isHidden && !ice.node.isHidden)
assert(pile.h == savedSnow && pile.body.path!.contains(CGPoint(x: 220, y: 402)))
// Closing the cover reveals the previously stored ground snow too.
scene.applyWindowSnapshot([back], dt: 0.1)
scene.redrawPiles()
assert(ground.h == savedGround && !ground.occ[100])
assert(ground.body.path!.contains(CGPoint(x: 220, y: 2)))
// Unchanged snapshots and static masks reuse their prior results.
let revision = scene.windowSnapshotRevision
for _ in 0..<100 { scene.applyWindowSnapshot([back], dt: 0.1) }
assert(scene.windowSnapshotRevision == revision)
tree.layout()
let treePath = tree.mask.path!
for _ in 0..<100 { tree.layout() }
assert(tree.mask.path === treePath)
gift.layout(time: 10)
let giftPath = gift.mask.path!
for _ in 0..<100 { gift.layout(time: 10) }
assert(gift.mask.path === giftPath)
pile.add(at: pile.col(at: 340)!, amount: 1)
tree.layout()
assert(tree.mask.path !== treePath)
// Off removes live flakes immediately, but retains loose snow and all other interactions.
Cfg.targetFlakes = 120
for _ in 0..<12 { scene.spawnFlake(y: 700) }
scene.spawnClump(at: CGPoint(x: 30, y: 700), vel: .zero, sourceID: -1)
scene.spawnClump(at: CGPoint(x: 40, y: 700), vel: .zero, sourceID: -1)
scene.setSnowAmount(0)
assert(Cfg.targetFlakes == 0 && scene.flakes.count == 2 && scene.flakes.allSatisfy { $0.isClump })
assert(scene.balls.count == 3 && !scene.isPaused)
let childElapsed = kid.elapsed, iceLength = ice.length
scene.t += 0.1; scene.stepChildren(0.1); scene.stepIce(0.1); scene.stepFlakes(0.01)
assert(kid.elapsed > childElapsed && ice.length > iceLength)
assert(scene.flakes.allSatisfy { $0.isClump })
// Replacing the ground refreshes visibility even when the window snapshot itself is unchanged.
scene.applyWindowSnapshot([front, back], dt: 0.1)
scene.resetGround()
scene.applyWindowSnapshot([front, back], dt: 0.1)
assert(scene.ground!.occ[100])
let quiet = SnowScene(size: scene.size)
quiet.childrenOn = false; quiet.santaOn = false; quiet.lightsOn = false; quiet.icicleAmount = 0
assert(quiet.desiredFrameRate == 15)
quiet.tex = SKTexture()
quiet.spawnClump(at: .zero, vel: .zero, sourceID: -1)
assert(quiet.desiredFrameRate == 30)
quiet.dragBall = bottom
assert(quiet.desiredFrameRate == 60)
let stableIce = WindowIcicle(windowID: 1, fraction: 0.5, texture: scene.tex!)
stableIce.grow(100, amount: 3, time: 100)
let stablePath = stableIce.body.path!
stableIce.grow(1, amount: 3, time: 101)
assert(stableIce.body.path === stablePath)
let timed = SnowScene(size: scene.size)
timed.childrenOn = false; timed.santaOn = false; timed.lightsOn = false; timed.icicleAmount = 0
// A 15fps idle frame must advance the full elapsed time; timers continue at normal speed.
timed.lastT = 100; timed.pollAcc = -10
timed.update(100 + 1.0 / 15.0)
assert(abs(timed.t - 1.0 / 15.0) < 0.00001)
print("Visibility/energy checks passed: preserved covered snow and snowmen, hidden objects, no hidden snowfall, reveal/close, stable snapshot and geometry caches, snowfall Off with continued play, adaptive frame rates, mature ice caching")
}
'''
with tempfile.TemporaryDirectory(prefix="winter-visibility-checks-") as directory:
    work = Path(directory)
    swift = work / "VisibilityChecks.swift"
    binary = work / "VisibilityChecks"
    swift.write_text(source + checks)
    subprocess.run(["swiftc", "-module-cache-path", str(work / "cache"), str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
