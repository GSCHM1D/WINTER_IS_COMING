// WinterIsComing — snow on your Mac desktop.
// Snow piles up on top of windows, the Dock and the bottom of the screen and flies off when you drag a
// window. Hover over the snow to roll snowballs, push them into each other, drag them with the mouse and
// stack three of them into a snowman. See README.md for the full list.
// Build: swiftc -O WinterIsComing.swift -o WinterIsComing
// Run:   ./WinterIsComing   (a ❄︎ icon appears in the menu bar: pause / snow amount / quit)

import Cocoa
import SpriteKit

// MARK: - Settings (feel free to tweak)

enum Cfg {
    static var targetFlakes: Int = {
        let stored = UserDefaults.standard.object(forKey: "snowAmount") as? Int ?? 260
        return [0, 120, 260, 500].contains(stored) ? stored : 260
    }() // number of ambient flakes; zero stops only live snowfall
    static let colW: CGFloat = 3             // width of one column of the snow height map (px)
    static let windowPileMax: CGFloat = 16   // max snow height on top of a window
    static let groundPileMax: CGFloat = 34   // max snow height at the bottom of the screen
    static let gravity: CGFloat = 900        // gravity for snow sliding off
    static let pollInterval = 1.0 / 30.0     // how often window positions are checked (s)
    static let windowCornerRadius: CGFloat = 12
    static let maxClumps = 900               // max number of falling snow clumps at once
    static let dockPileMax: CGFloat = 18     // max snow height on the Dock
    static let dockPad: CGFloat = 4          // extra width of the Dock pile on each side of the icon area
    static let dockTopOffset: CGFloat = -1   // lower it if the snow floats above the Dock, raise it if it sinks in
    static let fallSpeed: CGFloat = 1.5      // falling speed multiplier (1 = original, bigger = faster)
    static let flakesInFront = true          // some of the smallest flakes fall in front of windows, so they can reach the Dock
    static let inFrontFraction: CGFloat = 0.4 // share of the smallest layer that falls in front (0...1)
    static let ballStartRadius: CGFloat = 3  // a new snowball starts this small
    static let ballMaxRadius: CGFloat = 28   // and stops growing at this size
    static let maxBalls = 20                 // oldest resting snowballs are removed beyond this
    static let lightSpacing: CGFloat = 22    // distance between fairy light bulbs
    static let lightSpan: CGFloat = 120      // distance between the points where the wire is "hooked"
    static let lightSag: CGFloat = 9         // how far the wire droops between hooks
    static let lightInset: CGFloat = 14      // keep clear of the window's rounded corners
    static let bulbGlow: CGFloat = 19        // size of a bulb's soft glow
    static let bulbCore: CGFloat = 5.5       // size of a bulb's bright center
    static let dockGain: CGFloat = 3.0       // snow landing on the Dock counts this many times more, so it builds up
}

// MARK: - Find the Dock (needs Accessibility permission)

@MainActor final class DockTracker {
    private var trusted = false
    private var warned = false
    var lastError = ""

    init() {
        // On first run macOS shows a prompt asking you to grant the permission
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        trusted = AXIsProcessTrustedWithOptions(opts)
    }

    /// Frame of the Dock icon area (global macOS coordinates, origin top-left); nil if unavailable
    func frame() -> CGRect? {
        if !trusted {
            trusted = AXIsProcessTrusted()
            if !trusted {
                if !warned {
                    warned = true
                    print("❄︎ For snow on the Dock: System Settings → Privacy & Security → Accessibility, enable Terminal (or whichever app you run this from), then restart.")
                }
                lastError = "no Accessibility permission"
                return nil
            }
        }
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            lastError = "Dock process not found"
            return nil
        }
        let axApp = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.25)   // never wait long on a busy Dock (e.g. right after waking up)
        var childrenRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(axApp, kAXChildrenAttribute as CFString, &childrenRef)
        guard err == .success, let children = childrenRef as? [AXUIElement] else {
            lastError = "could not read Dock children (AXError \(err.rawValue))"
            return nil
        }
        var roles: [String] = []
        for child in children {
            var roleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleRef)
            let role = (roleRef as? String) ?? "?"
            roles.append(role)
            guard role == kAXListRole else { continue }
            var posRef: CFTypeRef?
            var sizeRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(child, kAXPositionAttribute as CFString, &posRef) == .success,
                  AXUIElementCopyAttributeValue(child, kAXSizeAttribute as CFString, &sizeRef) == .success,
                  let pv = posRef, let sv = sizeRef,
                  CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { continue }
            var pos = CGPoint.zero
            var sz = CGSize.zero
            AXValueGetValue(pv as! AXValue, .cgPoint, &pos)
            AXValueGetValue(sv as! AXValue, .cgSize, &sz)
            return CGRect(origin: pos, size: sz)
        }
        lastError = "no AXList among Dock children (roles: \(roles))"
        return nil
    }
}

// Three depth layers: far = small, faint, slow; near = big, bright, fast
struct Layer {
    let size: ClosedRange<CGFloat>
    let speed: ClosedRange<CGFloat>
    let alpha: ClosedRange<CGFloat>
    let sway: ClosedRange<CGFloat>
    let wind: CGFloat
    let z: CGFloat
}

let layers: [Layer] = [
    Layer(size: 1.8...3.0, speed: 22...38,  alpha: 0.30...0.50, sway: 5...10,  wind: 0.5, z: 1),
    Layer(size: 3.0...4.8, speed: 40...65,  alpha: 0.60...0.80, sway: 9...16,  wind: 0.8, z: 2),
    Layer(size: 4.8...7.5, speed: 70...105, alpha: 0.85...1.00, sway: 14...24, wind: 1.1, z: 7),
]

@inline(__always) func rnd(_ a: CGFloat, _ b: CGFloat) -> CGFloat { CGFloat.random(in: a...b) }

// Soft round flake texture: solid center, fading edge
@MainActor func makeFlakeTexture() -> SKTexture {
    let s: CGFloat = 64
    let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        let colors = [
            CGColor(red: 1, green: 1, blue: 1, alpha: 1.0),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.6),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
        ] as CFArray
        let locs: [CGFloat] = [0, 0.45, 1]
        guard let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs) else { return false }
        let c = CGPoint(x: s / 2, y: s / 2)
        ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: s / 2, options: [])
        return true
    }
    return SKTexture(image: img)
}

// Snowball body: lit from the top-left, bluish shade at the bottom-right (this part never rotates)
@MainActor func makeSnowballTexture() -> SKTexture {
    let s: CGFloat = 128
    let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        ctx.addEllipse(in: CGRect(x: 1, y: 1, width: s - 2, height: s - 2))
        ctx.clip()
        let colors = [
            CGColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 1),
            CGColor(red: 0.94, green: 0.96, blue: 1.00, alpha: 1),
            CGColor(red: 0.68, green: 0.75, blue: 0.88, alpha: 1),
        ] as CFArray
        let locs: [CGFloat] = [0, 0.55, 1]
        guard let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs) else { return false }
        ctx.drawRadialGradient(grad,
                               startCenter: CGPoint(x: s * 0.38, y: s * 0.64), startRadius: 0,
                               endCenter: CGPoint(x: s * 0.5, y: s * 0.5), endRadius: s * 0.55,
                               options: [.drawsAfterEndLocation])
        return true
    }
    return SKTexture(image: img)
}

// Little grey-blue specks on top of the body; this layer rotates so you can see the ball roll
@MainActor func makeSpeckTexture() -> SKTexture {
    let s: CGFloat = 128
    let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        ctx.addEllipse(in: CGRect(x: 6, y: 6, width: s - 12, height: s - 12))
        ctx.clip()
        for _ in 0..<30 {
            let d = rnd(3, 8)
            ctx.setFillColor(CGColor(red: 0.66, green: 0.73, blue: 0.87, alpha: rnd(0.25, 0.55)))
            ctx.fillEllipse(in: CGRect(x: rnd(6, s - 14), y: rnd(6, s - 14), width: d, height: d))
        }
        return true
    }
    return SKTexture(image: img)
}

// MARK: - Snowball

@MainActor final class Snowball {
    let node = SKNode()
    let body: SKSpriteNode
    let specks: SKSpriteNode
    var x: CGFloat = 0
    var y: CGFloat = 0
    var r: CGFloat = Cfg.ballStartRadius
    weak var pile: Pile?         // the surface it rests on (nil while falling, dragged or stacked)
    weak var below: Snowball?    // the ball it is stacked on (snowman), if any
    var falling = false
    var dragging = false
    var vel = CGVector.zero
    var decor: SKNode?           // snowman face / scarf / buttons drawn on this ball

    init(body bodyTex: SKTexture, specks speckTex: SKTexture) {
        body = SKSpriteNode(texture: bodyTex)
        specks = SKSpriteNode(texture: speckTex)
        specks.zPosition = 0.1
        specks.zRotation = rnd(0, 6.28)
        node.zPosition = 6.5
        node.addChild(body)
        node.addChild(specks)
    }

    func layout() {
        let point = CGPoint(x: x, y: y)
        if abs(node.position.x - x) > 0.0001 || abs(node.position.y - y) > 0.0001 { node.position = point }
        let d = CGSize(width: r * 2, height: r * 2)
        if abs(body.size.width - d.width) > 0.0001 {
            body.size = d
            specks.size = d
        }
    }

    func drop(vel v: CGVector) {
        falling = true
        dragging = false
        pile = nil
        below = nil
        vel = v
    }
}

/// Geometry is rebuilt only after the object or its supporting snow actually changes.
struct SurfaceLayoutStamp: Equatable {
    let x: CGFloat
    let y: CGFloat
    let pile: ObjectIdentifier?
    let revision: UInt64
    let state: Int
}

// MARK: - Christmas tree

@MainActor final class ChristmasTree {
    static let height: CGFloat = 76
    static let halfWidth: CGFloat = 25
    let node = SKNode()
    let snow = SKNode()
    let lights = SKNode()
    let crop = SKCropNode()
    let mask = SKShapeNode()
    let fallen = SKNode()
    var bulbs: [Bulb] = []
    var caps: [SKShapeNode] = []
    var snowGlows: [SKSpriteNode] = []
    private var layoutStamp: SurfaceLayoutStamp?
    private var cachedSnowCoverage: [CGFloat] = []
    private var coverageDirty = true
    private var coverageToppled = false
    private var lastLightsOn: Bool?
    var x: CGFloat = 0
    var y: CGFloat = 0
    weak var pile: Pile?
    var falling = false
    var dragging = false
    var toppled = false
    var lightsOn = false
    var velocity = CGVector.zero
    var fallPeak: CGFloat = 0
    static let snowSamples = 21
    var branchSnow = Array(repeating: Array(repeating: CGFloat(0), count: snowSamples), count: 3)
    var frontSnow = Array(repeating: Array(repeating: CGFloat(0), count: snowSamples), count: 3)
    var frontCaps: [SKShapeNode] = []
    var branches: [SKShapeNode] = []
    var snowLoad: CGFloat { branchSnow.flatMap { $0 }.reduce(0, +) + frontSnow.flatMap { $0 }.reduce(0, +) }

