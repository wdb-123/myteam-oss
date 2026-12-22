import Foundation
import MyteamCore

package enum ScheduleDetail: Identifiable {
    case routine(UUID, Date)
    case assigned(DailyAgenda.Task, Date)

    package var id: UUID {
        switch self {
        case .routine(let id, _): id
        case .assigned(let task, _): task.id
        }
    }

    package var day: Date {
        switch self {
        case .routine(_, let day), .assigned(_, let day): day
        }
    }
}
