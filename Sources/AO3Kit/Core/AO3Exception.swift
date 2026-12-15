import Foundation

/// Errors thrown by AO3Kit operations.
public enum AO3Exception: Error, LocalizedError, Sendable {
    case invalidStatusCode(Int, String?)
    case noBodyReturned
    case parsingError(String, (any Error)?)
    case workNotFound(Int)
    case userNotFound(String)
    case chapterNotFound(Int)
    case tooManyRedirects
    case registeredUsersOnly
    case authenticationFailed(String)
    case sessionExpired
    case notAuthenticated
    case csrfTokenNotFound
    case csrfTokenExpired
    case rateLimited(retryAfter: TimeInterval?)
    case searchUnavailable
    case timeout
    case generic(String)

    public var errorDescription: String? {
        switch self {
        case .invalidStatusCode(let code, let message):
            if let message {
                return "Invalid status code from AO3: \(message)"
            }
            return "Invalid status code from AO3: \(code)"
        case .noBodyReturned:
            return "No body returned from AO3"
        case .parsingError(let context, let error):
            if let error {
                return "\(context): \(error.localizedDescription)"
            }
            return context
        case .workNotFound(let id):
            return "Cannot find work with ID: \(id)"
        case .userNotFound(let username):
            return "Cannot find user: \(username)"
        case .chapterNotFound(let id):
            return "Chapter not found! Either the ID is invalid or doesn't exist in the current work object: \(id)"
        case .tooManyRedirects:
            return "Too many redirects in adult work confirmation!"
        case .registeredUsersOnly:
            return "This work is only available to registered users!"
        case .authenticationFailed(let reason):
            return "Authentication failed: \(reason)"
        case .sessionExpired:
            return "Your session has expired. Please log in again."
        case .notAuthenticated:
            return "You must be logged in to perform this action."
        case .csrfTokenNotFound:
            return "Could not extract authentication token from AO3."
        case .csrfTokenExpired:
            return "Your session token has expired. Please try again."
        case .rateLimited(let retryAfter):
            if let retryAfter {
                return "AO3 rate limit reached. Please retry after \(Int(ceil(retryAfter))) seconds."
            }
            return "AO3 rate limit reached. Please try again later."
        case .searchUnavailable:
            return "AO3 search is temporarily unavailable (HTTP 445). Please try again shortly."
        case .timeout:
            return "AO3 timed out while processing the request (HTTP 504)."
        case .generic(let message):
            return message
        }
    }
}
