import SwiftUI
import MyteamCore
import MyteamDesktop
import MetalKit
import CoreImage

/// Present the latest surface on arrival instead of waiting for the next AppKit update.
private final class VideoCanvas: MTKView {
    private let context: CIContext
    private let queue: MTLCommandQueue
    private let space = CGColorSpaceCreateDeviceRGB()
    var surface: VideoSurface? {
        didSet {
            if window?.occlusionState.contains(.visible) == true && !bounds.isEmpty {
                draw()
            } else {
                needsDisplay = true
            }
        }
    }

    init?(in rect: CGRect) {
        guard let gpu = MTLCreateSystemDefaultDevice(), let commands = gpu.makeCommandQueue() else { return nil }
        context = CIContext(mtlDevice: gpu, options: [.cacheIntermediates: false])
        queue = commands
        super.init(frame: rect, device: gpu)
        isPaused = true
        enableSetNeedsDisplay = true
        framebufferOnly = false
        if let metal = layer as? CAMetalLayer {
            metal.displaySyncEnabled = false
            metal.maximumDrawableCount = 2
        }
        autoresizingMask = [.width, .height]
    }
    required init(coder: NSCoder) { fatalError("init(coder:) unavailable") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let surface, let drawable = currentDrawable, let commands = queue.makeCommandBuffer() else { return }
        let image = CIImage(cvPixelBuffer: surface.buffer)
        let size = drawableSize
        let target = CGRect(origin: .zero, size: size)
        let scale = min(size.width/image.extent.width, size.height/image.extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let fitted = scaled.transformed(by: CGAffineTransform(translationX: target.midX-scaled.extent.midX,
                                                               y: target.midY-scaled.extent.midY))
        let scene = fitted.composited(over: CIImage(color: .black).cropped(to: target))
        context.render(scene, to: drawable.texture, commandBuffer: commands, bounds: target, colorSpace: space)
        commands.present(drawable)
        commands.commit()
    }
}

struct DesktopViewport: NSViewRepresentable {
    let session: DesktopSession
    let frame: DesktopImage
    let control: Bool

    func makeNSView(context: Context) -> RemoteScreen { RemoteScreen(session: session) }
    func updateNSView(_ view: RemoteScreen, context: Context) { view.display(frame, control: control) }
}

/// Only events directed to the focused viewer can reach the remote machine.
final class RemoteScreen: NSView {
    private let session: DesktopSession
    private var image: CGImage?
    private var canvas: VideoCanvas?
    private var dimensions: (width: Int, height: Int)?
    private var mask: UInt8 = 0
    private var keys = [UInt16: UInt32]()
    private var controlling = false
    private var tracking: NSTrackingArea?

    init(session: DesktopSession) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { session.control || session.ownerTouched != nil }

    override func layout() {
        super.layout()
        canvas?.frame = bounds
    }

    func present(_ surface: VideoSurface) { canvas?.surface = surface }