    init(texture: SKTexture) {
        node.zPosition = 6.6
        let trunk = SKShapeNode(rect: CGRect(x: -4, y: 0, width: 8, height: 19), cornerRadius: 2)
        trunk.fillColor = NSColor(calibratedRed: 0.35, green: 0.21, blue: 0.12, alpha: 1)
        trunk.strokeColor = .clear
        node.addChild(trunk)
        for i in 0..<3 {
            let base = CGFloat(12 + i * 17)
            let width = CGFloat(25 - i * 6)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: -width, y: base))
            path.addQuadCurve(to: CGPoint(x: 0, y: base + 30), control: CGPoint(x: -8, y: base + 19))
            path.addQuadCurve(to: CGPoint(x: width, y: base), control: CGPoint(x: 8, y: base + 19))
            path.addQuadCurve(to: CGPoint(x: -width, y: base), control: CGPoint(x: 0, y: base - 5))
            let branch = SKShapeNode(path: path)
            branch.fillColor = NSColor(calibratedRed: 0.08, green: 0.28 + CGFloat(i) * 0.035, blue: 0.19, alpha: 1)
            branch.strokeColor = NSColor(calibratedRed: 0.05, green: 0.21, blue: 0.15, alpha: 1)
            branch.lineWidth = 1
            node.addChild(branch)
            branches.append(branch)
            for _ in 0..<Self.snowSamples {
                let cap = SKShapeNode()
                cap.strokeColor = NSColor(calibratedWhite: 0.98, alpha: 1)
                cap.lineCap = .round
                snow.addChild(cap)
                caps.append(cap)
                let front = SKShapeNode()
                front.fillColor = NSColor(calibratedWhite: 0.98, alpha: 1)
                front.strokeColor = .clear
                snow.addChild(front)
                frontCaps.append(front)
            }
        }
        snow.zPosition = 2
        node.addChild(snow)
        let wire = CGMutablePath()
        for i in 0..<16 {
            let f = CGFloat(i) / 15
            let y = 17 + f * 51
            let x = sin(f * .pi * 6) * (24 - f * 18)
            let point = CGPoint(x: x, y: y)
            if i == 0 { wire.move(to: point) } else { wire.addLine(to: point) }
            let bulb = Bulb(texture: texture, color: LightString.colors[i % LightString.colors.count])
            bulb.glow.position = point
            bulb.core.position = point
            bulb.glow.setScale(0.65)
            bulb.core.setScale(0.65)
            bulbs.append(bulb)
            let throughSnow = SKSpriteNode(texture: texture)
            throughSnow.color = bulb.glow.color
            throughSnow.colorBlendFactor = 1
            throughSnow.size = CGSize(width: 15, height: 15)
            throughSnow.zPosition = 2.1
            throughSnow.alpha = 0
            node.addChild(throughSnow)
            snowGlows.append(throughSnow)
            lights.addChild(bulb.glow)
            lights.addChild(bulb.core)
        }
        let cord = SKShapeNode(path: wire)
        cord.strokeColor = NSColor(calibratedWhite: 0.15, alpha: 1)
        cord.lineWidth = 0.8
        lights.addChild(cord)
        lights.zPosition = 1
        lights.isHidden = true
        node.addChild(lights)
        // A fallen fir has a horizontal trunk and flattened branch fans resting on the ground.
        let fallenTrunk = SKShapeNode(rect: CGRect(x: -Self.height / 2, y: 1, width: Self.height - 3, height: 5), cornerRadius: 2)
        fallenTrunk.fillColor = trunk.fillColor
        fallenTrunk.strokeColor = .clear
        fallen.addChild(fallenTrunk)
        for i in 0..<3 {
            let start = CGFloat(-29 + i * 19)
            let length = CGFloat(37 - i * 5)
            let rise = CGFloat(17 - i * 3)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: start - 5, y: 1))
            path.addQuadCurve(to: CGPoint(x: start, y: rise), control: CGPoint(x: start - 11, y: rise * 0.65))
            path.addLine(to: CGPoint(x: start + length, y: 4))
            path.addQuadCurve(to: CGPoint(x: start - 5, y: 1), control: CGPoint(x: start + length * 0.4, y: -1))
            let fan = SKShapeNode(path: path)
            fan.fillColor = NSColor(calibratedRed: 0.08, green: 0.28 + CGFloat(i) * 0.035, blue: 0.19, alpha: 1)
            fan.strokeColor = NSColor(calibratedRed: 0.05, green: 0.21, blue: 0.15, alpha: 1)
            fallen.addChild(fan)
            let needles = CGMutablePath()
            for j in 0..<5 {
                let x = start + CGFloat(j) * length / 6
                needles.move(to: CGPoint(x: x + 8, y: 4))
                needles.addLine(to: CGPoint(x: x, y: max(5, rise - CGFloat(j) * 2)))
            }
            let detail = SKShapeNode(path: needles)
            detail.strokeColor = NSColor(calibratedRed: 0.15, green: 0.39, blue: 0.25, alpha: 1)
            detail.lineWidth = 0.7
            fallen.addChild(detail)
        }
        crop.addChild(fallen)
        mask.fillColor = .white
        mask.strokeColor = .clear
        crop.maskNode = mask
        crop.addChild(node)
        crop.zPosition = 6.6
        updateSnow()
    }

    func sideLoad(tier: Int, right: Bool) -> CGFloat {
        let middle = Self.snowSamples / 2
        return branchSnow[tier].enumerated().reduce(CGFloat(0)) { sum, sample in
            sum + ((right ? sample.offset >= middle : sample.offset <= middle) ? sample.element + frontSnow[tier][sample.offset] : 0)
        }
    }

    func droop(tier: Int, at localX: CGFloat) -> CGFloat {
        let width = CGFloat(25 - tier * 6)
        let fraction = min(1, abs(localX) / width)
        return min(11, sideLoad(tier: tier, right: localX >= 0) * 1.1) * fraction * fraction
    }

    func branchY(tier: Int, at localX: CGFloat) -> CGFloat {
        let width = CGFloat(25 - tier * 6)
        return CGFloat(12 + tier * 17) + 30 * (1 - abs(localX) / width) - droop(tier: tier, at: localX)
    }

    func sampleIndex(tier: Int, at localX: CGFloat) -> Int {
        let width = CGFloat(25 - tier * 6)
        return max(0, min(Self.snowSamples - 1, Int(((localX / width + 1) * CGFloat(Self.snowSamples - 1) / 2).rounded())))
    }

    func canopyHit(at worldX: CGFloat) -> (tier: Int, sample: Int, height: CGFloat)? {
        let localX = worldX - x
        var best: (tier: Int, sample: Int, height: CGFloat)?
        for tier in 0..<3 where abs(localX) <= CGFloat(25 - tier * 6) {
            let sample = sampleIndex(tier: tier, at: localX)
            let height = y + branchY(tier: tier, at: localX) + branchSnow[tier][sample]
            if best == nil || height > best!.height { best = (tier, sample, height) }
        }
        return best
    }

    func frontY(tier: Int, at localX: CGFloat) -> CGFloat {
        let bottom = CGFloat(12 + tier * 17) - 3 - droop(tier: tier, at: localX)
        return bottom + (branchY(tier: tier, at: localX) - bottom) * 0.55
    }

    func snowImpact(at worldX: CGFloat, from: CGFloat, to: CGFloat, inFront: Bool, depthTier: Int? = nil)
        -> (tier: Int, sample: Int, height: CGFloat)? {
        if !inFront {
            guard let hit = canopyHit(at: worldX), from >= hit.height, to <= hit.height else { return nil }
            if let pile = pile, let c = pile.col(at: worldX), hit.height <= pile.surface(c) { return nil }
            return hit
        }
        // Foreground flakes can strike the visible branch faces below the outer silhouette.
        let localX = worldX - x
        var best: (tier: Int, sample: Int, height: CGFloat)?
        for tier in 0..<3 where (depthTier == nil || depthTier == tier) && abs(localX) < CGFloat(25 - tier * 6) - 1 {
            let sample = sampleIndex(tier: tier, at: localX)
            let height = y + frontY(tier: tier, at: localX) + frontSnow[tier][sample] / 2
            let point = CGPoint(x: localX, y: height - y)
            guard branches[tier].path?.contains(point) == true,
                  (depthTier != nil || !branches.indices.contains(where: { $0 > tier && branches[$0].path?.contains(point) == true })),
                  from >= height, to <= height else { continue }
            if let pile = pile, let c = pile.col(at: worldX), height <= pile.surface(c) { continue }
            if best == nil || height > best!.height { best = (tier, sample, height) }
        }
        return best
    }

    /// A hit settles across a small branch fan; repeated random hits form irregular, joined pillows.
    func accumulateSnow(tier: Int, sample: Int, amount: CGFloat) {
        let radius = 4
        let indices = max(0, sample - radius)...min(Self.snowSamples - 1, sample + radius)
        let total = indices.reduce(CGFloat(0)) { $0 + CGFloat(radius + 1 - abs($1 - sample)) }
        for index in indices {
            let share = amount * CGFloat(radius + 1 - abs(index - sample)) / total
            branchSnow[tier][index] += share * 0.25
            frontSnow[tier][index] += share * 0.75
        }
    }

    /// Rounded joins prevent thin snow ribbons from exposing the sampled polygon corners.
    func appendSnowCurve(_ points: [CGPoint], to path: CGMutablePath, move: Bool) {
        guard let first = points.first else { return }
        if move { path.move(to: first) } else { path.addLine(to: first) }
        for index in 1..<points.count {
            let control = points[index - 1]
            let point = points[index]
            let middle = CGPoint(x: (control.x + point.x) / 2, y: (control.y + point.y) / 2)
            path.addQuadCurve(to: middle, control: control)
        }
        if let last = points.last { path.addQuadCurve(to: last, control: last) }
    }

    func snowThickness(tier: Int, sample: Int) -> CGFloat {
        let weights: [CGFloat] = [1, 4, 6, 4, 1]
        var load: CGFloat = 0
        for offset in -2...2 {
            let index = min(Self.snowSamples - 1, max(0, sample + offset))
            load += frontSnow[tier][index] * weights[offset + 2] / 16
        }
        return min(12, load * 14)
    }

    func updateSnow() {
        coverageDirty = true
        for tier in 0..<3 {
            let width = CGFloat(25 - tier * 6)
            let step = 2 * width / CGFloat(Self.snowSamples - 1)
            let branch = CGMutablePath()
            for sample in 0..<Self.snowSamples {
                let localX = -width + CGFloat(sample) * step
                let point = CGPoint(x: localX, y: branchY(tier: tier, at: localX))
                if sample == 0 { branch.move(to: point) } else { branch.addLine(to: point) }
                let cap = caps[tier * Self.snowSamples + sample]
                let load = branchSnow[tier][sample]
                cap.isHidden = load <= 0
                if load < 0.8 {
                    // Fresh dust settles in compact soft clumps, never hairline strokes.
                    let diameter = min(2.8, 1.1 + load * 2)
                    cap.path = CGPath(ellipseIn: CGRect(x: localX - diameter / 2,
                        y: point.y - diameter * 0.2, width: diameter, height: diameter * 0.8), transform: nil)
                    cap.fillColor = .white
                    cap.strokeColor = .clear
                    cap.alpha = min(1, load / 0.18)
                } else {
                    let patch = CGMutablePath()
                    let lo = max(-width, localX - step * 0.65)
                    let hi = min(width, localX + step * 0.65)
                    let points = (0...4).map { index -> CGPoint in
                        let x = lo + (hi - lo) * CGFloat(index) / 4
                        return CGPoint(x: x, y: branchY(tier: tier, at: x) + load / 2)
                    }
                    appendSnowCurve(points, to: patch, move: true)
                    cap.path = patch
                    cap.fillColor = .clear
                    cap.strokeColor = .white
                    cap.lineWidth = load
                    cap.lineJoin = .round
                    cap.alpha = 1
                }
                frontCaps[tier * Self.snowSamples + sample].isHidden = true
            }
            // Continuous front-facing pillows, with thickness driven by local landed snow.
            let pillow = CGMutablePath()
            var upper: [CGPoint] = []
            var lower: [CGPoint] = []
            for sample in 0..<Self.snowSamples {
                let localX = -width + CGFloat(sample) * step
                let thickness = snowThickness(tier: tier, sample: sample)
                let center = frontY(tier: tier, at: localX)
                upper.append(CGPoint(x: localX, y: center + thickness * 0.65))
                lower.append(CGPoint(x: localX, y: center - thickness * 0.35))
            }
            appendSnowCurve(upper, to: pillow, move: true)
            appendSnowCurve(Array(lower.reversed()), to: pillow, move: false)
            pillow.closeSubpath()
            let front = frontCaps[tier * Self.snowSamples]
            front.path = pillow
            let deepest = (frontSnow[tier].max() ?? 0) * 14
            let joined = max(0, min(1, (deepest - 1.5) / 1.5))
            front.alpha = joined
            front.isHidden = deepest <= 0
            // Blend fresh rounded deposits into the established continuous snow cover.
            for sample in stride(from: 1, to: Self.snowSamples, by: 3) {
                let dust = frontCaps[tier * Self.snowSamples + sample]
                let load = frontSnow[tier][sample] * 14
                dust.isHidden = load <= 0 || joined >= 1
                let localX = -width + CGFloat(sample) * step
                let radius = 0.7 + min(1.1, load * 0.55)
                dust.path = CGPath(ellipseIn: CGRect(x: localX - radius,
                    y: frontY(tier: tier, at: localX) - radius * 0.5,
                    width: radius * 2, height: radius * 1.5), transform: nil)
                dust.alpha = min(1, load / 0.8) * (1 - joined)
            }
            // Each half bends independently under the snow actually resting on it.
            for sample in (0..<Self.snowSamples).reversed() {
                let localX = -width + CGFloat(sample) * step
                branch.addLine(to: CGPoint(x: localX, y: CGFloat(12 + tier * 17) - 3 - droop(tier: tier, at: localX)))
            }
            branch.closeSubpath()
            branches[tier].path = branch
        }
    }

    func drop(_ velocity: CGVector = .zero) {
        pile = nil
        dragging = false
        falling = true
        self.velocity = velocity
        fallPeak = y
    }

    func layout() {
        let stamp = SurfaceLayoutStamp(x: x, y: y, pile: pile.map { ObjectIdentifier($0) },
            revision: pile?.revision ?? 0, state: (toppled ? 1 : 0) + (lightsOn ? 2 : 0) + (falling ? 4 : 0) + (dragging ? 8 : 0))
        guard stamp != layoutStamp else { return }
        layoutStamp = stamp
        crop.position = CGPoint(x: x, y: y)
        node.isHidden = toppled
        fallen.isHidden = !toppled
        // The mask follows the real snow height in every ground column. The tree remains intact.
        let visible = CGMutablePath()
        if !falling && !dragging, let pile = pile {
            let extent = toppled ? Self.height / 2 : Self.halfWidth
            let left = x - extent - 2
            let right = x + extent + 2
            visible.move(to: CGPoint(x: left - x, y: 200))
            var edge = left
            while edge < right {
                let c = pile.col(at: edge + 0.01)
                let end = min(right, c.map { pile.minX + CGFloat($0 + 1) * Cfg.colW } ?? (edge + Cfg.colW))
                let surface = c.map { pile.surface($0) - y } ?? 0
                visible.addLine(to: CGPoint(x: edge - x, y: surface))
                visible.addLine(to: CGPoint(x: end - x, y: surface))
                edge = max(edge + 0.01, end)
            }
            visible.addLine(to: CGPoint(x: right - x, y: 200))
            visible.closeSubpath()
        } else {
            visible.addRect(CGRect(x: -100, y: -40, width: 200, height: 200))
        }
        mask.path = visible
        // Keep the same bulbs, following the branch fans when the tree lies down.
        for (i, bulb) in bulbs.enumerated() {
            let f = CGFloat(i) / 15
            let point = toppled
                ? CGPoint(x: -Self.height / 2 + 17 + f * 51, y: 4 + abs(sin(f * .pi * 6)) * (9 - f * 6))
                : CGPoint(x: sin(f * .pi * 6) * (24 - f * 18), y: 17 + f * 51)
            bulb.glow.position = point
            bulb.core.position = point
            if toppled {
                if bulb.glow.parent !== fallen { bulb.glow.removeFromParent(); fallen.addChild(bulb.glow) }
                if bulb.core.parent !== fallen { bulb.core.removeFromParent(); fallen.addChild(bulb.core) }
            } else {
                if bulb.glow.parent !== lights { bulb.glow.removeFromParent(); lights.addChild(bulb.glow) }
                if bulb.core.parent !== lights { bulb.core.removeFromParent(); lights.addChild(bulb.core) }
            }
            bulb.glow.isHidden = !lightsOn
            bulb.core.isHidden = !lightsOn
        }
        lights.isHidden = !lightsOn
    }

    func snowCoverage(at point: CGPoint) -> CGFloat {
        var covered: CGFloat = 0
        let probes = [CGPoint.zero, CGPoint(x: -2, y: 0), CGPoint(x: 2, y: 0),
                      CGPoint(x: 0, y: -2), CGPoint(x: 0, y: 2)]
        for offset in probes {
            let probe = CGPoint(x: point.x + offset.x, y: point.y + offset.y)
            var opacity: CGFloat = 0
            for patch in caps + frontCaps where !patch.isHidden && patch.alpha > 0 {
                guard let path = patch.path else { continue }
                let padding = patch.strokeColor.alphaComponent > 0 ? patch.lineWidth / 2 : 0
                guard path.boundingBoxOfPath.insetBy(dx: -padding, dy: -padding).contains(probe) else { continue }
                let outline = patch.strokeColor.alphaComponent > 0
                    ? path.copy(strokingWithWidth: patch.lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 1)
                    : path
                if outline.contains(probe) { opacity = max(opacity, patch.alpha) }
            }
            covered += opacity / CGFloat(probes.count)
        }
        return covered
    }

    func twinkleLights(_ time: CGFloat) {
        guard !crop.isHidden else { return }
        if !lightsOn {
            if lastLightsOn != false {
                for bulb in bulbs { bulb.twinkle(time, reveal: 0) }
                for glow in snowGlows { glow.alpha = 0 }
            }
            lastLightsOn = false
            return
        }
        lastLightsOn = true
        if lightsOn && (coverageDirty || coverageToppled != toppled || cachedSnowCoverage.count != bulbs.count) {
            cachedSnowCoverage = bulbs.map { toppled ? 0 : snowCoverage(at: $0.glow.position) }
            coverageDirty = false
            coverageToppled = toppled
        }
        for (index, bulb) in bulbs.enumerated() {
            bulb.twinkle(time, reveal: lightsOn ? 1 : 0)
            let glow = snowGlows[index]
            glow.position = bulb.glow.position
            let cover = lightsOn && !toppled ? cachedSnowCoverage[index] : 0
            // Snow hides the wire and bright core; only a faint diffuse color reaches its surface.
            glow.alpha = bulb.glow.alpha * cover * 0.22
            bulb.glow.alpha *= 1 - cover * 0.6
            bulb.core.alpha *= 1 - cover * 0.85
        }
    }

    func hit(_ point: CGPoint) -> Bool {
        guard !crop.isHidden else { return false }
        if !falling && !dragging, let pile = pile, let c = pile.col(at: point.x), point.y <= pile.surface(c) { return false }
        let rect = toppled
            ? CGRect(x: x - Self.height / 2, y: y, width: Self.height, height: 18)
            : CGRect(x: x - Self.halfWidth, y: y, width: Self.halfWidth * 2, height: Self.height)
        return rect.insetBy(dx: -3, dy: -3).contains(point)
    }

    func canopyY(at worldX: CGFloat) -> CGFloat? {
        canopyHit(at: worldX)?.height
    }

}

// MARK: - Flake

@MainActor final class Flake {
    let node: SKSpriteNode
    var vel = CGVector.zero
    var size: CGFloat = 4
    var swayAmp: CGFloat = 0
    var swayFreq: CGFloat = 1
    var phase: CGFloat = 0
    var windFactor: CGFloat = 1
    var inFront = false          // true = falls in front of windows (ignores them), lands on Dock / ground
    var isClump = false          // true = clump sliding off a surface (affected by gravity)
    var ignoreID = -1            // don't land right back on the surface it came from
    var ignoreUntil: CGFloat = 0

    init(texture: SKTexture) { node = SKSpriteNode(texture: texture) }
}

// MARK: - Snow pile (a height map drawn as a smooth white mound)

@MainActor final class Pile {
    var minX: CGFloat
    var topY: CGFloat
    let width: CGFloat
    let maxH: CGFloat
    let cornerRadius: CGFloat
    var h: [CGFloat]
    var caps: [CGFloat]          // max height per column, tapering at both ends so it looks rounded
    var occ: [Bool]              // whether this column is hidden behind a window in front
    let body = SKShapeNode()
    let shade = SKShapeNode()
    private(set) var revision: UInt64 = 0
    var dirty = false {
        didSet { if dirty { revision &+= 1 } }
    }

    init(minX: CGFloat, topY: CGFloat, width: CGFloat, maxH: CGFloat, cornerRadius: CGFloat = 0, parent: SKNode) {
        self.minX = minX
        self.topY = topY
        self.width = width
        self.maxH = maxH
        self.cornerRadius = min(cornerRadius, width / 2)
        let n = max(1, Int((width / Cfg.colW).rounded(.up)))
        h = Array(repeating: 0, count: n)
        occ = Array(repeating: false, count: n)
        caps = (0..<n).map { i in
            let edgeDist = min(CGFloat(i) + 0.5, CGFloat(n - i) - 0.5) * Cfg.colW
            let t = min(1, edgeDist / (maxH * 2.2))
            return maxH * t.squareRoot()
        }
        body.fillColor = NSColor(calibratedWhite: 1, alpha: 0.97)
        body.strokeColor = .clear
        body.lineWidth = 0
        body.zPosition = 5
        // light blue-grey layer underneath, like a shadow
        shade.fillColor = NSColor(calibratedRed: 0.70, green: 0.78, blue: 0.92, alpha: 0.9)
        shade.strokeColor = .clear
        shade.lineWidth = 0
        shade.zPosition = 4
        shade.position = CGPoint(x: 0, y: -1.5)
        parent.addChild(shade)
        parent.addChild(body)
    }

    var count: Int { h.count }
    var total: CGFloat { h.reduce(0, +) }

    func col(at x: CGFloat) -> Int? {
        let c = Int((x - minX) / Cfg.colW)
        return (c >= 0 && c < count) ? c : nil
    }
    func colX(_ c: Int) -> CGFloat { minX + (CGFloat(c) + 0.5) * Cfg.colW }
    func cornerDrop(_ c: Int) -> CGFloat {
        let distance = min(colX(c) - minX, minX + width - colX(c))
        guard cornerRadius > 0, distance < cornerRadius else { return 0 }
        let inset = cornerRadius - max(0, distance)
        return cornerRadius - sqrt(max(0, cornerRadius * cornerRadius - inset * inset))
    }
    func surface(_ c: Int) -> CGFloat { topY - cornerDrop(c) + h[c] }

    func add(at c: Int, amount: CGFloat) {
        let spread: [(Int, CGFloat)] = [(0, 1), (-1, 0.75), (1, 0.75), (-2, 0.45), (2, 0.45), (-3, 0.2), (3, 0.2)]
        for (o, w) in spread {
            let i = c + o
            guard i >= 0, i < count, !occ[i] else { continue }
            h[i] = min(caps[i], h[i] + amount * w)
        }
        dirty = true
    }

    // let snow slump sideways where the slope is too steep
    func relax() -> Bool {
        guard count > 1 else { return false }
        var moved = false
        for i in 0..<(count - 1) where !occ[i] && !occ[i + 1] {
            let d = h[i] - h[i + 1]
            if abs(d) > 1.0 {
                let m = (abs(d) - 1.0) * 0.3 * (d > 0 ? 1 : -1)
                guard abs(m) > 0.02 else { continue }
                h[i] = max(0, min(caps[i], h[i] - m))
                h[i + 1] = max(0, min(caps[i + 1], h[i + 1] + m))
                if abs(m) > 0.02 { moved = true }
            }
        }
        return moved
    }

    func clear() {
        for i in 0..<count { h[i] = 0 }
        dirty = true
    }

    func redraw() {
        guard dirty else { return }
        dirty = relax()
        if total < 0.5 {
            body.path = nil
            shade.path = nil
            return
        }
        let p = CGMutablePath()
        var column = 0
        // Keep the hidden height samples intact; draw independent visible spans instead.
        while column < count {
            if occ[column] { column += 1; continue }
            let first = column
            while column < count && !occ[column] { column += 1 }
            let last = column - 1
            let left = minX + CGFloat(first) * Cfg.colW
            let right = min(minX + width, minX + CGFloat(column) * Cfg.colW)
            p.move(to: CGPoint(x: left, y: topY - (first == 0 ? cornerRadius : cornerDrop(first))))
            for c in first...last { p.addLine(to: CGPoint(x: colX(c), y: surface(c))) }
            p.addLine(to: CGPoint(x: right, y: topY - (column == count ? cornerRadius : cornerDrop(last))))
            if cornerRadius > 0 {
                for c in (first...last).reversed() { p.addLine(to: CGPoint(x: colX(c), y: topY - cornerDrop(c))) }
            }
            p.closeSubpath()
        }
        body.path = p
        shade.path = p
    }

    func remove() {
        body.removeFromParent()
        shade.removeFromParent()
    }
}

// MARK: - Fairy lights

/// One glowing bulb: a soft colored glow with a brighter center that twinkles
@MainActor final class Bulb {
    let glow: SKSpriteNode
    let core: SKSpriteNode
    let phase = rnd(0, 6.28)
    let speed = rnd(1.2, 3.0)
    var pos = CGPoint.zero

    init(texture: SKTexture, color: NSColor) {
        glow = SKSpriteNode(texture: texture)
        glow.color = color
        glow.colorBlendFactor = 1
        glow.size = CGSize(width: Cfg.bulbGlow, height: Cfg.bulbGlow)
        core = SKSpriteNode(texture: texture)
        core.color = color.blended(withFraction: 0.2, of: .white) ?? color   // keep the center colorful
        core.colorBlendFactor = 1
        core.size = CGSize(width: Cfg.bulbCore, height: Cfg.bulbCore)
        core.zPosition = 0.1
    }

    /// reveal goes 0 → 1 as the bulb lights up after being hung
    func twinkle(_ t: CGFloat, reveal: CGFloat) {
        let k = 0.75 + 0.25 * sin(t * speed + phase)
        glow.alpha = 0.8 * k * reveal
        core.alpha = (0.85 + 0.15 * k) * reveal
    }
}

/// A string of fairy lights hanging just below the top edge of one window
@MainActor final class LightString {
    static let colors: [NSColor] = [
        NSColor(calibratedRed: 1.00, green: 0.10, blue: 0.12, alpha: 1),   // red
        NSColor(calibratedRed: 1.00, green: 0.62, blue: 0.00, alpha: 1),   // amber
        NSColor(calibratedRed: 0.05, green: 0.95, blue: 0.20, alpha: 1),   // green
        NSColor(calibratedRed: 0.10, green: 0.42, blue: 1.00, alpha: 1),   // blue
        NSColor(calibratedRed: 1.00, green: 0.15, blue: 0.62, alpha: 1),   // pink
    ]
    let node = SKNode()
    let wire = SKShapeNode()
    var bulbs: [Bulb] = []
    var rect = CGRect.null
    var hungAt: CGFloat = 0      // when this string was hung up
    var swing: CGFloat = 0       // extra droop while it bounces
    var sway: CGFloat = 0        // sideways swing of the bulbs
    static let swingTime: CGFloat = 1.4

    func animating(_ t: CGFloat) -> Bool { t - hungAt < LightString.swingTime }

    /// Just after being hung, the string bounces and the bulbs swing, then settle down (a damped wobble)
    func updateSwing(_ t: CGFloat) {
        let tau = t - hungAt
        guard tau < LightString.swingTime else { swing = 0; sway = 0; return }
        let e = exp(-4.0 * tau)
        swing = 0.9 * e * sin(13 * tau)
        sway = 3.5 * e * sin(9.5 * tau)
    }

    /// Bulbs light up one after another from left to right as the string is hung
    func reveal(_ i: Int, _ t: CGFloat) -> CGFloat {
        max(0, min(1, (t - hungAt - CGFloat(i) * 0.015) / 0.08))
    }

    init(parent: SKNode) {
        wire.strokeColor = NSColor(calibratedWhite: 0.12, alpha: 0.85)
        wire.lineWidth = 1.2
        node.zPosition = 5.5
        node.addChild(wire)
        parent.addChild(node)
    }

    /// Height of the wire at x: it droops between hooks like a real string of lights
    func wireY(_ x: CGFloat) -> CGFloat {
        let x0 = rect.minX + Cfg.lightInset
        let w = max(1, rect.width - 2 * Cfg.lightInset)
        let span = w / max(1, (w / Cfg.lightSpan).rounded())
        let f = max(0, min(1, ((x - x0) / span).truncatingRemainder(dividingBy: 1)))
        return rect.maxY - 3 - Cfg.lightSag * (1 + swing) * sin(.pi * f)
    }

    /// Follow the window; new bulbs are only made when its width changes
    func place(in r: CGRect, texture: SKTexture) {
        let w = max(0, r.width - 2 * Cfg.lightInset)
        let count = max(2, Int(w / Cfg.lightSpacing))
        rect = r
        if bulbs.count != count {
            for b in bulbs { b.glow.removeFromParent(); b.core.removeFromParent() }
            bulbs = (0..<count).map { Bulb(texture: texture, color: LightString.colors[$0 % LightString.colors.count]) }
            for b in bulbs { node.addChild(b.glow); node.addChild(b.core) }
        }
        for (i, b) in bulbs.enumerated() {
            let x = r.minX + Cfg.lightInset + (CGFloat(i) + 0.5) * w / CGFloat(bulbs.count)
            let dx = sway * (0.6 + 0.4 * sin(b.phase))      // each bulb swings a little differently
            b.pos = CGPoint(x: x + dx, y: wireY(x) - 4)     // bulbs hang just under the wire
            b.glow.position = b.pos
            b.core.position = b.pos
        }
    }

