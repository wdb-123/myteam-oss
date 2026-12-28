import Foundation

public struct ClientError: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}
