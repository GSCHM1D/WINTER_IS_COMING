#!/usr/bin/env python3
"""CPU-only benchmark of static tree/gift layout and tree-light snow coverage (not battery life)."""
from pathlib import Path
import argparse
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--baseline-ref", help="Optional Git ref to compare with the working tree")
args = parser.parse_args()
workload = r'''
MainActor.assumeIsolated {
    let world = SKNode()
    let ground = Pile(minX: 0, topY: 0, width: 1200, maxH: 34, parent: world)
    for c in 0..<ground.count { ground.h[c] = min(10, ground.caps[c]) }
    ground.dirty = true
    let texture = SKTexture()
    var trees: [ChristmasTree] = []
    var gifts: [SantaPresent] = []
    for i in 0..<8 {
        let tree = ChristmasTree(texture: texture)
        tree.x = 70 + CGFloat(i) * 145
        tree.pile = ground
        tree.lightsOn = true
        for tier in 0..<3 {
            for sample in 0..<ChristmasTree.snowSamples {
                tree.branchSnow[tier][sample] = 0.03
                tree.frontSnow[tier][sample] = 0.10
            }
        }
        tree.updateSnow()
        trees.append(tree)
        let gift = SantaPresent(at: CGPoint(x: tree.x + 30, y: 30), velocity: .zero,
                                size: CGSize(width: 22, height: 22), color: .systemRed)
        gift.land(on: ground, time: 0)
        gifts.append(gift)
    }
    var samples: [Double] = []
    for round in 0..<4 {
        let started = CFAbsoluteTimeGetCurrent()
        for frame in 0..<300 {
            let t = CGFloat(10 + round * 10) + CGFloat(frame) / 30
            for tree in trees { tree.layout(); tree.twinkleLights(t) }
            for gift in gifts { gift.layout(time: t) }
        }
        if round > 0 { samples.append((CFAbsoluteTimeGetCurrent() - started) * 1000) }
    }
    print(String(format: "%.2f", samples.sorted()[1]))
}
'''
versions = []
if args.baseline_ref:
    versions.append((args.baseline_ref, subprocess.check_output(
        ["git", "show", f"{args.baseline_ref}:WinterIsComing.swift"], cwd=root, text=True)))
versions.append(("working tree", (root / "WinterIsComing.swift").read_text()))
results = []
with tempfile.TemporaryDirectory(prefix="winter-benchmark-") as directory:
    work = Path(directory)
    for index, (label, source) in enumerate(versions):
        swift = work / f"Scene{index}.swift"
        binary = work / f"Scene{index}"
        swift.write_text(source.split("let app = NSApplication.shared")[0] + workload)
        subprocess.run(["swiftc", "-O", "-module-cache-path", str(work / "cache"), str(swift), "-o", str(binary)], check=True)
        milliseconds = float(subprocess.check_output([str(binary)], text=True).strip())
        results.append(milliseconds)
        print(f"{label}: {milliseconds:.2f} ms for 300 updates, 8 lit trees + 8 gifts", flush=True)
if len(results) == 2:
    print(f"CPU time reduction in this workload: {(1 - results[1] / results[0]) * 100:.1f}%")