    /// Redraw the wire and hide the parts that are behind a window in front
    func applyVisibility(hidden: (CGPoint) -> Bool) {
        let p = CGMutablePath()
        var pen = false
        var x = rect.minX + Cfg.lightInset * 0.5
        while x <= rect.maxX - Cfg.lightInset * 0.5 {
            let pt = CGPoint(x: x, y: wireY(x))
            if hidden(pt) { pen = false }
            else if pen { p.addLine(to: pt) }
            else { p.move(to: pt); pen = true }
            x += 4
        }
        wire.path = p
        for b in bulbs {
            let h = hidden(b.pos)
            b.glow.isHidden = h
            b.core.isHidden = h
        }
    }

    func remove() { node.removeFromParent() }
}

// MARK: - Santa's sleigh and presents

/// Small vector details share the palette and soft outlines of the snowmen and trees.
@MainActor enum HolidayArt {
    static let red = NSColor(calibratedRed: 0.72, green: 0.09, blue: 0.13, alpha: 1)
    static let gold = NSColor(calibratedRed: 0.96, green: 0.72, blue: 0.28, alpha: 1)
    static let brown = NSColor(calibratedRed: 0.43, green: 0.25, blue: 0.14, alpha: 1)

    @discardableResult static func shape(_ path: CGPath, color: NSColor, parent: SKNode,
                                        stroke: NSColor = .clear, width: CGFloat = 1) -> SKShapeNode {
        let node = SKShapeNode(path: path)
        node.fillColor = color
        node.strokeColor = stroke
        node.lineWidth = width
        node.lineCap = .round
        node.lineJoin = .round
        node.zPosition = CGFloat(parent.children.count) * 0.01
        parent.addChild(node)
        return node
    }

    @discardableResult static func oval(_ rect: CGRect, color: NSColor, parent: SKNode) -> SKShapeNode {
        shape(CGPath(ellipseIn: rect, transform: nil), color: color, parent: parent)
    }

    @discardableResult static func box(_ rect: CGRect, color: NSColor, parent: SKNode, radius: CGFloat = 2) -> SKShapeNode {
        shape(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil), color: color, parent: parent)
    }

    @discardableResult static func line(_ points: [CGPoint], color: NSColor, width: CGFloat, parent: SKNode) -> SKShapeNode {
        let path = CGMutablePath()
        if let first = points.first { path.move(to: first) }
        for point in points.dropFirst() { path.addLine(to: point) }
        return shape(path, color: .clear, parent: parent, stroke: color, width: width)
    }

    static func present(size: CGSize, color: NSColor) -> SKNode {
        let node = SKNode()
        let w = size.width, h = size.height
        box(CGRect(x: -w / 2, y: -h / 2, width: w, height: h), color: color, parent: node)
        box(CGRect(x: -w / 2, y: -h / 2, width: w, height: 3), color: .black.withAlphaComponent(0.13), parent: node, radius: 1)
        box(CGRect(x: -2, y: -h / 2, width: 4, height: h), color: gold, parent: node, radius: 0.5)
        box(CGRect(x: -w / 2 - 1, y: h / 2 - 4, width: w + 2, height: 5), color: color.blended(withFraction: 0.15, of: .white) ?? color, parent: node, radius: 1)
        box(CGRect(x: -2, y: h / 2 - 4, width: 4, height: 5), color: gold, parent: node, radius: 0.5)
        let bow = CGMutablePath()
        bow.move(to: CGPoint(x: 0, y: h / 2))
        bow.addCurve(to: CGPoint(x: 0, y: h / 2 + 1), control1: CGPoint(x: -13, y: h / 2 + 10), control2: CGPoint(x: -9, y: h / 2 - 2))
        bow.addCurve(to: CGPoint(x: 0, y: h / 2), control1: CGPoint(x: 10, y: h / 2 + 10), control2: CGPoint(x: 12, y: h / 2 - 2))
        shape(bow, color: .clear, parent: node, stroke: gold, width: 1.7)
        return node
    }
}

@MainActor final class SantaPresent {
    static let colors: [NSColor] = [HolidayArt.red,
        NSColor(calibratedRed: 0.08, green: 0.44, blue: 0.33, alpha: 1),
        NSColor(calibratedRed: 0.20, green: 0.32, blue: 0.64, alpha: 1),
        NSColor(calibratedRed: 0.58, green: 0.24, blue: 0.53, alpha: 1)]
    let crop = SKCropNode()
    let mask = SKShapeNode()
    let body: SKNode
    let size: CGSize
    var x: CGFloat
    var y: CGFloat
    var velocity: CGVector
    var spin: CGFloat
    var angle: CGFloat
    var restingAngle: CGFloat = 0
    weak var pile: Pile?
    var falling = true
    var settledAt: CGFloat = 0
    var landingOffset: CGFloat = 0
    var checkedForChildren = false
    var opened = false
    weak var claimedBy: PlayingChild?
    let lid = SKNode()
    let surprise = SKNode()
    private var maskStamp: SurfaceLayoutStamp?

    init(at point: CGPoint, velocity: CGVector, size: CGSize, color: NSColor) {
        self.size = size
        x = point.x; y = point.y
        self.velocity = velocity
        spin = rnd(-4, 4)
        angle = rnd(-0.4, 0.4)
        body = HolidayArt.present(size: size, color: color)
        for part in Array(body.children.dropFirst(3)) { part.removeFromParent(); lid.addChild(part) }
        lid.zPosition = 0.1
        body.addChild(lid)
        surprise.zPosition = 0.08
        surprise.alpha = 0
        for index in 0..<3 {
            let star = CGMutablePath()
            let x = CGFloat(index - 1) * 6
            star.move(to: CGPoint(x: x, y: 5))
            star.addLine(to: CGPoint(x: x + 2, y: 1)); star.addLine(to: CGPoint(x: x + 5, y: 0))
            star.addLine(to: CGPoint(x: x + 2, y: -1)); star.addLine(to: CGPoint(x: x, y: -5))
            star.addLine(to: CGPoint(x: x - 2, y: -1)); star.addLine(to: CGPoint(x: x - 5, y: 0))
            star.addLine(to: CGPoint(x: x - 2, y: 1)); star.closeSubpath()
            HolidayArt.shape(star, color: index == 1 ? .white : HolidayArt.gold, parent: surprise)
        }
        body.addChild(surprise)
        crop.addChild(body)
        mask.fillColor = .white
        mask.strokeColor = .clear
        crop.maskNode = mask
        crop.zPosition = 25
        layout(time: 0)
    }

    var bottom: CGFloat {
        y - (abs(cos(angle)) * size.height + abs(sin(angle)) * size.width) / 2
    }

    func drop(velocity: CGVector = .zero) {
        falling = true
        pile = nil
        self.velocity = velocity
        spin = rnd(-3, 3)
        crop.zPosition = 25
        crop.isHidden = false
    }

    func land(on pile: Pile, time: CGFloat) {
        self.pile = pile
        falling = false
        if !opened { checkedForChildren = false }
        velocity = .zero
        spin = 0
        restingAngle = rnd(-0.13, 0.13)
        angle = restingAngle
        let c = pile.col(at: x)!
        // Only the existing snow can cover the box on impact: at most its lower fifth.
        let sink = min(pile.h[c], size.height * 0.2)
        y = pile.surface(c) + size.height / 2 - sink
        landingOffset = y - pile.topY
        settledAt = time
        crop.zPosition = 9
        // Make room for a real local drift to eventually cover even a gift landing in deep snow.
        for column in 0..<pile.count where abs(pile.colX(column) - x) <= size.width / 2 + Cfg.colW * 2 {
            pile.caps[column] = max(pile.caps[column], y - pile.topY + size.height / 2 + 7)
        }
    }

    func animateOpening(_ progress: CGFloat) {
        let p = max(0, min(1, progress))
        lid.position = CGPoint(x: -size.width * 0.25 * p, y: 7 * p)
        lid.zRotation = 0.85 * p
        surprise.position.y = size.height / 2 + p * 13
        surprise.alpha = sin(p * .pi) * 0.9
        if p >= 1 { opened = true; claimedBy = nil }
    }

    func layout(time: CGFloat) {
        let elapsed = time - settledAt
        let rotation = falling ? angle : restingAngle + (elapsed < 1 ? 0.12 * exp(-elapsed * 8) * sin(elapsed * 18) : 0)
        if abs(body.zRotation - rotation) > 0.000001 { body.zRotation = rotation }
        let stamp = SurfaceLayoutStamp(x: x, y: y, pile: pile.map { ObjectIdentifier($0) }, revision: pile?.revision ?? 0, state: falling ? 1 : 0)
        guard stamp != maskStamp else { return }
        maskStamp = stamp
        crop.position = CGPoint(x: x, y: y)
        let visible = CGMutablePath()
        if !falling, let pile = pile {
            let extent = max(size.width, size.height) + 8
            var edge = x - extent
            visible.move(to: CGPoint(x: -extent, y: 100))
            while edge < x + extent {
                let c = pile.col(at: edge + 0.01)
                let end = min(x + extent, c.map { pile.minX + CGFloat($0 + 1) * Cfg.colW } ?? (edge + Cfg.colW))
                let height = c.map { pile.surface($0) - y } ?? -100
                visible.addLine(to: CGPoint(x: edge - x, y: height))
                visible.addLine(to: CGPoint(x: end - x, y: height))
                edge = max(edge + 0.01, end)
            }
            visible.addLine(to: CGPoint(x: extent, y: 100))
            visible.closeSubpath()
        } else { visible.addRect(CGRect(x: -100, y: -100, width: 200, height: 200)) }
        mask.path = visible
    }
}

@MainActor final class FlyingReindeer {
    let node = SKNode()
    let head = SKNode()
    let tail = SKNode()
    var legs: [SKNode] = []
    let phase: CGFloat

    init(phase: CGFloat, leader: Bool) {
        self.phase = phase
        for i in 0..<4 {
            let leg = SKNode()
            leg.position = CGPoint(x: i < 2 ? -10 : 10, y: -3)
            let path = CGMutablePath()
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: i % 2 == 0 ? -3 : 3, y: -9))
            path.addLine(to: CGPoint(x: 4, y: -18))
            HolidayArt.shape(path, color: .clear, parent: leg,
                             stroke: i % 2 == 0 ? HolidayArt.brown : HolidayArt.brown.blended(withFraction: 0.2, of: .black)!, width: 2.7)
            HolidayArt.box(CGRect(x: 1, y: -19, width: 6, height: 3), color: NSColor(calibratedWhite: 0.16, alpha: 1), parent: leg, radius: 1)
            node.addChild(leg)
            legs.append(leg)
        }
        HolidayArt.oval(CGRect(x: -19, y: -6, width: 38, height: 19), color: HolidayArt.brown, parent: node)
        HolidayArt.oval(CGRect(x: -10, y: -4, width: 22, height: 9), color: NSColor(calibratedRed: 0.64, green: 0.43, blue: 0.25, alpha: 1), parent: node)
        HolidayArt.box(CGRect(x: 3, y: -5, width: 4, height: 17), color: HolidayArt.red, parent: node)
        HolidayArt.oval(CGRect(x: 3, y: 2, width: 4, height: 4), color: HolidayArt.gold, parent: node)
        tail.position = CGPoint(x: -17, y: 5)
        HolidayArt.oval(CGRect(x: -9, y: -1, width: 11, height: 5), color: NSColor(calibratedRed: 0.76, green: 0.64, blue: 0.43, alpha: 1), parent: tail)
        node.addChild(tail)
        head.position = CGPoint(x: 12, y: 9)
        HolidayArt.oval(CGRect(x: -3, y: -3, width: 12, height: 21), color: HolidayArt.brown, parent: head)
        HolidayArt.oval(CGRect(x: 1, y: 11, width: 18, height: 11), color: HolidayArt.brown, parent: head)
        HolidayArt.oval(CGRect(x: 7, y: 12, width: 13, height: 6), color: NSColor(calibratedRed: 0.67, green: 0.47, blue: 0.29, alpha: 1), parent: head)
        HolidayArt.oval(CGRect(x: 17, y: 14, width: 4, height: 4), color: leader ? .systemRed : .black, parent: head)
        HolidayArt.oval(CGRect(x: 8, y: 18, width: 2, height: 2), color: .black, parent: head)
        HolidayArt.oval(CGRect(x: -3, y: 21, width: 8, height: 4), color: HolidayArt.brown, parent: head)
        for side in 0..<2 {
            let x = CGFloat(side * 5)
            HolidayArt.line([CGPoint(x: x, y: 21), CGPoint(x: x - 3, y: 28), CGPoint(x: x - 1, y: 35)], color: HolidayArt.gold, width: 1.5, parent: head)
            HolidayArt.line([CGPoint(x: x - 3, y: 28), CGPoint(x: x - 8, y: 31), CGPoint(x: x - 8, y: 35)], color: HolidayArt.gold, width: 1.3, parent: head)
        }
        node.addChild(head)
    }

    func animate(_ time: CGFloat) {
        for (i, leg) in legs.enumerated() { leg.zRotation = 0.65 * sin(time * 7 + phase + CGFloat(i) * .pi / 1.6) }
        head.zRotation = 0.07 * sin(time * 3.5 + phase)
        tail.zRotation = 0.3 * sin(time * 5 + phase)
    }
}

@MainActor final class SantaFlight {
    let node = SKNode()
    let sleigh = SKNode()
    let santa = SKNode()
    let arm = SKNode()
    let hat = SKNode()
    let scarf = SKShapeNode()
    let reins = SKShapeNode()
    var reindeer: [FlyingReindeer] = []
    var cargo: [SKNode] = []
    let startedAt: CGFloat
    let duration: CGFloat
    let screenWidth: CGFloat
    let baseY: CGFloat
    let amplitude: CGFloat
    let phase = rnd(0, .pi * 2)
    var dropFractions: [CGFloat]
    let dropCargoIndices: [Int]
    var dropped = 0
    private(set) var progress: CGFloat = 0
    private(set) var verticalVelocity: CGFloat = 0
    private(set) var horizontalVelocity: CGFloat = 0

    init(size: CGSize, time: CGFloat) {
        startedAt = time
        screenWidth = size.width
        duration = (size.width + 540) / rnd(145, 190)
        let margin = min(115, size.height * 0.3)
        // Keep each flight's gentle oscillation inside its randomly chosen screen half.
        amplitude = min(rnd(22, 48), max(0, (size.height / 2 - margin) / 2.25))
        let low = margin + amplitude
        let high = max(low, size.height - margin - amplitude)
        if rnd(0, 1) < 0.8 {
            baseY = rnd(min(high, size.height / 2 + amplitude * 1.25), high)
        } else {
            baseY = rnd(low, max(low, size.height / 2 - amplitude * 1.25))
        }
        let count = Int.random(in: 1...2)
        dropCargoIndices = Array((0..<SantaPresent.colors.count).shuffled().prefix(count))
        dropFractions = (0..<count).map { i in count == 1 ? rnd(0.36, 0.70) : (i == 0 ? rnd(0.30, 0.45) : rnd(0.59, 0.76)) }
        node.zPosition = 30
        node.setScale(min(1, size.height / 400))
        node.addChild(sleigh)
        // Cargo at the rear of the sleigh, with bows and ribbons visible above its rim.
        for i in 0..<4 {
            let present = HolidayArt.present(size: CGSize(width: 18 + CGFloat(i % 2) * 3, height: 19), color: SantaPresent.colors[i])
            present.position = CGPoint(x: -33 + CGFloat(i % 2) * 19, y: 14 + CGFloat(i / 2) * 17)
            sleigh.addChild(present)
            cargo.append(present)
        }
        let hull = CGMutablePath()
        hull.move(to: CGPoint(x: -49, y: 19))
        hull.addQuadCurve(to: CGPoint(x: -35, y: -8), control: CGPoint(x: -49, y: -9))
        hull.addLine(to: CGPoint(x: 30, y: -8))
        hull.addQuadCurve(to: CGPoint(x: 46, y: 17), control: CGPoint(x: 48, y: -1))
        hull.addQuadCurve(to: CGPoint(x: 35, y: 24), control: CGPoint(x: 47, y: 29))
        hull.addLine(to: CGPoint(x: 27, y: 10))
        hull.addLine(to: CGPoint(x: -30, y: 10))
        hull.closeSubpath()
        let body = HolidayArt.shape(hull, color: HolidayArt.red, parent: sleigh, stroke: HolidayArt.gold, width: 1.4)
        body.zPosition = 2
        let runner = CGMutablePath()
        runner.move(to: CGPoint(x: -47, y: -17))
        runner.addQuadCurve(to: CGPoint(x: 46, y: -17), control: CGPoint(x: 5, y: -24))
        runner.addCurve(to: CGPoint(x: 47, y: -7), control1: CGPoint(x: 66, y: -15), control2: CGPoint(x: 58, y: -1))
        HolidayArt.shape(runner, color: .clear, parent: sleigh, stroke: HolidayArt.gold, width: 2.3)
        for x: CGFloat in [-29, 23] { HolidayArt.line([CGPoint(x: x, y: -7), CGPoint(x: x + 4, y: -18)], color: HolidayArt.gold, width: 2, parent: sleigh) }
        for x: CGFloat in [-18, 0, 18] { HolidayArt.oval(CGRect(x: x, y: -2, width: 3, height: 3), color: HolidayArt.gold, parent: body) }
        santa.position = CGPoint(x: 12, y: 12)
        sleigh.addChild(santa)
        HolidayArt.box(CGRect(x: 2, y: -3, width: 20, height: 7), color: NSColor(calibratedWhite: 0.12, alpha: 1), parent: santa)
        HolidayArt.oval(CGRect(x: -12, y: 0, width: 28, height: 30), color: HolidayArt.red, parent: santa)
        HolidayArt.box(CGRect(x: -12, y: 5, width: 28, height: 5), color: NSColor(calibratedWhite: 0.15, alpha: 1), parent: santa)
        HolidayArt.box(CGRect(x: 5, y: 5, width: 5, height: 5), color: HolidayArt.gold, parent: santa, radius: 0.5)
        HolidayArt.oval(CGRect(x: -7, y: 24, width: 22, height: 21), color: NSColor(calibratedRed: 0.96, green: 0.77, blue: 0.63, alpha: 1), parent: santa)
        HolidayArt.oval(CGRect(x: -9, y: 18, width: 22, height: 17), color: .white, parent: santa)
        HolidayArt.oval(CGRect(x: 4, y: 30, width: 12, height: 5), color: .white, parent: santa)
        HolidayArt.oval(CGRect(x: 11, y: 33, width: 7, height: 5), color: NSColor(calibratedRed: 0.97, green: 0.67, blue: 0.56, alpha: 1), parent: santa)
        HolidayArt.oval(CGRect(x: 10, y: 39, width: 2, height: 2), color: .black, parent: santa)
        hat.position = CGPoint(x: 3, y: 43)
        hat.zPosition = 0.6
        santa.addChild(hat)
        let hatPath = CGMutablePath()
        hatPath.move(to: CGPoint(x: -11, y: 0))
        hatPath.addQuadCurve(to: CGPoint(x: -13, y: 18), control: CGPoint(x: -1, y: 24))
        hatPath.addQuadCurve(to: CGPoint(x: 11, y: 0), control: CGPoint(x: 11, y: 19))
        hatPath.closeSubpath()
        HolidayArt.shape(hatPath, color: HolidayArt.red, parent: hat)
        HolidayArt.box(CGRect(x: -12, y: -2, width: 25, height: 5), color: .white, parent: hat)
        HolidayArt.oval(CGRect(x: -18, y: 13, width: 8, height: 8), color: .white, parent: hat)
        arm.position = CGPoint(x: 9, y: 22)
        arm.zPosition = 0.5
        santa.addChild(arm)
        HolidayArt.line([.zero, CGPoint(x: 10, y: -4), CGPoint(x: 20, y: 2)], color: HolidayArt.red, width: 7, parent: arm)
        HolidayArt.oval(CGRect(x: 15, y: -1, width: 8, height: 7), color: NSColor(calibratedWhite: 0.94, alpha: 1), parent: arm)
        scarf.strokeColor = HolidayArt.red
        scarf.lineWidth = 4
        scarf.lineCap = .round
        santa.addChild(scarf)
        reins.strokeColor = NSColor(calibratedRed: 0.39, green: 0.23, blue: 0.12, alpha: 1)
        reins.lineWidth = 1.1
        reins.zPosition = 4
        node.addChild(reins)
        for i in 0..<3 {
            let deer = FlyingReindeer(phase: CGFloat(i) * 1.8, leader: i == 2)
            node.addChild(deer.node)
            reindeer.append(deer)
        }
        animate(time: time)
    }

