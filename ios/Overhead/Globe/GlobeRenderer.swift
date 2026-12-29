import MetalKit
import simd
import UIKit

/// Draws Earth and every satellite with Metal, and owns the camera.
@MainActor
final class GlobeRenderer: NSObject, MTKViewDelegate {
    // These four mirror the structs in GlobeShaders.metal.
    private struct Uniforms {
        var viewProjection: simd_float4x4
        var inverseViewProjection: simd_float4x4
        var eye: SIMD3<Float>
        var sun: SIMD3<Float>
        var viewport: SIMD2<Float>
        var pixelScale: Float
        var secondsAhead: Float
        var satelliteScale: Float
    }

    private struct SatelliteStyle {
        var color: SIMD4<UInt8>
        var size: Float
    }

    private struct Marker {
        var position: SIMD3<Float>
        var color: SIMD4<Float>
        var size: Float
        var ring: Float
    }

    private struct LineStyle {
        var color: SIMD4<Float>
        var width: Float
        var rotation: Float
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let sky, earth, satellites, markers, lines: MTLRenderPipelineState
    private let writeDepth, testDepth, ignoreDepth: MTLDepthStencilState
    private let dayTexture, nightTexture: MTLTexture
    private let gridVertices, gridIndices: MTLBuffer
    private let gridIndexCount: Int

    private var catalogID: UUID?
    private var count = 0
    private var baseStyles: [SatelliteStyle] = []
    private var styleBuffer: MTLBuffer?
    private var positionBuffer: MTLBuffer?
    private var velocityBuffer: MTLBuffer?
    private var visible: [Bool] = []
    private var snapshot: OrbitSnapshot?
    private var filterVersion = -1
    private var magnification = 1.0

    private var orbits: [SGP4] = []
    private var selection: Int?
    /// One lap of the selected orbit, in the frame that does not turn with Earth.
    private var orbitBuffer: MTLBuffer?
    private var orbitPointCount = 0

    private var place: GeoPoint?
    private var rayBuffer: MTLBuffer?
    private var rayCount = 0

    private(set) var camera = GlobeCamera()
    private var size = CGSize(width: 1, height: 1)
    private var pixelScale: CGFloat = 1
    private var isFramed = false
    private var lift = 0.0
    private var liftTarget = 0.0

    private var flightID: UUID?
    private var flight: (from: GlobeCamera, to: GlobeCamera, start: CFTimeInterval)?
    private var spin = SIMD2<Double>.zero   // degrees per second, longitude and latitude
    private var idleRotation = !UIAccessibility.isReduceMotionEnabled
    private var lastFrame: CFTimeInterval = 0
    private var lastTouch: CFTimeInterval = 0

    init?(view: MTKView) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }
        self.device = device
        self.queue = queue

        view.device = device
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.depthStencilPixelFormat = .depth32Float
        view.sampleCount = 4
        view.clearColor = MTLClearColor(red: 0.0015, green: 0.0024, blue: 0.0048, alpha: 1)

