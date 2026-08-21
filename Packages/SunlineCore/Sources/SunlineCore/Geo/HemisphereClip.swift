import Foundation

/// Clipping a closed spherical ring to the visible hemisphere of an
/// ``OrthographicProjection`` — the one operation both the coastline fill and the
/// day/night terminator depend on.
///
/// The far hemisphere folds back onto the near one under orthographic projection, so a
/// ring that straddles the limb cannot simply be projected and joined: the far part has
/// to be cut away and the cut closed **along the limb arc**, not with a straight chord
/// across the disc. Closing with a chord is the "vertical band" bug; doing it once, in
/// one tested place, is why this lives here rather than being written out at each call
/// site.
///
/// Two products from the same cut:
///
///   * ``OrthographicProjection/visibleArcs(of:)`` — the visible portions as open
///     polylines, for stroking the terminator line;
///   * ``OrthographicProjection/clippedToVisibleHemisphere(_:)`` — closed, fillable
///     polygons, with every limb-straddling gap bridged by the rim arc and the ring's
///     winding preserved so a set of rings whose orientation encodes fill-vs-hole
///     (coastlines with lakes) still fills correctly under the non-zero rule.
extension OrthographicProjection {

    /// The visible portions of `ring` as open polylines, split at every limb crossing.
    /// A ring wholly on the near hemisphere returns one polyline (its whole self);
    /// wholly on the far hemisphere returns none. Endpoints of a straddling arc sit
    /// exactly on the rim (the interpolated limb crossing), so a stroked line meets the
    /// globe's edge cleanly.
    public func visibleArcs(of ring: [Coordinate]) -> [[ProjectedPoint]] {
        RingClip(projection: self, ring: ring).visibleArcs()
    }

    /// `ring` clipped to the visible hemisphere as closed, fillable polygons. A ring
    /// wholly on the near hemisphere returns one polygon (itself); wholly on the far
    /// hemisphere returns none; a straddling ring returns one polygon per visible loop,
    /// each closed along the rim on the side its winding demands (never a chord).
    public func clippedToVisibleHemisphere(_ ring: [Coordinate]) -> [[ProjectedPoint]] {
        RingClip(projection: self, ring: ring).filledPolygons()
    }
}

/// One ring's worth of clipping state: the projected vertices, their visibility, and the
/// limb crossings between them. Built once, then asked for either open arcs or closed
/// polygons.
private struct RingClip {
    let projection: OrthographicProjection

    /// Unit vectors of the ring's vertices, with any explicit closing duplicate removed
    /// (the data repeats the first point) so the ring is treated as implicitly cyclic.
    let vectors: [SphereVector]
    let visible: [Bool]

    /// Rim samples are laid down so no bridge chord exceeds this in disc radii. Real
    /// coastline steps at this scale are ~0.01–0.06 radii, so a bridge is never the
    /// longest thing on screen; a spurious across-the-disc chord (~1–2 radii) always is.
    private static let rimChordTarget = 0.03

    init(projection: OrthographicProjection, ring: [Coordinate]) {
        self.projection = projection
        var coordinates = ring
        if coordinates.count >= 2, coordinates.first == coordinates.last {
            coordinates.removeLast()
        }
        let vectors = coordinates.map(SphereVector.init)
        self.vectors = vectors
        self.visible = vectors.map {
            projection.cosCentralAngle($0) >= -OrthographicProjection.rimTolerance
        }
    }

    // MARK: - Shared boundary walk

    /// One node of the ring walked in order: either a visible vertex, or a limb crossing
    /// (tagged with whether the ring is *entering* the visible hemisphere there).
    private enum Node {
        case vertex(ProjectedPoint)
        case crossing(ProjectedPoint, isEnter: Bool)
    }

    /// Walk the ring once, emitting each visible vertex and, on every edge whose ends
    /// differ in visibility, the interpolated limb crossing. The result is cyclic in
    /// ring order; crossings alternate enter/leave around it.
    private func boundary() -> [Node] {
        let n = vectors.count
        guard n > 0 else { return [] }
        var nodes: [Node] = []
        nodes.reserveCapacity(n + 8)
        for i in 0..<n {
            let j = (i + 1) % n
            if visible[i] { nodes.append(.vertex(projection.projectIgnoringCull(vectors[i]))) }
            if visible[i] != visible[j] {
                let point = projection.projectIgnoringCull(
                    limbCrossing(from: vectors[i], to: vectors[j]))
                nodes.append(.crossing(point, isEnter: !visible[i]))
            }
        }
        return nodes
    }