    func animate(time: CGFloat) {
        let age = max(0, time - startedAt)
        progress = age / duration
        let speed = (screenWidth + 540) / duration
        let y = baseY + amplitude * sin(age * 0.75 + phase) + amplitude * 0.25 * sin(age * 1.45 + phase)
        verticalVelocity = amplitude * 0.75 * cos(age * 0.75 + phase) + amplitude * 0.3625 * cos(age * 1.45 + phase)
        horizontalVelocity = speed
        node.position = CGPoint(x: -270 + speed * age, y: y)
        let pitch = atan2(verticalVelocity, speed)
        sleigh.zRotation = pitch * 0.55 + 0.025 * sin(age * 2.8)
        sleigh.position.y = 2 * sin(age * 3)
        santa.position.y = 12 + 1.3 * sin(age * 3 + 0.5)
        arm.zRotation = 0.08 * sin(age * 3.1) - pitch * 0.2
        hat.zRotation = 0.10 * sin(age * 2.4 + 1)
        for (i, gift) in cargo.enumerated() { gift.zRotation = 0.06 * sin(age * 2.6 + CGFloat(i)) }
        let cloth = CGMutablePath()
        cloth.move(to: CGPoint(x: -4, y: 24))
        cloth.addCurve(to: CGPoint(x: -27, y: 26 + 4 * sin(age * 5)), control1: CGPoint(x: -12, y: 27), control2: CGPoint(x: -18, y: 20 + 4 * cos(age * 4)))
        scarf.path = cloth
        let rope = CGMutablePath()
        let hand = node.convert(CGPoint(x: 20, y: 2), from: arm)
        for (i, deer) in reindeer.enumerated() {
            let offset = CGFloat(i)
            deer.node.position = CGPoint(x: 86 + offset * 65, y: 11 + offset * 8 + 5 * sin(age * 3.2 - offset * 0.8))
            deer.node.zRotation = pitch * 0.65 + 0.045 * sin(age * 3 + offset)
            deer.animate(age)
            let harness = node.convert(CGPoint(x: 5, y: 8), from: deer.node)
            for side in 0..<2 {
                let dy = CGFloat(side) * 2.5
                rope.move(to: CGPoint(x: hand.x, y: hand.y + dy))
                rope.addCurve(to: CGPoint(x: harness.x, y: harness.y + dy),
                    control1: CGPoint(x: hand.x + (harness.x - hand.x) * 0.35, y: hand.y - 9 + 4 * sin(age * 4 + offset) + dy),
                    control2: CGPoint(x: harness.x - 25, y: harness.y - 8 + 3 * cos(age * 4 - offset) + dy))
            }
        }
        reins.path = rope
    }

    func releasePresent() -> SantaPresent? {
        guard dropped < dropFractions.count, progress >= dropFractions[dropped] else { return nil }
        let cargoIndex = dropCargoIndices[dropped]
        let gift = cargo[cargoIndex]
        let point = node.parent?.convert(.zero, from: gift) ?? .zero
        gift.isHidden = true
        dropped += 1
        return SantaPresent(at: point, velocity: CGVector(dx: horizontalVelocity * 0.38, dy: verticalVelocity - 12),
                            size: CGSize(width: rnd(19, 25), height: rnd(19, 25)), color: SantaPresent.colors[cargoIndex])
    }
}

// MARK: - Growing window icicles

@MainActor func makeWetIceTexture() -> SKTexture {
    let image = NSImage(size: CGSize(width: 80, height: 48), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        ctx.translateBy(x: 40, y: 22)
        ctx.scaleBy(x: 1.8, y: 0.75)
        let colors = [CGColor(red: 0.90, green: 0.97, blue: 1, alpha: 0.45),
                      CGColor(red: 0.68, green: 0.88, blue: 0.98, alpha: 0.16),
                      CGColor(red: 0.70, green: 0.91, blue: 1, alpha: 0)] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.4, 1]) else { return false }
        ctx.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0,
                               endCenter: .zero, endRadius: 22, options: [])
        return true
    }
    return SKTexture(image: image)
}

@MainActor final class WindowIcicle {
    let windowID: Int
    let fraction: CGFloat
    let node = SKNode()
    let wet: SKSpriteNode
    let film = SKShapeNode()
    let body = SKShapeNode()
    let facet = SKShapeNode()
    let glint = SKShapeNode()
    let target = rnd(24, 60)
    let phase = rnd(0, .pi * 2)
    var age: CGFloat = 0
    var length: CGFloat = 0

    init(windowID: Int, fraction: CGFloat, texture: SKTexture) {
        self.windowID = windowID; self.fraction = fraction
        wet = SKSpriteNode(texture: texture)
        wet.size = CGSize(width: 33, height: 21)
        wet.position.y = 4
        wet.zPosition = -0.1
        node.addChild(wet)
        film.fillColor = NSColor(calibratedRed: 0.75, green: 0.92, blue: 1, alpha: 0.12)
        film.strokeColor = .clear
        node.addChild(film)
        body.fillColor = NSColor(calibratedRed: 0.65, green: 0.86, blue: 0.97, alpha: 0.38)
        body.strokeColor = NSColor(calibratedRed: 0.85, green: 0.96, blue: 1, alpha: 0.55)
        body.lineWidth = 0.6
        body.zPosition = 0.1
        node.addChild(body)
        facet.fillColor = NSColor(calibratedRed: 0.87, green: 0.97, blue: 1, alpha: 0.26)
        facet.strokeColor = .clear
        facet.zPosition = 0.2
        node.addChild(facet)
        glint.strokeColor = NSColor(calibratedWhite: 1, alpha: 0.7)
        glint.lineWidth = 0.65
        glint.lineCap = .round
        glint.zPosition = 0.3
        node.addChild(glint)
        node.zPosition = 8
        redraw(time: 0)
    }

    func grow(_ dt: CGFloat, amount: Int, time: CGFloat, maxLength: CGFloat = .greatestFiniteMagnitude) {
        age += dt
        // A wet patch forms first, then slowly freezes into a round-ended taper.
        let oldLength = length
        if age > 1.5 { length = min(target, max(0, maxLength), length + dt * (0.65 + CGFloat(amount) * 0.5)) }
        if length != oldLength || age <= 2.1 { redraw(time: time) }
        else { wet.alpha = 0.80 + 0.08 * sin(time * 1.2 + phase) }
    }

    func redraw(time: CGFloat) {
        let reveal = min(1, age / 2)
        wet.alpha = reveal * (0.80 + 0.08 * sin(time * 1.2 + phase))
        film.alpha = reveal
        film.path = CGPath(ellipseIn: CGRect(x: -8, y: -3, width: 16, height: 12), transform: nil)
        let width = min(5.5, 1.4 + length * 0.07)
        body.alpha = min(1, length / 4)
        facet.alpha = body.alpha
        glint.alpha = body.alpha
        let outline = CGMutablePath()
        outline.move(to: CGPoint(x: -width * 1.2, y: 5))
        outline.addCurve(to: CGPoint(x: -0.4, y: -length),
            control1: CGPoint(x: -width, y: 0), control2: CGPoint(x: -width * 0.45, y: -length * 0.7))
        outline.addQuadCurve(to: CGPoint(x: 0.7, y: -length), control: CGPoint(x: 0.1, y: -length - 1))
        outline.addCurve(to: CGPoint(x: width * 1.2, y: 5),
            control1: CGPoint(x: width * 0.5, y: -length * 0.6), control2: CGPoint(x: width, y: 0))
        outline.addQuadCurve(to: CGPoint(x: -width * 1.2, y: 5), control: CGPoint(x: 0, y: 8))
        outline.closeSubpath()
        body.path = outline
        let face = CGMutablePath()
        face.move(to: CGPoint(x: -width * 0.55, y: 4))
        face.addQuadCurve(to: CGPoint(x: 0, y: -length * 0.9), control: CGPoint(x: -width * 0.4, y: -length * 0.4))
        face.addQuadCurve(to: CGPoint(x: width * 0.35, y: 4), control: CGPoint(x: width * 0.15, y: -length * 0.25))
        face.closeSubpath()
        facet.path = face
        let shine = CGMutablePath()
        shine.move(to: CGPoint(x: -width * 0.8, y: 3))
        shine.addQuadCurve(to: CGPoint(x: -0.6, y: -length * 0.75), control: CGPoint(x: -width * 0.5, y: -length * 0.3))
        glint.path = shine
    }

    func hit(_ point: CGPoint) -> Bool {
        guard !node.isHidden, length >= 3, let path = body.path else { return false }
        let local = CGPoint(x: point.x - node.position.x, y: point.y - node.position.y)
        return path.contains(local) || path.copy(strokingWithWidth: 4, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(local)
    }
}

@MainActor final class IceShard {
    let node = SKShapeNode()
    let radius = rnd(2, 4)
    let lifetime = rnd(12, 22)
    let mass: CGFloat
    var velocity: CGVector
    var spin = rnd(-8, 8)
    var sourceWindowID: Int?
    var rimFraction: CGFloat = 0
    var meltSnow: CGFloat = 0
    weak var pile: Pile?
    var landed = false
    var thawed: CGFloat = 0

    init(at point: CGPoint, velocity: CGVector, mass: CGFloat) {
        self.mass = mass; self.velocity = velocity
        let shape = CGMutablePath()
        shape.move(to: CGPoint(x: -radius, y: 0))
        shape.addLine(to: CGPoint(x: radius * 0.2, y: radius * 1.5))
        shape.addLine(to: CGPoint(x: radius, y: -radius * 0.8))
        shape.closeSubpath()
        node.path = shape
        node.fillColor = NSColor(calibratedRed: 0.62, green: 0.84, blue: 0.96, alpha: 0.8)
        node.strokeColor = NSColor(calibratedWhite: 1, alpha: 0.9)
        node.lineWidth = 0.6
        node.zPosition = 26
        node.position = point
    }
    func drop(velocity: CGVector = .zero) {
        pile = nil
        landed = false
        self.velocity = velocity
        node.isHidden = false
        node.zPosition = 26
    }

}

// MARK: - Children playing in the snow

enum ChildAction {
    case idle, scooping, packing, windingUp, throwing, knockedOver, gettingUp, wiping, running, opening, celebrating
}

@MainActor final class PlayingChild {
    let windowID: Int
    let node = SKNode()
    let rig = SKNode()
    let head = SKNode()
    let leftArm = SKNode()
    let rightArm = SKNode()
    let leftLeg = SKNode()
    let rightLeg = SKNode()
    let scarf = SKShapeNode()
    let faceSnow = SKNode()
    let heldSnow = SKNode()
    var fraction: CGFloat
    var x: CGFloat = 0
    var y: CGFloat = 0
    var scale: CGFloat = 1
    var facing: CGFloat = 1
    var action: ChildAction = .idle
    var elapsed: CGFloat = 0
    var nextActionAt: CGFloat = 0
    var snowOnFace: CGFloat = 0
    var packedRadius: CGFloat = 3.7
    weak var target: PlayingChild?
    weak var gift: SantaPresent?
    let phase = rnd(0, .pi * 2)
    var watchingSanta = false

    init(windowID: Int, fraction: CGFloat, color: NSColor, skin: NSColor) {
        self.windowID = windowID; self.fraction = fraction
        node.zPosition = 15
        node.addChild(rig)
        let pants = NSColor(calibratedRed: 0.17, green: 0.22, blue: 0.31, alpha: 1)
        for (leg, x) in [(leftLeg, CGFloat(-4)), (rightLeg, CGFloat(4))] {
            leg.position = CGPoint(x: x, y: 10)
            HolidayArt.line([.zero, CGPoint(x: 0, y: -7)], color: pants, width: 4, parent: leg)
            HolidayArt.box(CGRect(x: -2.5, y: -10, width: 7, height: 4), color: NSColor(calibratedWhite: 0.16, alpha: 1), parent: leg)
            rig.addChild(leg)
        }
        HolidayArt.box(CGRect(x: -9, y: 10, width: 18, height: 17), color: color, parent: rig, radius: 5)
        HolidayArt.box(CGRect(x: -8, y: 10, width: 16, height: 3), color: color.blended(withFraction: 0.22, of: .black)!, parent: rig)
        for y: CGFloat in [14, 19, 24] {
            HolidayArt.oval(CGRect(x: 1, y: y, width: 1.6, height: 1.6), color: HolidayArt.gold, parent: rig)
        }
        head.position = CGPoint(x: 0, y: 32)
        head.zPosition = 1
        HolidayArt.oval(CGRect(x: -6.5, y: -6, width: 13, height: 13), color: skin, parent: head)
        HolidayArt.oval(CGRect(x: 4, y: -2, width: 4, height: 3), color: skin, parent: head)
        HolidayArt.oval(CGRect(x: 2.5, y: 1, width: 1.7, height: 1.7), color: .black, parent: head)
        HolidayArt.oval(CGRect(x: 1, y: -3, width: 3, height: 2), color: NSColor(calibratedRed: 0.94, green: 0.48, blue: 0.46, alpha: 0.7), parent: head)
        let hatColor = color.blended(withFraction: 0.25, of: .white)!
        HolidayArt.oval(CGRect(x: -7, y: 2, width: 14, height: 8), color: hatColor, parent: head)
        HolidayArt.box(CGRect(x: -7.5, y: 2, width: 15, height: 3), color: .white, parent: head, radius: 1)
        HolidayArt.oval(CGRect(x: -4, y: 8, width: 5, height: 5), color: .white, parent: head)
        for (arm, x) in [(leftArm, CGFloat(-7)), (rightArm, CGFloat(7))] {
            arm.position = CGPoint(x: x, y: 24)
            arm.zPosition = 3.5
            HolidayArt.line([.zero, CGPoint(x: 0, y: -9)], color: color, width: 5, parent: arm)
            HolidayArt.oval(CGRect(x: -2.5, y: -13, width: 5, height: 6), color: HolidayArt.gold, parent: arm)
            rig.addChild(arm)
        }
        rig.addChild(head)
        scarf.strokeColor = HolidayArt.gold
        scarf.lineWidth = 3
        scarf.lineCap = .round
        scarf.zPosition = 1.3
        rig.addChild(scarf)
        faceSnow.zPosition = 2
        for (x, y, w, h): (CGFloat, CGFloat, CGFloat, CGFloat) in [(-4,-3,7,5),(0,-1,6,5),(-2,2,5,3)] {
            HolidayArt.oval(CGRect(x: x, y: y, width: w, height: h), color: .white, parent: faceSnow)
        }
        head.addChild(faceSnow)
        heldSnow.zPosition = 4
        HolidayArt.oval(CGRect(x: -4, y: -3, width: 8, height: 6), color: .white, parent: heldSnow)
        HolidayArt.oval(CGRect(x: -2, y: -3.5, width: 5, height: 3), color: NSColor(calibratedRed: 0.78, green: 0.85, blue: 0.95, alpha: 1), parent: heldSnow)
        rig.addChild(heldSnow)
        pose(time: 0, santa: nil)
    }

    var headPoint: CGPoint { CGPoint(x: x + facing * 2 * scale, y: y + 32 * scale) }
    var canBeTarget: Bool {
        !node.isHidden && action != .knockedOver && action != .gettingUp && action != .wiping && action != .running && action != .opening
    }

    func begin(_ action: ChildAction) { self.action = action; elapsed = 0 }

    func hit() {
        snowOnFace = 1
        target = nil
        begin(.knockedOver)
    }

    func pose(time: CGFloat, santa: CGPoint?) {
        node.position = CGPoint(x: x, y: y)
        node.setScale(scale)
        rig.xScale = facing
        rig.yScale = 1
        rig.zRotation = 0
        rig.position = .zero
        leftArm.zRotation = -0.12
        rightArm.zRotation = 0.12
        leftLeg.zRotation = 0
        rightLeg.zRotation = 0
        leftLeg.position.y = 10; rightLeg.position.y = 10
        leftArm.position.y = 24; rightArm.position.y = 24
        head.zRotation = 0
        heldSnow.isHidden = true
        heldSnow.position = CGPoint(x: 10, y: 16)
        heldSnow.setScale(1)
        switch action {
        case .idle:
            rig.position.y = 0.4 * sin(time * 2 + phase)
        case .scooping:
            let bend = sin(min(1, elapsed / 0.9) * .pi)
            rig.position.y = -6 * bend
            head.position.y = 32 - 3 * bend
            leftArm.position.y -= 7 * bend; rightArm.position.y -= 7 * bend
            leftLeg.position.y += 6 * bend; rightLeg.position.y += 6 * bend
            leftLeg.zRotation = -0.4 * bend; rightLeg.zRotation = 0.4 * bend
            rightArm.zRotation = -0.5 * bend
            leftArm.zRotation = 0.5 * bend
            heldSnow.isHidden = elapsed < 0.55
            heldSnow.position = CGPoint(x: 3, y: 8)
            heldSnow.setScale(max(0.3, elapsed / 0.9))
        case .packing:
            leftArm.zRotation = 0.95 + 0.15 * sin(elapsed * 18)
            rightArm.zRotation = -0.5 - 0.15 * sin(elapsed * 18)
            heldSnow.isHidden = false
            heldSnow.position = CGPoint(x: 3, y: 20)
            heldSnow.xScale = 0.8 + 0.15 * sin(elapsed * 18)
            heldSnow.yScale = 1.1 - 0.1 * sin(elapsed * 18)
        case .windingUp:
            rightArm.zRotation = -2.2 * min(1, elapsed / 0.45)
            leftArm.zRotation = 0.4
            heldSnow.isHidden = false
            heldSnow.position = CGPoint(x: -2, y: 32)
            rig.zRotation = facing * 0.1 * min(1, elapsed / 0.45)
        case .throwing:
            rightArm.zRotation = 1.8 * (1 - min(1, elapsed / 0.45))
            rig.zRotation = -facing * 0.12 * sin(min(1, elapsed / 0.45) * .pi)
        case .knockedOver:
            rig.zRotation = -facing * .pi / 2 * min(1, elapsed / 0.4)
            rig.position.y = 9 * min(1, elapsed / 0.4)
            leftArm.zRotation = -0.9; rightArm.zRotation = 0.9
        case .gettingUp:
            rig.zRotation = -facing * .pi / 2 * (1 - min(1, elapsed / 0.8))
            rig.position.y = 9 * (1 - min(1, elapsed / 0.8))
            rightArm.zRotation = -0.6
        case .wiping:
            leftArm.zRotation = 2.65 + 0.3 * sin(elapsed * 13)
            rightArm.zRotation = -2.65 - 0.3 * sin(elapsed * 13)
        case .running:
            let stride = sin(time * 13)
            leftLeg.zRotation = stride * 0.65; rightLeg.zRotation = -stride * 0.65
            leftArm.zRotation = -stride * 0.7; rightArm.zRotation = stride * 0.7
            rig.position.y = abs(stride) * 1.5
        case .opening:
            rig.position.y = -4
            leftLeg.position.y = 14; rightLeg.position.y = 14
            leftArm.zRotation = 1.1 + 0.15 * sin(elapsed * 9)
            rightArm.zRotation = 1.5 + 0.15 * cos(elapsed * 9)
        case .celebrating:
            leftArm.zRotation = -2.7; rightArm.zRotation = 2.7
            rig.position.y = max(0, sin(elapsed * 8)) * 3
        }
        if action != .scooping { head.position.y = 32 }
        if let santa = santa {
            let direction: CGFloat = santa.x >= x ? 1 : -1
            rig.xScale = direction
            head.zRotation = min(0.35, max(-0.3, atan2(santa.y - headPoint.y, abs(santa.x - x) + 1) * 0.35))
            heldSnow.isHidden = action != .packing && action != .windingUp
            heldSnow.position = CGPoint(x: -8, y: 14)
            if action != .knockedOver && action != .gettingUp && action != .wiping {
                rig.position.y = 0
                leftLeg.zRotation = 0; rightLeg.zRotation = 0
                rightArm.zRotation = 2.5 + 0.15 * sin(time * 3 + phase)
                leftArm.zRotation = -0.15
            }
        }
        faceSnow.alpha = snowOnFace
        let cloth = CGMutablePath()
        cloth.move(to: CGPoint(x: -7, y: 27))
        cloth.addQuadCurve(to: CGPoint(x: -15, y: 24 + 1.5 * sin(time * 4 + phase)), control: CGPoint(x: -13, y: 28))
        scarf.path = cloth
    }
}

@MainActor final class ChildSnowball {
    static let gravity: CGFloat = 420
    let ball: Snowball
    let start: CGPoint
    let velocity: CGVector
    let intendedHit: Bool
    weak var target: PlayingChild?
    let sourceWindowID: Int
    var age: CGFloat = 0
    let flightTime: CGFloat

