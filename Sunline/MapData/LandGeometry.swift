import Foundation
import SunlineCore

/// The world's coastlines as closed rings of coordinates, loaded from the compact
/// resource `tools/land_geometry.py` bakes from Natural Earth. This is the only land
/// data the route map has — the map is fully offline, with no MapKit and no network.
///
/// Decoding is a thin, mechanical step: the file stores each ring as a flat integer
/// array `[lon, lat, …]` in units of `1/scale` degree, and this expands them back to
/// ``Coordinate`` values once at load. Projecting them onto the globe is the map's job.
struct LandGeometry {
    /// One closed ring per island or continent outline, in the source's order.
    let rings: [[Coordinate]]

    /// The coastline resolution the whole app draws. **This is the one-line performance
    /// fallback.**
    ///
    /// The map ships the 50m outline (60,642 vertices, 655 KiB) because 110m goes visibly
    /// coarse past ~2× zoom in the full-screen view — Italy collapses to a lump, the Aegean
    /// islands vanish. Measured cost: a 50m *rotation* frame is ~11× a 110m one (same
    /// workload, same hardware — 2.1 ms vs 0.2 ms in this machine's Release build; anchored
    /// to the device's ~3 ms 110m frame, ~33 ms). Whether that holds 60 fps during a
    /// sustained rotation drag is read on device from the diagnostic panel's **"Map rotate,
    /// worst frame"** line.
    ///
    /// **FALLBACK:** if that worst-frame figure exceeds ~16 ms (a dropped frame at 60 Hz)
    /// on device, change `"50m"` to `"110m"` here. That is the entire fix — it trades
    /// coastline detail for guaranteed-smooth rotation, and touches nothing else.
    ///
    /// **Do NOT reintroduce a 110m/50m level-of-detail swap.** It was tried: switching
    /// resolution on zoom or on drag-settle reads as the map *jumping*, not sharpening,
    /// because the two coastlines differ by kilometres — a visible pop already at 1.5×
    /// (Norway's fjords, Baltic islands articulate) and severe by 3× (Italy's boot appears,
    /// islands materialise). A pop on every finger-lift is worse than a permanently coarser
    /// coastline, so LOD is off the table. See the `fullscreen-map` work.
    static let mapResolution = "50m"

    /// The bundled land outlines, or an empty set if the resource is missing (the map
    /// then simply shows ocean and the route — a degraded view, never a crash).
    static func bundled(resolution: String = mapResolution) -> LandGeometry {
        guard
            let url = Bundle.main.url(forResource: "land_\(resolution)", withExtension: "json"),
            let data = try? Data(contentsOf: url)
        else { return LandGeometry(rings: []) }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let raw = try? decoder.decode(RawLand.self, from: data) else {
            return LandGeometry(rings: [])
        }

        let scale = raw.metadata.scale
        let rings = raw.rings.map { flat -> [Coordinate] in
            var coordinates: [Coordinate] = []
            coordinates.reserveCapacity(flat.count / 2)
            var index = 0
            while index + 1 < flat.count {
                coordinates.append(
                    Coordinate(
                        latitude: Double(flat[index + 1]) / scale,
                        longitude: Double(flat[index]) / scale
                    )
                )
                index += 2
            }
            return coordinates
        }
        return LandGeometry(rings: rings)
    }

    // MARK: - Compact on-disk form (mirrors tools/land_geometry.py)

    private struct RawLand: Decodable {
        struct Meta: Decodable {
            let scale: Double
            let resolution: String
            let ringCount: Int
            let vertexCount: Int
        }
        let metadata: Meta
        /// Flat `[lon, lat, …]` per ring, in units of `1 / metadata.scale` degree.
        let rings: [[Int]]
    }
}