    /// The unit point where the great-circle arc from `a` to `b` crosses the limb
    /// (`cosCentralAngle == 0`), where `a` is on the visible side and `b` on the far
    /// side. It is the intersection of the arc's plane (normal `a × b`) with the limb
    /// plane (normal `centerVector`); of the two antipodal solutions, the one on the
    /// short arc between `a` and `b`.
    private func limbCrossing(from a: SphereVector, to b: SphereVector) -> SphereVector {
        let arcNormal = a.cross(b)
        guard let line = projection.centerVector.cross(arcNormal).normalized() else {
            // `a` and `b` (nearly) share a great circle with the centre — degenerate;
            // the midpoint direction is a finite, harmless fallback.
            return a.adding(b).normalized() ?? a
        }
        return line.dot(a.adding(b)) >= 0 ? line : SphereVector(x: -line.x, y: -line.y, z: -line.z)
    }

    // MARK: - Open arcs (the terminator line)

    func visibleArcs() -> [[ProjectedPoint]] {
        let nodes = boundary()
        guard !nodes.isEmpty else { return [] }

        // No crossings: the ring is wholly visible (one arc) or wholly culled (none).
        if !nodes.contains(where: { if case .crossing = $0 { return true } else { return false } })
        {
            let points = nodes.compactMap { node -> ProjectedPoint? in
                if case .vertex(let p) = node { return p } else { return nil }
            }
            return points.isEmpty ? [] : [points]
        }

        // Start at an ENTER crossing so each arc is collected whole (a run may wrap the
        // cyclic seam), then cut a new arc at every ENTER.
        let count = nodes.count
        guard
            let start = nodes.firstIndex(where: {
                if case .crossing(_, true) = $0 { return true } else { return false }
            })
        else { return [] }

        var arcs: [[ProjectedPoint]] = []
        var current: [ProjectedPoint] = []
        for step in 0...count {
            let node = nodes[(start + step) % count]
            switch node {
            case .vertex(let p):
                current.append(p)
            case .crossing(let p, let isEnter):
                current.append(p)
                if isEnter {
                    // A leave then immediately an enter: close the run and open the next.
                    if current.count >= 2 { arcs.append(current) }
                    current = [p]
                }
            }
        }
        return arcs
    }

    // MARK: - Closed polygons (fills)

    /// Clip the ring to closed fill polygons: the visible arcs woven together with the
    /// rim arcs that close them (Weiler–Atherton against the disc). A ring wholly on the
    /// near hemisphere is returned as itself; wholly on the far side, not at all.
    ///
    /// A limb-straddling gap is closed along the rim, never with a chord (the band bug),
    /// and the closure follows the rim in the direction the ring's orientation demands.
    /// A visible arc always lies on the near hemisphere, where the projection preserves
    /// orientation, so the ring's *intrinsic* winding (``ringIsClockwise()``) is the right
    /// and reliable signal — unlike a projected whole-ring area, which a mostly-far-side
    /// ring (Japan seen from the Atlantic) folds and reverses, bridging the long way round
    /// the whole disc. Source order is preserved, so a set of rings whose winding encodes
    /// fill-vs-hole (coastlines with lakes) still fills correctly under the non-zero rule.
    func filledPolygons() -> [[ProjectedPoint]] {
        let nodes = boundary()
        guard !nodes.isEmpty else { return [] }

        let crossings = nodes.indices.compactMap {
            index -> (node: Int, isEnter: Bool, angle: Double)? in
            guard case .crossing(let point, let isEnter) = nodes[index] else { return nil }
            return (index, isEnter, atan2(point.y, point.x))
        }
        // Wholly visible → the ring itself; wholly culled → nothing.
        if crossings.isEmpty {
            let points = nodes.compactMap { node -> ProjectedPoint? in
                if case .vertex(let p) = node { return p } else { return nil }
            }
            return points.count >= 3 ? [points] : []
        }

        // The visible arc that follows each ENTER, up to and including its LEAVE crossing.
        let count = nodes.count
        var arcFromEnter: [Int: (points: [ProjectedPoint], leaveNode: Int)] = [:]
        for crossing in crossings where crossing.isEnter {
            var points: [ProjectedPoint] = []
            collect: for step in 0...count {
                let index = (crossing.node + step) % count
                switch nodes[index] {
                case .vertex(let p):
                    points.append(p)
                case .crossing(let p, _):
                    points.append(p)
                    if step > 0 {
                        arcFromEnter[crossing.node] = (points, index)
                        break collect
                    }
                }
            }
        }

        let clockwise = ringIsClockwise()
        let bridgeTarget = rimBridgeTargets(crossings, clockwise: clockwise)

        // Weave arcs and rim bridges into closed loops until every ENTER is consumed.
        var polygons: [[ProjectedPoint]] = []
        var usedEnter = Set<Int>()
        for crossing in crossings where crossing.isEnter && !usedEnter.contains(crossing.node) {
            var polygon: [ProjectedPoint] = []
            var enterNode = crossing.node
            while !usedEnter.contains(enterNode), let arc = arcFromEnter[enterNode] {
                usedEnter.insert(enterNode)
                polygon.append(contentsOf: arc.points)
                let target = bridgeTarget[arc.leaveNode]!
                polygon.append(
                    contentsOf: rimBridge(
                        fromAngle: rimAngle(nodes[arc.leaveNode]),
                        toAngle: rimAngle(nodes[target]), clockwise: clockwise))
                enterNode = target
            }
            if polygon.count >= 3 { polygons.append(polygon) }
        }
        return polygons
    }