    init(from start: CGPoint, to destination: CGPoint, target: PlayingChild, sourceWindowID: Int,
         intendedHit: Bool, radius: CGFloat, ceiling: CGFloat = .greatestFiniteMagnitude, body: SKTexture, specks: SKTexture) {
        self.start = start; self.target = target; self.sourceWindowID = sourceWindowID
        self.intendedHit = intendedHit
        let desiredPeak = max(start.y, destination.y) + max(35, min(110, abs(destination.x - start.x) * 0.18))
        let peak = min(desiredPeak, max(max(start.y, destination.y) + 8, ceiling - 8))
        let up = sqrt(2 * (peak - start.y) / Self.gravity)
        let down = sqrt(2 * (peak - destination.y) / Self.gravity)
        flightTime = up + down
        velocity = CGVector(dx: (destination.x - start.x) / flightTime, dy: Self.gravity * up)
        ball = Snowball(body: body, specks: specks)
        ball.r = radius
        ball.x = start.x; ball.y = start.y
        ball.node.zPosition = 22
        ball.layout()
    }

    func position(at time: CGFloat) -> CGPoint {
        CGPoint(x: start.x + velocity.dx * time,
                y: start.y + velocity.dy * time - 0.5 * Self.gravity * time * time)
    }

    func step(_ dt: CGFloat) {
        age += dt
        let point = position(at: age)
        ball.x = point.x; ball.y = point.y
        ball.vel = CGVector(dx: velocity.dx, dy: velocity.dy - Self.gravity * age)
        ball.specks.zRotation -= velocity.dx * dt / max(1, ball.r)
        ball.node.xScale = 1 + 0.04 * sin(age * 15)
        ball.node.yScale = 1 - 0.04 * sin(age * 15)
        ball.layout()
    }
}

// MARK: - Scene

final class SnowScene: SKScene {
    var childrenOn = UserDefaults.standard.bool(forKey: "childrenPlaying")
    var playingChildren: [PlayingChild] = []
    var childSnowballs: [ChildSnowball] = []
    var nextChildAt: CGFloat = 0.3
    var icicleAmount = max(0, min(3, UserDefaults.standard.integer(forKey: "icicleAmount")))
    var icicles: [WindowIcicle] = []
    var iceShards: [IceShard] = []
    var iceRims: [Int: Pile] = [:]
    var wetIceTexture: SKTexture?
    var nextIceAt: CGFloat = 3
    var flakes: [Flake] = []
    var pool: [Flake] = []
    var piles: [Int: Pile] = [:]                 // window number -> snow on top of it
    var lastRect: [Int: CGRect] = [:]
    var order: [(id: Int, rect: CGRect)] = []    // windows from front to back
    var ground: Pile?
    var tex: SKTexture?
    var lastT: TimeInterval = 0
    var pollAcc: CGFloat = 0
    private var activityMouse = NSEvent.mouseLocation
    private var interactiveUntil: CGFloat = 0
    private var cadenceAcc: CGFloat = 1
    private(set) var windowSnapshotRevision: UInt64 = 0
    private var occlusionNeedsRefresh = false
    var t: CGFloat = 0
    let myPID = getpid()
    let world = SKNode()
    lazy var dockTracker = DockTracker()
    var dockPile: Pile?
    var dockRect: CGRect?
    var dockAcc: CGFloat = 1
    var lastDockStatus = ""
    var lights: [Int: LightString] = [:]
    var lightsOn = UserDefaults.standard.bool(forKey: "fairyLights")   // off by default, remembered between launches
    var santaOn = UserDefaults.standard.bool(forKey: "santaFlights")
    var flight: SantaFlight?
    var presents: [SantaPresent] = []
    var nextSantaAt: CGFloat = 10
    var lastSantaAt: CGFloat = -.greatestFiniteMagnitude
    var trees: [ChristmasTree] = []
    var dragTree: ChristmasTree?
    var balls: [Snowball] = []
    weak var activeBall: Snowball?
    var lastMouse = NSEvent.mouseLocation
    var ballTex: SKTexture?
    var dragBall: Snowball?
    var dragTarget = CGPoint.zero
    var dragOffset = CGPoint.zero
    var dragVel = CGVector.zero
    var speckTex: SKTexture?
    static let dockID = -2

    override func didMove(to view: SKView) {
        backgroundColor = .clear
        tex = makeFlakeTexture()
        ballTex = makeSnowballTexture()
        speckTex = makeSpeckTexture()
        addChild(world)
        resetGround()
        if santaOn { nextSantaAt = t + rnd(10, 25) }
        for _ in 0..<Cfg.targetFlakes { spawnFlake(y: rnd(0, size.height)) }
    }

    override func didChangeSize(_ oldSize: CGSize) {
        guard tex != nil else { return }
        resetGround()
    }

    func resetGround() {
        for b in balls where b.pile === ground { b.drop(vel: .zero) }
        for tree in trees where tree.pile === ground { tree.drop() }
        for gift in presents where gift.pile === ground { gift.drop() }
        for shard in iceShards where shard.pile === ground { shard.drop() }
        ground?.remove()
        ground = Pile(minX: 0, topY: 0, width: size.width, maxH: Cfg.groundPileMax, parent: world)
        occlusionNeedsRefresh = true
    }

    func clearAll() {
        clearChildren()
        nextChildAt = t + 2
        for p in piles.values { p.clear(); p.redraw() }
        dockPile?.clear()
        dockPile?.redraw()
        ground?.clear()
        ground?.redraw()
        for b in balls { b.node.removeFromParent() }
        balls.removeAll()
        dragBall = nil
        dragTree = nil
        for tree in trees { tree.crop.removeFromParent() }
        trees.removeAll()
        for gift in presents { gift.crop.removeFromParent() }
        presents.removeAll()
        for icicle in icicles { icicle.node.removeFromParent() }
        for shard in iceShards { shard.node.removeFromParent() }
        icicles.removeAll(); iceShards.removeAll()
        for rim in iceRims.values { rim.remove() }
        iceRims.removeAll()
        nextIceAt = t + rnd(2, 5)
    }

    // MARK: Flake pool

    func obtain() -> Flake {
        let f = pool.popLast() ?? Flake(texture: tex!)
        world.addChild(f.node)
        flakes.append(f)
        return f
    }

    func recycle(at i: Int) {
        let f = flakes[i]
        f.node.removeFromParent()
        flakes.swapAt(i, flakes.count - 1)
        flakes.removeLast()
        pool.append(f)
    }

    func spawnFlake(y: CGFloat? = nil) {
        let f = obtain()
        let r = CGFloat.random(in: 0...1)
        let li = r < 0.40 ? 0 : (r < 0.68 ? 1 : 2)   // 40% far, 28% middle, 32% near
        let L = layers[li]
        f.inFront = Cfg.flakesInFront && li == 0 && CGFloat.random(in: 0...1) < Cfg.inFrontFraction
        f.isClump = false
        f.ignoreID = -1
        f.size = CGFloat.random(in: L.size)
        f.vel = CGVector(dx: 0, dy: -CGFloat.random(in: L.speed) * Cfg.fallSpeed)
        f.swayAmp = CGFloat.random(in: L.sway)
        f.swayFreq = rnd(0.6, 1.6)
        f.phase = rnd(0, 6.28)
        f.windFactor = L.wind
        f.node.alpha = CGFloat.random(in: L.alpha)
        f.node.size = CGSize(width: f.size * 2.2, height: f.size * 2.2)
        f.node.zPosition = L.z
        f.node.position = CGPoint(x: rnd(-40, size.width + 40), y: y ?? size.height + rnd(2, 30))
    }

    func spawnClump(at p: CGPoint, vel: CGVector, sourceID: Int) {
        let f = obtain()
        f.isClump = true
        f.inFront = false
        f.size = rnd(2.5, 5)
        f.vel = vel
        f.ignoreID = sourceID
        f.ignoreUntil = t + 0.35
        f.node.alpha = 0.95
        f.node.size = CGSize(width: f.size * 2.2, height: f.size * 2.2)
        f.node.zPosition = 6
        f.node.position = p
    }

    // Turn a pile into falling clumps; vel is the window's velocity, so faster drags fling snow farther
    func release(_ p: Pile, vel: CGVector, id: Int) {
        let fling = CGVector(dx: max(-900, min(900, vel.dx * 0.5)),
                             dy: max(-300, min(500, vel.dy * 0.4)))
        // Snowballs sitting on this surface get flung off too
        for b in balls where b.pile === p {
            b.drop(vel: CGVector(dx: fling.dx + rnd(-30, 30), dy: fling.dy + rnd(20, 80)))
        }
        for tree in trees where tree.pile === p { tree.drop(fling) }
        for gift in presents where gift.pile === p { gift.drop(velocity: fling) }
        for shard in iceShards where shard.pile === p { shard.drop(velocity: fling) }
        let total = p.total
        guard total > 0.5 else { p.clear(); return }
        let budget = CGFloat(max(0, Cfg.maxClumps - flakes.count + Cfg.targetFlakes))
        let k = min(1, budget / max(1, total / 3.5))
        for c in 0..<p.count where p.h[c] > 0.6 {
            var amount = p.h[c] / 3.5 * k
            while amount > 0 {
                if amount < 1 && CGFloat.random(in: 0...1) > amount { break }
                spawnClump(at: CGPoint(x: p.colX(c) + rnd(-1.5, 1.5), y: p.topY + rnd(0, p.h[c])),
                           vel: CGVector(dx: fling.dx + rnd(-40, 40), dy: fling.dy + rnd(10, 80)),
                           sourceID: id)
                amount -= 1
            }
        }
        p.clear()
    }

    // MARK: Per-frame update

    override func update(_ currentTime: TimeInterval) {
        if lastT == 0 { lastT = currentTime }
        let dt = CGFloat(min(currentTime - lastT, 1.0 / 10.0))
        lastT = currentTime
        t += dt
        let mouse = NSEvent.mouseLocation
        if mouse != activityMouse { activityMouse = mouse; interactiveUntil = t + 0.35; cadenceAcc = 1 }
        cadenceAcc += dt
        if cadenceAcc >= 0.5 {
            if let view = view {
                let rate = desiredFrameRate
                if view.preferredFramesPerSecond != rate { view.preferredFramesPerSecond = rate }
            }
            cadenceAcc = 0
        }
        pollAcc += dt
        let pollInterval = t < interactiveUntil || dragBall != nil || dragTree != nil ? Cfg.pollInterval : 0.1
        if Double(pollAcc) >= pollInterval {
            pollWindows(dt: pollAcc)
            pollAcc = 0
        }
        stepFlakes(dt)
        updateMouseCapture()
        if let tree = dragTree {
            tree.x = min(size.width - ChristmasTree.halfWidth, max(ChristmasTree.halfWidth, dragTarget.x + dragOffset.x))
            tree.y = max(0, dragTarget.y + dragOffset.y)
        } else if let b = dragBall { stepDrag(b, dt) } else { updateRolling() }
        stepTrees(dt)
        stepBalls(dt)
        stepSanta(dt)
        stepIce(dt)
        stepChildren(dt)
        redrawPiles()
        if lightsOn {
            if lights.values.contains(where: { $0.animating(t) }) { updateLights() }   // smooth swing, every frame
            for s in lights.values {
                for (i, b) in s.bulbs.enumerated() { b.twinkle(t, reveal: s.reveal(i, t)) }
            }
        }
    }

    var desiredFrameRate: Int {
        if dragBall != nil || dragTree != nil { return 60 }
        if t < interactiveUntil { return ballAt(activityMouse) != nil || activeBall != nil ? 60 : 30 }
        let animated = Cfg.targetFlakes > 0 || !flakes.isEmpty || flight != nil ||
            !childSnowballs.isEmpty || playingChildren.contains { !$0.node.isHidden } || !iceShards.isEmpty ||
            icicles.contains { !$0.node.isHidden } ||
            (lightsOn && lights.values.contains { $0.bulbs.contains { !$0.core.isHidden } }) ||
            trees.contains { (!$0.crop.isHidden && $0.lightsOn) || $0.falling } ||
            balls.contains { $0.falling } || presents.contains { $0.falling || (!$0.crop.isHidden && t - $0.settledAt < 1) }
        return animated ? 30 : 15
    }

    func setSnowAmount(_ count: Int) {
        Cfg.targetFlakes = max(0, count)
        UserDefaults.standard.set(Cfg.targetFlakes, forKey: "snowAmount")
        let ambient = flakes.indices.filter { !flakes[$0].isClump }
        for index in ambient.dropFirst(Cfg.targetFlakes).reversed() { recycle(at: index) }
        cadenceAcc = 1
    }

    func redrawPiles() {
        for pile in piles.values where pile.dirty { pile.redraw() }
        if let dock = dockPile, dock.dirty { dock.redraw() }
        if let ground = ground, ground.dirty { ground.redraw() }
    }

    // MARK: Snowball fights

    func setChildren(_ enabled: Bool) {
        childrenOn = enabled
        UserDefaults.standard.set(enabled, forKey: "childrenPlaying")
        nextChildAt = t + 0.3
        if !enabled { clearChildren() }
    }

    func clearChildren() {
        for child in playingChildren {
            child.node.removeFromParent()
            if let gift = child.gift, !gift.opened { gift.claimedBy = nil; gift.animateOpening(0) }
        }
        for shot in childSnowballs { shot.ball.node.removeFromParent() }
        playingChildren.removeAll(); childSnowballs.removeAll()
    }

    func childSpotFree(windowID: Int, x: CGFloat) -> Bool {
        guard let pile = piles[windowID] else { return false }
        return !playingChildren.contains { $0.windowID == windowID && abs($0.x - x) < 60 } &&
            !trees.contains { $0.pile === pile && abs($0.x - x) < 42 } &&
            !balls.contains { $0.pile === pile && abs($0.x - x) < $0.r + 18 } &&
            !presents.contains { $0.pile === pile && abs($0.x - x) < 30 }
    }

    @discardableResult func spawnChild() -> PlayingChild? {
        guard playingChildren.count < 10 else { return nil }
        let candidates = order.enumerated().filter { _, item in
            guard let pile = piles[item.id] else { return false }
            return pile.total > 6 && item.rect.maxY > 0 && item.rect.maxY < size.height - 20 &&
                playingChildren.filter { $0.windowID == item.id }.count < 3
        }.shuffled()
        for (index, item) in candidates {
            guard let pile = piles[item.id] else { continue }
            let positions = (0..<pile.count).filter { c in
                let x = pile.colX(c)
                return pile.h[c] > 0.5 && !pile.occ[c] && x > max(20, pile.minX + 22) &&
                    x < min(size.width - 20, pile.minX + pile.width - 22) &&
                    !order.prefix(index).contains(where: { $0.rect.contains(CGPoint(x: x, y: pile.topY + 20)) }) &&
                    childSpotFree(windowID: item.id, x: x)
            }
            guard let c = positions.randomElement() else { continue }
            let coats = [HolidayArt.red, NSColor(calibratedRed: 0.12, green: 0.48, blue: 0.58, alpha: 1),
                         NSColor(calibratedRed: 0.46, green: 0.29, blue: 0.65, alpha: 1),
                         NSColor(calibratedRed: 0.20, green: 0.43, blue: 0.28, alpha: 1)]
            let skins = [NSColor(calibratedRed: 0.96, green: 0.77, blue: 0.63, alpha: 1),
                         NSColor(calibratedRed: 0.66, green: 0.43, blue: 0.29, alpha: 1),
                         NSColor(calibratedRed: 0.39, green: 0.25, blue: 0.19, alpha: 1)]
            let child = PlayingChild(windowID: item.id, fraction: (pile.colX(c) - pile.minX) / pile.width,
                                     color: coats.randomElement()!, skin: skins.randomElement()!)
            child.x = pile.colX(c); child.y = pile.surface(c)
            child.scale = min(1, max(0.55, (size.height - child.y - 4) / 46))
            child.nextActionAt = t + rnd(0.5, 2.5)
            child.pose(time: t, santa: nil)
            playingChildren.append(child)
            world.addChild(child.node)
            return child
        }
        return nil
    }

    /// Scoop real surface snow; no snowball is created when the local pile is empty.
    func scoopSnow(for child: PlayingChild) -> Bool {
        guard let pile = piles[child.windowID], let center = pile.col(at: child.x) else { return false }
        let columns = max(0, center - 4)...min(pile.count - 1, center + 4)
        let available = columns.reduce(CGFloat(0)) { $0 + (pile.occ[$1] ? 0 : pile.h[$1]) }
        let radius = 3.7 * child.scale
        let required = CGFloat.pi * radius * radius * 0.7 / Cfg.colW
        guard available >= required else { return false }
        for c in columns where !pile.occ[c] { pile.h[c] -= required * pile.h[c] / available }
        pile.dirty = true
        child.packedRadius = radius
        return true
    }

    func opponent(for child: PlayingChild) -> PlayingChild? {
        let candidates = playingChildren.filter { $0 !== child && $0.canBeTarget && abs($0.x - child.x) > 35 }
        let across = candidates.filter { $0.windowID != child.windowID }
        return (!across.isEmpty && rnd(0, 1) < 0.65 ? across : candidates).randomElement()
    }

    func throwSnowball(from child: PlayingChild, hitDraw: CGFloat = rnd(0, 1)) {
        guard let target = child.target, target.canBeTarget, let pile = piles[target.windowID],
              let body = ballTex, let specks = speckTex else { return }
        let hit = hitDraw < 0.2
        let aim: CGPoint
        if hit { aim = target.headPoint }
        else {
            let side: CGFloat = Bool.random() ? 1 : -1
            let x = min(pile.minX + pile.width - 10, max(pile.minX + 10, target.x + side * rnd(23, 38)))
            let c = pile.col(at: x)!
            aim = CGPoint(x: x, y: pile.surface(c) + child.packedRadius)
        }
        let start = CGPoint(x: child.x + child.facing * 17 * child.scale, y: child.y + 27 * child.scale)
        let shot = ChildSnowball(from: start, to: aim, target: target, sourceWindowID: child.windowID,
                                 intendedHit: hit, radius: child.packedRadius, ceiling: size.height, body: body, specks: specks)
        childSnowballs.append(shot)
        world.addChild(shot.ball.node)
    }

    /// Exactly one 50% decision per landing; only playingChildren on this window can claim the gift.
    func considerGiftForChildren(_ gift: SantaPresent, draw: CGFloat = rnd(0, 1)) {
        guard childrenOn, !gift.falling, !gift.opened, !gift.checkedForChildren else { return }
        gift.checkedForChildren = true
        guard draw < 0.5, let surface = gift.pile,
              let child = playingChildren.filter({ child in
                  piles[child.windowID] === surface && child.canBeTarget && child.gift == nil
              }).min(by: { abs($0.x - gift.x) < abs($1.x - gift.x) }) else { return }
        child.gift = gift
        gift.claimedBy = child
        child.target = nil
        child.begin(.running)
    }

    func santaForChildren() -> CGPoint? {
        guard let flight = flight,
              flight.node.calculateAccumulatedFrame().intersects(CGRect(origin: .zero, size: size)) else { return nil }
        return flight.node.convert(CGPoint(x: 15, y: 40), to: world)
    }

