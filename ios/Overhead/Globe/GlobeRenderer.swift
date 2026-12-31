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
        var viewRotation: simd_float4x4
        var eye: SIMD3<Float>
        var sun: SIMD3<Float>
        var eyeFromAnchor: SIMD3<Float>
        var earth: SIMD3<Float>
        var viewport: SIMD2<Float>
        var focal: SIMD2<Float>
        var pixelScale: Float
        var secondsAhead: Float
        var lift: Float
        var magnification: Float
    }

    private struct SatelliteStyle {
        var color: SIMD4<UInt8>
        var size: Float
    }

    private struct Marker {
        var position: SIMD4<Float>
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
    private var norads: [Int] = []
    private var count = 0
    private var baseStyles: [SatelliteStyle] = []
    private var styleBuffer: MTLBuffer?
    private var positionBuffer: MTLBuffer?
    private var velocityBuffer: MTLBuffer?
    private var visible: [Bool] = []
    private var snapshot: OrbitSnapshot?
    private var filterVersion = -1
    private var chosenMagnification = 1.0
    private var magnification = 1.0
    /// Since the snapshot, for the frame being drawn. Satellites move in a straight line until the next one.
    private var secondsAhead = 0.0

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
    private var flight: (from: GlobeCamera, to: GlobeCamera, start: CFTimeInterval, duration: Double)?
    /// The satellite the camera is near, or on its way to or from.
    private var approach: Approach?
    private var isCloseUp = false
    /// Called when the camera starts or stops turning around a satellite.
    var onCloseUp: ((Bool) -> Void)?
    /// Called when satellites are drawn at a different enlargement.
    var onMagnification: ((Double) -> Void)?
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
        let approached = approach.map { norads[$0.satellite] }
        norads = catalog.satellites.map(\.norad)
        if let approached {
            if let i = catalog.index(norad: approached) { approach?.satellite = i } else { endApproach() }
        }
        // Everything below belongs to the previous catalog. The camera stays where it is.
        snapshot = nil
        positionBuffer = nil
        selection = nil
        orbitBuffer = nil
        filterVersion = -1
        count = catalog.satellites.count
        orbits = catalog.orbits
        let colors = catalog.categories.map { SIMD3<Float>(linearHex: $0.color) }
        baseStyles = catalog.satellites.map { s in
            let c = colors[s.category] * 255
            // Actual size, next to an Earth of radius 1. Of unknown size, there is nothing true to draw.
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
        secondsAhead = 0
        uploadPositions()
    }

    /// Relative to the satellite the camera is near, if any, so that they stay precise there.
    private func uploadPositions() {
        guard let snapshot else { return }
        var origin = SIMD3<Float>.zero, drift = SIMD3<Float>.zero
        if let i = approach?.satellite, !snapshot.positions[i].x.isNaN {
            origin = snapshot.positions[i]
            drift = snapshot.velocities[i]
        }
        let length = count * MemoryLayout<SIMD3<Float>>.stride
        // Decayed satellites go to the middle of Earth, which hides them.
        let positions = snapshot.positions.map { ($0.x.isNaN ? .zero : $0) - origin }
        let velocities = snapshot.velocities.map { $0 - drift }
        positionBuffer = device.makeBuffer(bytes: positions, length: length)
        velocityBuffer = device.makeBuffer(bytes: velocities, length: length)
    }

    /// From Earth's centre, in Earth radii. Nil once it has decayed.
    private func position(_ i: Int) -> SIMD3<Double>? {
        guard let snapshot, let p = snapshot.position(i) else { return nil }
        return (p + SIMD3<Double>(snapshot.velocities[i]) * secondsAhead) / 6371
    }

    /// Across, in Earth radii, as drawn. 0 when unknown.
    private func drawnSize(_ i: Int) -> Double { Double(baseStyles[i].size) * magnification }

    /// Where the satellite fills half the width of the screen at its actual size.
    private func closestDistance(_ i: Int) -> Double {
        GlobeCamera.closeUpDistance(size: Double(baseStyles[i].size), aspect: aspect)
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
        // A lap ends slightly off where it began, so it starts and ends across Earth from the satellite.
        for i in -samples / 2...samples / 2 {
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
        if let closeUp = request.closeUp {
            if closeUp { comeCloser() } else { leave() }
            return
        }
        if approach != nil {
            // Same place, looking at Earth again.
            let eye = camera.eye
            endApproach()
            camera.direction = simd_normalize(eye)
            camera.distance = simd_length(eye)
            camera.normalize()
        }
        var to = camera
        if let target = request.target {
            to.latitude = target.latitude
            to.longitude = target.longitude
        }
        to.distance = request.distance
        to.normalize()
        flight = (camera, to, CACurrentMediaTime(), 1.1)
    }

    /// Lets the camera come up to the selected satellite. False if there is nothing to come up to.
    private func startApproach() -> Bool {
        guard let selection, baseStyles[selection].size > 0, position(selection) != nil else { return false }
        // Still on the way back from another one.
        if let approach, approach.satellite != selection { return false }
        if approach == nil {
            approach = Approach(satellite: selection)
            uploadPositions()
        }
        approach?.isLeaving = false
        return true
    }

    private func comeCloser() {
        guard startApproach(), let selection, let p = position(selection) else { return }
        isFramed = true
        var to = camera
        to.direction = simd_normalize(p)
        to.distance = closestDistance(selection)
        flight = (camera, to, CACurrentMediaTime(), 3.5)
    }

    private func leave() {
        guard let approach, !approach.isLeaving else { return }
        self.approach?.isLeaving = true
        var to = camera
        to.distance = max(4, camera.distance)
        flight = (camera, to, CACurrentMediaTime(), 1.5)
    }

    private func endApproach() {
        approach = nil
        camera.center = .zero
        uploadPositions()
    }

    func setLift(_ value: Double) { liftTarget = value }

    func setMagnification(_ value: Double) { chosenMagnification = value }

    // MARK: - Touch

    private func touched() {
        // The way back to Earth cannot be stopped halfway.
        if approach?.isLeaving != true { flight = nil }
        idleRotation = false
        isFramed = true
        lastTouch = CACurrentMediaTime()
    }

    /// Degrees the globe turns per point of finger travel, so the ground follows the finger.
    private var degreesPerPoint: Double {
        if approach?.isClose == true { return 0.35 }
        let visible = min(camera.altitude, 7) * 2 * tan(GlobeCamera.fieldOfView / 2)
        return min(visible / Double(size.height) * 180 / .pi, 0.6)
    }

    func drag(by delta: CGPoint) {
        touched()
        spin = .zero
        let k = degreesPerPoint
        camera.longitude -= Double(delta.x) * k / max(cos(camera.latitude * .pi / 180), 0.35)
        camera.latitude += Double(delta.y) * k
        normalizeCamera()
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
        let scale = Double(max(scale, 0.01))
        if startApproach() || approach != nil {
            // It is a long way from planet to satellite, so close by each pinch goes further.
            camera.distance /= approach?.isClose == true ? scale * scale : scale
        } else {
            camera.distance = 1 + camera.altitude / scale
        }
        normalizeCamera()
    }

    /// During an approach, `Approach` decides how near the camera may come.
    private func normalizeCamera() {
        if approach == nil { camera.normalize() } else { camera.normalize(closest: 1e-9) }
    }

    /// The satellite closest to a tap, if one is within a fingertip. One too small to see cannot be tapped.
    func satellite(near tap: CGPoint) -> Int? {
        guard snapshot != nil, !visible.isEmpty else { return nil }
        let eye = camera.eye, lens = Lens(camera, aspect: aspect, lift: lift)
        let tapX = Double(tap.x), tapY = Double(tap.y)
        let width = Double(size.width), height = Double(size.height)
        var best: (id: Int, score: Double)?
        for i in 0..<count where visible[i] {
            guard let p = position(i) else { continue }
            let clip = lens.clip(fromEye: p - eye)
            guard clip.w > 0 else { continue }
            let across = GlobeCamera.pixelsAcross(size: drawnSize(i), depth: clip.w, viewportHeight: height)
            guard across * Double(pixelScale) >= 0.5 else { continue }
            let x = (clip.x / clip.w + 1) / 2 * width
            let y = (1 - clip.y / clip.w) / 2 * height
            let d = hypot(x - tapX, y - tapY)
            guard d < max(26, across / 2), d < (best?.score ?? .infinity), !Self.isBehindEarth(p, from: eye) else { continue }
            best = (i, d)
        }
        return best?.id
    }

    private static func isBehindEarth(_ p: SIMD3<Double>, from eye: SIMD3<Double>) -> Bool {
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
        if let approach, approach.satellite != selection { leave() }
        if let f = flight {
            let k = min((now - f.start) / f.duration, 1)
            let e = k * k * (3 - 2 * k)
            var turn = f.to.longitude - f.from.longitude
            if turn > 180 { turn -= 360 } else if turn < -180 { turn += 360 }
            camera.latitude = f.from.latitude + (f.to.latitude - f.from.latitude) * e
            camera.longitude = f.from.longitude + turn * e
            camera.distance = f.from.distance * pow(f.to.distance / f.from.distance, e)
            normalizeCamera()
            isFramed = true
            if k >= 1 { flight = nil }
        } else if simd_length(spin) > 0.05 {
            camera.longitude += spin.x * dt
            camera.latitude += spin.y * dt
            normalizeCamera()
            spin *= exp(-3.2 * dt)
        } else if idleRotation {
            camera.longitude -= 1.1 * dt
            camera.normalize()
        }
        // Without a snapshot, which is briefly so after an update, the camera waits where it is.
        if snapshot != nil, let i = approach?.satellite {
            if let p = position(i) {
                approach?.update(&camera, position: p, dt: dt, closest: closestDistance(i))
                if approach?.hasLeft(camera) == true { endApproach() }
            } else {
                endApproach()
                camera.normalize()
            }
        }
        let drawn = approach.map {
            Approach.magnification(chosenMagnification, distance: camera.distance, closest: closestDistance($0.satellite))
        } ?? chosenMagnification
        if drawn != magnification {
            magnification = drawn
            onMagnification?(drawn)
        }
        let closeUp = approach.map { $0.isClose && !$0.isLeaving } ?? false
        if closeUp != isCloseUp {
            isCloseUp = closeUp
            onCloseUp?(closeUp)
        }
        lift += (liftTarget - lift) * (1 - exp(-9 * dt))

        // Satellites crawl at this scale, so only motion under the finger needs 60 fps. Close by, the ground rushes past.
        let busy = flight != nil || approach?.isClose == true || simd_length(spin) > 0.05 || now - lastTouch < 1 || abs(liftTarget - lift) > 0.002
        view.preferredFramesPerSecond = busy ? 60 : 30
    }

    func draw(in view: MTKView) {
        let now = Date.now
        secondsAhead = min(max(now.timeIntervalSince(snapshot?.date ?? now), 0), 5)
        animate(view)
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let m = camera.viewProjection(aspect: aspect, lift: lift)
        let eye = camera.eye
        let anchor = approach.flatMap { position($0.satellite) } ?? .zero
        let (right, up, back) = camera.axes
        var uniforms = Uniforms(
            viewProjection: simd_float4x4(rounding: m),
            inverseViewProjection: simd_float4x4(rounding: m.inverse),
            viewRotation: simd_float4x4(rounding: simd_double4x4(rows: [
                SIMD4(right, 0), SIMD4(up, 0), SIMD4(back, 0), SIMD4(0, 0, 0, 1),
            ])),
            eye: SIMD3<Float>(eye),
            sun: SIMD3<Float>(Sidereal.sunDirection(at: now)),
            eyeFromAnchor: SIMD3<Float>(eye - anchor),
            earth: SIMD3<Float>(SIMD3(-simd_dot(right, eye), -simd_dot(up, eye), -simd_dot(back, eye))),
            viewport: SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height)),
            focal: SIMD2(Float(GlobeCamera.focal / aspect), Float(GlobeCamera.focal)),
            pixelScale: Float(pixelScale),
            secondsAhead: Float(secondsAhead),
            lift: Float(lift),
            magnification: Float(magnification))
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
            encoder.setDepthStencilState(ignoreDepth)
            encoder.setRenderPipelineState(satellites)
            encoder.setVertexBuffer(positionBuffer, offset: 0, index: 1)
            encoder.setVertexBuffer(velocityBuffer, offset: 0, index: 2)
            encoder.setVertexBuffer(styleBuffer, offset: 0, index: 3)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        drawMarkers(encoder)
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
            // The line joins points along the orbit, so up close it would miss the satellite.
            let opacity = approach?.isClose == true ? min(max((camera.distance - 0.1) / 0.2, 0), 1) * 0.7 : 0.7
            draw(orbitBuffer, segments: orbitPointCount - 1, stride: 1,
                 style: LineStyle(color: SIMD4(1, 1, 1, Float(opacity)), width: 1.2, rotation: Float(gmst)))
        }
    }

    /// Markers are flat discs that would sink into the ground, so they are hidden behind Earth here, not by depth.
    private func drawMarkers(_ encoder: MTLRenderCommandEncoder) {
        var list: [Marker] = []
        let eye = camera.eye, lens = Lens(camera, aspect: aspect, lift: lift)
        if let place {
            let p = SIMD3<Double>(Self.surface(place))
            if simd_dot(p, eye) > 1 {
                let clip = SIMD4<Float>(lens.clip(fromEye: p - eye))
                list.append(Marker(position: clip, color: SIMD4(Palette.placeLinear, 1), size: 9, ring: 0))
                list.append(Marker(position: clip, color: SIMD4(Palette.placeLinear, 0.75), size: 24, ring: 1.5))
            }
        }
        if let selection, let p = position(selection), !Self.isBehindEarth(p, from: eye) {
            // Only a ring to say where it is, until the satellite can be seen at its own size.
            let clip = lens.clip(fromEye: p - eye)
            let across = GlobeCamera.pixelsAcross(size: drawnSize(selection), depth: clip.w, viewportHeight: Double(size.height))
            if clip.w > 0, across < 16 {
                list.append(Marker(position: SIMD4<Float>(clip), color: SIMD4(1, 1, 1, 1), size: 24, ring: 1.8))
            }
        }
        guard !list.isEmpty else { return }
        encoder.setDepthStencilState(ignoreDepth)
        encoder.setRenderPipelineState(markers)
        encoder.setVertexBytes(list, length: list.count * MemoryLayout<Marker>.stride, index: 1)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: list.count)
    }
}