        func pipeline(_ name: String, blends: Bool) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "\(name)Vertex")
            d.fragmentFunction = library.makeFunction(name: "\(name)Fragment")
            d.rasterSampleCount = view.sampleCount
            d.depthAttachmentPixelFormat = view.depthStencilPixelFormat
            let color = d.colorAttachments[0]!
            color.pixelFormat = view.colorPixelFormat
            color.isBlendingEnabled = blends
            color.sourceRGBBlendFactor = .sourceAlpha
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.sourceAlphaBlendFactor = .one
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: d)
        }
        func depth(_ compare: MTLCompareFunction, writes: Bool) -> MTLDepthStencilState? {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = writes
            return device.makeDepthStencilState(descriptor: d)
        }
        let loader = MTKTextureLoader(device: device)
        func texture(_ name: String) throws -> MTLTexture {
            guard let url = Bundle.main.url(forResource: name, withExtension: "jpg") else {
                throw Catalog.LoadError.missing("\(name).jpg")
            }
            return try loader.newTexture(URL: url, options: [
                .SRGB: true, .generateMipmaps: true, .allocateMipmaps: true,
                .textureStorageMode: MTLStorageMode.private.rawValue,
            ])
        }

        // Earth as a longitude/latitude grid; the last column repeats the first at the date line.
        let columns = 160, rows = 80
        var vertices: [Float] = []
        var indices: [UInt16] = []
        for y in 0...rows {
            for x in 0...columns { vertices += [Float(x) / Float(columns), Float(y) / Float(rows)] }
        }
        for y in 0..<rows {
            for x in 0..<columns {
                let a = UInt16(y * (columns + 1) + x), b = a + 1
                let c = a + UInt16(columns + 1), d = c + 1
                indices += [a, c, b, b, c, d]
            }
        }
        do {
            sky = try pipeline("sky", blends: false)
            earth = try pipeline("earth", blends: false)
            satellites = try pipeline("satellite", blends: true)
            markers = try pipeline("marker", blends: true)
            lines = try pipeline("line", blends: true)
            dayTexture = try texture("earth-day")
            nightTexture = try texture("earth-night")
        } catch {
            return nil
        }
        guard let write = depth(.less, writes: true), let test = depth(.less, writes: false),
              let ignore = depth(.always, writes: false),
              let vertexBuffer = device.makeBuffer(bytes: vertices, length: vertices.count * 4),
              let indexBuffer = device.makeBuffer(bytes: indices, length: indices.count * 2) else { return nil }
        writeDepth = write
        testDepth = test
        ignoreDepth = ignore
        gridVertices = vertexBuffer
        gridIndices = indexBuffer
        gridIndexCount = indices.count
        super.init()
        view.delegate = self
    }

    // MARK: - Input from the app

    func setCatalog(_ catalog: Catalog) {
        guard catalog.id != catalogID else { return }
        catalogID = catalog.id
        // Everything below belongs to the previous catalog. The camera stays where it is.
        snapshot = nil
        selection = nil
        orbitBuffer = nil
        filterVersion = -1
        count = catalog.satellites.count
        orbits = catalog.orbits
        let colors = catalog.categories.map { SIMD3<Float>(linearHex: $0.color) }
        baseStyles = catalog.satellites.map { s in
            let c = colors[s.category] * 255
            // Actual size, next to an Earth of radius 1. Without a published size there is nothing true to draw.
            let size = s.sizeKnown ? GlobeCamera.earthRadii(meters: s.sizeM) : 0
            return SatelliteStyle(color: SIMD4(UInt8(c.x), UInt8(c.y), UInt8(c.z), 235), size: Float(size))
        }
    }

    func setVisible(_ visible: [Bool], version: Int) {
        guard version != filterVersion, visible.count == count else { return }
        filterVersion = version
        self.visible = visible
        var styles = baseStyles
        for i in styles.indices where !visible[i] { styles[i].color.w = 0 }
        styleBuffer = device.makeBuffer(bytes: styles, length: styles.count * MemoryLayout<SatelliteStyle>.stride)
    }

    func setSnapshot(_ new: OrbitSnapshot) {
        guard snapshot?.date != new.date, new.positions.count == count else { return }
        snapshot = new
        let length = new.positions.count * MemoryLayout<SIMD3<Float>>.stride
        let drawable = new.positions.map { $0.x.isNaN ? .zero : $0 }
        positionBuffer = device.makeBuffer(bytes: drawable, length: length)
        velocityBuffer = device.makeBuffer(bytes: new.velocities, length: length)
    }

    func setSelection(_ new: Int?) {
        guard new != selection else { return }
        selection = new
        orbitBuffer = nil
        guard let new else { return }
        idleRotation = false
        let orbit = orbits[new], start = Date.now
        let samples = 256
        var points: [SIMD3<Float>] = []
        for i in 0...samples {
            let t = start.addingTimeInterval(Double(i) / Double(samples) * orbit.periodMinutes * 60)
            guard let s = orbit.state(at: t) else { return }
            points.append(SIMD3<Float>(s.position / 6371))
        }
        orbitPointCount = points.count
        orbitBuffer = device.makeBuffer(bytes: points, length: points.count * MemoryLayout<SIMD3<Float>>.stride)
    }

    /// The pinned place, with sight lines to the highest satellites above it.
    func setPlace(_ point: GeoPoint?, overhead: [OverheadRow]) {
        place = point
        rayCount = 0
        guard let point, let snapshot else { return }
        let ground = Self.surface(point)
        var points: [SIMD3<Float>] = []
        for row in overhead.prefix(14) { points += [ground, snapshot.positions[row.id] / 6371] }
        guard !points.isEmpty else { return }
        rayCount = points.count / 2
        rayBuffer = device.makeBuffer(bytes: points, length: points.count * MemoryLayout<SIMD3<Float>>.stride)
    }

    func fly(_ request: Flight?) {
        guard let request, request.id != flightID else { return }
        flightID = request.id
        idleRotation = false
        spin = .zero
        var to = camera
        if let target = request.target {
            to.latitude = target.latitude
            to.longitude = target.longitude
        }
        to.distance = request.distance
        to.normalize()
        flight = (camera, to, CACurrentMediaTime())
    }

    func setLift(_ value: Double) { liftTarget = value }

    func setMagnification(_ value: Double) { magnification = value }

    // MARK: - Touch

    private func touched() {
        flight = nil
        idleRotation = false
        isFramed = true
        lastTouch = CACurrentMediaTime()
    }

    /// Degrees the globe turns per point of finger travel, so the ground follows the finger.
    private var degreesPerPoint: Double {
        let visible = min(camera.altitude, 7) * 2 * tan(GlobeCamera.fieldOfView / 2)
        return min(visible / Double(size.height) * 180 / .pi, 0.6)
    }

    func drag(by delta: CGPoint) {
        touched()
        spin = .zero
        let k = degreesPerPoint
        camera.longitude -= Double(delta.x) * k / max(cos(camera.latitude * .pi / 180), 0.35)
        camera.latitude += Double(delta.y) * k
        camera.normalize()
    }

    func release(velocity: CGPoint) {
        let k = degreesPerPoint
        spin = SIMD2(-Double(velocity.x) * k / max(cos(camera.latitude * .pi / 180), 0.35), Double(velocity.y) * k)
    }

    func stop() {
        touched()
        spin = .zero
    }

    func zoom(by scale: CGFloat) {
        touched()
        camera.distance = 1 + camera.altitude / Double(max(scale, 0.01))
        camera.normalize()
    }

    /// The drawn satellite closest to a tap, if one is within a fingertip. One too small to see cannot be tapped.
    func satellite(near tap: CGPoint) -> Int? {
        guard let snapshot, !visible.isEmpty else { return nil }
        let m = viewProjection
        let eye = SIMD3<Float>(camera.eye)
        let scale = Float(GlobeCamera.satelliteScale(magnification: magnification,
                                                     viewportHeight: Double(size.height * pixelScale)))
        var best: (id: Int, score: CGFloat)?
        for i in 0..<count where visible[i] && !snapshot.positions[i].x.isNaN {
            let p = snapshot.positions[i] / 6371
            let clip = m * SIMD4(p, 1)
            guard clip.w > 0 else { continue }
            let across = baseStyles[i].size * scale / clip.w
            guard across >= 1 else { continue }
            let x = (CGFloat(clip.x / clip.w) + 1) / 2 * size.width
            let y = (1 - CGFloat(clip.y / clip.w)) / 2 * size.height
            let d = hypot(x - tap.x, y - tap.y)
            guard d < max(26, CGFloat(across) / pixelScale / 2), d < (best?.score ?? .infinity), !Self.isBehindEarth(p, from: eye) else { continue }
            best = (i, d)
        }
        return best?.id
    }

    private static func isBehindEarth(_ p: SIMD3<Float>, from eye: SIMD3<Float>) -> Bool {
        let d = p - eye
        let t = -simd_dot(eye, d) / simd_length_squared(d)
        guard t > 0, t < 1 else { return false }
        return simd_length_squared(eye + d * t) < 1
    }

    private static func surface(_ p: GeoPoint) -> SIMD3<Float> {
        let lat = Float(p.latitude) * .pi / 180, lon = Float(p.longitude) * .pi / 180
        return SIMD3(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat)) * 1.002
    }

    // MARK: - Drawing

    private var aspect: Double { Double(size.width / max(size.height, 1)) }
    private var viewProjection: simd_float4x4 { camera.viewProjection(aspect: aspect, lift: lift) }

    func mtkView(_ view: MTKView, drawableSizeWillChange drawable: CGSize) {
        size = view.bounds.size
        pixelScale = size.width > 0 ? drawable.width / size.width : 1
        if !isFramed, size.width > 1 {
            camera.distance = GlobeCamera.framingDistance(aspect: aspect, fraction: 0.8)
        }
    }

    private func animate(_ view: MTKView) {
        let now = CACurrentMediaTime()
        let dt = min(now - lastFrame, 0.1)
        lastFrame = now
        if let f = flight {
            let k = min((now - f.start) / 1.1, 1)
            let e = k * k * (3 - 2 * k)
            var turn = f.to.longitude - f.from.longitude
            if turn > 180 { turn -= 360 } else if turn < -180 { turn += 360 }
            camera.latitude = f.from.latitude + (f.to.latitude - f.from.latitude) * e
            camera.longitude = f.from.longitude + turn * e
            camera.distance = f.from.distance * pow(f.to.distance / f.from.distance, e)
            camera.normalize()
            isFramed = true
            if k >= 1 { flight = nil }
        } else if simd_length(spin) > 0.05 {
            camera.longitude += spin.x * dt
            camera.latitude += spin.y * dt
            camera.normalize()
            spin *= exp(-3.2 * dt)
        } else if idleRotation {
            camera.longitude -= 1.1 * dt
            camera.normalize()
        }
        lift += (liftTarget - lift) * (1 - exp(-9 * dt))

        // Satellites crawl at this scale, so only motion under the finger needs 60 fps.
        let busy = flight != nil || simd_length(spin) > 0.05 || now - lastTouch < 1 || abs(liftTarget - lift) > 0.002
        view.preferredFramesPerSecond = busy ? 60 : 30
    }

    func draw(in view: MTKView) {
        animate(view)
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let now = Date.now
        let m = viewProjection
        var uniforms = Uniforms(
            viewProjection: m,
            inverseViewProjection: m.inverse,
            eye: SIMD3<Float>(camera.eye),
            sun: SIMD3<Float>(Sidereal.sunDirection(at: now)),
            viewport: SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height)),
            pixelScale: Float(pixelScale),
            secondsAhead: Float(min(max(now.timeIntervalSince(snapshot?.date ?? now), 0), 5)),
            satelliteScale: Float(GlobeCamera.satelliteScale(magnification: magnification,
                                                             viewportHeight: Double(view.drawableSize.height))))
        let uniformSize = MemoryLayout<Uniforms>.stride
        encoder.setVertexBytes(&uniforms, length: uniformSize, index: 0)
        encoder.setFragmentBytes(&uniforms, length: uniformSize, index: 0)

        encoder.setDepthStencilState(ignoreDepth)
        encoder.setRenderPipelineState(sky)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        encoder.setDepthStencilState(writeDepth)
        encoder.setRenderPipelineState(earth)
        encoder.setVertexBuffer(gridVertices, offset: 0, index: 1)
        encoder.setFragmentTexture(dayTexture, index: 0)
        encoder.setFragmentTexture(nightTexture, index: 1)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: gridIndexCount, indexType: .uint16,
                                      indexBuffer: gridIndices, indexBufferOffset: 0)

        encoder.setDepthStencilState(testDepth)
        drawLines(encoder, at: now)
        if let positionBuffer, let velocityBuffer, let styleBuffer {
            encoder.setRenderPipelineState(satellites)
            encoder.setVertexBuffer(positionBuffer, offset: 0, index: 1)
            encoder.setVertexBuffer(velocityBuffer, offset: 0, index: 2)
            encoder.setVertexBuffer(styleBuffer, offset: 0, index: 3)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        drawMarkers(encoder, secondsAhead: uniforms.secondsAhead)
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    private func drawLines(_ encoder: MTLRenderCommandEncoder, at now: Date) {
        func draw(_ buffer: MTLBuffer, segments: Int, stride: UInt32, style: LineStyle) {
            var style = style, stride = stride
            encoder.setRenderPipelineState(lines)
            encoder.setVertexBuffer(buffer, offset: 0, index: 1)
            encoder.setVertexBytes(&style, length: MemoryLayout<LineStyle>.stride, index: 2)
            encoder.setVertexBytes(&stride, length: 4, index: 3)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: segments)
        }
        if let rayBuffer, rayCount > 0 {
            draw(rayBuffer, segments: rayCount, stride: 2,
                 style: LineStyle(color: SIMD4(Palette.placeLinear, 0.4), width: 0.8, rotation: 0))
        }
        if let orbitBuffer {
            let gmst = Sidereal.gmst(julianDate: now.julianDate)
            draw(orbitBuffer, segments: orbitPointCount - 1, stride: 1,
                 style: LineStyle(color: SIMD4(1, 1, 1, 0.7), width: 1.2, rotation: Float(gmst)))
        }
    }

    /// Markers are flat discs that would sink into the ground, so they are hidden behind Earth here, not by depth.
    private func drawMarkers(_ encoder: MTLRenderCommandEncoder, secondsAhead: Float) {
        var list: [Marker] = []
        let eye = SIMD3<Float>(camera.eye)
        if let place, simd_dot(Self.surface(place), eye) > 1 {
            let p = Self.surface(place)
            list.append(Marker(position: p, color: SIMD4(Palette.placeLinear, 1), size: 9, ring: 0))
            list.append(Marker(position: p, color: SIMD4(Palette.placeLinear, 0.75), size: 24, ring: 1.5))
        }
        if let selection, let snapshot, !snapshot.positions[selection].x.isNaN {
            let p = (snapshot.positions[selection] + snapshot.velocities[selection] * secondsAhead) / 6371
            if !Self.isBehindEarth(p, from: eye) {
                // Only a ring to say where it is. The satellite itself is drawn at its own size, if that can be seen.
                list.append(Marker(position: p, color: SIMD4(1, 1, 1, 1), size: 24, ring: 1.8))
            }
        }
        guard !list.isEmpty else { return }
        encoder.setDepthStencilState(ignoreDepth)
        encoder.setRenderPipelineState(markers)
        encoder.setVertexBytes(list, length: list.count * MemoryLayout<Marker>.stride, index: 1)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: list.count)
    }
}
