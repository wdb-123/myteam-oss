import Foundation

package struct CursorNote: Codable {
    package let percent: Int
    package let recorded: Date

    package init(percent: Int, recorded: Date) {
        self.percent = percent
        self.recorded = recorded
    }
}