    func stepChildren(_ dt: CGFloat) {
        guard childrenOn else { return }
        playingChildren.removeAll { child in
            guard piles[child.windowID] != nil else {
                child.node.removeFromParent()
                child.gift?.claimedBy = nil
                return true
            }
            return false
        }
        if t >= nextChildAt {
            spawnChild()
            nextChildAt = t + rnd(1.5, 3.5)
        }
        let santa = santaForChildren()
        for child in playingChildren {
            guard let pile = piles[child.windowID] else { continue }
            child.x = pile.minX + child.fraction * pile.width
            guard let c = pile.col(at: child.x) else { child.node.isHidden = true; continue }
            let index = order.firstIndex { $0.id == child.windowID } ?? 0
            child.y = pile.surface(c)
            child.node.isHidden = pile.occ[c] || order.prefix(index).contains { $0.rect.contains(child.headPoint) }
            child.watchingSanta = santa != nil
            let recovery = child.action == .knockedOver || child.action == .gettingUp || child.action == .wiping
            if santa != nil && !recovery {
                child.pose(time: t, santa: santa)
                continue
            }
            if child.node.isHidden { continue }
            child.elapsed += dt
            switch child.action {
            case .idle:
                if t >= child.nextActionAt, let target = opponent(for: child) {
                    child.target = target
                    child.facing = target.x >= child.x ? 1 : -1
                    child.begin(.scooping)
                }
            case .scooping:
                if child.elapsed >= 0.9 {
                    if scoopSnow(for: child) { child.begin(.packing) }
                    else { child.begin(.idle); child.nextActionAt = t + rnd(1, 3) }
                }
            case .packing:
                if child.elapsed >= 0.65 { child.begin(.windingUp) }
            case .windingUp:
                if child.elapsed >= 0.45 { throwSnowball(from: child); child.begin(.throwing) }
            case .throwing:
                if child.elapsed >= 0.45 { child.begin(.idle); child.nextActionAt = t + rnd(2, 5) }
            case .knockedOver:
                if child.elapsed >= 0.8 { child.begin(.gettingUp) }
            case .gettingUp:
                if child.elapsed >= 0.8 { child.begin(.wiping) }
            case .wiping:
                child.snowOnFace = max(0, 1 - max(0, child.elapsed - 0.3) / 1.2)
                if child.elapsed >= 1.5 { child.snowOnFace = 0; child.begin(.idle); child.nextActionAt = t + 1 }
            case .running, .opening:
                guard let gift = child.gift, !gift.falling, !gift.opened, gift.pile === pile,
                      presents.contains(where: { $0 === gift }) else {
                    child.gift?.claimedBy = nil; child.gift = nil; child.begin(.idle); continue
                }
                if child.action == .running {
                    let side: CGFloat = child.x <= gift.x ? -1 : 1
                    let goal = min(pile.minX + pile.width - 16, max(pile.minX + 16, gift.x + side * 15))
                    let distance = goal - child.x
                    child.facing = gift.x >= child.x ? 1 : -1
                    let movement = min(abs(distance), dt * 52) * (distance >= 0 ? 1 : -1)
                    child.x += movement
                    child.fraction = (child.x - pile.minX) / pile.width
                    if abs(distance) < 2 { child.begin(.opening) }
                } else {
                    gift.animateOpening(child.elapsed / 1.6)
                    if gift.opened { child.gift = nil; child.begin(.celebrating) }
                }
            case .celebrating:
                if child.elapsed >= 0.9 { child.begin(.idle); child.nextActionAt = t + 1 }
            }
            child.pose(time: t, santa: santa)
        }
        stepChildSnowballs(dt)
    }