    func display(_ frame: DesktopImage, control: Bool) {
        session.screen = self
        dimensions = (frame.width, frame.height)
        switch frame {
        case .video(let surface):
            image = nil
            if canvas == nil, let video = VideoCanvas(in: bounds) {
                addSubview(video)
                canvas = video
            }
            present(session.latestVideo ?? surface)
        case .bitmap(let bitmap):
            canvas?.removeFromSuperview()
            canvas = nil
            guard let provider = CGDataProvider(data: bitmap.pixels as CFData) else { return }
            image = CGImage(width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bitsPerPixel: 32,
                            bytesPerRow: frame.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
                            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        if controlling != control {
            controlling = control
            mask = 0
            keys.removeAll()
            if control { window?.makeFirstResponder(self) }
            else if window?.firstResponder === self { window?.makeFirstResponder(nil) }
        }
        if canvas == nil { needsDisplay = true }
    }

    override func resignFirstResponder() -> Bool {
        session.releaseControl()
        return super.resignFirstResponder()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let region = NSTrackingArea(rect: .zero, options: [.inVisibleRect,.activeInKeyWindow,.mouseMoved],
                                    owner: self, userInfo: nil)
        tracking = region
        addTrackingArea(region)
    }

    private func area(_ image: (width: Int, height: Int)) -> CGRect {
        let scale = min(bounds.width / CGFloat(image.width), bounds.height / CGFloat(image.height))
        let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
        return CGRect(x: (bounds.width-w)/2, y: (bounds.height-h)/2, width: w, height: h)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        if let image, let dimensions { NSGraphicsContext.current?.cgContext.draw(image, in: area(dimensions)) }
    }

    /// While the operator acts, the owner's first press takes the screen back instead of reaching the remote.
    private func ownerTakesOver() -> Bool {
        guard !session.control, let touched = session.ownerTouched else { return false }
        touched()
        return true
    }
    private func pointer(_ event: NSEvent, press: UInt8 = 0, release: UInt8 = 0, wheel: UInt8 = 0) {
        if press != 0 || wheel != 0, ownerTakesOver() { return }
        guard session.control, window?.isKeyWindow == true, let image = dimensions else { return }
        let rect = area(image), point = convert(event.locationInWindow, from: nil)
        guard rect.width > 0, rect.height > 0, rect.contains(point) || mask != 0 else { return }
        if press != 0 { window?.makeFirstResponder(self) }
        guard window?.firstResponder === self else { return }
        let x = min(image.width-1, max(0, Int((point.x-rect.minX) * CGFloat(image.width) / rect.width)))
        let y = min(image.height-1, max(0, Int((rect.maxY-point.y) * CGFloat(image.height) / rect.height)))
        mask = (mask | press) & ~release
        if wheel != 0 { session.move(x, y, mask: mask | wheel) }
        session.move(x, y, mask: mask)
    }
    override func mouseMoved(with event: NSEvent) { pointer(event) }
    override func mouseDown(with event: NSEvent) { pointer(event, press: 1) }
    override func mouseDragged(with event: NSEvent) { pointer(event) }
    override func mouseUp(with event: NSEvent) { pointer(event, release: 1) }
    override func rightMouseDown(with event: NSEvent) { pointer(event, press: 4) }
    override func rightMouseDragged(with event: NSEvent) { pointer(event) }
    override func rightMouseUp(with event: NSEvent) { pointer(event, release: 4) }
    override func scrollWheel(with event: NSEvent) {
        if event.scrollingDeltaY != 0 { pointer(event, wheel: event.scrollingDeltaY > 0 ? 8 : 16) }
    }

    override func flagsChanged(with event: NSEvent) {
        for (flag, symbol): (NSEvent.ModifierFlags, UInt32) in [(.shift,0xffe1),(.control,0xffe3),(.option,0xffe9)] {
            let down = event.modifierFlags.contains(flag)
            if down != session.isPressed(symbol) { session.key(symbol, down) }
        }
    }
    override func keyDown(with event: NSEvent) {
        if ownerTakesOver() { return }
        guard session.control else { return }
        if event.keyCode == 53 { session.releaseControl(); return }
        guard !event.modifierFlags.contains(.command) else { return }
        let special: [UInt16: UInt32] = [36:0xff0d,76:0xff0d,48:0xff09,51:0xff08,117:0xffff,123:0xff51,
            124:0xff53,125:0xff54,126:0xff52,115:0xff50,119:0xff57,116:0xff55,121:0xff56]
        let symbol: UInt32
        if let code = special[event.keyCode] { symbol = code }
        else if let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first,
                scalar.value >= 32, scalar.value < 0xf700 {
            symbol = scalar.value <= 255 ? scalar.value : scalar.value | 0x01000000
        } else { return }
        keys[event.keyCode] = symbol
        session.key(symbol, true)
    }
    override func keyUp(with event: NSEvent) {
        if let symbol = keys.removeValue(forKey: event.keyCode) { session.key(symbol, false) }
    }
}
