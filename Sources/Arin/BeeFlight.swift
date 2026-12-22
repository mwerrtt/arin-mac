import SwiftUI
import ImageIO

enum BeePose: String, CaseIterable {
    case scan, sweep, wait, joy
    static let count = 16

    func frame(_ index: Int) -> CGImage? {
        guard let url = Bundle.assets.url(forResource: rawValue + String(index),
                                          withExtension: "png", subdirectory: "Bee"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    func fps(motion: Motion, playing: Bool, visible: Bool) -> Int {
        guard playing, visible, motion != .off else { return 0 }
        if motion == .calm || self == .wait || ProcessInfo.processInfo.isLowPowerModeEnabled { return 8 }
        return 16
    }
}

/// Core Animation plays a single Blender clip. No display link or SwiftUI timer.
struct BeeSprite: NSViewRepresentable {
    let pose: BeePose
    let playing: Bool
    var previewMotion: Motion? = nil
    @AppStorage("motion") private var motion = Motion.lively
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase

    func makeNSView(context: Context) -> BeePlayer { BeePlayer(frame: .zero) }
    func updateNSView(_ view: BeePlayer, context: Context) {
        view.configure(pose, motion: previewMotion ?? motion, playing: playing && !reduced && phase == .active)
    }
    static func dismantleNSView(_ view: BeePlayer, coordinator: ()) { view.stop() }
}

final class BeePlayer: NSView {
    private var pose = BeePose.scan
    private var motion = Motion.off
    private var playing = false
    private var current: BeePose?
    private var rate = 0
    private let sprite = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        sprite.contentsGravity = .resizeAspect
        layer?.addSublayer(sprite)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sprite.frame = bounds
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            center.addObserver(self, selector: #selector(refresh),
                               name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        refresh()
    }

    override func viewDidHide() { super.viewDidHide(); stop() }
    override func viewDidUnhide() { super.viewDidUnhide(); refresh() }

    func configure(_ pose: BeePose, motion: Motion, playing: Bool) {
        self.pose = pose
        self.motion = motion
        self.playing = playing
        refresh()
    }

    func stop() {
        sprite.removeAnimation(forKey: "flight")
        rate = 0
    }

    @objc private func refresh() {
        let visible = window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
        let next = pose.fps(motion: motion, playing: playing, visible: visible)
        guard current != pose || next != rate else { return }
        stop()
        if current != pose {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sprite.contents = pose.frame(0) ?? Artwork.bee.cgImage(forProposedRect: nil, context: nil, hints: nil)
            CATransaction.commit()
            current = pose
        }
        guard next > 0, let first = sprite.contents else { return }
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = [first] + (1..<BeePose.count).compactMap { pose.frame($0) as Any? }
        animation.duration = Double(BeePose.count) / Double(next)
        animation.calculationMode = .discrete
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = true
        sprite.add(animation, forKey: "flight")
        rate = next
    }
}