    func segmentDistance(_ point: CGPoint, from a: CGPoint, to b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        let fraction = lengthSquared > 0 ? min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared)) : 0
        return hypot(point.x - a.x - fraction * dx, point.y - a.y - fraction * dy)
    }

    func stepChildSnowballs(_ dt: CGFloat) {
        childSnowballs.removeAll { shot in
            let previous = CGPoint(x: shot.ball.x, y: shot.ball.y)
            shot.step(dt)
            let current = CGPoint(x: shot.ball.x, y: shot.ball.y)
            var surface: Pile?
            if shot.intendedHit, let target = shot.target, target.canBeTarget,
               playingChildren.contains(where: { $0 === target }),
               segmentDistance(target.headPoint, from: previous, to: current) <= 6 * target.scale + shot.ball.r {
                target.hit()
                surface = piles[target.windowID]
            } else if shot.ball.vel.dy < 0 {
                surface = iceLandingSurface(x: current.x, from: previous.y - shot.ball.r, to: current.y - shot.ball.r)
            }
            if let surface = surface {
                splat(shot.ball, on: surface)
                shot.ball.node.removeFromParent()
                return true
            }
            if shot.age > 10 || current.y < -40 || current.x < -80 || current.x > size.width + 80 {
                shot.ball.node.removeFromParent(); return true
            }
            return false
        }
    }

    // MARK: Icicle controls and physics

    func setIcicleAmount(_ amount: Int) {
        icicleAmount = max(0, min(3, amount))
        UserDefaults.standard.set(icicleAmount, forKey: "icicleAmount")
        nextIceAt = t + rnd(2, 5)
        if icicleAmount == 0 {
            for icicle in icicles { icicle.node.removeFromParent() }
            icicles.removeAll()
        }
    }

    func icicleAt(_ point: CGPoint) -> WindowIcicle? {
        icicles.reversed().first { icicle in
            guard icicle.hit(point), let index = order.firstIndex(where: { $0.id == icicle.windowID }) else { return false }
            return !icePointHidden(point, windowIndex: index)
        }
    }

    func shatterIcicle(_ icicle: WindowIcicle) {
        let count = max(3, min(14, Int(icicle.length / 4)))
        for index in 0..<count where iceShards.count < 180 {
            let position = CGPoint(x: icicle.node.position.x + rnd(-2, 2),
                y: icicle.node.position.y - icicle.length * CGFloat(index) / CGFloat(count))
            let shard = IceShard(at: position, velocity: CGVector(dx: rnd(-80, 80), dy: rnd(10, 65)),
                                 mass: max(2, icicle.length * 0.5) / CGFloat(count))
            shard.sourceWindowID = icicle.windowID
            world.addChild(shard.node)
            iceShards.append(shard)
        }
        icicle.node.removeFromParent()
        icicles.removeAll { $0 === icicle }
    }

    func icePointHidden(_ point: CGPoint, windowIndex: Int) -> Bool {
        point.x < 0 || point.x > size.width || point.y < 0 || point.y > size.height ||
            order.prefix(windowIndex).contains { $0.rect.contains(point) }
    }

    func iceLandingSurface(x: CGFloat, from: CGFloat, to: CGFloat, sourceWindowID: Int? = nil) -> Pile? {
        var surfaces = piles.filter { $0.key != sourceWindowID }.map { $0.value } + [dockPile, ground].compactMap { $0 }
        if let source = sourceWindowID, let rim = iceRims[source] { surfaces.append(rim) }
        return surfaces.filter { pile in
            guard let c = pile.col(at: x), pile === ground || !pile.occ[c] else { return false }
            return from >= pile.surface(c) - 0.01 && to <= pile.surface(c)
        }.max { a, b in a.surface(a.col(at: x)!) < b.surface(b.col(at: x)!) }
    }

    func updateIceRims() {
        for shard in iceShards {
            guard let id = shard.sourceWindowID, iceRims[id] == nil,
                  let item = order.first(where: { $0.id == id }) else { continue }
            iceRims[id] = Pile(minX: item.rect.minX, topY: item.rect.minY + 2,
                               width: item.rect.width, maxH: 5, parent: world)
        }
        for id in Array(iceRims.keys) {
            guard let rim = iceRims[id] else { continue }
            guard let index = order.firstIndex(where: { $0.id == id }) else {
                for shard in iceShards where shard.pile === rim { shard.drop() }
                for shard in iceShards where shard.sourceWindowID == id { shard.sourceWindowID = nil }
                release(rim, vel: .zero, id: id)
                rim.remove(); iceRims[id] = nil
                continue
            }
            let rect = order[index].rect
            // Rebuild a resized sill, keeping fragments attached to their relative horizontal position.
            if abs(rim.width - rect.width) > 0.5 {
                let replacement = Pile(minX: rect.minX, topY: rect.minY + 2, width: rect.width, maxH: 5, parent: world)
                let attached = iceShards.filter { $0.pile === rim && $0.landed }
                release(rim, vel: .zero, id: id)
                for shard in attached {
                    shard.pile = replacement; shard.landed = true
                    shard.velocity = .zero; shard.node.zPosition = 4.8
                }
                rim.remove(); iceRims[id] = replacement
            }
            guard let current = iceRims[id] else { continue }
            current.minX = rect.minX; current.topY = rect.minY + 2
            for c in 0..<current.count {
                current.occ[c] = icePointHidden(CGPoint(x: current.colX(c), y: current.topY), windowIndex: index)
            }
            for shard in iceShards where shard.pile === current && shard.landed {
                shard.node.position.x = current.minX + shard.rimFraction * current.width
                shard.node.position.y = current.topY + shard.radius * 0.2
            }
            current.dirty = true
            current.redraw()
        }
    }

    func shedRimSnow(_ shard: IceShard, final: Bool = false) {
        guard let id = shard.sourceWindowID, let rim = iceRims[id], shard.pile === rim else { return }
        while shard.meltSnow >= 0.4 || (final && shard.meltSnow > 0.001) {
            guard flakes.count < Cfg.targetFlakes + Cfg.maxClumps else { break }
            spawnClump(at: CGPoint(x: shard.node.position.x + rnd(-2, 2), y: rim.topY - 7),
                       vel: CGVector(dx: rnd(-12, 12), dy: -18), sourceID: id)
            shard.meltSnow = max(0, shard.meltSnow - 0.4)
            if let c = rim.col(at: shard.node.position.x) {
                for offset in -3...3 where c + offset >= 0 && c + offset < rim.count { rim.h[c + offset] *= 0.5 }
                rim.dirty = true
            }
        }
    }

    func stepIce(_ dt: CGFloat) {
        guard icicleAmount > 0 || !icicles.isEmpty || !iceShards.isEmpty || !iceRims.isEmpty else { return }
        updateIceRims()
        if icicleAmount > 0 && t >= nextIceAt {
            let candidates = order.enumerated().filter { index, item in
                item.rect.maxY > 20 && item.rect.maxY < size.height + 4 && item.rect.maxX > 20 && item.rect.minX < size.width - 20 &&
                icicles.filter { $0.windowID == item.id }.count < icicleAmount * 6
            }
            if icicles.count < 90, let chosen = candidates.randomElement() {
                for _ in 0..<12 {
                    let rect = chosen.element.rect
                    let inset = min(40, rect.width * 0.35) / rect.width
                    let fraction = rnd(inset, 1 - inset)
                    let center = rect.minX + rect.width * fraction
                    let point = CGPoint(x: center, y: rect.maxY - 1)
                    guard !icePointHidden(point, windowIndex: chosen.offset),
                          !icicles.contains(where: { $0.windowID == chosen.element.id && abs($0.fraction - fraction) * rect.width < 42 }) else { continue }
                    if wetIceTexture == nil { wetIceTexture = makeWetIceTexture() }
                    let remaining = min(90 - icicles.count, icicleAmount * 6 - icicles.filter { $0.windowID == chosen.element.id }.count)
                    let count = min(remaining, Int.random(in: 2...4))
                    let spacing = rnd(8, 10)
                    for member in 0..<count {
                        let x = center + (CGFloat(member) - CGFloat(count - 1) / 2) * spacing
                        let position = CGPoint(x: x, y: rect.maxY - 1)
                        guard x > rect.minX + 12 && x < rect.maxX - 12,
                              !icePointHidden(position, windowIndex: chosen.offset) else { continue }
                        let localFraction = (x - rect.minX) / rect.width
                        let icicle = WindowIcicle(windowID: chosen.element.id, fraction: localFraction, texture: wetIceTexture!)
                        icicle.node.position = CGPoint(x: x, y: rect.maxY - 1)
                        icicles.append(icicle)
                        world.addChild(icicle.node)
                    }
                    break
                }
            }
            let intervals: [(CGFloat, CGFloat)] = [(0, 0), (6, 12), (2.5, 5), (0.8, 2)]
            nextIceAt = t + rnd(intervals[icicleAmount].0, intervals[icicleAmount].1)
        }
        for icicle in Array(icicles) {
            guard let index = order.firstIndex(where: { $0.id == icicle.windowID }) else { shatterIcicle(icicle); continue }
            let rect = order[index].rect
            icicle.node.position = CGPoint(x: rect.minX + rect.width * icicle.fraction, y: rect.maxY - 1)
            let top = CGPoint(x: icicle.node.position.x, y: rect.maxY - 1)
            let bottom = CGPoint(x: top.x, y: rect.maxY - 1 - icicle.length)
            icicle.node.isHidden = icePointHidden(top, windowIndex: index) || icePointHidden(bottom, windowIndex: index)
            icicle.node.zPosition = 4.5 // hang beneath the opaque snow along the top edge
            if icicleAmount > 0 {
                icicle.grow(dt, amount: icicleAmount, time: t, maxLength: rect.height - 8)
            }
        }
        iceShards.removeAll { shard in
            if shard.landed && shard.pile == nil { shard.drop() }
            if !shard.landed {
                let previous = shard.node.position.y
                shard.velocity.dy -= Cfg.gravity * dt
                shard.node.position.x += shard.velocity.dx * dt
                if let id = shard.sourceWindowID, let owner = order.first(where: { $0.id == id }),
                   previous >= owner.rect.minY {
                    shard.node.position.x = min(owner.rect.maxX - 6, max(owner.rect.minX + 6, shard.node.position.x))
                }
                shard.node.position.y += shard.velocity.dy * dt
                shard.node.zRotation += shard.spin * dt
                if shard.velocity.dy <= 0, let surface = iceLandingSurface(x: shard.node.position.x, from: previous, to: shard.node.position.y, sourceWindowID: shard.sourceWindowID),
                   let c = surface.col(at: shard.node.position.x) {
                    shard.landed = true
                    shard.pile = surface
                    shard.rimFraction = (shard.node.position.x - surface.minX) / surface.width
                    shard.velocity = .zero
                    shard.node.position.y = surface.surface(c) + shard.radius * 0.2
                    shard.node.zPosition = 4.8 // supporting snow covers the lower part of each fragment
                } else if shard.node.position.y < -40 || shard.node.position.x < -40 || shard.node.position.x > size.width + 40 {
                    shard.node.removeFromParent(); return true
                }
            } else {
                let delta = min(1 - shard.thawed, dt / shard.lifetime)
                shard.thawed += delta
                if let surface = shard.pile, let c = surface.col(at: shard.node.position.x) {
                    let onRim = shard.sourceWindowID.flatMap { iceRims[$0] } === surface
                    surface.add(at: c, amount: delta * shard.mass * (onRim ? 0.5 : 1))
                    if onRim { shard.meltSnow += delta * shard.mass; shedRimSnow(shard) }
                    shard.node.isHidden = surface !== ground && surface.occ[c]
                }
                shard.node.fillColor = NSColor(calibratedRed: 0.62 + 0.38 * shard.thawed,
                    green: 0.84 + 0.16 * shard.thawed, blue: 0.96 + 0.04 * shard.thawed, alpha: 0.8 + 0.2 * shard.thawed)
                shard.node.setScale(1 - shard.thawed * 0.7)
                if shard.thawed >= 0.999 { shedRimSnow(shard, final: true); shard.node.removeFromParent(); return true }
            }
            return false
        }
        for id in Array(iceRims.keys) where !iceShards.contains(where: { $0.sourceWindowID == id }) {
            guard let rim = iceRims[id] else { continue }
            if rim.total > 0.2 && flakes.count < Cfg.targetFlakes + Cfg.maxClumps {
                let column = rim.h.indices.max(by: { rim.h[$0] < rim.h[$1] }) ?? 0
                spawnClump(at: CGPoint(x: rim.colX(column), y: rim.topY - 7), vel: CGVector(dx: 0, dy: -20), sourceID: id)
            }
            rim.remove(); iceRims[id] = nil
        }
    }

    // MARK: Santa flights

    func setSanta(_ enabled: Bool) {
        santaOn = enabled
        UserDefaults.standard.set(enabled, forKey: "santaFlights")
        if enabled {
            nextSantaAt = max(t + rnd(10, 25), lastSantaAt + 10)
        } else {
            flight?.node.removeFromParent()
            flight = nil
        }
    }

    /// Window tops and ground only; choose by geometric height, independent of window enumeration.
    func presentLanding(x: CGFloat, from: CGFloat, to: CGFloat) -> Pile? {
        let surfaces = Array(piles.values) + [ground].compactMap { $0 }
        return surfaces.filter { pile in
            guard let c = pile.col(at: x), pile === ground || !pile.occ[c] else { return false }
            return from >= pile.surface(c) - 0.5 && to <= pile.surface(c)
        }.max { a, b in
            a.surface(a.col(at: x)!) < b.surface(b.col(at: x)!)
        }
    }

    func stepSanta(_ dt: CGFloat) {
        guard santaOn || flight != nil || !presents.isEmpty else { return }
        if santaOn {
            if flight == nil && t >= nextSantaAt && t - lastSantaAt >= 10 {
                let visitor = SantaFlight(size: size, time: t)
                flight = visitor
                world.addChild(visitor.node)
                lastSantaAt = t
            }
            if let visitor = flight {
                visitor.animate(time: t)
                while let gift = visitor.releasePresent() {
                    presents.append(gift)
                    world.addChild(gift.crop)
                }
                if visitor.progress >= 1 {
                    visitor.node.removeFromParent()
                    flight = nil
                    nextSantaAt = max(lastSantaAt + 10, t + rnd(10, 30))
                }
            }
        }
        for gift in presents {
            if gift.falling {
                let previous = gift.bottom
                gift.velocity.dy -= Cfg.gravity * dt
                gift.x = min(size.width - gift.size.width / 2, max(gift.size.width / 2, gift.x + gift.velocity.dx * dt))
                gift.y += gift.velocity.dy * dt
                gift.angle += gift.spin * dt
                if gift.velocity.dy <= 0, let pile = presentLanding(x: gift.x, from: previous, to: gift.bottom) {
                    gift.land(on: pile, time: t)
                    considerGiftForChildren(gift)
                }
            } else if let pile = gift.pile, let c = pile.col(at: gift.x) {
                gift.y = pile.topY + gift.landingOffset
                gift.crop.isHidden = pile.occ[c]
            } else { gift.drop() }
            gift.layout(time: t)
        }
        // Presents remain intact beneath the real snow, just like fallen trees.
    }

    // MARK: Christmas trees

    func treeAt(_ point: CGPoint) -> ChristmasTree? {
        trees.reversed().first { $0.hit(point) }
    }

    @discardableResult func addChristmasTree() -> Bool {
        guard let texture = tex else { return false }
        pollWindows(dt: CGFloat(Cfg.pollInterval))
        // Height means geometric height, rather than the front-to-back window order.
        guard let highest = order.filter({ $0.rect.maxY > 0 && $0.rect.maxY <= size.height && $0.rect.maxX > 0 && $0.rect.minX < size.width })
            .max(by: { $0.rect.maxY < $1.rect.maxY }), let pile = piles[highest.id] else { return false }
        let margin = ChristmasTree.halfWidth + 5
        let lo = max(margin, pile.minX + margin)
        let hi = min(size.width - margin, pile.minX + pile.width - margin)
        guard hi >= lo else { return false }
        // Choose uniformly among free columns; a crowded top never causes an overlap.
        let candidates = (0..<pile.count).map { pile.colX($0) }.filter { x in
            guard x >= lo && x <= hi else { return false }
            for c in 0..<pile.count where abs(pile.colX(c) - x) < margin && pile.occ[c] { return false }
            if trees.contains(where: { abs($0.x - x) < margin + ($0.toppled ? ChristmasTree.height / 2 : ChristmasTree.halfWidth) && abs($0.y - pile.topY) < ChristmasTree.height }) { return false }
            if balls.contains(where: { abs($0.x - x) < margin + $0.r && abs($0.y - pile.topY) < ChristmasTree.height + $0.r }) { return false }
            return true
        }
        guard let x = candidates.randomElement() else { return false }
        let tree = ChristmasTree(texture: texture)
        tree.x = x
        tree.y = pile.topY
        tree.pile = pile
        tree.layout()
        world.addChild(tree.crop)
        trees.append(tree)
        return true
    }

    func treeLanding(x: CGFloat, from: CGFloat, to: CGFloat) -> Pile? {
        let surfaces = Array(piles.values) + [dockPile, ground].compactMap { $0 }
        return surfaces.filter { pile in
            guard let c = pile.col(at: x), pile === ground || !pile.occ[c] else { return false }
            return from >= pile.topY - 0.5 && to <= pile.topY
        }.max { $0.topY < $1.topY }
    }

    func stepTrees(_ dt: CGFloat) {
        for tree in trees {
            if tree.falling {
                let previous = tree.y
                tree.velocity.dy -= Cfg.gravity * dt
                tree.x = min(size.width - ChristmasTree.halfWidth, max(ChristmasTree.halfWidth, tree.x + tree.velocity.dx * dt))
                tree.y += tree.velocity.dy * dt
                tree.fallPeak = max(tree.fallPeak, tree.y)
                if tree.velocity.dy <= 0, let pile = treeLanding(x: tree.x, from: previous, to: tree.y) {
                    tree.toppled = pile === ground && tree.fallPeak - pile.topY >= ChristmasTree.height * 2
                    if tree.toppled {
                        tree.x = min(size.width - ChristmasTree.height / 2, max(ChristmasTree.height / 2, tree.x))
                    }
                    tree.y = pile.topY
                    tree.pile = pile
                    tree.falling = false
                    tree.velocity = .zero
                }
            } else if !tree.dragging {
                if let pile = tree.pile, let c = pile.col(at: tree.x) {
                    tree.y = pile.topY
                    tree.crop.isHidden = pile.occ[c]
                } else { tree.drop() }
            }
            if tree.dragging || tree.falling { tree.crop.isHidden = false }
            tree.layout()
            tree.twinkleLights(t)
        }
    }

    /// Intercept actual falling flakes, so pause and snow intensity also govern coating and burial.
    func catchTreeSnow(_ flake: Flake, x: CGFloat, from: CGFloat, to: CGFloat) -> Bool {
        guard !flake.isClump else { return false } // shed snow must reach the supporting surface
        // Independent tree depth gives every visible branch tier an equal chance of catching snow.
        // Window foreground/background classification must not starve the front of the tree.
        let front = flake.inFront || sin(flake.phase * 13.7) > -0.35
        let depth = front ? Int(abs(flake.phase * 37.3)) % 3 : nil
        var hit: ChristmasTree?
        var hitY: CGFloat = -.greatestFiniteMagnitude
        for tree in trees where !tree.dragging && !tree.falling && !tree.toppled && !tree.crop.isHidden {
            let height: CGFloat
            guard let impact = tree.snowImpact(at: x, from: from, to: to, inFront: front, depthTier: depth) else { continue }
            height = impact.height
            // A window in front of the tree blocks flakes and tree interaction equally.
            let point = CGPoint(x: x, y: height)
            if let support = tree.pile, let index = order.firstIndex(where: { piles[$0.id] === support }),
               order.prefix(index).contains(where: { $0.rect.contains(point) }) { continue }
            if height > hitY { hit = tree; hitY = height }
        }
        guard let tree = hit else { return false }
        guard let impact = tree.snowImpact(at: x, from: from, to: to, inFront: front, depthTier: depth) else { return false }
        let tier = impact.tier
        let sample = impact.sample
        tree.accumulateSnow(tier: tier, sample: sample, amount: flake.size * 0.3)
        let right = x >= tree.x
        if tree.branchSnow[tier][sample] + tree.frontSnow[tier][sample] >= 3.6 || tree.sideLoad(tier: tier, right: right) >= 9 {
            let middle = ChristmasTree.snowSamples / 2
            var shed: CGFloat = 0
            for index in 0..<ChristmasTree.snowSamples where right ? index >= middle : index <= middle {
                let amount = tree.branchSnow[tier][index] * 0.8
                tree.branchSnow[tier][index] -= amount
                let frontAmount = tree.frontSnow[tier][index] * 0.8
                tree.frontSnow[tier][index] -= frontAmount
                shed += amount + frontAmount
            }
            // Start at the struck branch, inside its supporting window, so the snow lands below it.
            let count = max(2, Int(ceil(shed / 0.8)))
            for _ in 0..<count where flakes.count < Cfg.targetFlakes + Cfg.maxClumps {
                spawnClump(at: CGPoint(x: x + rnd(-1, 1), y: impact.height - 2),
                           vel: CGVector(dx: (right ? 1 : -1) * rnd(3, 12), dy: -35), sourceID: -4)
            }
        }
        tree.updateSnow()
        return true
    }

    // MARK: Fairy lights

    func setLights(_ on: Bool) {
        lightsOn = on
        UserDefaults.standard.set(on, forKey: "fairyLights")
        updateLights()
    }

    /// Hang a string of lights on every window, following it when it moves
    func updateLights() {
        guard lightsOn, let tex = tex else {
            for s in lights.values { s.remove() }
            lights.removeAll()
            return
        }
        var alive = Set<Int>()
        for (i, item) in order.enumerated() {
            alive.insert(item.id)
            let s: LightString
            if let existing = lights[item.id] { s = existing } else {
                s = LightString(parent: world)
                s.hungAt = t
                lights[item.id] = s
            }
            if s.rect != item.rect || s.animating(t) {
                s.updateSwing(t)
                s.place(in: item.rect, texture: tex)
            }
            s.applyVisibility { pt in
                if pt.y > self.size.height { return true }
                for j in 0..<i where self.order[j].rect.contains(pt) { return true }
                return false
            }
        }
        for (id, s) in lights where !alive.contains(id) {
            s.remove()
            lights[id] = nil
        }
    }

    // MARK: Dragging & snowmen

    /// The overlay normally lets every click through. Only while the mouse is over a snowball (or dragging one)
    /// does it catch clicks, so you can grab the ball without clicking the window underneath.
    func updateMouseCapture() {
        guard let w = view?.window else { return }
        let capture = icicleAt(NSEvent.mouseLocation) != nil || dragTree != nil || treeAt(NSEvent.mouseLocation) != nil || dragBall != nil || ballAt(NSEvent.mouseLocation) != nil
        if w.ignoresMouseEvents == capture { w.ignoresMouseEvents = !capture }
    }

    /// The visible, resting snowball under a point (top of a stack first)
    func ballAt(_ m: CGPoint) -> Snowball? {
        var best: Snowball?
        for b in balls where !b.falling && !b.node.isHidden {
            let dx = m.x - b.x, dy = m.y - b.y
            if dx * dx + dy * dy <= (b.r + 2) * (b.r + 2), best == nil || b.y > best!.y { best = b }
        }
        return best
    }

    func above(_ b: Snowball) -> Snowball? { balls.first { $0.below === b } }

    func base(of b: Snowball) -> Snowball {
        var x = b
        while let y = x.below { x = y }
        return x
    }

    /// Balls in a stack from the bottom up
    func stack(from base: Snowball) -> [Snowball] {
        var out = [base]
        while let a = above(out.last!), out.count < 10 { out.append(a) }
        return out
    }

    override func mouseDown(with event: NSEvent) {
        let m = event.location(in: self)
        if let icicle = icicleAt(m) { shatterIcicle(icicle); return }
        if let tree = treeAt(m) {
            if event.clickCount == 2 {
                tree.lightsOn.toggle()
                return
            }
            tree.dragging = true
            tree.falling = false
            tree.pile = nil
            tree.toppled = false
            tree.crop.zPosition = 8
            dragTree = tree
            activeBall = nil
            dragOffset = CGPoint(x: tree.x - m.x, y: tree.y - m.y)
            dragTarget = m
            return
        }
        guard let b = ballAt(m) else { return }
        // Anything stacked on top of the grabbed ball tumbles off
        var a = above(b)
        while let x = a {
            a = above(x)
            x.drop(vel: CGVector(dx: rnd(-50, 50), dy: rnd(40, 100)))
        }
        removeDecor(stackOf: b)
        b.pile = nil
        b.below = nil
        b.dragging = true
        b.node.zPosition = 8                 // in front while dragging
        dragBall = b
        activeBall = nil
        dragOffset = CGPoint(x: b.x - m.x, y: b.y - m.y)
        dragTarget = m
        dragVel = .zero
    }

    override func mouseDragged(with event: NSEvent) {
        dragTarget = event.location(in: self)
    }

    override func mouseUp(with event: NSEvent) {
        if let tree = dragTree {
            dragTarget = event.location(in: self)
            tree.x = min(size.width - ChristmasTree.halfWidth, max(ChristmasTree.halfWidth, dragTarget.x + dragOffset.x))
            tree.y = max(0, dragTarget.y + dragOffset.y)
            tree.crop.zPosition = 6.6
            tree.drop()
            dragTree = nil
            return
        }
        guard let b = dragBall else { return }
        dragBall = nil
        b.dragging = false
        if let target = stackTarget(for: b) {
            b.below = target
            b.vel = .zero
            let st = stack(from: base(of: b))
            for (i, x) in st.enumerated() { x.node.zPosition = 6.5 + CGFloat(i) * 0.3 }
            if st.count == 3 { makeSnowman(st) }
        } else {
            b.node.zPosition = 6.5
            // Let go: it falls (with a bit of the throw) and lands on whatever is below
            b.drop(vel: CGVector(dx: max(-600, min(600, dragVel.dx * 0.5)),
                                 dy: max(-400, min(400, dragVel.dy * 0.5))))
        }
    }

    func stepDrag(_ b: Snowball, _ dt: CGFloat) {
        let target = CGPoint(x: dragTarget.x + dragOffset.x, y: dragTarget.y + dragOffset.y)
        if dt > 0 {
            let v = CGVector(dx: (target.x - b.x) / dt, dy: (target.y - b.y) / dt)
            dragVel = CGVector(dx: dragVel.dx * 0.7 + v.dx * 0.3, dy: dragVel.dy * 0.7 + v.dy * 0.3)
        }
        b.specks.zRotation -= (target.x - b.x) / b.r
        b.x = target.x
        b.y = target.y
        lastMouse = NSEvent.mouseLocation
    }

    /// A ball dropped just above another ball (that isn't already a full snowman) gets stacked on it
    func stackTarget(for b: Snowball) -> Snowball? {
        var best: Snowball?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for c in balls where c !== b && !c.falling && !c.dragging && !c.node.isHidden {
            guard above(c) == nil, stack(from: base(of: c)).count < 3 else { continue }
            let dx = abs(b.x - c.x), dy = b.y - c.y
            guard dx < c.r * 0.9 + b.r * 0.3, dy > 0, dy < c.r + b.r + 30 else { continue }
            if dx < bestDist { best = c; bestDist = dx }
        }
        return best
    }

    func removeDecor(stackOf b: Snowball) {
        for x in stack(from: base(of: b)) {
            x.decor?.removeFromParent()
            x.decor = nil
        }
    }

    /// Three stacked balls become a snowman: face and scarf on the head, buttons and stick arms on the body
    func makeSnowman(_ st: [Snowball]) {
        let body = st[1], head = st[2]
        removeDecor(stackOf: head)
        let R = head.r

        let h = SKNode()
        h.zPosition = 0.5
        for sx in [-1.0, 1.0] as [CGFloat] {
            let eye = SKShapeNode(circleOfRadius: max(1, R * 0.09))
            eye.fillColor = NSColor(calibratedWhite: 0.08, alpha: 1)
            eye.strokeColor = .clear
            eye.position = CGPoint(x: sx * R * 0.3, y: R * 0.22)
            h.addChild(eye)
        }
        let nose = CGMutablePath()
        nose.move(to: CGPoint(x: R * 0.02, y: R * 0.06))
        nose.addLine(to: CGPoint(x: R * 0.75, y: -R * 0.04))
        nose.addLine(to: CGPoint(x: R * 0.02, y: -R * 0.12))
        nose.closeSubpath()
        let carrot = SKShapeNode(path: nose)
        carrot.fillColor = NSColor(calibratedRed: 0.96, green: 0.52, blue: 0.13, alpha: 1)
        carrot.strokeColor = .clear
        h.addChild(carrot)
        for k in 0..<5 {
            let a = CGFloat.pi * (1.2 + 0.15 * CGFloat(k))
            let dot = SKShapeNode(circleOfRadius: max(0.7, R * 0.05))
            dot.fillColor = NSColor(calibratedWhite: 0.1, alpha: 1)
            dot.strokeColor = .clear
            dot.position = CGPoint(x: cos(a) * R * 0.42, y: sin(a) * R * 0.42 - R * 0.05)
            h.addChild(dot)
        }
        let red = NSColor(calibratedRed: 0.82, green: 0.16, blue: 0.18, alpha: 1)
        let scarf = SKShapeNode(rect: CGRect(x: -R * 0.85, y: -R * 0.98, width: R * 1.7, height: R * 0.3),
                                cornerRadius: R * 0.12)
        scarf.fillColor = red
        scarf.strokeColor = .clear
        h.addChild(scarf)
        let tail = SKShapeNode(rect: CGRect(x: R * 0.3, y: -R * 1.55, width: R * 0.28, height: R * 0.7),
                               cornerRadius: R * 0.08)
        tail.fillColor = red
        tail.strokeColor = .clear
        tail.zRotation = -0.15
        h.addChild(tail)
        head.node.addChild(h)
        head.decor = h

        let B = body.r
        let bd = SKNode()
        bd.zPosition = 0.5
        for k in 0..<3 {
            let btn = SKShapeNode(circleOfRadius: max(0.8, B * 0.07))
            btn.fillColor = NSColor(calibratedWhite: 0.08, alpha: 1)
            btn.strokeColor = .clear
            btn.position = CGPoint(x: 0, y: B * (0.35 - 0.33 * CGFloat(k)))
            bd.addChild(btn)
        }
        let brown = NSColor(calibratedRed: 0.42, green: 0.28, blue: 0.16, alpha: 1)
        for sx in [-1.0, 1.0] as [CGFloat] {
            let arm = CGMutablePath()
            arm.move(to: CGPoint(x: sx * B * 0.85, y: B * 0.15))
            arm.addLine(to: CGPoint(x: sx * B * 1.75, y: B * 0.65))
            arm.move(to: CGPoint(x: sx * B * 1.4, y: B * 0.45))
            arm.addLine(to: CGPoint(x: sx * B * 1.55, y: B * 0.85))
            let stick = SKShapeNode(path: arm)
            stick.strokeColor = brown
            stick.lineWidth = max(1.2, B * 0.09)
            stick.lineCap = .round
            bd.addChild(stick)
        }
        body.node.addChild(bd)
        body.decor = bd
    }

    // MARK: Snowballs

    /// Is the mouse inside the snow band of this pile (a bit below the edge up to a bit above the snow)?
    func mouseOver(_ p: Pile, _ m: CGPoint) -> Bool {
        guard let c = p.col(at: m.x), !p.occ[c] else { return false }
        return m.y >= p.topY - 6 && m.y <= p.topY + p.h[c] + 14
    }

    /// Which snow surface is the mouse hovering over? Dock first, then windows front to back, then the ground.
    func surfaceUnderMouse(_ m: CGPoint) -> Pile? {
        // Hovering over a snowball counts as hovering over the snow it sits on. Without this, a big ball
        // stops rolling as soon as the cursor rises above the thin snow band, which makes pushing jerky.
        for b in balls where !b.falling && !b.dragging && !b.node.isHidden && b.below == nil {
            guard let p = b.pile, abs(m.x - b.x) < b.r + 8 else { continue }
            if m.y >= p.topY - 6 && m.y <= p.topY + 2 * b.r + 8 { return p }
        }
        if let d = dockPile, mouseOver(d, m) { return d }
        if let dr = dockRect, dr.contains(m) { return nil }
        for item in order {
            if let p = piles[item.id], mouseOver(p, m) { return p }
            if item.rect.contains(m) { return nil }      // over a window's content
        }
        if let g = ground, mouseOver(g, m) { return g }
        return nil
    }

    func updateRolling() {
        let m = NSEvent.mouseLocation     // same coordinates as the scene (origin bottom-left of main screen)
        let dx = m.x - lastMouse.x
        lastMouse = m
        guard let p = surfaceUnderMouse(m) else { activeBall = nil; return }
        guard abs(dx) > 0.2 else { return }

        // Keep rolling the current ball, pick up a resting one under the mouse, or start a new one
        if let b = activeBall, b.pile === p, above(b) == nil, abs(b.x - (m.x - dx)) < b.r + 25 {   // ball was at the previous mouse x
            // keep it
        } else if let b = balls.first(where: { !$0.falling && $0.pile === p && abs($0.x - m.x) < $0.r + 10 }) {
            guard above(b) == nil else { activeBall = nil; return }   // don't roll the bottom of a snowman
            activeBall = b
        } else if let c = p.col(at: m.x), p.h[c] > 1.5 {
            let b = Snowball(body: ballTex!, specks: speckTex!)
            b.x = m.x
            b.pile = p
            b.y = p.topY + b.r - 1.5
            b.layout()
            world.addChild(b.node)
            balls.append(b)
            activeBall = b
            trimBalls()
        } else {
            activeBall = nil
            return
        }
        guard let b = activeBall else { return }

        // Move the ball to the mouse, staying on the surface
        let lo = p.minX + b.r, hi = p.minX + p.width - b.r
        let newX = lo < hi ? min(max(m.x, lo), hi) : b.x
        let moved = newX - b.x
        guard abs(moved) > 0.01 else { return }
        let oldX = b.x
        roll(b, on: p, to: newX)
        push(from: b, oldX: oldX, dir: moved > 0 ? 1 : -1, on: p)
    }

    /// Roll a ball to newX: it picks up snow from the columns it passes over and grows
    func roll(_ b: Snowball, on p: Pile, to newX: CGFloat) {
        let moved = newX - b.x
        guard abs(moved) > 0.01 else { return }
        if b.r < Cfg.ballMaxRadius {
            var collected: CGFloat = 0
            let from = min(b.x, newX) - b.r * 0.8
            let to = max(b.x, newX) + b.r * 0.8
            let frac = min(0.6, 0.6 * abs(moved) / (1.6 * b.r))
            if let c0 = p.col(at: max(from, p.minX)), let c1 = p.col(at: min(to, p.minX + p.width - 0.1)), c0 <= c1 {
                for c in c0...c1 where !p.occ[c] {
                    let take = p.h[c] * frac
                    p.h[c] -= take
                    collected += take
                }
                p.dirty = true
            }
            // Ball area grows by the snow area it picked up
            let area = CGFloat.pi * b.r * b.r + collected * Cfg.colW * 0.8
            b.r = min(Cfg.ballMaxRadius, (area / .pi).squareRoot())
        }
        b.x = newX
        b.specks.zRotation -= moved / b.r     // roll
    }

    /// The moving ball pushes any ball it touches in front of it; that ball can push the next one, and so on.
    /// A ball pushed past the end of a surface falls off.
    func push(from b: Snowball, oldX: CGFloat, dir: CGFloat, on p: Pile) {
        // Look for balls ahead of where the pusher *was*: after a fast mouse move it may already have
        // jumped past a ball, and that ball must still be pushed instead of being passed through.
        let ahead = balls
            .filter { $0 !== b && !$0.falling && !$0.dragging && $0.pile === p && ($0.x - oldX) * dir > 0 }
            .sorted { abs($0.x - oldX) < abs($1.x - oldX) }
        var pusher = b
        for o in ahead {
            let need = pusher.x + dir * (pusher.r + o.r)     // where o must be to just touch the pusher
            guard (need - o.x) * dir > 0 else { break }       // not touching: the chain stops here
            let lo = p.minX + o.r, hi = p.minX + p.width - o.r
            if need < lo || need > hi {
                o.x = need
                o.drop(vel: CGVector(dx: dir * 140, dy: 40))  // pushed off the edge
            } else {
                roll(o, on: p, to: need)
            }
            pusher = o
        }
    }

    func trimBalls() {
        while balls.count > Cfg.maxBalls,
              let i = balls.firstIndex(where: { !$0.falling && !$0.dragging && $0.decor == nil && $0 !== activeBall }) {
            balls[i].node.removeFromParent()
            balls.remove(at: i)
        }
    }

    func stepBalls(_ dt: CGFloat) {
        var i = balls.count - 1
        while i >= 0 {
            let b = balls[i]
            var gone = false
            if b.falling {
                if b.decor != nil { b.decor?.removeFromParent(); b.decor = nil }
                b.node.zPosition = 6.5
                let prevBottom = b.y - b.r
                b.vel.dy -= Cfg.gravity * dt
                b.x += b.vel.dx * dt
                b.y += b.vel.dy * dt
                b.specks.zRotation -= b.vel.dx * dt / b.r
                if b.vel.dy < 0, let p = landingSurface(x: b.x, from: prevBottom, to: b.y - b.r) {
                    splat(b, on: p)                  // falling snowballs burst into a heap of snow
                    gone = true
                } else if b.y < -b.r * 2 || b.x < -100 || b.x > size.width + 100 {
                    gone = true
                }
            } else if b.dragging {
                // position is set by stepDrag
            } else if let under = b.below {
                if under.falling || under.dragging {
                    b.drop(vel: CGVector(dx: under.vel.dx + rnd(-40, 40), dy: max(under.vel.dy, 0) + rnd(30, 80)))
                } else {
                    b.x = under.x
                    b.y = under.y + under.r + b.r * 0.82   // sits slightly sunk into the ball below
                    let support = base(of: b)
                    if let pile = support.pile, let c = pile.col(at: support.x) { b.node.isHidden = pile.occ[c] }
                    else { b.node.isHidden = under.node.isHidden }
                }
            } else if let p = b.pile {
                if let c = p.col(at: b.x) {
                    b.node.isHidden = p.occ[c]     // hidden behind a window in front
                } else {
                    b.node.isHidden = true
                }
                b.y = p.topY + b.r - 1.5           // sits slightly sunk into the snow
            } else {
                b.drop(vel: .zero)                 // lost its support (e.g. the ball below was removed)
            }
            if gone {
                b.node.removeFromParent()
                balls.remove(at: i)
            } else {
                b.layout()
            }
            i -= 1
        }
    }

    /// First surface a falling ball hits between two heights: the Dock, then window tops (front to back),
    /// then the bottom of the screen. Returns nil if it hits nothing this frame.
    func landingSurface(x: CGFloat, from top: CGFloat, to bottom: CGFloat) -> Pile? {
        func crosses(_ p: Pile) -> Bool {
            guard let c = p.col(at: x), !p.occ[c] else { return false }
            let s = p.surface(c)
            return top >= s && bottom < s
        }
        if let d = dockPile, crosses(d) { return d }
        for item in order {
            if let p = piles[item.id], crosses(p) { return p }
        }
        // The ground catches everything that reaches the bottom, even where a window covers it
        if let g = ground, let c = g.col(at: x), bottom < g.surface(c) { return g }
        return nil
    }

    /// A falling ball bursts where it lands: its snow becomes a mound on that surface, plus a puff of powder
    func splat(_ b: Snowball, on p: Pile) {
        if let c0 = p.col(at: b.x) {
            let snow = CGFloat.pi * b.r * b.r * 0.7 / Cfg.colW     // ball area -> total column height
            let half = max(2, Int(b.r * 1.4 / Cfg.colW))
            var sum: CGFloat = 0
            for o in -half...half { sum += 1 - abs(CGFloat(o)) / CGFloat(half + 1) }
            for o in -half...half {
                let i = c0 + o
                guard i >= 0, i < p.count, !p.occ[i] else { continue }
                let w = (1 - abs(CGFloat(o)) / CGFloat(half + 1)) / sum
                p.h[i] = min(p.caps[i], p.h[i] + snow * w)
            }
            p.dirty = true
        }
        for _ in 0..<min(14, Int(b.r * 0.6) + 2) {
            spawnClump(at: CGPoint(x: b.x + rnd(-b.r, b.r), y: b.y - b.r * 0.5 + rnd(0, b.r * 0.5)),
                       vel: CGVector(dx: b.vel.dx * 0.2 + rnd(-90, 90), dy: rnd(60, 180)),
                       sourceID: -3)
        }
    }

    /// A falling ball comes to rest on a surface and can be rolled again from there (currently unused)
    func land(_ b: Snowball, on p: Pile) {
        b.falling = false
        b.vel = .zero
        b.pile = p
        let lo = p.minX + b.r, hi = p.minX + p.width - b.r
        if lo < hi { b.x = min(max(b.x, lo), hi) }
        b.y = p.topY + b.r - 1.5
    }

    /// A falling snowball bursts into loose snow when it hits the ground
    func poof(_ b: Snowball) {
        let n = min(40, Int(b.r * 1.6))
        for _ in 0..<n {
            spawnClump(at: CGPoint(x: b.x + rnd(-b.r, b.r), y: b.y + rnd(-b.r * 0.5, b.r * 0.5)),
                       vel: CGVector(dx: b.vel.dx * 0.3 + rnd(-90, 90), dy: rnd(40, 170)),
                       sourceID: -3)
        }
    }

    // Read all window frames (macOS origin is top-left, SpriteKit is bottom-left, so flip y)
    func pollWindows(dt: CGFloat) {
        let H = size.height
        var newOrder: [(id: Int, rect: CGRect)] = []
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return }
        do {
            for w in info {
                guard let layerN = w[kCGWindowLayer as String] as? NSNumber, layerN.intValue == 0,
                      let pidN = w[kCGWindowOwnerPID as String] as? NSNumber, pidN.int32Value != myPID,
                      let numN = w[kCGWindowNumber as String] as? NSNumber,
                      let bd = w[kCGWindowBounds as String] as? NSDictionary,
                      let b = CGRect(dictionaryRepresentation: bd as CFDictionary) else { continue }
                let alpha = (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
                if alpha < 0.05 || b.width < 80 || b.height < 40 { continue }
                newOrder.append((id: numN.intValue,
                                 rect: CGRect(x: b.minX, y: H - b.maxY, width: b.width, height: b.height)))
            }
        }

        applyWindowSnapshot(newOrder, dt: dt)
        dockAcc += dt
        if dockAcc >= 0.5 { dockAcc = 0; updateDock() }
        redrawPiles()
    }

    func applyWindowSnapshot(_ newOrder: [(id: Int, rect: CGRect)], dt: CGFloat) {
        let unchanged = newOrder.count == order.count && zip(newOrder, order).allSatisfy { a, b in a.id == b.id && a.rect == b.rect }
        guard !unchanged else {
            if occlusionNeedsRefresh { computeOcclusion(); occlusionNeedsRefresh = false }
            return
        }
        windowSnapshotRevision &+= 1
        // Closed / minimized windows: their snow just falls
        let alive = Set(newOrder.map { $0.id })
        for (id, pile) in piles where !alive.contains(id) {
            release(pile, vel: .zero, id: id)
            pile.remove()
            piles[id] = nil
            lastRect[id] = nil
        }

        for item in newOrder {
            let id = item.id, r = item.rect
            if let pile = piles[id], let old = lastRect[id] {
                if abs(old.width - r.width) > 0.5 {
                    // Width changed: drop the snow and start a new pile
                    release(pile, vel: .zero, id: id)
                    pile.remove()
                    piles[id] = Pile(minX: r.minX, topY: r.maxY, width: r.width, maxH: Cfg.windowPileMax, cornerRadius: Cfg.windowCornerRadius, parent: world)
                } else if abs(old.minX - r.minX) > 0.3 || abs(old.maxY - r.maxY) > 0.3 {
                    // Window dragged: fling the snow off
                    let v = CGVector(dx: (r.minX - old.minX) / dt, dy: (r.maxY - old.maxY) / dt)
                    pile.minX = r.minX
                    pile.topY = r.maxY
                    release(pile, vel: v, id: id)
                }
            } else {
                piles[id] = Pile(minX: r.minX, topY: r.maxY, width: r.width, maxH: Cfg.windowPileMax, cornerRadius: Cfg.windowCornerRadius, parent: world)
            }
            lastRect[id] = r
        }
        order = newOrder
        computeOcclusion()
        occlusionNeedsRefresh = false
        updateLights()
    }

    func updateDock() {
        var r: CGRect? = nil
        var status: String
        if let f = dockTracker.frame() {
            var s = CGRect(x: f.minX - Cfg.dockPad, y: size.height - f.maxY,
                           width: f.width + 2 * Cfg.dockPad, height: f.height)
            // The AX frame can reach a bit above the visible Dock shelf. When the Dock is always
            // shown, the space macOS reserves for it (bottom of visibleFrame) is a better top edge.
            if let screen = NSScreen.screens.first {
                let reserved = screen.visibleFrame.minY - screen.frame.minY
                if reserved > 10 && reserved < s.maxY { s.size.height = reserved - s.minY }
            }
            // Only handle a Dock that sits at the bottom of the screen and is currently on screen.
            // With auto-hide, a hidden Dock is reported below the screen edge, so it fails this check.
            if s.width > s.height && s.minY < 40 && s.maxY > 8 {
                r = s
                status = "found at x=\(Int(s.minX)) width=\(Int(s.width)) top=\(Int(s.maxY)) (AX top \(Int(size.height - f.minY)), screen \(Int(size.width))x\(Int(size.height)))"
            } else {
                status = "ignored (not at bottom or hidden), AX frame = \(f)"
            }
        } else {
            status = "not found: \(dockTracker.lastError)"
        }
        // Log only problems, and only when the status changes, so the terminal stays quiet
        let key = status.components(separatedBy: " at ").first ?? status
        if key != lastDockStatus {
            if r == nil { print("❄︎ Dock " + status) }
            lastDockStatus = key
        }
        if let old = dockRect, let r = r,
           abs(old.minX - r.minX) < 0.5, abs(old.width - r.width) < 0.5, abs(old.maxY - r.maxY) < 0.5 {
            return
        }
        // Dock resized (new app opened, magnification): drop its snow and start again
        if let p = dockPile {
            release(p, vel: .zero, id: SnowScene.dockID)
            p.remove()
            dockPile = nil
        }
        dockRect = r
        if let r = r {
            dockPile = Pile(minX: r.minX, topY: r.maxY + Cfg.dockTopOffset, width: r.width,
                            maxH: Cfg.dockPileMax, parent: world)
        }
    }

    // Parts of a window top hidden behind a front window get no snow and aren't drawn
    func computeOcclusion() {
        for (i, item) in order.enumerated() {
            guard let p = piles[item.id] else { continue }
            for c in 0..<p.count {
                let pt = CGPoint(x: p.colX(c), y: p.topY + 1)
                var o = pt.x < 0 || pt.x > size.width || pt.y > size.height
                if !o {
                    for j in 0..<i where order[j].rect.contains(pt) { o = true; break }
                }
                if o != p.occ[c] {
                    p.occ[c] = o
                    p.dirty = true
                }
            }
        }
        if let g = ground {
            for c in 0..<g.count {
                let pt = CGPoint(x: g.colX(c), y: 1)
                var o = false
                for item in order where item.rect.contains(pt) { o = true; break }
                if o != g.occ[c] {
                    g.occ[c] = o
                    g.dirty = true
                }
            }
        }
    }

    func stepFlakes(_ dt: CGFloat) {
        // A few sines at different frequencies add up to gusty wind
        let wind = 14 * sin(t * 0.11) + 9 * sin(t * 0.37 + 1.3) + 6 * sin(t * 0.9 + 0.4)
        var normal = 0
        var i = flakes.count - 1
        while i >= 0 {
            let f = flakes[i]
            var p = f.node.position
            let prevY = p.y

            if f.isClump {
                f.vel.dy -= Cfg.gravity * dt
                f.vel.dx *= max(0, 1 - 1.2 * dt)
                p.x += f.vel.dx * dt
                p.y += f.vel.dy * dt
            } else {
                let sway = sin(t * f.swayFreq + f.phase) * f.swayAmp
                p.x += (wind * f.windFactor + sway) * dt
                p.y += f.vel.dy * dt
                if p.x < -40 { p.x += size.width + 80 } else if p.x > size.width + 40 { p.x -= size.width + 80 }
            }

            var gone = false
            if p.y < prevY {
                gone = catchTreeSnow(f, x: p.x, from: prevY, to: p.y)

                // The Dock is always in front of every window, so check it first
                if !gone, let d = dockPile, let c = d.col(at: p.x),
                   !(f.isClump && f.ignoreID == SnowScene.dockID && t < f.ignoreUntil) {
                    let s = d.surface(c)
                    if prevY >= s && p.y < s {
                        d.add(at: c, amount: (f.isClump ? 1.6 : f.size * 0.16) * Cfg.dockGain)
                        gone = true
                    }
                }
                // Then check window tops, front to back
                if !gone && !f.inFront { for item in order {
                    guard let pile = piles[item.id] else { continue }
                    if f.isClump && item.id == f.ignoreID && t < f.ignoreUntil { continue }
                    guard let c = pile.col(at: p.x), !pile.occ[c] else { continue }
                    let s = pile.surface(c)
                    if prevY >= s && p.y < s {
                        pile.add(at: c, amount: f.isClump ? 1.6 : f.size * 0.16)
                        gone = true
                        break
                    }
                } }
                // Finally the bottom of the screen
                if !gone, let g = ground, let c = g.col(at: p.x), p.y < g.surface(c) {
                    if !g.occ[c] { g.add(at: c, amount: f.isClump ? 1.6 : f.size * 0.12) }
                    gone = true
                }
            }
            if !gone {
                // Flakes that fall "behind" a window disappear
                if !f.inFront {
                    for item in order where item.rect.contains(p) { gone = true; break }
                }
                if p.y < -20 { gone = true }
                if f.isClump && (p.x < -80 || p.x > size.width + 80) { gone = true }
            }

            if gone {
                recycle(at: i)
            } else {
                f.node.position = p
                if !f.isClump { normal += 1 }
            }
            i -= 1
        }

        // Top up flakes (max 6 per frame so they don't appear in a row)
        let deficit = min(6, Cfg.targetFlakes - normal)
        if deficit > 0 { for _ in 0..<deficit { spawnFlake() } }
    }
}

