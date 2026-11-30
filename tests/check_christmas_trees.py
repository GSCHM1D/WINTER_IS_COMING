#!/usr/bin/env python3
"""Run tree physics checks against the app source without launching the overlay."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "WinterIsComing.swift").read_text().split("let app = NSApplication.shared")[0]
checks = r'''
MainActor.assumeIsolated {
let scene = SnowScene(size: CGSize(width: 1000, height: 800))
scene.resetGround()
let texture = SKTexture()
scene.tex = texture
let tree = ChristmasTree(texture: texture)
tree.x = 400
tree.y = 400
tree.drop()
scene.trees = [tree]
for _ in 0..<200 { scene.stepTrees(1.0 / 60) }
assert(tree.toppled && !tree.falling && tree.pile === scene.ground)
assert(tree.hit(CGPoint(x: tree.x, y: 10)))
assert(!tree.fallen.isHidden && tree.node.isHidden)
assert(tree.mask.path!.contains(CGPoint(x: 0, y: 10)))
let flake = Flake(texture: texture)
flake.size = 4
// A fallen tree lets flakes reach the actual ground instead of advancing an artificial burial counter.
assert(!scene.catchTreeSnow(flake, x: tree.x, from: 60, to: 0))
let ground = scene.ground!
let center = ground.col(at: tree.x)!
ground.add(at: center, amount: 12)
scene.stepTrees(0)
assert(!tree.mask.path!.contains(CGPoint(x: 0, y: 5)))
assert(tree.mask.path!.contains(CGPoint(x: 0, y: 16)))
assert(!tree.hit(CGPoint(x: tree.x, y: 5)))
assert(tree.mask.path!.contains(CGPoint(x: -30, y: 5))) // uncovered side stays visible
for _ in 0..<60 { ground.add(at: center, amount: 2) }
scene.stepTrees(0)
assert(scene.trees.count == 1) // buried trees remain under the snow
assert(!tree.mask.path!.contains(CGPoint(x: 0, y: 17)))
ground.clear()
scene.stepTrees(0)
assert(tree.mask.path!.contains(CGPoint(x: 0, y: 5))) // snow removal reveals the intact tree
// Actual flakes build the ground pile; more arrivals produce more cover.
Cfg.targetFlakes = 0
@MainActor func landFlake() {
    let falling = scene.obtain()
    falling.isClump = false
    falling.inFront = true
    falling.size = 4
    falling.vel = CGVector(dx: 0, dy: -1000)
    falling.windFactor = 0
    falling.swayAmp = 0
    falling.node.position = CGPoint(x: tree.x, y: 20)
    scene.stepFlakes(0.03)
}
landFlake()
let lightCover = ground.h[center]
assert(lightCover > 0)
for _ in 0..<9 { landFlake() }
assert(ground.h[center] > lightCover)
let standing = ChristmasTree(texture: texture)
standing.x = 200
standing.y = 30
standing.drop()
scene.trees = [standing]
for _ in 0..<60 { scene.stepTrees(1.0 / 60) }
assert(!standing.toppled && !standing.falling)
let impactX = standing.x + 22
let impact = standing.canopyHit(at: impactX)!
let leftBefore = standing.branchY(tier: impact.tier, at: -22)
let rightBefore = standing.branchY(tier: impact.tier, at: 22)
assert(scene.catchTreeSnow(flake, x: impactX, from: 100, to: 0))
assert(standing.branchSnow[impact.tier][impact.sample] > 0)
assert(standing.branchSnow.flatMap { $0 }.filter { $0 > 0 }.count > 1)
assert(standing.branchY(tier: impact.tier, at: 22) < rightBefore)
assert(standing.branchY(tier: impact.tier, at: -22) == leftBefore)
let loadBefore = standing.snowLoad
for _ in 0..<100 { scene.stepTrees(1.0 / 60) }
assert(standing.snowLoad == loadBefore) // time alone adds no snow
for _ in 0..<12 { assert(scene.catchTreeSnow(flake, x: impactX, from: 100, to: 0)) }
assert(scene.flakes.contains { $0.isClump && $0.ignoreID == -4 })
assert(standing.branchSnow[impact.tier][impact.sample] < 3.6)
let groundBeforeShedding = ground.total
for _ in 0..<100 { scene.stepFlakes(0.03) }
assert(ground.total > groundBeforeShedding) // shed clumps really reach the supporting ground
// Foreground flakes hit the interior face, below the tree's silhouette.
let frontTree = ChristmasTree(texture: texture)
frontTree.x = 700
frontTree.y = 0
frontTree.pile = ground
scene.trees = [frontTree]
let frontHeight = frontTree.frontY(tier: 2, at: 0)
assert(frontHeight < frontTree.canopyY(at: frontTree.x)!)
flake.inFront = true
flake.phase = 2.1 / 37.3
assert(scene.catchTreeSnow(flake, x: frontTree.x, from: frontHeight + 1, to: frontHeight - 1))
let frontIndex = ChristmasTree.snowSamples / 2
assert(frontTree.frontSnow[2][frontIndex] > 0)
assert(frontTree.branchSnow[2][frontIndex] > 0)
assert(!frontTree.frontCaps[2 * ChristmasTree.snowSamples].isHidden)
// Ground snow covers the base of standing trees, column by column, including hit testing.
frontTree.layout()
assert(frontTree.mask.path!.contains(CGPoint(x: 0, y: 5)))
ground.add(at: ground.col(at: frontTree.x)!, amount: 12)
frontTree.layout()
assert(!frontTree.mask.path!.contains(CGPoint(x: 0, y: 5)))
assert(frontTree.mask.path!.contains(CGPoint(x: 0, y: 20)))
assert(frontTree.mask.path!.contains(CGPoint(x: -20, y: 5)))
assert(!frontTree.hit(CGPoint(x: frontTree.x, y: 5)))
assert(frontTree.hit(CGPoint(x: frontTree.x, y: 20)))
// Equal exposure of all front tiers, with random-looking local variation and no timed growth.
let naturalTree = ChristmasTree(texture: texture)
naturalTree.x = 850
naturalTree.pile = ground
scene.trees = [naturalTree]
flake.size = 0.8
for i in 0..<60 {
    let tier = i % 3
    flake.phase = CGFloat(tier) / 37.3 + 0.001
    let localX = sin(CGFloat(i) * 2.399) * CGFloat(25 - tier * 6) * 0.75
    assert(scene.catchTreeSnow(flake, x: naturalTree.x + localX, from: 100, to: -20))
}
for tier in 0..<3 {
    assert(naturalTree.frontSnow[tier].reduce(0, +) > 0)
    assert(naturalTree.frontSnow[tier].max()! > naturalTree.frontSnow[tier].min()!)
    assert(!naturalTree.frontCaps[tier * ChristmasTree.snowSamples].isHidden)
}
let naturalLoad = naturalTree.snowLoad
for _ in 0..<60 { scene.stepTrees(1.0 / 60) }
assert(naturalTree.snowLoad == naturalLoad)
// Snow sits above the light wire; covered bulbs retain only a muted diffuse glow.
let lightTree = ChristmasTree(texture: texture)
lightTree.lightsOn = true
lightTree.layout()
lightTree.twinkleLights(1)
let bulb = lightTree.bulbs[5]
let originalCore = bulb.core.alpha
lightTree.updateSnow() // invalidate the cached coating before placing the coverage fixture
let patch = lightTree.frontCaps[0]
patch.isHidden = false
patch.alpha = 1
patch.path = CGPath(rect: CGRect(x: bulb.glow.position.x - 5, y: bulb.glow.position.y - 5,
    width: 10, height: 10), transform: nil)
assert(lightTree.snow.zPosition > lightTree.lights.zPosition)
assert(lightTree.snowCoverage(at: bulb.glow.position) == 1)
lightTree.twinkleLights(1)
assert(bulb.core.alpha < originalCore * 0.2)
assert(lightTree.snowGlows[5].alpha > 0 && lightTree.snowGlows[5].alpha < 0.25)
lightTree.lightsOn = false
lightTree.twinkleLights(1)
assert(lightTree.snowGlows[5].alpha == 0)
let low = Pile(minX: 0, topY: 100, width: 500, maxH: 16, parent: scene.world)
let high = Pile(minX: 0, topY: 200, width: 500, maxH: 16, parent: scene.world)
scene.piles = [1: low, 2: high]
assert(scene.treeLanding(x: 250, from: 300, to: 50) === high)
print("Tree checks passed: hard/soft landing, column-based snow cover, preserved buried tree, local impacts, asymmetric droop, no timed coating, shed snow landing, front face impacts, standing tree snow cover, all-tier uneven snow pillows, highest crossed surface")

}
'''
with tempfile.TemporaryDirectory(prefix="winter-tree-checks-") as directory:
    work = Path(directory)
    swift = work / "TreeChecks.swift"
    binary = work / "TreeChecks"
    swift.write_text(source + checks)
    subprocess.run(["swiftc", "-module-cache-path", str(work / "cache"), str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
