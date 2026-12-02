//
//  GroupValidation.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import SantaAPI

/// Collects every field error of a request, so all of them are reported at once and nothing is
/// saved unless all fields are valid (spec §10).
struct FieldErrors {
    private(set) var errors: [Components.Schemas.FieldError] = []

    mutating func add(_ field: String, _ message: String) {
        errors.append(.init(field: field, message: message))
    }

    /// Throws `validation_failed` listing every error, if there are any.
    func check() throws(APIError) {
        guard errors.isEmpty else { throw APIError(.validationFailed, fieldErrors: errors) }
    }
}

/// Field names in field errors, matching the request bodies.
enum GroupField {
    static let name = "name"
    static let description = "description"
    static let budget = "budget"
    static let budgetAmount = "budget.amountMinor"
    static let budgetCurrency = "budget.currency"
    static let exchangeDate = "exchangeDate"
    static let secretNames = "secretNames"
    static let mySecretName = "mySecretName"
    static let secretName = "secretName"
    static let clear = "clear"
    static let title = "title"
    static let url = "url"
    static let note = "note"
}

/// Checks for the fields of a group (spec §5.3).
enum GroupValidation {
    /// The trimmed name, or an error if it isn't 1 to 80 characters.
    static func name(_ raw: String, into errors: inout FieldErrors) -> String {
        let name = GroupRules.trimmed(raw)
        if !GroupRules.nameLengths.contains(name.count) { errors.add(GroupField.name, FieldErrorMessage.groupName) }
        return name
    }

    /// The trimmed description, nil if blank, or an error if it's over 1000 characters.
    static func description(_ raw: String, into errors: inout FieldErrors) -> String? {
        let description = GroupRules.trimmed(raw)
        if description.count > GroupRules.maximumDescriptionLength {
            errors.add(GroupField.description, FieldErrorMessage.groupDescription)
        }
        return description.isEmpty ? nil : description
    }

    static func budget(_ budget: Components.Schemas.Budget, into errors: inout FieldErrors) -> (amountMinor: Int64, currency: String) {
        if budget.amountMinor < 0 { errors.add(GroupField.budgetAmount, FieldErrorMessage.budgetAmount) }
        if !GroupRules.currencyCodes.contains(budget.currency) {
            errors.add(GroupField.budgetCurrency, FieldErrorMessage.budgetCurrency)
        }
        return (budget.amountMinor, budget.currency)
    }

    /// The date as stored, or an error if it isn't a real `YYYY-MM-DD` date from yesterday (UTC) on.
    static func exchangeDate(_ raw: String, now: Date, into errors: inout FieldErrors) -> String {
        guard let date = CalendarDate(raw) else {
            errors.add(GroupField.exchangeDate, FieldErrorMessage.exchangeDateFormat)
            return raw
        }
        if !GroupRules.isAcceptableExchangeDate(date, now: now) {
            errors.add(GroupField.exchangeDate, FieldErrorMessage.exchangeDatePast)
        }
        return date.description
    }

    /// The trimmed secret name, or an error if it isn't 1 to 30 characters.
    static func secretName(_ raw: String, field: String, into errors: inout FieldErrors) -> String {
        let name = GroupRules.trimmed(raw)
        if !GroupRules.secretNameLengths.contains(name.count) { errors.add(field, FieldErrorMessage.secretName) }
        return name
    }

    /// A secret name exactly when the group uses them (spec §5.6): required in secret-names
    /// groups, and an error in plain ones.
    static func secretName(
        _ raw: String?,
        groupUsesSecretNames: Bool,
        field: String,
        into errors: inout FieldErrors
    ) -> String? {
        if let raw {
            guard groupUsesSecretNames else {
                errors.add(field, FieldErrorMessage.secretNameNotUsed)
                return nil
            }
            return secretName(raw, field: field, into: &errors)
        }
        if groupUsesSecretNames { errors.add(field, FieldErrorMessage.secretNameRequired) }
        return nil
    }

    /// A wishlist item's fields, trimmed: title 1 to 200 characters, an optional http(s) URL
    /// up to 2000, an optional note up to 500. Blank URL and note mean none.
    static func wishlistItem(
        _ input: Components.Schemas.WishlistItemInput
    ) throws(APIError) -> (title: String, url: String?, note: String?) {
        var errors = FieldErrors()
        let title = GroupRules.trimmed(input.title)
        if !GroupRules.wishlistTitleLengths.contains(title.count) { errors.add(GroupField.title, FieldErrorMessage.wishlistTitle) }
        let url = input.url.map(GroupRules.trimmed).flatMap { $0.isEmpty ? nil : $0 }
        if let url, !GroupRules.isAcceptableWishlistURL(url) { errors.add(GroupField.url, FieldErrorMessage.wishlistURL) }
        let note = input.note.map(GroupRules.trimmed).flatMap { $0.isEmpty ? nil : $0 }
        if let note, note.count > GroupRules.maximumWishlistNoteLength { errors.add(GroupField.note, FieldErrorMessage.wishlistNote) }
        try errors.check()
        return (title, url, note)
    }
}