// MARK: - Transparent full-screen window + menu bar icon

/// Lets the very first click reach the scene even though this app is never the active app
final class OverlaySKView: SKView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class OverlayWindow: NSPanel {
    // Stop macOS from pushing the window below the menu bar
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: OverlayWindow!
    var scene: SnowScene!
    var statusItem: NSStatusItem!
    var pauseItem: NSMenuItem!
    var lightsItem: NSMenuItem!
    var santaItem: NSMenuItem!
    var childrenItem: NSMenuItem!
    var icicleItems: [NSMenuItem] = []
    var amountItems: [NSMenuItem] = []
    var userPaused = false          // paused from the menu (SpriteKit's own isPaused also changes on sleep, so we can't rely on it)
    var sessionActive = true        // false while the screen is locked or another user is logged in

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let screen = NSScreen.screens.first else { return }
        // A non-activating panel can take a click (to grab a snowball) without stealing focus from your apps
        window = OverlayWindow(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true          // clicks pass straight through
        window.level = .floating                  // above normal windows, below the Dock and menu bar
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let view = OverlaySKView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.allowsTransparency = true
        view.preferredFramesPerSecond = 30
        view.ignoresSiblingOrder = true
        scene = SnowScene(size: screen.frame.size)
        scene.scaleMode = .resizeFill
        view.presentScene(scene)
        window.contentView = view
        window.setFrame(screen.frame, display: true)
        window.orderFrontRegardless()

        setupMenu()
        // Show the how-to-play tips once, the very first time the app opens
        if !UserDefaults.standard.bool(forKey: "seenGuide") {
            UserDefaults.standard.set(true, forKey: "seenGuide")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.showGuide() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)

        // Stop rendering while the display sleeps or the screen is locked; otherwise SpriteKit
        // logs "no drawables available" because nothing is being shown.
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            ws.addObserver(self, selector: #selector(suspendRendering), name: name, object: nil)
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            ws.addObserver(self, selector: #selector(wakeUp), name: name, object: nil)
        }
        ws.addObserver(self, selector: #selector(sessionResigned), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        ws.addObserver(self, selector: #selector(sessionBecameActive), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)

        // Safety net: every 2 seconds, if the snow should be falling but rendering is still stopped
        // (a missed wake-up notification, a display that came back differently...), start it again.
        let recoveryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.checkRendering() }
        recoveryTimer.tolerance = 0.4
    }

    var skView: SKView? { window.contentView as? SKView }

    @objc func suspendRendering() {
        skView?.isPaused = true
    }

    @objc func sessionResigned() {
        sessionActive = false
        suspendRendering()
    }

    @objc func sessionBecameActive() {
        sessionActive = true
        wakeUp()
    }

    /// Back from sleep or the lock screen: resume now, and once more a moment later,
    /// because the displays are sometimes still being set up when the first notification arrives
    @objc func wakeUp() {
        resumeRendering()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.resumeRendering() }
    }

    func resumeRendering() {
        // Stay paused if the user paused snow from the menu, or while the screen is locked
        guard !userPaused, sessionActive, CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
        screensChanged()                      // the screen may have changed while asleep (e.g. a monitor unplugged)
        scene.lastT = 0                       // don't count the time asleep as one huge frame
        scene.isPaused = false                // SpriteKit pauses the scene too when the view is paused
        skView?.isPaused = false
        window.orderFrontRegardless()
    }

    func checkRendering() {
        guard let v = skView, v.isPaused || scene.isPaused else { return }
        resumeRendering()
    }

    func setupMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "❄︎"
        let menu = NSMenu()

        pauseItem = NSMenuItem(title: "Pause Snow", action: #selector(togglePause), keyEquivalent: "p")
        pauseItem.target = self
        menu.addItem(pauseItem)

        let amount = NSMenuItem(title: "Snow Amount", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (title, n) in [("Off", 0), ("Light", 120), ("Medium", 260), ("Heavy", 500)] {
            let it = NSMenuItem(title: title, action: #selector(setAmount(_:)), keyEquivalent: "")
            it.target = self
            it.tag = n
            it.state = (n == Cfg.targetFlakes) ? .on : .off
            sub.addItem(it)
            amountItems.append(it)
        }
        amount.submenu = sub
        menu.addItem(amount)

        lightsItem = NSMenuItem(title: "Fairy Lights ✨", action: #selector(toggleLights), keyEquivalent: "l")
        lightsItem.target = self
        lightsItem.state = scene.lightsOn ? .on : .off
        menu.addItem(lightsItem)

        let tree = NSMenuItem(title: "Christmas Tree 🎄", action: #selector(addChristmasTree), keyEquivalent: "t")
        tree.target = self
        menu.addItem(tree)

        santaItem = NSMenuItem(title: "Santa 🎅", action: #selector(toggleSanta), keyEquivalent: "s")
        santaItem.target = self
        santaItem.state = scene.santaOn ? .on : .off
        menu.addItem(santaItem)

        childrenItem = NSMenuItem(title: "Kinder 🧒", action: #selector(toggleChildren), keyEquivalent: "k")
        childrenItem.target = self
        childrenItem.state = scene.childrenOn ? .on : .off
        menu.addItem(childrenItem)

        let iceMenu = NSMenuItem(title: "Icicles 🧊", action: nil, keyEquivalent: "")
        let iceOptions = NSMenu()
        for (level, title) in ["Off", "Light", "Medium", "Heavy"].enumerated() {
            let option = NSMenuItem(title: title, action: #selector(setIceAmount(_:)), keyEquivalent: "")
            option.target = self
            option.tag = level
            option.state = scene.icicleAmount == level ? .on : .off
            iceOptions.addItem(option)
            icicleItems.append(option)
        }
        iceMenu.submenu = iceOptions
        menu.addItem(iceMenu)

        let clear = NSMenuItem(title: "Clear Snow", action: #selector(clearSnow), keyEquivalent: "c")
        clear.target = self
        menu.addItem(clear)

        let guide = NSMenuItem(title: "How to Play ❔", action: #selector(showGuide), keyEquivalent: "")
        guide.target = self
        menu.addItem(guide)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    @objc func togglePause() {
        userPaused.toggle()
        if userPaused {
            scene.isPaused = true
            skView?.isPaused = true
            window.orderOut(nil)
            pauseItem.title = "Resume Snow"
        } else {
            pauseItem.title = "Pause Snow"
            resumeRendering()
        }
    }

    @objc func setAmount(_ sender: NSMenuItem) {
        scene.setSnowAmount(sender.tag)
        for it in amountItems { it.state = (it === sender) ? .on : .off }
    }

    @objc func setIceAmount(_ sender: NSMenuItem) {
        scene.setIcicleAmount(sender.tag)
        for option in icicleItems { option.state = option.tag == scene.icicleAmount ? .on : .off }
    }

    @objc func toggleChildren() {
        scene.setChildren(!scene.childrenOn)
        childrenItem.state = scene.childrenOn ? .on : .off
    }

    @objc func toggleSanta() {
        scene.setSanta(!scene.santaOn)
        santaItem.state = scene.santaOn ? .on : .off
    }

    @objc func addChristmasTree() {
        if !scene.addChristmasTree() { NSSound.beep() }
    }

    @objc func clearSnow() { scene.clearAll() }

    /// A small how-to-play note: the app has no window or Dock icon, so this is where people learn the tricks
    @objc func showGuide() {
        let alert = NSAlert()
        alert.messageText = "Welcome to WinterIsComing ❄️"
        alert.informativeText = """
        It's snowing on your desktop! Here's what you can do:

        🌨️  Stop live snowfall: Snow Amount → Off (everything else keeps playing)
        ⚪  Roll a snowball: slide your mouse sideways over snow
        🎳  Push it: roll one snowball into another
        🖐️  Carry it: hold the left mouse button on a snowball and drag
        ⛄  Build a snowman: stack three snowballs
        🪟  Make snow fly: drag a window
        🧒  Children: ❄︎ menu → Kinder; watch a snowball fight, Santa and gift surprises
        🧊  Icicles: ❄︎ menu → Icicles → Light / Medium / Heavy; click to break
        🎅  Santa: ❄︎ menu → Santa; watch for flying reindeer and falling presents
        🎄  Add a tree: ❄︎ menu → Christmas Tree; drag to move, double-click for lights
        ✨  Hang fairy lights: ❄︎ menu → Fairy Lights

        Find everything under the ❄︎ in your menu bar. To get snow on the Dock too, allow this app in System Settings → Privacy & Security → Accessibility.
        """
        alert.addButton(withTitle: "Let it snow!")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc func toggleLights() {
        scene.setLights(!scene.lightsOn)
        lightsItem.state = scene.lightsOn ? .on : .off
    }

    @objc func screensChanged() {
        guard let screen = NSScreen.screens.first else { return }
        if window.frame != screen.frame { window.setFrame(screen.frame, display: true) }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // no Dock icon
app.run()
