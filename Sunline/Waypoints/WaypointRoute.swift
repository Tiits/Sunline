import SunlineCore

/// A push within an open flight's detail column: the waypoint list, or the editor for one
/// waypoint. Value-based so the detail path is explicit state (`navigationDestination(for:)`)
/// rather than a chain of `isPresented` booleans — see ``FlightDetailView`` and ``ContentView``.
///
/// `.editor` carries the whole ``Waypoint`` captured at push time, so the editor seeds its
/// draft from exactly the row that was tapped; the commit still routes through
/// ``FlightReportModel/commitWaypointEdit(id:to:shiftLater:)`` by the waypoint's id.
enum WaypointRoute: Hashable {
    case list
    case editor(Waypoint)
}