    private func rimAngle(_ node: Node) -> Double {
        if case .crossing(let point, _) = node { return atan2(point.y, point.x) }
        return 0
    }

    /// Whether the ring winds clockwise as seen from outside the sphere — its intrinsic
    /// orientation, independent of the projection centre. Read from the local turn at the
    /// northernmost vertex, which (being an extreme point) is always convex, so its turn
    /// is the whole ring's orientation. Computed in 3-D, so the antimeridian seam and the
    /// poles cannot distort it the way a longitude/latitude signed area would.
    private func ringIsClockwise() -> Bool {
        let n = vectors.count
        var top = 0
        for i in 1..<n where vectors[i].z > vectors[top].z { top = i }
        let before = vectors[(top + n - 1) % n]
        let apex = vectors[top]
        let after = vectors[(top + 1) % n]
        let incoming = SphereVector(
            x: apex.x - before.x, y: apex.y - before.y, z: apex.z - before.z)
        let outgoing = SphereVector(
            x: after.x - apex.x, y: after.y - apex.y, z: after.z - apex.z)
        // A left turn crosses toward the outward normal (apex); a right turn away from it.
        return incoming.cross(outgoing).dot(apex) < 0
    }

    /// For every LEAVE crossing, the node index of the ENTER crossing it bridges to: the
    /// crossing adjacent along the rim in the bridge direction. Crossings alternate
    /// enter/leave around the rim, so that neighbour is always an ENTER.
    private func rimBridgeTargets(
        _ crossings: [(node: Int, isEnter: Bool, angle: Double)], clockwise: Bool
    ) -> [Int: Int] {
        let byAngle = crossings.sorted { $0.angle < $1.angle }
        let m = byAngle.count
        var position: [Int: Int] = [:]
        for (rank, crossing) in byAngle.enumerated() { position[crossing.node] = rank }
        var target: [Int: Int] = [:]
        for crossing in crossings where !crossing.isEnter {
            let rank = position[crossing.node]!
            // Rim angle increases counter-clockwise; bridge the clockwise (decreasing-angle)
            // way for a clockwise ring, the counter-clockwise way otherwise.
            let neighbour = byAngle[clockwise ? (rank - 1 + m) % m : (rank + 1) % m]
            target[crossing.node] = neighbour.node
        }
        return target
    }

    /// Interior rim samples from `fromAngle` to `toAngle` in the given winding direction,
    /// laid down so no chord exceeds `rimChordTarget`. Endpoints are excluded — the
    /// crossing points already carry them.
    private func rimBridge(fromAngle: Double, toAngle: Double, clockwise: Bool) -> [ProjectedPoint]
    {
        let twoPi = 2 * Double.pi
        var sweep = (toAngle - fromAngle).truncatingRemainder(dividingBy: twoPi)
        if clockwise {
            if sweep > 0 { sweep -= twoPi }  // decreasing angle
        } else {
            if sweep < 0 { sweep += twoPi }  // increasing angle
        }
        let steps = max(1, Int((abs(sweep) / Self.rimChordTarget).rounded(.up)))
        guard steps > 1 else { return [] }
        var points: [ProjectedPoint] = []
        points.reserveCapacity(steps - 1)
        for step in 1..<steps {
            let angle = fromAngle + sweep * Double(step) / Double(steps)
            points.append(ProjectedPoint(x: cos(angle), y: sin(angle)))
        }
        return points
    }
}
