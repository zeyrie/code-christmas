//
//  APIError.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import HTTPTypes
import SantaAPI

/// Machine-readable error codes (spec §10). The raw value is what clients see in `code`.
enum ErrorCode: String, Sendable, CaseIterable {
    // 400
    case validationFailed = "validation_failed"
    // 401
    case unauthenticated
    case tokenExpired = "token_expired"
    // 403
    case forbidden
    case onboardingRequired = "onboarding_required"
    case accountSuspended = "account_suspended"
    // 404
    case notFound = "not_found"
    // 409
    case groupNotOpen = "group_not_open"
    case groupNotDrawn = "group_not_drawn"
    case groupFull = "group_full"
    case wishlistFull = "wishlist_full"
    case secretNameTaken = "secret_name_taken"
    case settingLocked = "setting_locked"
    case alreadyMember = "already_member"
    case organizerCannotLeave = "organizer_cannot_leave"
    case wouldDropBelowMinimum = "would_drop_below_minimum"
    case appleReauthorizationRequired = "apple_reauthorization_required"
    // 422
    case drawInfeasible = "draw_infeasible"
    case insertionInfeasible = "insertion_infeasible"
    // 429
    case rateLimited = "rate_limited"
    // 500 / 501
    case internalError = "internal_error"
    case notImplemented = "not_implemented"

    var status: HTTPResponse.Status {
        switch self {
        case .validationFailed: .badRequest
        case .unauthenticated, .tokenExpired: .unauthorized
        case .forbidden, .onboardingRequired, .accountSuspended: .forbidden
        case .notFound: .notFound
        case .groupNotOpen, .groupNotDrawn, .groupFull, .wishlistFull, .secretNameTaken,
            .settingLocked, .alreadyMember, .organizerCannotLeave, .wouldDropBelowMinimum, .appleReauthorizationRequired:
            .conflict
        case .drawInfeasible, .insertionInfeasible: .unprocessableContent
        case .rateLimited: .tooManyRequests
        case .internalError: .internalServerError
        case .notImplemented: .notImplemented
        }
    }
}

/// An error that becomes an RFC 9457 problem response. Throw it from any handler.
struct APIError: Error, Sendable {
    var code: ErrorCode
    var detail: String?
    var fieldErrors: [Components.Schemas.FieldError]
    var drawProblems: [Components.Schemas.DrawProblem]
    /// Seconds for `Retry-After`, used with `rate_limited`.
    var retryAfter: Int?

    init(
        _ code: ErrorCode,
        detail: String? = nil,
        fieldErrors: [Components.Schemas.FieldError] = [],
        drawProblems: [Components.Schemas.DrawProblem] = [],
        retryAfter: Int? = nil
    ) {
        self.code = code
        self.detail = detail
        self.fieldErrors = fieldErrors
        self.drawProblems = drawProblems
        self.retryAfter = retryAfter
    }

    static let notImplemented = APIError(.notImplemented, detail: ErrorDetail.notImplemented)

    var problem: Components.Schemas.Problem {
        let status = code.status
        return .init(
            _type: APIContract.Problem.defaultType,
            title: status.reasonPhrase,
            status: status.code,
            detail: detail,
            code: code.rawValue,
            drawProblems: drawProblems.isEmpty ? nil : drawProblems,
            errors: fieldErrors.isEmpty ? nil : fieldErrors
        )
    }
}
