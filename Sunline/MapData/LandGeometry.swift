import Foundation
import SunlineCore

/// The world's coastlines as closed rings of coordinates, loaded from the compact
/// resource `tools/land_geometry.py` bakes from Natural Earth. This is the only land
/// data the route map has — the map is fully offline, with no MapKit and no network.
///
/// Decoding is a thin, mechanical step: the file stores each ring as a flat integer
/// array `[lon, lat, …]` in units of `1/scale` degree, and this expands them back to
/// ``Coordinate`` values once at load. Projecting them onto the globe is the map's job.
struct LandGeometry: Sendable {
    /// One closed ring per island or continent outline, in the source's order.
    let rings: [[Coordinate]]

    /// The coastline resolution the whole app draws — preview and full-screen alike, from one
    /// shared source. **This is the one-line performance fallback.**
    ///
    /// The app ships the 50m outline (60,642 vertices, 655 KiB) because 110m goes visibly
    /// coarse past ~2× zoom in the full-screen view — Italy collapses to a lump, the Aegean
    /// islands vanish. **Measured on a real iPhone, Release build**, its worst flight: a 50m
    /// rotation frame runs **1.64 ms mean / 2.20 ms worst** against the 16.7 ms 60 fps budget —
    /// ~7× headroom, comfortably smooth in both the preview and full-screen. (An earlier ~33 ms
    /// figure was a `-Onone` Debug measurement and does not reflect the shipping build; do not
    /// reason from it.) Read the live figure on device from the diagnostic panel's **"Rotate,
    /// worst frame"** line, now measured lazily and off the open path.
    ///
    /// **Do NOT reintroduce a level-of-detail swap.** It was tried: switching resolution on
    /// zoom or drag-settle reads as the map *jumping*, not sharpening, because two coastlines
    /// differ by kilometres — a visible pop already at 1.5× (Norway's fjords) and severe by 3×
    /// (Italy's boot). A pop is worse than a permanently coarser coastline, so LOD is off the
    /// table. (A per-*view* split — coarse preview, fine full-screen — was also tried and then
    /// reverted: the measurement above showed the preview holds 50m at 60 fps, so the split had
    /// no justification and cost a second dataset.)
    ///
    /// **FALLBACK:** if a future device ever shows the worst frame exceeding ~16 ms, the
    /// cheapest lever is to lower this resolution (or bake a simplified coastline to a vertex
    /// target in `tools/land_geometry.py`); it touches nothing else. See the `fullscreen-map`
    /// work.
    static let mapResolution = "50m"

    /// The app's single shared coastline, decoded once. The route map (preview and full-screen)
    /// and the off-main performance benchmark all read this, so the 655 KiB file is parsed
    /// exactly once per launch rather than per flight opened.
    static let shared = bundled()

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
