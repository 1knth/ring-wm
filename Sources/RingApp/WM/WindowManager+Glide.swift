import CoreGraphics
import Foundation
import RingPolicy

struct SpringAxis {
    var position: Double
    var velocity: Double = 0

    mutating func step(to target: Double, omega: Double, dt: Double) {
        let offset = position - target
        let decay = exp(-omega * dt)
        let rate = velocity + omega * offset
        position = target + (offset + rate * dt) * decay
        velocity = (velocity - omega * rate * dt) * decay
    }

    func isSettled(at target: Double) -> Bool {
        abs(position - target) < 1 && abs(velocity) < 40
    }
}

struct Glide {
    var x: SpringAxis
    var y: SpringAxis
    var size: CGSize
    var target: CGRect
    var lastSent: CGPoint
    var age: TimeInterval = 0
    var needsShrink: Bool
    var isLanding = false

    init(from start: CGRect, to target: CGRect) {
        let glideSize = CGSize(width: min(start.width, target.width), height: min(start.height, target.height))
        x = SpringAxis(position: Double(start.minX))
        y = SpringAxis(position: Double(start.minY))
        size = glideSize
        self.target = target
        lastSent = start.origin
        needsShrink = abs(glideSize.width - start.width) > 1 || abs(glideSize.height - start.height) > 1
    }

    var origin: CGPoint {
        CGPoint(x: x.position.rounded(), y: y.position.rounded())
    }

    var frame: CGRect {
        CGRect(origin: origin, size: size)
    }

    mutating func retarget(_ newTarget: CGRect) {
        let nextSize = CGSize(width: min(size.width, newTarget.width), height: min(size.height, newTarget.height))
        needsShrink = needsShrink || abs(nextSize.width - size.width) > 1 || abs(nextSize.height - size.height) > 1
        size = nextSize
        target = newTarget
        age = 0
        isLanding = false
    }

    mutating func step(omega: Double, dt: Double, timeout: TimeInterval) -> Bool {
        age += dt
        x.step(to: Double(target.minX), omega: omega, dt: dt)
        y.step(to: Double(target.minY), omega: omega, dt: dt)
        let done = x.isSettled(at: Double(target.minX)) && y.isSettled(at: Double(target.minY))
        return done || age >= timeout
    }
}

extension WindowManager {
    func canGlide(from start: CGRect, to target: CGRect) -> Bool {
        guard config.animationDuration > 0, !reducesMotion() else { return false }
        return Self.bothEdgesMove(target.minX - start.minX, target.maxX - start.maxX)
            || Self.bothEdgesMove(target.minY - start.minY, target.maxY - start.maxY)
    }

    private static func bothEdgesMove(_ near: CGFloat, _ far: CGFloat) -> Bool {
        (near > 1 && far > 1) || (near < -1 && far < -1)
    }

    func enqueueGlide(_ window: UInt32, from start: CGRect, to target: CGRect) {
        if glides[window] != nil {
            glides[window]?.retarget(target)
        } else {
            glides[window] = Glide(from: start, to: target)
        }
    }

    func startGlideLoopIfNeeded() {
        guard glideLink == nil, glides.values.contains(where: { !$0.isLanding }) else { return }
        glideLink = scheduler.displayLink { [weak self] dt in self?.stepGlides(dt: dt) }
    }

    func cancelGlide(_ window: UInt32) {
        guard glides.removeValue(forKey: window) != nil else { return }
        stopGlideLinkIfIdle()
    }

    func stopGlideLinkIfIdle() {
        if !glides.values.contains(where: { !$0.isLanding }) {
            glideLink?.cancel()
            glideLink = nil
        }
    }

    private func stepGlides(dt: TimeInterval) {
        let response = Double(config.animationDuration) / 1000
        let omega = 7.5 / max(response, 0.01)
        let timeout = max(response * 2, 0.4)
        for (id, var glide) in glides where !glide.isLanding {
            guard let record = records[id], record.stage == .managed, !record.isDragged,
                  !record.facts.isChangingFullscreen, modifierDrag?.window != id,
                  !isMissionControlActive, !isPausedForPermission,
                  ledger.requested(id).map({ FrameLedger.same($0, glide.target) }) == true else {
                glides[id] = nil
                ledger.failed(id, requested: glide.target)
                continue
            }
            if glide.step(omega: omega, dt: dt, timeout: timeout) {
                glide.isLanding = true
                glides[id] = glide
                write(glide.target, to: record, current: CGRect(origin: glide.lastSent, size: glide.size))
                continue
            }
            let nextOrigin = glide.origin
            if glide.needsShrink {
                glide.needsShrink = false
                glide.lastSent = nextOrigin
                let shrunk = CGRect(origin: nextOrigin, size: glide.size)
                glides[id] = glide
                apps.setFrame(id, pid: record.pid, to: shrunk, current: record.facts.frame) { [weak self] actual in
                    guard let self, let actual else { return }
                    self.glides[id]?.size = actual.size
                    self.scheduleCommit()
                }
                continue
            }
            if nextOrigin != glide.lastSent {
                apps.glide(id, pid: record.pid, to: nextOrigin)
                glide.lastSent = nextOrigin
            }
            glides[id] = glide
        }
        stopGlideLinkIfIdle()
    }
}
