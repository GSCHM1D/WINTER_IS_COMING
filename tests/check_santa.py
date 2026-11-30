#!/usr/bin/env python3
"""Compile the real app logic and check Santa scheduling, animation and snowy gift landings."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "WinterIsComing.swift").read_text().split("let app = NSApplication.shared")[0]
checks = r'''
MainActor.assumeIsolated {
let size = CGSize(width: 1100, height: 700)
// Every randomized flight starts and ends outside the screen, releasing precisely 1–2 gifts.
for _ in 0..<20 {
    let parent = SKNode()
    let visitor = SantaFlight(size: size, time: 0)
    parent.addChild(visitor.node)
    assert(visitor.dropCargoIndices.count == visitor.dropFractions.count)
    assert(Set(visitor.dropCargoIndices).count == visitor.dropCargoIndices.count)
    assert(visitor.dropCargoIndices.allSatisfy { SantaPresent.colors.indices.contains($0) })
    assert(visitor.node.zPosition > 20)
    assert(visitor.node.calculateAccumulatedFrame().maxX < 0)
    let firstLeg = visitor.reindeer[0].legs[0].zRotation
    let firstHand = visitor.arm.zRotation
    visitor.animate(time: 0.4)
    assert(visitor.reindeer[0].legs[0].zRotation != firstLeg)
    assert(visitor.arm.zRotation != firstHand)
    assert(visitor.reins.path != nil)
    var released = 0
    for step in 0...200 {
        visitor.animate(time: visitor.duration * CGFloat(step) / 200)
        let frame = visitor.node.calculateAccumulatedFrame()
        assert(frame.minY >= 0 && frame.maxY <= size.height)
        while let gift = visitor.releasePresent() {
            let selected = visitor.dropCargoIndices[released]
            let box = gift.body.children.first as! SKShapeNode
            let expectedBox = SKShapeNode()
            expectedBox.fillColor = SantaPresent.colors[selected]
            assert(box.fillColor == expectedBox.fillColor)
            assert(visitor.cargo[selected].isHidden)
            assert(gift.x > 0 && gift.x < size.width)
            assert(gift.crop.zPosition > 20)
            assert(gift.velocity.dx > 0)
            released += 1
        }
    }
    assert((1...2).contains(released))
    assert(released == visitor.dropFractions.count)
    assert(visitor.cargo.filter { $0.isHidden }.count == released)
    assert(visitor.node.calculateAccumulatedFrame().minX > size.width)
}
let scene = SnowScene(size: size)
scene.resetGround()
scene.tex = SKTexture()
let originalSetting = UserDefaults.standard.object(forKey: "santaFlights")
defer {
    if let original = originalSetting { UserDefaults.standard.set(original, forKey: "santaFlights") }
    else { UserDefaults.standard.removeObject(forKey: "santaFlights") }
}
scene.t = 100
scene.setSanta(true)
let scheduled = scene.nextSantaAt
assert(scheduled >= 110)
scene.t = scheduled - 0.01
scene.stepSanta(0)
assert(scene.flight == nil)
scene.t = scheduled
scene.stepSanta(0)
assert(scene.flight != nil)
let started = scene.lastSantaAt
let flightDuration = scene.flight!.duration
scene.t = started + flightDuration + 0.1
scene.stepSanta(0)
assert(scene.flight == nil && scene.presents.count >= 1 && scene.presents.count <= 2)
assert(scene.nextSantaAt >= scene.t + 10)
scene.setSanta(false)
scene.setSanta(true)
assert(scene.nextSantaAt >= scene.t + 10)
scene.setSanta(false)
scene.clearAll()
assert(scene.presents.isEmpty)
// A spinning gift crosses two window tops and lands on the highest visible one.
let low = Pile(minX: 0, topY: 100, width: 800, maxH: 16, parent: scene.world)
let high = Pile(minX: 0, topY: 240, width: 800, maxH: 16, parent: scene.world)
scene.piles = [1: low, 2: high]
assert(scene.presentLanding(x: 300, from: 400, to: 50) === high)
let gift = SantaPresent(at: CGPoint(x: 300, y: 400), velocity: .zero,
                        size: CGSize(width: 22, height: 22), color: HolidayArt.red)
gift.spin = 3
scene.presents = [gift]
scene.t += 0.02
scene.stepSanta(0.02)
assert(gift.angle != 0 && gift.falling)
for _ in 0..<200 { scene.t += 0.02; scene.stepSanta(0.02) }
assert(!gift.falling && gift.pile === high)
assert(abs(gift.y - (high.topY + 11)) < 0.01)
scene.release(high, vel: .zero, id: 2)
assert(gift.falling && gift.pile == nil)
// Existing snow buries at most the lower 20% on impact; accumulating snow covers more later.
let ground = scene.ground!
let x: CGFloat = 900
let center = ground.col(at: x)!
for c in 0..<ground.count where abs(ground.colX(c) - x) < 40 { ground.h[c] = 24 }
let snowy = SantaPresent(at: CGPoint(x: x, y: 100), velocity: .zero,
                         size: CGSize(width: 24, height: 24), color: .systemGreen)
snowy.land(on: ground, time: scene.t)
snowy.layout(time: scene.t)
let sunk = ground.surface(center) - (snowy.y - snowy.size.height / 2)
assert(abs(sunk - 4.8) < 0.01)
assert(!snowy.mask.path!.contains(CGPoint(x: 0, y: -10)))
assert(snowy.mask.path!.contains(CGPoint(x: 0, y: 0)))
let fixedY = snowy.y
for c in 0..<ground.count where abs(ground.colX(c) - x) < 40 {
    ground.h[c] = min(ground.caps[c], ground.h[c] + 9)
}
ground.dirty = true // notify cached surface geometry after changing fixture heights
scene.presents = [snowy]
scene.stepSanta(0)
assert(snowy.y == fixedY)
assert(!snowy.mask.path!.contains(CGPoint(x: 0, y: 0)))
assert(snowy.mask.path!.contains(CGPoint(x: 0, y: 10)))
let snowBeforeTime = ground.total
for _ in 0..<60 { scene.t += 0.02; scene.stepSanta(0.02) }
assert(ground.total == snowBeforeTime)
// A cleared drift reveals the original intact box again.
ground.clear()
snowy.layout(time: scene.t)
assert(snowy.mask.path!.contains(CGPoint(x: 0, y: -10)))
assert(scene.presents.count == 1)
print("Santa checks passed: random flights, foreground, articulated animation, 1–2 drops, 10s cooldown, rotation, highest landing, 20% snow entry, local burial, preserved gifts")
}
'''
with tempfile.TemporaryDirectory(prefix="winter-santa-checks-") as directory:
    work = Path(directory)
    swift = work / "SantaChecks.swift"
    binary = work / "SantaChecks"
    swift.write_text(source + checks)
    subprocess.run(["swiftc", "-module-cache-path", str(work / "cache"), str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
